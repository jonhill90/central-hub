#!/bin/bash
# Post-job hook (ACTIONS_RUNNER_HOOK_JOB_COMPLETED): sweep per-job temporary files from /tmp
# after each job completes so the EmptyDir volume never hits its sizeLimit on this long-lived
# runner pod. Leave .NET/CLR runtime extract directories and diagnostic pipes untouched.
set -euo pipefail
TMP_DIR=${TMP_CLEAN_DIR:-/tmp}
[[ -d "$TMP_DIR" ]] || exit 0
shopt -s dotglob nullglob
for entry in "$TMP_DIR"/*; do
  base=${entry##*/}
  case "$base" in
    .net|.net-*|clr-debug-pipe-*|dotnet-*|CoreFxPipe_*) continue ;;
  esac
  if [[ -L "$entry" ]]; then
    rm -f -- "$entry" 2>/dev/null || true
    continue
  fi
  if [[ -d "$entry" ]]; then
    find "$entry" -type d -exec chmod u+rwx -- {} + 2>/dev/null || true
  fi
  rm -rf -- "$entry" 2>/dev/null || true
done
