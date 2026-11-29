#!/bin/bash
# /usr/local/libexec/agent-box/pickup-gate.sh: run one task's `done-check` command from a copy of notebook main, for the
# pickup scan's close gate (pickup-scan.py). Root runs it (the scan's user `keys` has one sudo line for it) and drops to
# the user `pickup-gate` before the command starts: no group, no keys, no sudo, no new privileges, a network namespace
# with no interface, a time limit, a private copy that is deleted after. Installed by the agent_box role; root owns it.
#   pickup-gate.sh /var/lib/agent-box/gate/<folder>   (the folder holds main's files and `.done-check`, one command line)
# Prints the last 20 lines of the command's output. Exit: the command's exit code (124 when the limit hit);
# 99 when the gate itself could not run (bad folder, no command, no user).
set -uo pipefail
base=/var/lib/agent-box/gate
user=pickup-gate
limit=${PICKUP_GATE_SECONDS:-120}
[[ $# == 1 ]] || { echo "usage: pickup-gate.sh <folder under $base>" >&2; exit 99; }
src=$(realpath -e -- "$1" 2>/dev/null) || exit 99
[[ $src == "$base"/* && -d $src && ! -L $1 && -f $src/.done-check ]] || exit 99
id -u "$user" >/dev/null 2>&1 || exit 99
cmd=$(head -n 1 -- "$src/.done-check")
[[ -n $cmd ]] || exit 99
work=$(mktemp -d /var/lib/agent-box/gate-run.XXXXXX) || exit 99
trap 'rm -rf --one-file-system "$work"' EXIT
cp -a --no-dereference -- "$src/." "$work/" || exit 99
rm -f -- "$work/.done-check"
unshare --net true 2>/dev/null || exit 99    # no network namespace: refuse rather than run a check online
chown -R "$user:$user" "$work" || exit 99
chmod 0700 "$work"
out=$(cd "$work" && env -i HOME="$work" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
  unshare --net setpriv --reuid="$user" --regid="$user" --clear-groups --no-new-privs \
  timeout -k 5 "$limit" bash -c "$cmd" 2>&1)
code=$?
printf '%s\n' "$out" | tail -n 20
exit "$code"
