#!/usr/bin/env bash
# Deterministic AST-only Graphify graph refresh for read-only Hermes repo mirrors and agent-notebook.
# Runs via hermes-graphify-sync.timer (role vps_app_host). Stages clean copies outside the git mirrors
# (excluding .git, symlinks, and any existing graphify-out), runs `graphify update` inside the hermes
# container as the unprivileged hermes user with provider API keys unset ($0 LLM calls), validates the
# generated graph.json, and atomically swaps each output into /home/hermes/data/knowledge/graphify-out/.
set -euo pipefail
umask 077

HOME_DIR="${HERMES_HOME_DIR:-/home/hermes}"
CONTAINER="${HERMES_CONTAINER:-hermes}"
CONTAINER_DATA="${HERMES_CONTAINER_DATA:-/opt/data}"
GRAPHIFY_BIN="${HERMES_GRAPHIFY_BIN:-/usr/local/bin/graphify}"
LOCK_FILE="${HERMES_GRAPHIFY_LOCK:-/run/hermes-graphify-sync.lock}"

exec 9>"$LOCK_FILE"
flock -n 9 || { echo "hermes-graphify-sync already running"; exit 0; }

if ! command -v rsync >/dev/null 2>&1; then
  echo "hermes-graphify-sync: rsync is required" >&2
  exit 1
fi
if ! command -v docker >/dev/null 2>&1; then
  echo "hermes-graphify-sync: docker is required" >&2
  exit 1
fi

check_no_symlink_chain() {
  local target="$1"
  local must_exist="${2:-1}"
  case "$target" in
    /*) ;;
    *) echo "hermes-graphify-sync: refusing non-absolute path: $target" >&2; exit 1 ;;
  esac
  local cur=""
  local part
  local IFS=/
  for part in $target; do
    [ -n "$part" ] || continue
    if [ "$part" = "." ] || [ "$part" = ".." ]; then
      echo "hermes-graphify-sync: refusing traversal segment in path: $target" >&2
      exit 1
    fi
    cur="${cur}/${part}"
    if [ -L "$cur" ]; then
      echo "hermes-graphify-sync: refusing symlinked path component: $cur" >&2
      exit 1
    fi
    if [ -e "$cur" ] && [ ! -d "$cur" ]; then
      echo "hermes-graphify-sync: path component is not a directory: $cur" >&2
      exit 1
    fi
  done
  if [ "$must_exist" = "1" ] && [ ! -d "$target" ]; then
    echo "hermes-graphify-sync: required directory missing: $target" >&2
    exit 1
  fi
}

DATA_DIR="${HOME_DIR}/data"
KNOWLEDGE_DIR="${DATA_DIR}/knowledge"
OUT_DIR="${KNOWLEDGE_DIR}/graphify-out"

check_no_symlink_chain "$HOME_DIR" 1
check_no_symlink_chain "$DATA_DIR" 1
check_no_symlink_chain "$KNOWLEDGE_DIR" 0
check_no_symlink_chain "$OUT_DIR" 0

runuser -u hermes -- mkdir -p "$KNOWLEDGE_DIR" "$OUT_DIR"
runuser -u hermes -- chmod 0750 "$KNOWLEDGE_DIR" "$OUT_DIR"
check_no_symlink_chain "$KNOWLEDGE_DIR" 1
check_no_symlink_chain "$OUT_DIR" 1

stage_root="$(runuser -u hermes -- mktemp -d "${KNOWLEDGE_DIR}/.graphify-stage-XXXXXX")"
cleanup() {
  if [ -n "${stage_root:-}" ] && [ ! -L "$stage_root" ] && [ -d "$stage_root" ]; then
    case "$stage_root" in
      "${KNOWLEDGE_DIR}/.graphify-stage-"*)
        runuser -u hermes -- rm -rf -- "$stage_root"
        ;;
    esac
  fi
}
trap cleanup EXIT

swap_root="$(runuser -u hermes -- mktemp -d "${OUT_DIR}/.swap-XXXXXX")"
cleanup_all() {
  if [ -n "${swap_root:-}" ] && [ ! -L "$swap_root" ] && [ -d "$swap_root" ]; then
    case "$swap_root" in
      "${OUT_DIR}/.swap-"*)
        runuser -u hermes -- rm -rf -- "$swap_root"
        ;;
    esac
  fi
  cleanup
}
trap cleanup_all EXIT

stage_base="$(basename "$stage_root")"
failures=0
updated=0

corpora=(
  "central-hub:${DATA_DIR}/workspace/repos/central-hub"
  "central-hub-app:${DATA_DIR}/workspace/repos/central-hub-app"
  "agent-notebook:${DATA_DIR}/knowledge/agent-notebook"
)

for entry in "${corpora[@]}"; do
  name="${entry%%:*}"
  src="${entry#*:}"
  check_no_symlink_chain "$src" 0
  if [ ! -d "$src" ]; then
    echo "hermes-graphify-sync: skip ${name} (source directory absent)"
    continue
  fi

  dst="${OUT_DIR}/${name}"
  check_no_symlink_chain "$dst" 0

  stage_src="${stage_root}/${name}"
  container_stage_src="${CONTAINER_DATA}/knowledge/${stage_base}/${name}"
  stage_out="${stage_src}/graphify-out"
  runuser -u hermes -- mkdir -p "$stage_src"
  # Copy only regular files and directories as hermes; exclude .git, symlinks, and any stray graphify-out.
  if ! runuser -u hermes -- rsync -rt --no-links --exclude=.git --exclude=graphify-out --exclude='.graphify-stage-*' \
      --chmod=D0750,F0640 "${src}/" "${stage_src}/"; then
    echo "hermes-graphify-sync: failed to stage ${name}" >&2
    failures=$((failures + 1))
    continue
  fi

  # Seed prior graphify-out so `graphify update` can run incrementally without dirtying the mirror.
  if [ -d "$dst" ]; then
    runuser -u hermes -- mkdir -p "$stage_out"
    if ! runuser -u hermes -- rsync -rt --no-links --chmod=D0750,F0640 "${dst}/" "${stage_out}/"; then
      echo "hermes-graphify-sync: failed to seed prior graph for ${name}" >&2
      failures=$((failures + 1))
      continue
    fi
  fi

  # Clear provider API keys in the exec environment so AST-only updates never trigger LLM calls.
  if ! docker exec -u hermes "$CONTAINER" env \
      -u OPENAI_API_KEY \
      -u ANTHROPIC_API_KEY \
      -u OPENROUTER_API_KEY \
      -u GEMINI_API_KEY \
      -u GOOGLE_API_KEY \
      -u XAI_API_KEY \
      "$GRAPHIFY_BIN" update "$container_stage_src"; then
    echo "hermes-graphify-sync: graphify update failed for ${name}" >&2
    failures=$((failures + 1))
    continue
  fi

  if [ ! -d "$stage_out" ] || [ -L "$stage_out" ] || [ ! -f "${stage_out}/graph.json" ] || [ -L "${stage_out}/graph.json" ]; then
    echo "hermes-graphify-sync: missing or invalid graph.json after update for ${name}" >&2
    failures=$((failures + 1))
    continue
  fi

  if [ -n "$(runuser -u hermes -- find "$stage_out" -type l -print -quit)" ]; then
    echo "hermes-graphify-sync: refusing symlink inside generated output for ${name}" >&2
    failures=$((failures + 1))
    continue
  fi

  runuser -u hermes -- chmod -R u=rwX,g=rX,o= "$stage_out"

  # Atomic same-filesystem swap with rollback if moving the new output into place fails.
  new_dir="${swap_root}/${name}.new"
  old_dir="${swap_root}/${name}.old"
  runuser -u hermes -- mv "$stage_out" "$new_dir"
  if [ -d "$dst" ]; then
    runuser -u hermes -- mv "$dst" "$old_dir"
  fi
  if ! runuser -u hermes -- mv "$new_dir" "$dst"; then
    if [ -d "$old_dir" ]; then
      runuser -u hermes -- mv "$old_dir" "$dst" || true
    fi
    echo "hermes-graphify-sync: atomic swap failed for ${name}" >&2
    failures=$((failures + 1))
    continue
  fi
  if [ -d "$old_dir" ]; then
    runuser -u hermes -- rm -rf -- "$old_dir"
  fi
  runuser -u hermes -- rm -rf -- "$stage_src"
  updated=$((updated + 1))
  echo "hermes-graphify-sync: ok ${name}"
done

if [ "$failures" -gt 0 ]; then
  echo "hermes-graphify-sync: completed with ${failures} failure(s), ${updated} updated" >&2
  exit 1
fi
echo "hermes-graphify-sync: done updated=${updated}"
