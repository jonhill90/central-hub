#!/bin/bash
# /usr/local/libexec/agent-box/box-proof.sh: read-only proof of what the box installed, for a session whose user cannot
# open the root-only log. Runs as root through sudo; it writes nothing, makes no network call and takes no path.
#   box-proof apply-log           the last 50 lines of /var/log/box-apply.log (box-apply's one JSON line per run)
# Every line printed goes through one filter that replaces a token-like value (a GitHub token, a bearer value, a private
# key block line, an sk- key) with [filtered]. Nothing but that one fixed file is opened.
set -euo pipefail
umask 077

log=/var/log/box-apply.log
export PATH=/usr/local/bin:/usr/bin:/bin

usage() { echo "usage: box-proof apply-log" >&2; exit 2; }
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
  *) usage ;;
esac
