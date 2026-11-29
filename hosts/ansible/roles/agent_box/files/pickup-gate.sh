#!/bin/bash
# /usr/local/libexec/agent-box/pickup-gate.sh: run one task's `done-check` command on notebook main, for the pickup
# scan's close gate (pickup-scan.py). The scan (user `keys`) has one sudo line for it, with no argument. Nothing but the
# command and the archive crosses to root, and both arrive on stdin: line 1 is the command in base64, the rest is main's
# .tar.gz. Root makes its own run folder, hands it to the user `pickup-gate`, and everything after that, the unpacking
# included, runs as that user with no group, no keys, no sudo, no new privileges, an empty network namespace and a time
# limit. The folder is deleted after. Installed by the agent_box role; root owns it.
# Prints the last 20 lines of the command's output. Exit: the command's exit code (124 when the limit hit);
# 99 when the gate itself could not run (no command, no user, no namespace, no archive).
set -uo pipefail
user=pickup-gate
limit=${PICKUP_GATE_SECONDS:-120}
[[ $# == 0 ]] || exit 99
id -u "$user" >/dev/null 2>&1 || exit 99
unshare --net true 2>/dev/null || exit 99          # no network namespace: refuse rather than run a check online
IFS= read -r enc || exit 99
cmd=$(printf '%s' "$enc" | base64 -d 2>/dev/null) || exit 99
[[ -n $cmd && $cmd != *$'\n'* && ${#cmd} -le 500 ]] || exit 99
run=/run/pickup-gate
mkdir -p "$run" && chmod 0711 "$run" || exit 99
work=$(mktemp -d "$run/run.XXXXXX") || exit 99
trap 'rm -rf --one-file-system "$work"' EXIT
chown "$user:$user" "$work" && chmod 0700 "$work" || exit 99
# One namespace, one user: unpack the archive from stdin, then run the command in the unpacked tree.
out=$(cd "$work" && env -i HOME="$work" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 CHECK="$cmd" LIMIT="$limit" \
  unshare --net setpriv --reuid="$user" --regid="$user" --clear-groups --no-new-privs \
  bash -c 'tar -xz --no-same-owner --no-same-permissions --strip-components=1 -C "$HOME" 2>/dev/null || exit 99
           exec timeout -k 5 "$LIMIT" bash -c "$CHECK"' 2>&1)
code=$?
printf '%s\n' "$out" | tail -n 20
exit "$code"
