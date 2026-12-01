#!/usr/bin/env bash
# The box's box-proof wrapper (hosts/ansible/roles/agent_box/files/box-proof.sh), against a throwaway copy of the one
# root-only file it reads:
#   1. apply-log prints the last 50 lines only, and a token-like value on them comes out as [filtered].
#   2. digest-pass, the retired pass ledger's reader, is a usage error, and the wrapper names no ledger.
#   3. caps, the retired pickup scan's cap reader, is a usage error, and the wrapper names no pickup file.
#   4. Anything else is a usage error (exit 2), and nothing is written: the wrapper opens its one file for reading only.
#   5. The wrapper entry runs as root with exactly apply-log, and the session's sudo line is that.
# Usage: .github/hosts-check/tests/test_box_proof.sh   (needs python3 with jinja2 and pyyaml)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/agent_box
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

sed -e "s|^log=.*|log=$t/box-apply.log|" \
  "$role/files/box-proof.sh" > "$t/box-proof.sh"
grep -q "log=$t/box-apply.log" "$t/box-proof.sh" || { echo "FAIL: paths not replaced"; exit 1; }
run() { out=$(bash "$t/box-proof.sh" "$@" 2>&1); rc=$?; }
h1=$(printf 'a%.0s' $(seq 40))

# 1
for i in $(seq 1 60); do echo "{\"run\": $i}"; done > "$t/box-apply.log"
echo '{"run": 61, "note": "token ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ123456 here"}' >> "$t/box-apply.log"
run apply-log
[[ $rc == 0 && $(wc -l <<<"$out") == 50 && $out == *'"run": 61'* && $out != *'"run": 11}'* && $out != *ghp_* && $out == *'[filtered]'* ]] \
  && ok "1. apply-log prints 50 lines and filters a token" || bad "1. rc=$rc lines=$(wc -l <<<"$out")"

# 2
run digest-pass "$h1"
[[ $rc == 2 && $out == usage* ]] && ok "2a. digest-pass is a usage error" || bad "2a. rc=$rc [$out]"
grep -q -e 'limits.jsonl' -e 'passes/' "$role/files/box-proof.sh" && bad "2b. the wrapper still names the pass ledger" || ok "2b. the wrapper names no pass ledger"

# 3
run caps
[[ $rc == 2 && $out == usage* ]] && ok "3a. caps is a usage error" || bad "3a. rc=$rc [$out]"
grep -q 'pickup' "$role/files/box-proof.sh" && bad "3b. the wrapper still names the pickup file" || ok "3b. the wrapper names no pickup file"

# 4
before=$(cd "$t" && sha256sum box-apply.log)
for args in "" "bogus" "apply-log extra" "caps" "digest-pass $h1"; do
  run $args
  [[ $rc == 2 && $out == usage* ]] || bad "4. [$args] rc=$rc [$out]"
done
after=$(cd "$t" && sha256sum box-apply.log)
[[ $before == "$after" ]] && ok "4. other arguments are usage errors and the files are unchanged" || bad "4. a file changed"
grep -n -E '>>|[^>]>[^&/ ]|tee|rm |curl|wget|install ' "$role/files/box-proof.sh" | grep -v -E '^[0-9]+:#|2>&1|>&2|>/dev/null' | grep -q . \
  && bad "4b. the wrapper has a write or network command" || ok "4b. no write or network command in the wrapper"

# 5
python3 - "$root" <<'PY' && ok "5. run as root, exactly one argument form, session line the same" || bad "5. sudo entry"
import sys, yaml, jinja2
role = sys.argv[1] + "/hosts/ansible/roles/agent_box/"
w = [w for w in yaml.safe_load(open(role + "defaults/main.yml"))["agent_box_wrappers"] if w["name"] == "box-proof"]
assert len(w) == 1 and w[0]["args"] == ["apply-log"] and w[0]["run_as"] == "root" and "session_args" not in w[0] and not w[0].get("runner")
env = jinja2.Environment(loader=jinja2.FileSystemLoader(role + "templates"))
env.filters["regex_replace"] = lambda s, a, b: __import__("re").sub(a, b, s)
env.filters["bool"] = bool
txt = env.get_template("sudoers.j2").render(agent_box_wrappers=w, agent_box_user="sess", agent_box_keys_user="keys",
      agent_box_libexec_dir="/x", agent_box_self_apply=False, agent_box_runner_user="run")
line = [l for l in txt.splitlines() if l.startswith("sess ALL=")]
assert line == ["sess ALL=(root) NOPASSWD: /x/box-proof.sh apply-log"], line
PY
exit $fail
