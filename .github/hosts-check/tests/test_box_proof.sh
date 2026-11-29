#!/usr/bin/env bash
# The box's box-proof wrapper (hosts/ansible/roles/agent_box/files/box-proof.sh), against throwaway copies of the three
# root-only files it reads:
#   1. apply-log prints the last 50 lines only, and a token-like value on them comes out as [filtered].
#   2. digest-pass <head> prints the ledger lines that name that head and no others, filters token-like values, and
#      refuses an argument that is not 40 hex digits; no match is a message, not an error.
#   3. caps prints project and cap only (1 when none is set), never the repository, the pull request number or a token.
#   4. Anything else is a usage error (exit 2), and nothing is written: the wrapper opens its three files for reading only.
#   5. The wrapper entry runs as root with exactly apply-log, digest-pass * and caps, and the session's sudo line is that.
# Usage: .github/hosts-check/tests/test_box_proof.sh   (needs python3 with jinja2 and pyyaml)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/agent_box
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

sed -e "s|^log=.*|log=$t/box-apply.log|" -e "s|^ledger=.*|ledger=$t/limits.jsonl|" -e "s|^target=.*|target=$t/pickup.json|" \
  "$role/files/box-proof.sh" > "$t/box-proof.sh"
grep -q "log=$t/box-apply.log" "$t/box-proof.sh" && grep -q "target=$t/pickup.json" "$t/box-proof.sh" || { echo "FAIL: paths not replaced"; exit 1; }
run() { out=$(bash "$t/box-proof.sh" "$@" 2>&1); rc=$?; }
h1=$(printf 'a%.0s' $(seq 40)); h2=$(printf 'b%.0s' $(seq 40))

# 1
for i in $(seq 1 60); do echo "{\"run\": $i}"; done > "$t/box-apply.log"
echo '{"run": 61, "note": "token ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ123456 here"}' >> "$t/box-apply.log"
run apply-log
[[ $rc == 0 && $(wc -l <<<"$out") == 50 && $out == *'"run": 61'* && $out != *'"run": 11}'* && $out != *ghp_* && $out == *'[filtered]'* ]] \
  && ok "1. apply-log prints 50 lines and filters a token" || bad "1. rc=$rc lines=$(wc -l <<<"$out")"

# 2
{ echo "{\"from\": \"$h1\", \"to\": \"$h2\", \"digest\": \"d\", \"relay_ref\": \"cmsg_x\"}"
  echo "{\"from\": \"$h2\", \"to\": \"$h2\", \"note\": \"Bearer abcdefghijklmnop12345\"}"
  echo "{\"from\": \"c\", \"to\": \"d\"}"; } > "$t/limits.jsonl"
run digest-pass "$h1"
[[ $rc == 0 && $(wc -l <<<"$out") == 1 && $out == *"$h1"* ]] && ok "2a. digest-pass prints the one line that names the head" || bad "2a. rc=$rc [$out]"
run digest-pass "$h2"
[[ $rc == 0 && $(wc -l <<<"$out") == 2 && $out != *abcdefghijklmnop12345* && $out == *'[filtered]'* ]] && ok "2b. a token-like value is filtered" || bad "2b. [$out]"
run digest-pass "$(printf 'c%.0s' $(seq 40))"
[[ $rc == 0 && $out == *"no digest pass names"* ]] && ok "2c. no match is a message" || bad "2c. rc=$rc [$out]"
run digest-pass 'abc; rm -rf /'
[[ $rc == 2 && $out == usage* ]] && ok "2d. a head that is not 40 hex digits is refused" || bad "2d. rc=$rc [$out]"
run digest-pass
[[ $rc == 2 ]] && ok "2e. no head is refused" || bad "2e. rc=$rc"

# 3
echo '{"projects": {"agent-notebook": {"repo": "agent-notebook", "number": 801, "cap": 3}, "central-hub": {"repo": "agent-notebook", "number": 1077}}, "token": "ghs_ABCDEFGHIJKLMNOPQRSTUVWXYZ1234"}' > "$t/pickup.json"
run caps
[[ $rc == 0 && $out == $'agent-notebook cap=3\ncentral-hub cap=1' ]] && ok "3. caps prints project and cap only" || bad "3. rc=$rc [$out]"

# 4
before=$(cd "$t" && sha256sum box-apply.log limits.jsonl pickup.json)
for args in "" "bogus" "apply-log extra" "caps extra" "digest-pass $h1 extra"; do
  run $args
  [[ $rc == 2 && $out == usage* ]] || bad "4. [$args] rc=$rc [$out]"
done
after=$(cd "$t" && sha256sum box-apply.log limits.jsonl pickup.json)
[[ $before == "$after" ]] && ok "4. other arguments are usage errors and the files are unchanged" || bad "4. a file changed"
grep -n -E '>>|[^>]>[^&/ ]|tee|rm |curl|wget|install ' "$role/files/box-proof.sh" | grep -v -E '^[0-9]+:#|2>&1|>&2|>/dev/null' | grep -q . \
  && bad "4b. the wrapper has a write or network command" || ok "4b. no write or network command in the wrapper"

# 5
python3 - "$root" <<'PY' && ok "5. run as root, exactly three argument forms, session line the same" || bad "5. sudo entry"
import sys, yaml, jinja2
role = sys.argv[1] + "/hosts/ansible/roles/agent_box/"
w = [w for w in yaml.safe_load(open(role + "defaults/main.yml"))["agent_box_wrappers"] if w["name"] == "box-proof"]
assert len(w) == 1 and w[0]["args"] == ["apply-log", "digest-pass *", "caps"] and w[0]["run_as"] == "root" and "session_args" not in w[0] and not w[0].get("runner")
env = jinja2.Environment(loader=jinja2.FileSystemLoader(role + "templates"))
env.filters["regex_replace"] = lambda s, a, b: __import__("re").sub(a, b, s)
env.filters["bool"] = bool
txt = env.get_template("sudoers.j2").render(agent_box_wrappers=w, agent_box_user="sess", agent_box_keys_user="keys",
      agent_box_libexec_dir="/x", agent_box_self_apply=False, agent_box_runner_user="run")
line = [l for l in txt.splitlines() if l.startswith("sess ALL=")]
assert line == ["sess ALL=(root) NOPASSWD: /x/box-proof.sh apply-log, /x/box-proof.sh digest-pass *, /x/box-proof.sh caps"], line
PY
exit $fail
