#!/usr/bin/env bash
set -euo pipefail

AGENT_NAME="${AGENT_NAME:-unknown}"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
REPOS_DIR="$WORKSPACE_ROOT/repos"
WORKTREES_DIR="$WORKSPACE_ROOT/worktrees"
BUNDLES_DIR="$WORKSPACE_ROOT/pr-bundles"

usage() {
  cat <<USAGE
Usage:
  worktree-pr.sh create  <repo> <branch>
  worktree-pr.sh test    <repo> <worktree-path>
  worktree-pr.sh bundle  <repo> <worktree-path> <pr-title> [test-summary]
  worktree-pr.sh cleanup <repo> <worktree-path> [branch]
Repos: central-hub | central-hub-app | agent-notebook
USAGE
  exit 2
}

# A repo is one of the three names; anything else (a path, "..", an empty name) is refused.
check_repo() {
  case "${1:-}" in
    central-hub|central-hub-app|agent-notebook) ;;
    *) echo "Unsupported repo: ${1:-}" >&2; exit 1 ;;
  esac
}

# Check that a target folder and every folder above it are real (no symlinks), checked with [ -L ] before any `cd -P`.
check_real_dir() {
  local target="$1" path="" part
  [[ "$target" == /* ]] || { echo "Refusing a relative folder: $target" >&2; exit 1; }
  IFS=/ read -r -a parts <<<"${target#/}"
  for part in "${parts[@]}"; do
    [[ -n "$part" ]] || continue
    case "$part" in .|..) echo "Refusing folder $target" >&2; exit 1 ;; esac
    path="$path/$part"
    [[ ! -L "$path" ]] || { echo "Refusing a symlinked folder on the path: $path" >&2; exit 1; }
  done
}

# The worktrees folder and every folder above it must be real, checked with [ -L ] before any `cd -P`, so a
# symlinked $WORKSPACE_ROOT, $WORKTREES_DIR or ancestor can never become the trusted base for a removal.
check_base() {
  check_real_dir "$WORKTREES_DIR"
}

# A worktree path this script may remove: a real folder (or nothing yet) whose canonical parent is exactly the
# worktrees folder, with a plain child name. Prints that canonical path. Refuses empty, "/", ".", "..", a symlink,
# or anything outside $WORKTREES_DIR, so a bad argument can never reach rm -rf.
safe_worktree() {
  local p="${1:-}" base parent name
  [[ -n "$p" && "$p" != *$'\n'* ]] || { echo "Refusing an empty worktree path" >&2; exit 1; }
  check_base
  mkdir -p "$WORKTREES_DIR"
  check_base
  base="$(cd -P "$WORKTREES_DIR" && pwd)" || exit 1
  name="${p%/}"; name="${name##*/}"
  case "$name" in ''|.|..) echo "Refusing worktree path $p" >&2; exit 1 ;; esac
  [[ ! -L "${p%/}" ]] || { echo "Refusing a symlinked worktree path $p" >&2; exit 1; }
  parent="$(cd -P "$(dirname -- "${p%/}")" 2>/dev/null && pwd)" || { echo "Refusing worktree path $p" >&2; exit 1; }
  [[ "$parent" == "$base" ]] || { echo "Refusing worktree path $p: not directly under $base" >&2; exit 1; }
  if [[ -e "$base/$name" && ! -d "$base/$name" ]]; then echo "Refusing worktree path $p: not a folder" >&2; exit 1; fi
  printf '%s\n' "$base/$name"
}

# Remove a worktree that safe_worktree has checked: git first, then the checked folder itself if git did not.
remove_worktree() {
  local repo_dir="$1" wt
  wt="$(safe_worktree "$2")" || exit 1
  git -C "$repo_dir" worktree remove --force "$wt" 2>/dev/null || { [[ ! -e "$wt" ]] || rm -rf -- "$wt"; }
}

cmd="${1:-}"
[[ -n "$cmd" ]] || usage
shift

case "$cmd" in
  create)
    repo="${1:-}"; branch="${2:-}"
    [[ -n "$repo" && -n "$branch" ]] || usage
    check_repo "$repo"
    repo_dir="$REPOS_DIR/$repo"
    [[ -d "$repo_dir/.git" ]] || { echo "Missing repo: $repo_dir" >&2; exit 1; }
    safe_branch="${branch//\//-}"
    check_base
    wt_dir="$WORKTREES_DIR/${repo}-${safe_branch}"
    if [[ -e "$wt_dir" || -L "$wt_dir" ]]; then
      remove_worktree "$repo_dir" "$wt_dir"
    fi
    wt_dir="$(safe_worktree "$wt_dir")" || exit 1
    git -C "$repo_dir" worktree prune
    if git -C "$repo_dir" show-ref --verify --quiet "refs/heads/$branch"; then
      git -C "$repo_dir" branch -D "$branch" >/dev/null
    fi
    git -C "$repo_dir" worktree add -b "$branch" "$wt_dir" main >&2
    echo "$wt_dir"
    ;;

  test)
    repo="${1:-}"; wt_dir="${2:-}"
    [[ -n "$repo" && -d "$wt_dir" ]] || usage
    case "$repo" in
      central-hub)
        (cd "$wt_dir" && bash .github/spec-check/tests/test_spec_check.sh)
        ;;
      central-hub-app)
        (cd "$wt_dir" && python3 -m unittest discover -s scripts -p "test_check_docs.py" -v)
        ;;
      agent-notebook)
        (cd "$wt_dir" && python3 -m unittest 99-meta/tools/note-ids/test_note_ids.py -v)
        ;;
      *)
        echo "Unsupported repo: $repo" >&2; exit 1
        ;;
    esac
    ;;

  bundle)
    repo="${1:-}"; wt_dir="${2:-}"; pr_title="${3:-}"; test_summary="${4:-verified}"
    [[ -n "$repo" && -d "$wt_dir" && -n "$pr_title" ]] || usage
    check_repo "$repo"
    [[ "$AGENT_NAME" =~ ^[A-Za-z0-9._-]+$ && "$AGENT_NAME" != .* ]] || { echo "Refusing AGENT_NAME $AGENT_NAME" >&2; exit 1; }
    branch="$(git -C "$wt_dir" rev-parse --abbrev-ref HEAD)"
    [[ "$branch" != "main" && "$branch" != "HEAD" ]] || { echo "Refusing to bundle main/detached HEAD" >&2; exit 1; }
    if [[ -n "$(git -C "$wt_dir" status --porcelain)" ]]; then
      echo "Refusing to bundle dirty worktree" >&2; exit 1
    fi
    base_sha="$(git -C "$wt_dir" merge-base main HEAD)"
    head_sha="$(git -C "$wt_dir" rev-parse HEAD)"
    commit_count="$(git -C "$wt_dir" rev-list --count main..HEAD)"
    [[ "$commit_count" -ge 1 ]] || { echo "No commits ahead of main" >&2; exit 1; }

    safe_branch="${branch//\//-}"
    bundle_id="${AGENT_NAME}-${repo}-${safe_branch}-${head_sha:0:8}"
    [[ "$bundle_id" =~ ^[A-Za-z0-9._-]+$ && "$bundle_id" != *..* ]] || { echo "Refusing bundle id $bundle_id" >&2; exit 1; }
    check_real_dir "$BUNDLES_DIR"
    mkdir -p "$BUNDLES_DIR"
    check_real_dir "$BUNDLES_DIR"
    bundles_base="$(cd -P "$BUNDLES_DIR" && pwd)" || exit 1
    out_dir="$bundles_base/$bundle_id"
    [[ ! -L "$out_dir" ]] || { echo "Refusing a symlinked bundle folder $out_dir" >&2; exit 1; }
    rm -rf -- "$out_dir"
    mkdir -p "$out_dir"

    git -C "$wt_dir" bundle create "$out_dir/${repo}.bundle" "main..$branch" >&2
    git -C "$wt_dir" bundle verify "$out_dir/${repo}.bundle" >&2
    git -C "$wt_dir" format-patch --stdout "main..$branch" > "$out_dir/${repo}.patch"

    (cd "$out_dir" && sha256sum "${repo}.bundle" "${repo}.patch" > SHA256SUMS)

    python3 - "$out_dir" "$AGENT_NAME" "$repo" "$branch" "$base_sha" "$head_sha" "$commit_count" "$pr_title" "$test_summary" "$wt_dir" <<'PY'
import json, subprocess, sys
from datetime import datetime, timezone
from pathlib import Path

out_dir = Path(sys.argv[1])
agent, repo, branch, base_sha, head_sha, count, title, test_summary, wt_dir = sys.argv[2:11]
files = subprocess.check_output(["git", "-C", wt_dir, "diff", "--name-only", "main..HEAD"], text=True).splitlines()
checksums = {}
for line in (out_dir / "SHA256SUMS").read_text().splitlines():
    digest, fname = line.split(None, 1)
    checksums[fname] = digest

manifest = {
    "bundle_id": out_dir.name,
    "created_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "agent": agent,
    "repo": repo,
    "base_branch": "main",
    "head_branch": branch,
    "base_sha": base_sha,
    "head_sha": head_sha,
    "commit_count": int(count),
    "pr_title": title,
    "files_changed": files,
    "test_summary": test_summary,
    "handoff_mode": "verified-patch-bundle",
    "artifacts": {
        "git_bundle": f"{repo}.bundle",
        "patch": f"{repo}.patch",
        "checksums": checksums,
    },
}
(out_dir / "pr-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
PY
    echo "$out_dir"
    ;;

  cleanup)
    repo="${1:-}"; wt_dir="${2:-}"; branch="${3:-}"
    [[ -n "$repo" && -n "$wt_dir" ]] || usage
    check_repo "$repo"
    repo_dir="$REPOS_DIR/$repo"
    remove_worktree "$repo_dir" "$wt_dir"
    git -C "$repo_dir" worktree prune
    if [[ -n "$branch" && "$branch" != "main" ]]; then
      git -C "$repo_dir" branch -D "$branch" 2>/dev/null || true
    fi
    ;;

  *)
    usage
    ;;
esac
