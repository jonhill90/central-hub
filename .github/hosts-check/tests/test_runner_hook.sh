#!/usr/bin/env bash
# Deterministic test for workbench_previews ephemeral GitHub Actions runner hook assertion:
# 1. Verifies tasks/main.yml contains an ansible.builtin.assert checking both
#    runner_hook_stat.stat.exists and runner_hook_stat.stat.executable when workbench_runner_hook_enabled.
# 2. Runs the assertion logic in a real local ansible-playbook against a missing hook (must fail)
#    and an executable hook (must pass).
# Usage: test_runner_hook.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
tasks="$top/hosts/ansible/roles/workbench_previews/tasks/main.yml"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: runner-hook: $*" >&2; exit 1; }

# 1. Static contract check on tasks/main.yml
python3 -I - "$tasks" <<'PY' || fail "tasks/main.yml assert contract"
import sys, yaml

with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)

stat_tasks = [t for t in doc if t.get("ansible.builtin.stat") and t.get("register") == "runner_hook_stat"]
assert len(stat_tasks) == 1, f"expected 1 runner_hook_stat stat task, got {len(stat_tasks)}"
assert stat_tasks[0].get("when") == "workbench_runner_hook_enabled", stat_tasks[0]

assert_tasks = [
    t for t in doc
    if t.get("ansible.builtin.assert")
    and any("runner_hook_stat.stat.exists" in str(x) for x in t["ansible.builtin.assert"].get("that", []))
    and any("runner_hook_stat.stat.executable" in str(x) for x in t["ansible.builtin.assert"].get("that", []))
]
assert len(assert_tasks) == 1, f"expected 1 runner_hook_stat assert task, got {len(assert_tasks)}"
assert assert_tasks[0].get("when") == "workbench_runner_hook_enabled", assert_tasks[0]
PY

# 2. Runtime positive/negative tests using the exact stat + assert tasks extracted from tasks/main.yml
python3 -I - "$tasks" "$work/play.yml" <<'PY'
import sys, yaml
with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
selected = [
    t for t in doc
    if t.get("register") == "runner_hook_stat"
    or (t.get("ansible.builtin.assert") and "runner_hook_stat" in str(t))
]
play = [{
    "hosts": "localhost",
    "connection": "local",
    "gather_facts": False,
    "tasks": selected,
}]
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    yaml.safe_dump(play, fh)
PY

# Negative case: missing hook must fail
if (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, "$work/play.yml" \
    -e workbench_runner_hook_enabled=true \
    -e workbench_runner_hook_path="$work/does-not-exist.sh" >/dev/null 2>"$work/err"); then
  fail "missing hook should have failed assert"
fi

# Positive case: executable hook must pass
cat >"$work/hook.sh" <<'SH'
#!/usr/bin/env bash
exit 0
SH
chmod 0755 "$work/hook.sh"
if ! (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, "$work/play.yml" \
    -e workbench_runner_hook_enabled=true \
    -e workbench_runner_hook_path="$work/hook.sh" >/dev/null 2>"$work/err"); then
  cat "$work/err" >&2
  fail "executable hook should have passed assert"
fi

echo "runner-hook: assert contract + missing-hook fail + executable-hook pass"
