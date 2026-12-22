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

  # Run with a minimal allowlisted environment so Graphify inherits zero container credentials.
  if ! docker exec -u hermes "$CONTAINER" env -i \
      PATH=/usr/local/bin:/usr/bin:/bin \
      HOME=/tmp \
      LANG=C.UTF-8 \
      LC_ALL=C.UTF-8 \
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

  # Publish files in place using O_NOFOLLOW dir_fds, staging each file via O_CREAT|O_EXCL|O_NOFOLLOW + fsync
  # and atomically replacing graph.json last (zero gap where graph.json disappears, zero symlink TOCTOU,
  # zero rollback deletion risk).
  if ! runuser -u hermes -- python3 -I -c '
import os, secrets, stat, sys

out_dir, name, src_dir = sys.argv[1], sys.argv[2], sys.argv[3]
if not name or "/" in name or name in (".", "..") or "\x00" in name:
    raise SystemExit("invalid corpus name")

DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
NONBLOCK = getattr(os, "O_NONBLOCK", 0)
CHUNK = 1024 * 1024

def open_dir_chain(raw, create_leaf=False):
    if not raw.startswith("/"):
        raise SystemExit(f"non-absolute path: {raw}")
    parts = [p for p in raw.split("/") if p]
    if not parts or any(p in (".", "..") for p in parts):
        raise SystemExit(f"invalid path: {raw}")
    fd = os.open("/", DIR_FLAGS)
    for idx, part in enumerate(parts):
        try:
            nfd = os.open(part, DIR_FLAGS, dir_fd=fd)
        except FileNotFoundError:
            if not create_leaf or idx < len(parts) - 1:
                os.close(fd)
                raise SystemExit(f"missing directory: {raw}")
            os.mkdir(part, 0o750, dir_fd=fd)
            nfd = os.open(part, DIR_FLAGS, dir_fd=fd)
            os.fchmod(nfd, 0o750)
        except OSError:
            os.close(fd)
            raise SystemExit(f"symlink or non-directory in path: {part}")
        os.close(fd)
        fd = nfd
    return fd

def open_subdir(parent_fd, part, create=False):
    if not part or "/" in part or part in (".", "..") or "\x00" in part:
        raise SystemExit(f"invalid directory entry: {part}")
    try:
        fd = os.open(part, DIR_FLAGS, dir_fd=parent_fd)
    except FileNotFoundError:
        if not create:
            raise
        os.mkdir(part, 0o750, dir_fd=parent_fd)
        fd = os.open(part, DIR_FLAGS, dir_fd=parent_fd)
        os.fchmod(fd, 0o750)
    except OSError:
        raise SystemExit(f"symlink or non-directory: {part}")
    st = os.fstat(fd)
    if not stat.S_ISDIR(st.st_mode):
        os.close(fd)
        raise SystemExit(f"not a directory: {part}")
    return fd

def fsync_dir(fd):
    try:
        os.fsync(fd)
    except OSError:
        pass

def collect_tree(root_fd):
    dirs = set()
    files = []
    def walk(dfd, rel):
        for entry in sorted(os.listdir(dfd)):
            st = os.stat(entry, dir_fd=dfd, follow_symlinks=False)
            if stat.S_ISLNK(st.st_mode):
                raise SystemExit(f"refusing symlink in generated output: {entry}")
            if stat.S_ISDIR(st.st_mode):
                sub_rel = rel + (entry,)
                dirs.add(sub_rel)
                sfd = open_subdir(dfd, entry, create=False)
                try:
                    walk(sfd, sub_rel)
                finally:
                    os.close(sfd)
            elif stat.S_ISREG(st.st_mode):
                files.append((rel, entry))
            else:
                raise SystemExit(f"refusing non-regular entry in generated output: {entry}")
    walk(root_fd, ())
    return dirs, files

def ensure_rel_dir(base_fd, rel):
    cur = os.dup(base_fd)
    for part in rel:
        nxt = open_subdir(cur, part, create=True)
        os.close(cur)
        cur = nxt
    os.fchmod(cur, 0o750)
    return cur

def publish_file(s_root_fd, d_root_fd, rel, fname):
    s_dir = ensure_rel_dir(s_root_fd, rel)
    d_dir = ensure_rel_dir(d_root_fd, rel)
    tmp = f".{fname}.tmp-{secrets.token_hex(8)}"
    tfd = None
    try:
        sfd = os.open(fname, os.O_RDONLY | os.O_NOFOLLOW | NONBLOCK, dir_fd=s_dir)
        try:
            sst = os.fstat(sfd)
            if not stat.S_ISREG(sst.st_mode):
                raise SystemExit(f"source entry is not a regular file: {fname}")
            try:
                dst_st = os.stat(fname, dir_fd=d_dir, follow_symlinks=False)
                if not stat.S_ISREG(dst_st.st_mode):
                    raise SystemExit(f"refusing to replace non-regular destination entry: {fname}")
            except FileNotFoundError:
                pass
            tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o640, dir_fd=d_dir)
            while True:
                buf = os.read(sfd, CHUNK)
                if not buf:
                    break
                view = memoryview(buf)
                written = 0
                while written < len(view):
                    n = os.write(tfd, view[written:])
                    if n <= 0:
                        raise SystemExit(f"short write publishing {fname}")
                    written += n
            os.fchmod(tfd, 0o640)
            os.fsync(tfd)
            os.close(tfd)
            tfd = None
        finally:
            os.close(sfd)
        os.replace(tmp, fname, src_dir_fd=d_dir, dst_dir_fd=d_dir)
        fsync_dir(d_dir)
    except Exception:
        if tfd is not None:
            os.close(tfd)
        try:
            os.unlink(tmp, dir_fd=d_dir)
        except OSError:
            pass
        raise
    finally:
        os.close(s_dir)
        os.close(d_dir)

def prune_stale(d_root_fd, keep_dirs, keep_files):
    def walk(dfd, rel):
        for entry in list(os.listdir(dfd)):
            try:
                st = os.stat(entry, dir_fd=dfd, follow_symlinks=False)
            except FileNotFoundError:
                continue
            if stat.S_ISLNK(st.st_mode):
                raise SystemExit(f"refusing symlink in destination output: {entry}")
            if stat.S_ISDIR(st.st_mode):
                sub_rel = rel + (entry,)
                sfd = open_subdir(dfd, entry, create=False)
                try:
                    walk(sfd, sub_rel)
                finally:
                    os.close(sfd)
                if sub_rel not in keep_dirs:
                    try:
                        os.rmdir(entry, dir_fd=dfd)
                    except OSError:
                        pass
            elif stat.S_ISREG(st.st_mode):
                if (rel, entry) not in keep_files:
                    os.unlink(entry, dir_fd=dfd)
    walk(d_root_fd, ())
    fsync_dir(d_root_fd)

out_fd = open_dir_chain(out_dir, create_leaf=False)
try:
    dst_fd = open_subdir(out_fd, name, create=True)
finally:
    os.close(out_fd)
src_fd = open_dir_chain(src_dir, create_leaf=False)
try:
    src_dirs, src_files = collect_tree(src_fd)
    if ((), "graph.json") not in src_files:
        raise SystemExit("graph.json missing from generated output")
    os.fchmod(dst_fd, 0o750)
    ordered = sorted(src_files, key=lambda item: (item == ((), "graph.json"), item))
    for rel, fname in ordered:
        publish_file(src_fd, dst_fd, rel, fname)
    prune_stale(dst_fd, src_dirs, set(src_files))
finally:
    os.close(src_fd)
    os.close(dst_fd)
' "$OUT_DIR" "$name" "$stage_out"; then
    echo "hermes-graphify-sync: atomic publish failed for ${name}" >&2
    failures=$((failures + 1))
    continue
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
