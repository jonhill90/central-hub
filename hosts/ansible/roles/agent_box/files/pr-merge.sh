#!/bin/bash
# /usr/local/libexec/agent-box/pr-merge.sh: check or squash-merge pull requests as the GitHub App
# "Central Hub Agents", under D-0031 and D-0042. It runs as user `keys`; sessions may run only `check` through sudo,
# so a session never sees the App key.
#   pr-merge check OWNER/REPO PR_NUMBER HEAD_SHA   read the PR and print its verdict; changes nothing.
#   pr-merge merge OWNER/REPO PR_NUMBER HEAD_SHA   the same, then squash-merge pinned to HEAD_SHA (no sudo line gives it to a session).
#   pr-merge lane  OWNER/REPO PR_NUMBER            print the PR body's Author-Lane label (pass-record uses it).
#   pr-merge review-list                           print "OWNER/REPO PR HEAD" for each open, non-draft PR whose only missing piece is the
#                                                  reviewer's pass and that has no verdict file yet (review-runner.sh reads this).
#   pr-merge review-bundle OWNER/REPO PR HEAD OUT  write what a stateless reviewer reads, as JSON, to OUT: the PR's title, body, lane,
#                                                  the changed files with their patches, and the repository's AGENTS.md at the PR's base.
#   pr-merge review-comment OWNER/REPO PR HEAD FILE  post FILE as a comment on the PR, only while its head is still HEAD.
#   pr-merge sweep                                 what the systemd timer runs: for each open, non-draft PR, the same checks, then
#                                                  merge (a guarded path also needs the reviewer's recorded pass). Skips everything while
#                                                  the halt flag is set. It is not GitHub's auto-merge.
# The verdict is decided by pr-merge-verdict.py from files this script fetches: the checks, a clean merge, the ledger of passes,
# and the fold-in checks for a status change. It never enables auto-merge,
# never passes --admin and does not delete the branch (the repositories delete merged branches themselves).
set -euo pipefail
umask 077

repos=(jonhill90/central-hub jonhill90/inpara jonhill90/agent-notebook jonhill90/obsidian-graph-3d jonhill90/wizards jonhill90/central-hub-app)
usage() { echo "usage: pr-merge check|merge OWNER/REPO PR_NUMBER HEAD_SHA | lane OWNER/REPO PR_NUMBER | review-list | review-bundle OWNER/REPO PR_NUMBER HEAD_SHA OUT | review-comment OWNER/REPO PR_NUMBER HEAD_SHA FILE | sweep" >&2; exit 2; }
action=${1:-}
case $action in
  check | merge) [[ $# == 4 ]] || usage ;;
  lane) [[ $# == 3 ]] || usage ;;
  review-bundle | review-comment) [[ $# == 5 ]] || usage ;;
  review-list | sweep) [[ $# == 1 ]] || usage ;;
  *) usage ;;
esac
check_repo() {
  case $1 in
    jonhill90/central-hub | jonhill90/inpara | jonhill90/agent-notebook | jonhill90/obsidian-graph-3d | jonhill90/wizards | jonhill90/central-hub-app) ;;
    *) echo "pr-merge: $1 is not one of the project's repositories" >&2; exit 2 ;;
  esac
}
full=${2:-}; pr=${3:-}; head=${4:-}
if [[ $action != sweep && $action != review-list ]]; then
  check_repo "$full"
  [[ $pr =~ ^[0-9]{1,6}$ ]] || { echo "pr-merge: PR_NUMBER must be a number" >&2; exit 2; }
  if [[ $action != lane ]]; then
    [[ $head =~ ^[0-9a-f]{40}$ ]] || { echo "pr-merge: HEAD_SHA must be the full 40-character head" >&2; exit 2; }
  fi
fi

keys=/etc/agent-keys
work=/var/lib/agent-box
passes=$work/passes
libexec=/usr/local/libexec/agent-box
settings=$work/ci-runner.json   # holds github_app_id; private, written by the agent_box role
export HOME=$work PATH=/usr/local/bin:/usr/bin:/bin

[[ -f $settings ]] || { echo "pr-merge: $settings is missing" >&2; exit 1; }
app_id=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["github_app_id"])' "$settings")

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# One GitHub API call, with the bearer token in BEARER. The token goes to curl as a config line on
# stdin, never as an argument, because any local user can read arguments from /proc/<pid>/cmdline.
# On an error it prints the status and GitHub's message (never a token) and fails.
api() {
  local out code
  out=$(printf 'header = "Authorization: Bearer %s"\n' "$BEARER" |
    curl -sS -K - -w '\n%{http_code}' -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@") || return 1
  code=${out##*$'\n'}
  out=${out%$'\n'*}
  if [[ $code != 2* ]]; then
    printf 'pr-merge: GitHub returned %s for %s: %s\n' "$code" "${*: -1}" \
      "$(printf '%s' "$out" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("message", ""))' 2>/dev/null)" >&2
    return 1
  fi
  printf '%s' "$out"
}


# The installation token for one repository, cut down to what a merge needs. Commit statuses are asked
# for first and dropped if the installation has not accepted them: GitHub Actions reports check
# runs, and only older tools report statuses.
mint() {
  BEARER=$jwt api -X POST \
    -d "{\"repositories\":[\"$name\"],\"permissions\":$1}" \
    "https://api.github.com/app/installations/$inst/access_tokens" |
    python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])'
}
errf=$(mktemp "$work/state/pr-merge-err.XXXXXX")
tmp=$(mktemp -d "$work/state/pr-merge.XXXXXX")
trap 'rm -rf "$tmp" "$errf"' EXIT

# Sets name, base, tok and have_status for one repository.
setup_repo() {
  full=$1; name=${full#*/}; base=https://api.github.com/repos/$full
  local now; now=$(date +%s)
  jwt="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url).$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now - 60)) $((now + 540)) "$app_id" | b64url)"
  jwt="$jwt.$(printf '%s' "$jwt" | openssl dgst -sha256 -sign "$keys/github-app.pem" | b64url)"
  inst=$(BEARER=$jwt api "https://api.github.com/repos/$full/installation" |
    python3 -I -c 'import json,sys; print(json.load(sys.stdin)["id"])') ||
    { echo "pr-merge: no App installation on $full" >&2; return 1; }
  have_status=1
  tok=$(mint '{"contents":"write","pull_requests":"write","checks":"read","statuses":"read"}' 2>"$errf") || {
    # Only a 422 from GitHub means a permission was not accepted; any other failure (network, 5xx,
    # a bad key) stops here instead of quietly dropping the status check.
    grep -q 'returned 422' "$errf" || { cat "$errf" >&2; echo "pr-merge: no installation token" >&2; return 1; }
    have_status=0
    tok=$(mint '{"contents":"write","pull_requests":"write","checks":"read"}') ||
      { echo "pr-merge: no installation token (has the installation accepted contents and pull requests write, and checks read?)" >&2; return 1; }
    echo "pr-merge: the installation has not accepted Commit statuses (read); legacy statuses are not checked" >&2
  }
  # A second token with Actions (read) alone, only to tell which workflow made each check run. Without it the verdict
  # counts every run, as before, so a failure here never passes anything.
  atok=$(mint '{"actions":"read"}' 2>/dev/null) || atok=
}
gh() { BEARER=$tok api "$@"; }

# GitHub's compare, up to 3 pages of 100 files, merged into one JSON file.
fetch_compare() { # out basehead
  local out=$1 bh=$2 p
  for p in 1 2 3; do gh "$base/compare/$bh?per_page=100&page=$p" > "$tmp/cmp.$p.json" || return 1; done
  python3 -I - "$out" "$tmp"/cmp.[123].json <<'PY'
import json, sys
out, parts = sys.argv[1], [json.load(open(p)) for p in sys.argv[2:]]
merged = dict(parts[0]); seen = {}
for p in parts:
    for f in p.get("files", []): seen[f["filename"]] = f
merged["files"] = list(seen.values())
json.dump(merged, open(out, "w"))
PY
}

# The PR's changed files, every page: GitHub lists at most 3000 files for a PR, 100 to a page, so up to 30 pages. A page of fewer
# than 100 ends the list. If page 30 is still full, the list is cut short and the verdict refuses the PR (3000 files or more).
fetch_pr_files() { # pr out
  local pr=$1 out=$2 p n
  : > "$tmp/files.parts"
  for p in $(seq 1 30); do
    gh "$base/pulls/$pr/files?per_page=100&page=$p" > "$tmp/files.$p.json" || return 1
    n=$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$tmp/files.$p.json") || return 1
    echo "$tmp/files.$p.json" >> "$tmp/files.parts"
    [[ $n -lt 100 ]] && break
  done
  python3 -I - "$out" "$tmp/files.parts" <<'PY'
import json, sys
out, parts = sys.argv[1], open(sys.argv[2]).read().split()
files = []
for p in parts: files += json.load(open(p))
json.dump(files, open(out, "w"))
PY
}

# Fetches everything the verdict needs into $tmp/d, then runs pr-merge-verdict.py. Sets verdict (last line) and
# out (all lines). Returns 1 if a fetch failed (nothing is decided on a failed read).
evaluate() { # pr head
  local pr=$1 head=$2 d=$tmp/d
  rm -rf "$d"; mkdir -p "$d/content/base" "$d/content/head" "$d/approved"
  gh "$base/pulls/$pr" > "$d/pr.json" || return 1
  fetch_pr_files "$pr" "$d/files.json" || return 1
  # Only to explain a "blocked" (the verdict names unverified commits); it decides nothing, so a failed read just leaves it out.
  gh "$base/pulls/$pr/commits?per_page=100" > "$d/commits.json" 2>/dev/null || rm -f "$d/commits.json"
  gh "$base/commits/$head/check-runs?per_page=100" > "$d/checks.json" || return 1
  # Which workflow and event made each check run, so a run is not counted once a newer run of the same job passed. A failed
  # read leaves the file out, and then the verdict counts every run, as before.
  { [[ -n $atok ]] && BEARER=$atok api "$base/actions/runs?head_sha=$head&per_page=100" > "$d/runs.json" 2>/dev/null; } || rm -f "$d/runs.json"
  if [[ $have_status == 1 ]]; then gh "$base/commits/$head/status" > "$d/status.json" || return 1; else echo '{}' > "$d/status.json"; fi
  [[ -f $passes/$name/$head.jsonl ]] && cp "$passes/$name/$head.jsonl" "$d/ledger.jsonl" || true
  [[ -f $work/reviews/$name/$head.json ]] && cp "$work/reviews/$name/$head.json" "$d/review.json" || true
  if [[ $full == jonhill90/central-hub ]]; then
    local recs
    recs=$(python3 -I -c '
import json, re, sys
for f in json.load(open(sys.argv[1])):
    n = f["filename"]
    if (re.match(r"^docs/(decisions|standards)/[^/]+\.md$", n) and not n.endswith("README.md")) or n == "hosts/ansible/roles/agent_box/defaults/main.yml": print(n)
' "$d/files.json" | head -20)
    if [[ -n $recs ]]; then
      fetch_compare "$d/compare-head.json" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["base"]["sha"])' "$d/pr.json")...$head" || return 1
      local mb path q
      mb=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["merge_base_commit"]["sha"])' "$d/compare-head.json") || return 1
      while IFS= read -r path; do
        q=$(python3 -I -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$path")
        for side in base head; do
          ref=$mb; [[ $side == head ]] && ref=$head
          # Only a 404 means the file is absent at that commit (new at the base, removed at the head); any other failure
          # (a 5xx, a rate limit) fails the evaluation, and the verdict refuses a changed record whose head content is missing.
          if gh "$base/contents/$path?ref=$ref" > "$tmp/c.json" 2>"$errf"; then
            python3 -I -c 'import base64,json,sys; sys.stdout.write(base64.b64decode(json.load(open(sys.argv[1]))["content"]).decode())' "$tmp/c.json" > "$d/content/$side/$q" || return 1
          else
            grep -q 'returned 404' "$errf" || { cat "$errf" >&2; return 1; }
          fi
        done
        ac=$(sed -n 's/^  approved-commit: \([0-9a-f]\{40\}\)$/\1/p' "$d/content/head/$q" | head -1)
        if [[ -n $ac ]]; then
          fetch_compare "$d/approved/$ac.compare.json" "$mb...$ac" 2>/dev/null || rm -f "$d/approved/$ac.compare.json"
          [[ -f $passes/$name/$ac.jsonl ]] && cp "$passes/$name/$ac.jsonl" "$d/approved/$ac.jsonl" || true
        fi
      done <<< "$recs"
    fi
  fi
  out=$(python3 -I "$libexec/pr-merge-verdict.py" "$full" "$pr" "$head" "$d") || return 1
  verdict=${out##*$'\n'}
}

# Squash-merge pinned to the head, then say on the PR which passes it rested on.
do_merge() { # pr head
  local pr=$1 head=$2 res sha
  res=$(gh -X PUT -d "{\"merge_method\":\"squash\",\"sha\":\"$head\"}" "$base/pulls/$pr/merge") || return 1
  sha=$(printf '%s' "$res" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("sha",""))')
  echo "pr-merge: merged, commit ${sha:0:7}"
  python3 -I - "$tmp/d/ledger.jsonl" "$sha" "$head" > "$tmp/comment.txt" <<'PY' || true
import json, sys
path, sha, head = sys.argv[1:4]
print("Merged by the box's sweep (D-0042 rule 2) at head `%s` as `%s`, on these recorded passes:\n" % (head[:7], sha[:7]))
print("| role | relay | relay time | recorder |\n|---|---|---|---|")
for line in open(path):
    o = json.loads(line)
    print("| %s | `%s` | %s | %s |" % (o["role"], o["relay_ref"], o["relay_time"], o["recorder"]))
print("\nOne identity records each pass, so a line is the recorder's word with the relay id it gave.")
PY
  python3 -I -c 'import json,sys; print(json.dumps({"body": open(sys.argv[1]).read()}))' "$tmp/comment.txt" > "$tmp/comment.json" 2>/dev/null &&
    gh -X POST -d @"$tmp/comment.json" "$base/issues/$pr/comments" > /dev/null || echo "pr-merge: the PR comment could not be posted (the merge stands)" >&2
}

# Writes the stateless reviewer's input for one exact head to $out: the PR as GitHub shows it, every changed file with its patch, and
# the repository's AGENTS.md as it is at the PR's base (never the head's copy, so a PR cannot rewrite the rules it is judged by).
bundle() { # pr head out
  local pr=$1 head=$2 out=$3 d=$tmp/b
  rm -rf "$d"; mkdir -p "$d"
  gh "$base/pulls/$pr" > "$d/pr.json" || return 1
  fetch_pr_files "$pr" "$d/files.json" || return 1
  gh "$base/contents/AGENTS.md?ref=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["base"]["sha"])' "$d/pr.json")" > "$d/rules.json" 2>/dev/null || echo '{}' > "$d/rules.json"
  python3 -I - "$d" "$head" "$full" "$pr" "$out" <<'PY'
import base64, json, sys
d, head, full, pr, out = sys.argv[1:6]
p = json.load(open(d + "/pr.json"))
if p["head"]["sha"] != head or p.get("state") != "open":
    sys.exit("the PR head moved or the PR is not open")
import re
m = re.search(r"^Author-Lane:[ \t]*(.+?)[ \t]*$", p.get("body") or "", re.M)
rules = json.load(open(d + "/rules.json")).get("content", "")
json.dump({"repo": full, "pr": int(pr), "head": head, "title": p["title"], "body": (p.get("body") or "")[:6000],
           "author_lane": m.group(1) if m else "", "base": p["base"]["ref"],
           "rules_agents_md_at_base": base64.b64decode(rules).decode(errors="replace") if rules else "",
           "files": [{k: f.get(k) for k in ("filename", "status", "additions", "deletions", "patch")} for f in json.load(open(d + "/files.json"))]},
          open(out, "w"))
PY
}

halted() { [[ -e $passes/HALT || -L $passes/HALT ]]; }   # a flag that exists in any state, even unreadable, stops the sweep

case $action in
  lane)
    setup_repo "$full"
    lane=$(gh "$base/pulls/$pr" | python3 -I -c '
import json, re, sys
m = re.search(r"^Author-Lane:[ \t]*([A-Za-z0-9][A-Za-z0-9 _-]{0,60}?)[ \t]*$", json.load(sys.stdin).get("body") or "", re.M)
print(m.group(1) if m else "")') || exit 1
    [[ -n $lane ]] || { echo "pr-merge: no Author-Lane line" >&2; exit 1; }
    echo "$lane"
    exit 0
    ;;
  review-bundle)
    setup_repo "$full"
    bundle "$pr" "$head" "$4" || { echo "pr-merge: the review bundle could not be made" >&2; exit 1; }
    ;;
  review-comment)
    setup_repo "$full"
    [[ -f $5 ]] || { echo "pr-merge: $5 is not a file" >&2; exit 2; }
    [[ $(gh "$base/pulls/$pr" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["head"]["sha"])') == "$head" ]] || { echo "pr-merge: the head moved; no comment" >&2; exit 1; }
    python3 -I -c 'import json,sys; print(json.dumps({"body": open(sys.argv[1]).read()[:8000]}))' "$5" > "$tmp/c.json"
    gh -X POST -d @"$tmp/c.json" "$base/issues/$pr/comments" > /dev/null
    ;;
  review-list)
    # Read-only. A PR is listed when the verdict's one reason is the reviewer's missing pass and no verdict file exists for its head:
    # a head the runner already judged (clear or block) is not judged again, a new head is.
    for r in "${repos[@]}"; do
      setup_repo "$r" || continue
      gh "$base/pulls?state=open&per_page=100" > "$tmp/open.json" || continue
      while read -r n h; do
        [[ -f $work/reviews/$name/$h.json ]] && continue
        evaluate "$n" "$h" || continue
        case $verdict in "NOT GREEN: no ledger" | "NOT GREEN: ledger lacks reviewer") echo "$r $n $h" ;; esac
      done < <(python3 -I -c '
import json, sys
for p in sorted(json.load(open(sys.argv[1])), key=lambda p: p["number"]):
    if not p.get("draft"): print(p["number"], p["head"]["sha"])' "$tmp/open.json")
    done
    ;;
  check | merge)
    if [[ $action == merge ]] && halted; then echo "pr-merge: the halt flag is set; nothing merged" >&2; exit 1; fi
    # Printed on every run, as the keys user (the flag's folder is 0700 keys): a caller that cannot read the folder must not
    # guess "not halted" from a failed test, so it requires exactly "HALT: clear" (the Mac's checked merge does).
    if halted; then echo "HALT: set"; else echo "HALT: clear"; fi
    setup_repo "$full"
    evaluate "$pr" "$head" || { echo "pr-merge: a GitHub read failed; nothing decided" >&2; exit 1; }
    [[ $out == *$'\n'* ]] && echo "${out%$'\n'*}"
    echo "pr-merge: $full#$pr ${head:0:7}: $verdict"
    case $verdict in GREEN) ;; OWNER:*) exit 3 ;; *) exit 1 ;; esac
    [[ $action == merge ]] || exit 0
    halted && { echo "pr-merge: the halt flag is set; nothing merged" >&2; exit 1; }
    do_merge "$pr" "$head"
    ;;
  sweep)
    if halted; then echo "pr-merge sweep: the halt flag is set; nothing merged"; logger -t pr-merge "sweep skipped: halt flag set" 2>/dev/null || true; exit 0; fi
    for r in "${repos[@]}"; do
      setup_repo "$r" || { echo "pr-merge sweep: $r skipped (no token)"; continue; }
      gh "$base/pulls?state=open&per_page=100" > "$tmp/open.json" || { echo "pr-merge sweep: $r skipped (could not list PRs)"; continue; }
      # Oldest first (GitHub lists the newest first, so a stream of new PRs would starve an older one that is green).
      while read -r n h; do
        # Every open PR is judged: one that changes no guarded path needs no recorded pass (pr-merge-verdict.py).
        # A merge makes GitHub work out every other open PR's mergeability again, and until it has, it reports mergeable=null
        # (shown as None): ask again, a few seconds apart, so one run can merge every green PR, one at a time, each judged
        # after the one before it.
        # A cheap look first, to keep a 2-minute sweep inside GitHub's hourly limit for the App: a PR whose head still
        # has a check queued or running can't be GREEN yet, so it costs one read, not the verdict's six or more.
        if gh "$base/commits/$h/check-runs?per_page=100" > "$tmp/pre.json" 2>/dev/null && python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1])); runs = c.get("check_runs", [])
sys.exit(0 if c.get("total_count", len(runs)) == len(runs) and any(r.get("status") != "completed" for r in runs) else 1)' "$tmp/pre.json"; then
          echo "pr-merge sweep: $r#$n ${h:0:7}: waiting on checks"; continue
        fi
        tries=0 failed=0
        while :; do
          evaluate "$n" "$h" || { failed=1; break; }
          [[ $verdict == *"mergeable=None"* && $tries -lt 3 ]] || break
          tries=$((tries + 1)); sleep "${SWEEP_RECHECK_SECONDS:-10}"
        done
        [[ $failed == 0 ]] || { echo "pr-merge sweep: $r#$n skipped (a GitHub read failed)"; continue; }
        [[ $out == *$'\n'* ]] && echo "${out%$'\n'*}"
        echo "pr-merge sweep: $r#$n ${h:0:7}: $verdict"
        [[ $verdict == GREEN ]] || continue
        halted && { echo "pr-merge sweep: halted before the merge of $r#$n"; exit 0; }
        do_merge "$n" "$h" || echo "pr-merge sweep: $r#$n merge call failed"
      done < <(python3 -I -c '
import json, sys
for p in sorted(json.load(open(sys.argv[1])), key=lambda p: p["number"]):
    if not p.get("draft"): print(p["number"], p["head"]["sha"])  # a draft is never merged, so it costs no reads' "$tmp/open.json")
    done
    ;;
esac
