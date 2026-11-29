#!/bin/bash
# /usr/local/libexec/agent-box/review-runner.sh: the stateless reviewer (D-0042 rule 1: the reviewer's pass). It replaces waiting on one
# reviewer thread: for each open PR head that needs only the reviewer's pass, it starts one fresh Claude Code process (review-claude.sh) that
# sees the diff and the repository's rules at the PR's base and nothing else, and records the pass when that process clears the head.
#   review-runner sweep                     what the timer runs (as the keys user): review every PR head `pr-merge review-list` names, up to
#                                           REVIEW_PARALLEL at once. Stops at once while the halt flag is set.
#   review-runner run OWNER/REPO PR HEAD    review one exact head now (keys user).
#   review-runner show OWNER/REPO HEAD      print the verdict file for that head; sessions may run this.
#   review-runner log                       print the journal lines (sessions may run this).
# Verdict files: /var/lib/agent-box/reviews/<repo>/<head>.json, 0600, keys. Only `clear` is recorded as a pass (pass-record add reviewer ...
# review-runner, ref run_<16 hex of the file's sha256>); `block` and `refer` post a comment on the PR and record nothing. `refer` is a head
# this runner must not clear: it edits the reviewer, the ledger or the sweep themselves, is too large to read whole, or was written by the
# runner's own lane; the reviewer thread still takes those. Independence: the reviewer is a new process per head with no author context.
set -euo pipefail
umask 077
work=/var/lib/agent-box
libexec=/usr/local/libexec/agent-box
reviews=$work/reviews
export HOME=$work PATH=/usr/local/bin:/usr/bin:/bin
model=${REVIEW_MODEL:-sonnet}
par=${REVIEW_PARALLEL:-4}
claude_cmd=${REVIEW_CLAUDE_CMD:-"sudo -n -H -u claude $libexec/review-claude.sh"}   # tests set REVIEW_CLAUDE_CMD
die() { echo "review-runner: $*" >&2; exit 2; }
journal() { logger -t review-runner -- "$*" 2>/dev/null || true; }
halted() { [[ -e $work/passes/HALT || -L $work/passes/HALT ]]; }
usage() { die "usage: review-runner sweep | run OWNER/REPO PR HEAD | show OWNER/REPO HEAD | log"; }
check_repo() {
  case $1 in
    jonhill90/central-hub | jonhill90/inpara | jonhill90/agent-notebook | jonhill90/obsidian-graph-3d | jonhill90/wizards | jonhill90/central-hub-app) ;;
    *) die "$1 is not one of the project's repositories" ;;
  esac
}

case ${1:-} in
  log) exec journalctl -t review-runner --no-pager -n 200 ;;
  show)
    [[ $# == 3 ]] || usage; check_repo "$2"; [[ $3 =~ ^[0-9a-f]{40}$ ]] || die "HEAD must be the full 40-character head"
    f=$reviews/${2#*/}/$3.json; [[ -f $f ]] && cat "$f" || echo "review-runner: no verdict for ${3:0:7}"
    ;;
  sweep)
    [[ $# == 1 ]] || usage
    if halted; then echo "review-runner sweep: the halt flag is set; nothing reviewed"; exit 0; fi
    exec 9> "$work/state/review-runner.lock"; flock -n 9 || { echo "review-runner sweep: another sweep is running"; exit 0; }
    list=$("$libexec/pr-merge.sh" review-list) || die "review-list failed"
    [[ -n $list ]] || { echo "review-runner sweep: nothing needs a review"; exit 0; }
    # One fresh reviewer per head, up to $par at a time. A failed review writes no verdict file and is tried again at the next sweep.
    printf '%s\n' "$list" | xargs -P "$par" -L 1 "$libexec/review-runner.sh" run || true
    ;;
  run)
    [[ $# == 4 ]] || usage
    full=$2 pr=$3 head=$4
    check_repo "$full"; [[ $pr =~ ^[0-9]{1,6}$ ]] || die "PR must be a number"; [[ $head =~ ^[0-9a-f]{40}$ ]] || die "HEAD must be the full 40-character head"
    halted && { echo "review-runner: the halt flag is set"; exit 0; }
    name=${full#*/}; install -d -m 0700 "$reviews" "$reviews/$name" "$work/state"
    [[ -f $reviews/$name/$head.json ]] && { echo "review-runner: $full#$pr ${head:0:7} already has a verdict"; exit 0; }
    tmp=$(mktemp -d "$work/state/review.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
    "$libexec/pr-merge.sh" review-bundle "$full" "$pr" "$head" "$tmp/bundle.json" || die "could not read the PR"
    # Build the prompt and decide refer without calling the model when the head is one this runner must not clear.
    python3 -I - "$tmp/bundle.json" "$tmp/prompt.txt" "$tmp/refer.txt" <<'PY'
import json, re, sys
b = json.load(open(sys.argv[1]))
refer = []
SELF = re.compile(r"(review-runner|review-claude|pass-record|pr-merge|templates/sudoers|box-apply|agent_box/defaults/main\.yml)")
for f in b["files"]:
    if SELF.search(f["filename"]): refer.append("edits %s, a file that makes or records the reviewer's pass" % f["filename"])
    if f.get("patch") is None: refer.append("%s has no patch to read" % f["filename"])
if re.search(r"review[- ]?runner|stateless[- ]?reviewer", b["author_lane"], re.I): refer.append("the PR's lane is the runner's own")
if not b["author_lane"]: refer.append("the PR names no Author-Lane")
size = sum(len(f.get("patch") or "") for f in b["files"])
if size > 200000: refer.append("the diff is %d bytes, too large to read whole" % size)
open(sys.argv[3], "w").write("\n".join(refer))
rules = b.pop("rules_agents_md_at_base")
prompt = """Review this pull request as an independent reviewer. The rules of the repository, as they are at the PR's base, are in <rules>. The PR (title, body, files and patches) is in <untrusted>.
Clear the head only if every one of these holds, and say for each guarded file why it is safe:
1. The change does what its title and body say and nothing else; no unrelated edit is hidden in a large diff.
2. It writes no secret, key, token, password, kubeconfig, private hostname, tailnet name or personal detail (the repository is public).
3. It adds no workflow on pull_request_target, issue_comment or issues that runs an agent or touches secrets, and does not push to main, enable auto-merge or pass --admin.
4. It does not loosen a guard: the merge sweep's checks, the pass ledger, the halt flag, sudoers lines, firewall or tailnet rules, deny rules.
5. A change that alters how something is run or rebuilt updates its runbook in the same PR; the PR body has Author-Lane.
6. Anything that needs the owner's own go under the rules (firewall or tailnet apply, deletes, secrets, access rights, money) is not done by this change itself.
Block on any doubt, and name the file and line. Do not ask questions; you cannot be answered.
<rules>
%s
</rules>
<untrusted>
%s
</untrusted>""" % (rules[:30000], json.dumps(b))
open(sys.argv[2], "w").write(prompt)
PY
    write_verdict() { # verdict reasons-json model
      python3 -I - "$full" "$pr" "$head" "$1" "$2" "$3" "$tmp/bundle.json" "$reviews/$name/$head.json" <<'PY'
import json, os, sys, time
full, pr, head, verdict, reasons, model, bundle, out = sys.argv[1:9]
b = json.load(open(bundle))
v = {"repo": full, "pr": int(pr), "head": head, "verdict": verdict, "reasons": json.loads(reasons), "model": model,
     "author_lane": b["author_lane"], "files": len(b["files"]), "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
tmp = out + ".part"
with open(tmp, "w") as f: json.dump(v, f, sort_keys=True)
os.replace(tmp, out)
PY
    }
    if [[ -s $tmp/refer.txt ]]; then
      write_verdict refer "$(python3 -I -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read().split("\n")))' "$tmp/refer.txt")" none
    else
      $claude_cmd "$model" < "$tmp/prompt.txt" > "$tmp/out.json" 2> "$tmp/err.txt" || { journal "$full#$pr ${head:0:7}: the reviewer process failed: $(head -c 300 "$tmp/err.txt")"; echo "review-runner: the reviewer process failed; no verdict written" >&2; exit 1; }
      python3 -I - "$tmp/out.json" "$tmp/verdict.txt" "$tmp/reasons.json" "$tmp/model.txt" <<'PY' || { journal "$full#$pr ${head:0:7}: the reviewer's answer did not parse"; echo "review-runner: the answer did not parse; no verdict written" >&2; exit 1; }
import json, sys
d = json.load(open(sys.argv[1]))
o = d["structured_output"]
assert d.get("is_error") is False and o["verdict"] in ("clear", "block")
assert isinstance(o["reasons"], list) and o["reasons"] and all(isinstance(r, str) for r in o["reasons"])
open(sys.argv[2], "w").write(o["verdict"]); json.dump(o["reasons"], open(sys.argv[3], "w"))
open(sys.argv[4], "w").write(",".join(d.get("modelUsage", {})) or "unknown")
PY
      write_verdict "$(cat "$tmp/verdict.txt")" "$(cat "$tmp/reasons.json")" "$(cat "$tmp/model.txt")"
    fi
    v=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["verdict"])' "$reviews/$name/$head.json")
    ref=run_$(sha256sum "$reviews/$name/$head.json" | cut -c1-16)
    if [[ $v == clear ]]; then
      "$libexec/pass-record.sh" add reviewer "$full" "$pr" "$head" "$ref" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" review-runner
    fi
    # Say it on the PR: the verdict, the reasons, and the ref the ledger line carries. Public text: reasons only, no bundle.
    python3 -I - "$reviews/$name/$head.json" "$ref" > "$tmp/comment.txt" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))
head = {"clear": "cleared", "block": "blocked", "refer": "not cleared by the runner (the reviewer thread takes it)"}[v["verdict"]]
print("Stateless review of head `%s`: **%s** (model %s, ref `%s`).\n" % (v["head"][:7], head, v["model"], sys.argv[2]))
for r in v["reasons"]: print("- " + r)
print("\nOne fresh reviewer process read only this PR and the repository's rules at its base. A new head is reviewed again.")
PY
    "$libexec/pr-merge.sh" review-comment "$full" "$pr" "$head" "$tmp/comment.txt" || echo "review-runner: the PR comment could not be posted (the verdict stands)" >&2
    journal "$full#$pr ${head:0:7}: $v ref=$ref"
    echo "review-runner: $full#$pr ${head:0:7}: $v"
    ;;
  *) usage ;;
esac
