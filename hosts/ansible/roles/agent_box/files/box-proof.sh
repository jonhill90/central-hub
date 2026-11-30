#!/bin/bash
# /usr/local/libexec/agent-box/box-proof.sh: read-only proof of what the box installed, for a session whose user cannot
# open the root-only files. Runs as root through sudo; it writes nothing, makes no network call and takes no path.
#   box-proof apply-log           the last 50 lines of /var/log/box-apply.log (box-apply's one JSON line per run)
#   box-proof digest-pass <HEAD>  the reviewer's recorded digest passes whose from or to commit is that 40-hex head,
#                                 from /var/lib/agent-box/passes/limits.jsonl (pass-record digest-pass writes it)
#   box-proof caps                the pickup cap of each project in /var/lib/agent-box/pickup.json: project, cap
#                                 (1 when the file sets none); never the repository, pull request number or anything else
# Every line printed goes through one filter that replaces a token-like value (a GitHub token, a bearer value, a private
# key block line, an sk- key) with [filtered]. Nothing but these three fixed files is opened; the head is checked
# against ^[0-9a-f]{40}$ before use and is never put in a path or a command line of another program except grep -F.
set -euo pipefail
umask 077

log=/var/log/box-apply.log
ledger=/var/lib/agent-box/passes/limits.jsonl
target=/var/lib/agent-box/pickup.json
export PATH=/usr/local/bin:/usr/bin:/bin

usage() { echo "usage: box-proof apply-log | digest-pass <40-hex head> | caps" >&2; exit 2; }
filter() {
  sed -E \
    -e 's/(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})/[filtered]/g' \
    -e 's/([Bb]earer|[Tt]oken|[Pp]assword|[Ss]ecret)([" :=]+)[A-Za-z0-9._~+\/=-]{12,}/\1\2[filtered]/g' \
    -e 's/sk-[A-Za-z0-9_-]{20,}/[filtered]/g' \
    -e 's/-----(BEGIN|END)[A-Z ]*PRIVATE KEY-----.*/[filtered]/g'
}

case ${1:-} in
  apply-log)
    [[ $# == 1 ]] || usage
    [[ -f $log ]] || { echo "box-proof: $log does not exist yet"; exit 0; }
    tail -n 50 -- "$log" | filter
    ;;
  digest-pass)
    [[ $# == 2 && $2 =~ ^[0-9a-f]{40}$ ]] || usage
    [[ -f $ledger ]] || { echo "box-proof: no digest pass is recorded yet"; exit 0; }
    grep -F -- "$2" "$ledger" | filter || echo "box-proof: no digest pass names ${2:0:7}"
    ;;
  caps)
    [[ $# == 1 ]] || usage
    [[ -f $target ]] || { echo "box-proof: $target does not exist"; exit 0; }
    python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1])).get("projects", {})
for name in sorted(d):
    cap = d[name].get("cap", 1) if isinstance(d[name], dict) else 1
    print(f"{name} cap={cap}")
' "$target" | filter
    ;;
  *) usage ;;
esac
