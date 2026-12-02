#!/usr/bin/env bash
# The agent box role's "Check the sudo list" proof (tasks/main.yml), run with ansible-playbook on localhost against a
# made-up `sudo -l -U` output:
#   1. The keys user's line, box-apply's root line and box-proof's root line pass.
#   2. With self-apply off, the keys user's line and box-proof's root line pass.
#   3. With self-apply off, box-apply's root line fails.
#   4. Any other root line fails: box-proof with another argument, a third root wrapper, root ALL, (ALL : ALL) ALL.
#   5. The task without box-proof's line fails on case 1's list (the test's own proof that it tests it).
# Usage: .github/hosts-check/tests/test_box_sudo_proof.sh   (needs ansible-playbook and python3 with PyYAML)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
fail=0
lx=/usr/local/libexec/agent-box
keys="(keys) NOPASSWD: $lx/a.sh plan, $lx/a.sh apply"
apply="(root) NOPASSWD: $lx/box-apply.py plan, $lx/box-apply.py apply"
proof="(root) NOPASSWD: $lx/box-proof.sh apply-log"

# build <playbook> <self_apply true|false> <strip box-proof 0|1> <root lines...>
build() {
  python3 -I - "$root/hosts/ansible/roles/agent_box/tasks/main.yml" "$lx" "$@" <<'PY'
import sys, yaml
path, lx, out, self_apply, strip, *lines = sys.argv[1:]
tasks = yaml.safe_load(open(path))
block = next(x for x in tasks if x.get("name") == "Proofs, after a real run")["block"]
task = next(x for x in block if x.get("name") == "Check the sudo list")
task.pop("tags", None)
if strip == "1":
    task["vars"]["agent_box_root_lines"] = "{{ [agent_box_box_apply_line] if agent_box_self_apply | bool else [] }}"
stdout = ["Matching Defaults entries for sess on box:", "    env_reset", "",
          "User sess may run the following commands on box:"] + ["    " + l for l in lines]
play = [{"hosts": "localhost", "connection": "local", "gather_facts": False,
         "vars": {"agent_box_user": "sess", "agent_box_keys_user": "keys", "agent_box_libexec_dir": lx,
                  "agent_box_self_apply": self_apply == "true",
                  "agent_box_sudo_list": {"stdout": "\n".join(stdout), "stdout_lines": stdout}},
         "tasks": [task]}]
yaml.safe_dump(play, open(out, "w"), sort_keys=False)
PY
}
# run <self_apply> <strip> <root lines...>: prints pass or fail
run() {
  build "$t/p.yml" "$@"
  if ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/p.yml" >"$t/out" 2>&1; then echo pass
  elif grep -q "may run more than the wrappers" "$t/out"; then echo fail
  else cat "$t/out" >&2; echo error; fi
}

[[ $(run true 0 "$keys" "$apply" "$proof") == pass ]] && ok "1. keys, box-apply and box-proof lines pass" || bad "1"
[[ $(run false 0 "$keys" "$proof") == pass ]] && ok "2. self-apply off: keys and box-proof lines pass" || bad "2"
[[ $(run false 0 "$keys" "$apply" "$proof") == fail ]] && ok "3. self-apply off: box-apply's line fails" || bad "3"
for extra in "(root) NOPASSWD: $lx/box-proof.sh apply-log, $lx/box-proof.sh bogus" \
             "(root) NOPASSWD: $lx/box-proof.sh" \
             "(root) NOPASSWD: $lx/other.sh run" \
             "(root) NOPASSWD: ALL" \
             "(ALL : ALL) ALL"; do
  [[ $(run true 0 "$keys" "$apply" "$extra") == fail ]] && ok "4. fails: $extra" || bad "4. $extra"
done
[[ $(run true 0 "$keys" "$apply" "$proof" "(root) NOPASSWD: $lx/other.sh run") == fail ]] \
  && ok "4. fails: the two allowed lines and a third root line" || bad "4. third root line"
[[ $(run true 1 "$keys" "$apply" "$proof") == fail ]] && ok "5. without box-proof's line the task fails" || bad "5"
exit $fail
