#!/usr/bin/env bash
# Regression test for hosts/ansible/roles/workbench_previews/tasks/main.yml runner-hook assert:
# 1. Static contract check: tasks/main.yml asserts runner_hook_stat exists and executable.
# 2. Missing hook fails with the explicit assert fail_msg.
# 3. Non-executable hook (0644) fails with the explicit assert fail_msg.
# 4. Executable hook (0755) passes.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
tasks="$root/hosts/ansible/roles/workbench_previews/tasks/main.yml"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 1. Static contract check
python3 -I - "$tasks" <<'PY'
import sys, yaml

tasks = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
assert_tasks = [t for t in tasks if "ansible.builtin.assert" in t]
assert assert_tasks, "workbench_previews/tasks/main.yml missing ansible.builtin.assert for runner hook"
found = False
for t in assert_tasks:
    that = t["ansible.builtin.assert"].get("that", [])
    if isinstance(that, str):
        that = [that]
    joined = " ".join(str(x) for x in that)
    if "runner_hook_stat.stat.exists" in joined and "runner_hook_stat.stat.executable" in joined:
        found = True
        assert t.get("when") == "workbench_runner_hook_enabled", t
assert found, "runner_hook_stat assert must check both exists and executable"
PY

# Extract the two runner-hook tasks into a minimal local playbook for runtime negative/positive tests
python3 -I - "$tasks" "$work/hook_play.yml" <<'PY'
import sys, yaml

tasks = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
hook_tasks = [
    t for t in tasks
    if t.get("register") == "runner_hook_stat"
    or ("ansible.builtin.assert" in t and "runner_hook_stat" in str(t))
]
assert len(hook_tasks) == 2, f"expected 2 runner-hook tasks, got {len(hook_tasks)}"
play = [{"name": "Test workbench runner hook assert", "hosts": "localhost", "gather_facts": False, "tasks": hook_tasks}]
with open(sys.argv[2], "w", encoding="utf-8") as fh:
    yaml.safe_dump(play, fh, sort_keys=False)
PY

run_play() {
  local path=$1
  local vars
  vars=$(python3 -I -c 'import json, sys; print(json.dumps({"workbench_runner_hook_enabled": True, "workbench_runner_hook_path": sys.argv[1]}))' "$path")
  (cd "$root/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, -c local "$work/hook_play.yml" -e "$vars" 2>&1)
}

# 2. Missing hook MUST fail with our assert message
missing_out=""
if missing_out=$(run_play "$work/does-not-exist.sh"); then
  echo "FAIL: workbench-runner-hook: missing hook unexpectedly passed" >&2
  exit 1
fi
if ! grep -q "Ephemeral runner hook .* is missing or not executable" <<<"$missing_out"; then
  echo "FAIL: workbench-runner-hook: missing hook failed with unexpected message: $missing_out" >&2
  exit 1
fi

# 3. Non-executable hook MUST fail with our assert message
nonexec="$work/nonexec-hook.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$nonexec"
chmod 0644 "$nonexec"
nonexec_out=""
if nonexec_out=$(run_play "$nonexec"); then
  echo "FAIL: workbench-runner-hook: non-executable hook unexpectedly passed" >&2
  exit 1
fi
if ! grep -q "Ephemeral runner hook .* is missing or not executable" <<<"$nonexec_out"; then
  echo "FAIL: workbench-runner-hook: non-executable hook failed with unexpected message: $nonexec_out" >&2
  exit 1
fi

# 4. Executable hook MUST pass
exec_hook="$work/exec-hook.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$exec_hook"
chmod 0755 "$exec_hook"
if ! exec_out=$(run_play "$exec_hook"); then
  echo "FAIL: workbench-runner-hook: executable hook unexpectedly failed: $exec_out" >&2
  exit 1
fi

echo "workbench-runner-hook: assert contract + missing-hook fail + non-executable fail + executable pass"
