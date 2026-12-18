#!/usr/bin/env bash
# Fast-forward the read-only Hermes workspace mirrors of central-hub and central-hub-app from origin/main, as the hermes
# user, from hermes-repo-mirror-sync.timer (role vps_app_host). A mirror with local changes is fetched, not merged.
# agent-notebook is not mirrored here: its one copy is the read-only rsync in knowledge/agent-notebook
# (sync-agent-notebook.sh), bound read-only into every profile.
set -euo pipefail
repos=${HERMES_MIRROR_REPOS:-/home/hermes/data/workspace/repos}
for r in "$repos/central-hub" "$repos/central-hub-app"; do
  [ -d "$r/.git" ] || continue
  git -C "$r" fetch --prune origin
  if [ -z "$(git -C "$r" status --porcelain)" ]; then
    git -C "$r" merge --ff-only origin/main || true
  fi
done
