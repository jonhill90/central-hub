#!/bin/bash
# Post-job hook (ACTIONS_RUNNER_HOOK_JOB_COMPLETED): sweep per-job temporary files from /tmp
# after each job completes so the EmptyDir volume never hits its sizeLimit on this long-lived
# runner pod. Only live .NET/CLR IPC sockets and FIFOs are preserved; regular files and
# directories under those prefixes are still swept so nothing can grow /tmp unbounded.
set -euo pipefail
TMP_DIR=${TMP_CLEAN_DIR:-/tmp}
[[ -d "$TMP_DIR" ]] || exit 0
shopt -s dotglob nullglob
rc=0
for entry in "$TMP_DIR"/*; do
  base=${entry##*/}
  if [[ -S "$entry" || -p "$entry" ]]; then
    case "$base" in
      clr-debug-pipe-*|dotnet-diagnostic-*|CoreFxPipe_*) continue ;;
    esac
  fi
  if [[ -L "$entry" ]]; then
    if ! rm -f -- "$entry"; then
      echo "job-completed: failed to remove symlink $base" >&2
      rc=1
    fi
    continue
  fi
  if [[ -d "$entry" ]]; then
    find "$entry" -type d -exec chmod u+rwx -- {} + 2>/dev/null || true
  fi
  if ! rm -rf -- "$entry"; then
    echo "job-completed: failed to remove $base" >&2
    rc=1
  fi
done
exit "$rc"
