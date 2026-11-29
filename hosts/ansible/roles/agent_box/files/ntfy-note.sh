#!/bin/bash
# /usr/local/libexec/agent-box/ntfy-note.sh: publish one fixed-format line to c1's ntfy, with the box's publish-only
# token, so an alert reaches the owner when GitHub posts are failing (the pickup scan calls it after two failed
# findings posts in a row; TASK-0432). It runs as user `keys`; no session has a sudo line for it.
#   ntfy-note post N   N findings (1 to 999): "pickup-scan: N finding(s) on the agent box at <time>; GitHub posts failed twice."
#   ntfy-note log      the last 20 runs from the wrapper's own log.
# The address is `url` in /var/lib/agent-box/ntfy-note.json, which the agent_box role writes from agent_box_ntfy_note
# (private, set in the inventory). The token is the file <keys>/ntfy/agent-box.token, made by playbooks/ntfy-access.yml.
# Neither is ever printed, logged or passed as an argument: curl reads the token from a config line on stdin. A missing
# token or address is one printed line and exit 1, never a crash.
set -euo pipefail
umask 077

usage() { echo "usage: ntfy-note post N | log" >&2; exit 2; }
action=${1:-}
case $action in
  post) [[ $# == 2 ]] || usage ;;
  log) [[ $# == 1 ]] || usage ;;
  *) usage ;;
esac
what=${2:-}
if [[ $action == post && ! $what =~ ^[1-9][0-9]{0,2}$ ]]; then
  echo "ntfy-note: post takes a count of findings from 1 to 999" >&2
  exit 2
fi

keys=/etc/agent-keys
work=/var/lib/agent-box
target=$work/ntfy-note.json
tokenf=$keys/ntfy/agent-box.token
logf=$work/state/ntfy-note.log
export HOME=$work PATH=/usr/local/bin:/usr/bin:/bin

if [[ $action == log ]]; then
  [[ -f $logf ]] || { echo "ntfy-note: no runs yet"; exit 0; }
  tail -n 20 "$logf"
  exit 0
fi

note() { # result, then detail: one line in the log and in the journal; never the address or the token
  printf '%s post %s %s %s\n' "$(date -u +%FT%TZ)" "$what" "$1" "${2:-}" >> "$logf" 2>/dev/null || true
  logger -t ntfy-note "post $what $1 ${2:-}" 2>/dev/null || true
}
die() { note "$1" "${2:-}"; echo "ntfy-note: ${3:-$2}" >&2; exit 1; }

[[ -f $target ]] || die failed "no-address" "$target is missing; set agent_box_ntfy_note and run the agent_box role"
url=$(python3 -I -c 'import json,sys
print(json.load(open(sys.argv[1])).get("url",""))' "$target" 2>/dev/null) || die failed "bad-address" "$target is not readable JSON"
[[ $url =~ ^https?://[^[:space:]]+$ ]] || die failed "bad-address" "$target holds no https address"
[[ -s $tokenf ]] || die failed "no-token" "no publish token at $tokenf; make it with playbooks/ntfy-access.yml"
tok=$(head -n 1 "$tokenf" | tr -d '[:space:]')
[[ -n $tok ]] || die failed "no-token" "the token file at $tokenf is empty"

text="pickup-scan: $what finding(s) on the agent box at $(date -u +%FT%TZ); GitHub posts failed twice in a row."
code=$(printf 'header = "Authorization: Bearer %s"\n' "$tok" |
  curl -sS -K - -o /dev/null -w '%{http_code}' -X POST -H "Title: Agent box" -H "Priority: high" -H "Tags: warning" \
    --data-binary "$text" "$url") || die failed "curl" "ntfy did not answer"
[[ $code == 200 ]] || die failed "publish-$code" "ntfy returned $code for the line"
note posted "ok"
echo "ntfy-note: sent one line through ntfy"
