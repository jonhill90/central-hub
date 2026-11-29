#!/usr/bin/env bash
# review-runner.sh: one verdict file per head; only `clear` records a pass; files that make the reviewer are referred, not cleared; a forged
# review-runner ledger line is refused by pass-record and not counted by the verdict script. The model call, pr-merge and logger are faked.
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd); files=$root/hosts/ansible/roles/agent_box/files
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
check() { if [[ $2 == *"$3"* ]]; then echo "ok   $1"; else echo "FAIL $1: $2"; fail=1; fi; }
mkdir -p "$t/libexec" "$t/work/state" "$t/bin"
for f in review-runner pass-record; do
  sed "s|^work=/var/lib/agent-box|work=$t/work|; s|^libexec=/usr/local/libexec/agent-box|libexec=$t/libexec|" "$files/$f.sh" > "$t/libexec/$f.sh"; chmod +x "$t/libexec/$f.sh"
done
cp "$t/libexec/review-runner.sh" "$t/rr.sh"
# fake pr-merge: bundle writes $BUNDLE; comment copies the body next to the verdicts
cat > "$t/libexec/pr-merge.sh" <<'F'
#!/bin/bash
case $1 in
  review-bundle) cp "$BUNDLE" "$5" ;;
  review-comment) cp "$5" "$(dirname "$0")/../work/comment.txt" ;;
  *) exit 1 ;;
esac
F
chmod +x "$t/libexec/pr-merge.sh"
printf '#!/bin/bash\ncat > "$(dirname "$0")/prompt.seen"\ncat "$FAKE_ANSWER"\n' > "$t/bin/claude-fake"; chmod +x "$t/bin/claude-fake"
export REVIEW_CLAUDE_CMD="$t/bin/claude-fake"
H=$(printf 'a%.0s' $(seq 40)); H2=$(printf 'b%.0s' $(seq 40)); H3=$(printf 'c%.0s' $(seq 40)); H4=$(printf 'd%.0s' $(seq 40)); F=jonhill90/central-hub
bundle() { # head file lane
  python3 -I -c 'import json,sys; json.dump({"repo":"jonhill90/central-hub","pr":7,"head":sys.argv[1],"title":"fix: x","body":"b","author_lane":sys.argv[3],"base":"main","rules_agents_md_at_base":"RULES-AT-BASE","files":[{"filename":sys.argv[2],"status":"modified","additions":1,"deletions":0,"patch":"+x"}]},open(sys.argv[4],"w"))' "$1" "$2" "$3" "$t/b.json"
  export BUNDLE=$t/b.json
}
answer() { printf '{"is_error":false,"structured_output":{"verdict":"%s","reasons":["%s"]},"modelUsage":{"claude-sonnet-5-5":{}}}' "$1" "$2" > "$t/ans.json"; export FAKE_ANSWER=$t/ans.json; }
rr() { bash "$t/rr.sh" "$@" 2>&1; echo "rc=$?"; }
led() { cat "$t/work/passes/central-hub/$1.jsonl" 2>/dev/null; }

bundle $H docs/x.md plan; answer clear "matches its title"
out=$(rr run $F 7 $H); check "a clear head exits 0" "$out" "rc=0"
check "a clear head is recorded as the reviewer by the review-runner" "$(led $H)" '"recorder": "review-runner"'
check "the ledger ref is run_ and 16 hex" "$(led $H)" '"relay_ref": "run_'
check "the prompt carries the rules at the base" "$(cat "$t/bin/prompt.seen")" "RULES-AT-BASE"
check "the comment says cleared" "$(cat "$t/work/comment.txt")" "cleared"
out=$(rr run $F 7 $H); check "a head with a verdict is not reviewed twice" "$out" "already has a verdict"
[[ $(led $H | wc -l) == 1 ]] && echo "ok   one ledger line" || { echo "FAIL ledger lines"; fail=1; }

bundle $H2 docs/y.md plan; answer block "adds a password on line 3"
out=$(rr run $F 7 $H2); check "a blocked head exits 0" "$out" "rc=0"
[[ -z $(led $H2) ]] && echo "ok   a blocked head records no pass" || { echo "FAIL block recorded"; fail=1; }
check "the comment says blocked" "$(cat "$t/work/comment.txt")" "blocked"

bundle $H3 hosts/ansible/roles/agent_box/files/pass-record.sh plan; answer clear "fine"
out=$(rr run $F 7 $H3); check "a PR that edits pass-record is referred" "$out" "rc=0"
check "its verdict file says refer" "$(bash "$t/rr.sh" show $F $H3 2>&1)" '"verdict": "refer"'
[[ -z $(led $H3) ]] && echo "ok   a referred head records no pass" || { echo "FAIL refer recorded"; fail=1; }

bundle $H4 docs/z.md "Stateless reviewer runner"; answer clear "fine"
out=$(rr run $F 7 $H4); check "the runner's own lane is referred" "$out" "rc=0"; check "that verdict is refer" "$(bash "$t/rr.sh" show $F $H4 2>&1)" '"verdict": "refer"'

# a model failure writes no verdict, so the next sweep tries again
H5=$(printf 'e%.0s' $(seq 40)); bundle $H5 docs/q.md plan; printf '#!/bin/bash\nexit 1\n' > "$t/bin/claude-bad"; chmod +x "$t/bin/claude-bad"
out=$(REVIEW_CLAUDE_CMD="$t/bin/claude-bad" rr run $F 7 $H5); check "a failed model call exits 1" "$out" "rc=1"
out=$(bash "$t/rr.sh" show $F $H5 2>&1); check "and writes no verdict" "$out" "no verdict"

# forging: a session that names itself review-runner has no verdict file to point at
R=run_0123456789abcdef; T=2026-11-14T13:00:00Z; H6=$(printf 'f%.0s' $(seq 40))
out=$(bash "$t/libexec/pass-record.sh" add reviewer $F 9 $H6 $R $T review-runner 2>&1; echo "rc=$?"); check "a review-runner line with no verdict file is refused" "$out" "rc=2"
out=$(bash "$t/libexec/pass-record.sh" add council-a $F 7 $H $R $T review-runner 2>&1; echo "rc=$?"); check "the review-runner records only the reviewer role" "$out" "rc=2"
out=$(bash "$t/libexec/pass-record.sh" add reviewer $F 7 $H cmsg_ABCDEFGHIJKL $T review-runner 2>&1; echo "rc=$?"); check "a cmsg ref is refused for the review-runner" "$out" "rc=2"

# the verdict script counts a review-runner line only with its matching verdict file
d=$t/d; mkdir -p "$d"; led $H > "$d/ledger.jsonl"; cp "$t/work/reviews/central-hub/$H.json" "$d/review.json"
roles() { python3 -I -c '
import importlib.util, sys
s = importlib.util.spec_from_file_location("v", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
r, l, e = m.read_ledger(sys.argv[2] + "/ledger.jsonl", "jonhill90/central-hub", sys.argv[3], 7, sys.argv[2])
print(sorted(r), e)' "$files/pr-merge-verdict.py" "$d" "$H"; }
check "the verdict script counts the line with its file" "$(roles)" "['reviewer']"
rm "$d/review.json"; check "and not without the file" "$(roles)" "[] None"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["reasons"]=["edited after the fact"]; json.dump(d,open(p,"w"))' "$t/work/reviews/central-hub/$H.json"
cp "$t/work/reviews/central-hub/$H.json" "$d/review.json"; check "and not when the file was changed after the pass" "$(roles)" "[] None"
# pr-merge.sh review-bundle OWNER/REPO PR HEAD OUT: the real script must write to the fifth argument (it once wrote to the fourth, the head)
real=$files/pr-merge.sh
check "review-bundle writes to its fifth argument" "$(grep -n 'bundle "\$pr" "\$head"' "$real")" '"$5"'
check "review-comment reads its fifth argument" "$(grep -n -A2 '^  review-comment)' "$real")" '$5'
exit $fail
