#!/usr/bin/env bash
# Offline checks for opt-in human user + neutral agent user support in role agent_box:
#   1. defaults/main.yml and meta/argument_specs.yml declare agent_box_human_user ("") and
#      agent_box_human_groups ([]), while keeping agent_box_user default as claude.
#   2. The validation assert in tasks/main.yml accepts valid human + neutral agent users, and
#      rejects root, all service/session users, invalid usernames, and privileged/handoff/key groups.
#   3. box-apply-limits.txt.j2 adds `user <human>` only when agent_box_human_user is non-empty,
#      and tracks a neutral agent_box_user (`agent`) cleanly.
#   4. sudoers.j2, agent-browser.nft.j2, and central-hub-harness-worker.service.j2 render cleanly
#      for a neutral agent_box_user (`agent`), grant zero sudo rules to agent_box_human_user (`owner`),
#      and carry zero hardcoded `claude` Linux user assumptions.
#   5. self_apply_inventory_vars.yml includes agent_box_human_user and agent_box_human_groups in
#      the declared role variable set.
# Usage: .github/hosts-check/tests/test_agent_box_human_user.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/agent_box
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

# 1, 3, 4, 5: defaults, argument specs, template rendering, and task structure.
if python3 - "$role" <<'PY'
import re
import sys
import jinja2
import yaml

role = sys.argv[1]
defaults = yaml.safe_load(open(role + "/defaults/main.yml"))
specs = yaml.safe_load(open(role + "/meta/argument_specs.yml"))["argument_specs"]["main"]["options"]

assert defaults["agent_box_user"] == "claude", "agent_box_user default must stay claude"
assert defaults["agent_box_human_user"] == "", "agent_box_human_user must default to empty"
assert defaults["agent_box_human_groups"] == [], "agent_box_human_groups must default to empty list"
assert specs["agent_box_user"]["default"] == "claude"
assert specs["agent_box_human_user"]["type"] == "str" and specs["agent_box_human_user"]["default"] == ""
assert specs["agent_box_human_groups"]["type"] == "list" and specs["agent_box_human_groups"]["default"] == []

env = jinja2.Environment(loader=jinja2.FileSystemLoader(role + "/templates"))
env.filters["regex_replace"] = lambda s, a, b: re.sub(a, b, s)
env.filters["bool"] = bool

# box-apply-limits.txt.j2: empty human user vs set human user + neutral agent user
lim_t = env.get_template("box-apply-limits.txt.j2")
base_lim = {
    "agent_box_libexec_dir": "/usr/local/libexec/agent-box",
    "agent_box_front_dir": "/usr/local/bin",
    "agent_box_wrappers": [{"name": "dev-vms"}],
    "agent_box_work_dir": "/var/lib/agent-box",
    "agent_box_keys_dir": "/etc/agent-keys",
    "agent_box_host_dir": "/etc/agent-keys-host",
    "agent_box_host_work_dir": "/var/lib/agent-box-host",
    "agent_box_guard_dir": "/etc/agent-keys-guard",
    "agent_box_guard_work_dir": "/var/lib/agent-box-guard",
    "agent_box_inventory_dir": "/etc/agent-keys-inventory",
    "agent_box_inventory_work_dir": "/var/lib/agent-box-inventory",
    "agent_box_inventory_sealed_dir": "/etc/agent-keys-inventory-sealed",
    "agent_box_user": "claude",
    "agent_box_human_user": "",
    "agent_box_keys_user": "keys",
    "agent_box_host_user": "hostops",
    "agent_box_guard_user": "guardops",
    "agent_box_inventory_user": "invops",
    "agent_box_runner_user": "",
}
lim_default = lim_t.render(**base_lim).splitlines()
assert "user claude" in lim_default
assert not any(l.strip() == "user" for l in lim_default), "blank user line rendered"
assert "user owner" not in lim_default

lim_split = lim_t.render(**{**base_lim, "agent_box_user": "agent", "agent_box_human_user": "owner"}).splitlines()
assert "user agent" in lim_split
assert "user owner" in lim_split
assert "user claude" not in lim_split

# sudoers.j2: neutral agent user gets wrappers, human user gets zero sudo lines
sud_t = env.get_template("sudoers.j2")
sud = sud_t.render(
    agent_box_wrappers=defaults["agent_box_wrappers"],
    agent_box_user="agent",
    agent_box_human_user="alice",
    agent_box_keys_user="keys",
    agent_box_guard_user="guardops",
    agent_box_guard_dir="/etc/agent-keys-guard",
    agent_box_inventory_user="invops",
    agent_box_keys_dir="/etc/agent-keys",
    agent_box_libexec_dir="/usr/local/libexec/agent-box",
    agent_box_self_apply=True,
    agent_box_runner_user="",
)
assert "Defaults:agent env_reset" in sud
assert "agent ALL=(keys) NOPASSWD:" in sud
assert "agent ALL=(root) NOPASSWD:" in sud
assert "alice" not in sud, "human user must never appear in sudoers"
assert not any(l.startswith(("owner ", "Defaults:owner")) for l in sud.splitlines()), "human user must never get a sudoers rule"
assert "claude" not in sud, "neutral agent user render must not contain claude"

# agent-browser.nft.j2
nft = env.get_template("agent-browser.nft.j2").render(agent_box_browser_cdp_port=9222, agent_box_user="agent")
assert 'meta skuid != "agent"' in nft and "claude" not in nft

# central-hub-harness-worker.service.j2
svc = env.get_template("central-hub-harness-worker.service.j2").render(
    agent_box_harness_worker_commit="0" * 40,
    agent_box_harness_worker_dir="/var/lib/agent-box-harness-worker",
    agent_box_harness_worker_home="/home/agent",
    agent_box_harness_worker_hub_url="https://hub.example.invalid",
    agent_box_harness_worker_id="agent-box-1",
    agent_box_harness_worker_harnesses=["claude-acpx", "codex-acpx"],
    agent_box_user="agent",
    agent_box_front_dir="/usr/local/bin",
    agent_box_libexec_dir="/usr/local/libexec/agent-box",
)
assert "User=agent" in svc and "Group=agent" in svc and "Environment=HOME=/home/agent" in svc
assert "User=claude" not in svc and "/home/claude" not in svc

# Human user task checks: create_home true, shell /bin/bash, append false, loop label
tasks = yaml.safe_load(open(role + "/tasks/main.yml"))
human_task = next(x for x in tasks if x.get("name", "").startswith("Human user, least-privilege"))
u = human_task["ansible.builtin.user"]
assert u["shell"] == "/bin/bash"
assert u["create_home"] is True
assert u["append"] is False
assert u["groups"] == "{{ agent_box_human_groups }}"
assert human_task["loop"] == ["{{ agent_box_human_user }}"]
assert human_task["loop_control"]["label"] == "{{ item }}"

# 5. self_apply_inventory_vars.yml propagates declared defaults and argument_specs options
self_apply_vars = open(role + "/tasks/self_apply_inventory_vars.yml").read()
assert "defaults/main.yml" in self_apply_vars and "meta/argument_specs.yml" in self_apply_vars
declared = set(defaults.keys()) | set(specs.keys())
assert {"agent_box_user", "agent_box_human_user", "agent_box_human_groups"} <= declared
PY
then
  ok "1/3/4/5. defaults, argument_specs, limits, sudoers, nft, worker unit, and tasks cleanly separate human and neutral agent users"
else
  bad "1/3/4/5. structural or template check failed"
fi

# 2. Run the actual validation assert task via ansible-playbook against valid and invalid cases.
build_play() {
  python3 -I - "$role/tasks/main.yml" "$1" "$2" "$3" "$4" "$5" <<'PY'
import json, sys, yaml
tasks_path, out_path, human_user, human_groups_json, agent_user, runner_user = sys.argv[1:7]
tasks = yaml.safe_load(open(tasks_path))
assert_task = next(x for x in tasks if x.get("name") == "Validate optional human user name and least-privilege groups")
assert_task.pop("tags", None)
play = [{
    "hosts": "localhost",
    "connection": "local",
    "gather_facts": False,
    "vars": {
        "agent_box_user": agent_user,
        "agent_box_human_user": human_user,
        "agent_box_human_groups": json.loads(human_groups_json),
        "agent_box_keys_user": "keys",
        "agent_box_host_user": "hostops",
        "agent_box_guard_user": "guardops",
        "agent_box_inventory_user": "invops",
        "agent_box_runner_user": runner_user,
        "agent_box_caddy_user": "caddy",
        "agent_box_devaddr_group": "devaddr",
    },
    "tasks": [assert_task],
}]
yaml.safe_dump(play, open(out_path, "w"), sort_keys=False)
PY
}

run_case() { # expect(pass|fail) label human_user human_groups_json agent_user runner_user
  local expect=$1 label=$2
  build_play "$t/play.yml" "$3" "$4" "$5" "$6"
  if ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/play.yml" >"$t/out" 2>&1; then
    actual=pass
  else
    actual=fail
  fi
  if [[ $actual == "$expect" ]]; then
    ok "2. $label ($expect)"
  else
    bad "2. $label: expected $expect, got $actual: $(tail -5 "$t/out")"
  fi
}

run_case pass "empty human user skips assert cleanly" "" '[]' "claude" ""
run_case pass "valid human user (owner) with neutral agent user (agent) and empty groups" "owner" '[]' "agent" ""
run_case pass "valid human user (alice) with non-privileged supplementary group" "alice" '["developers"]' "agent" ""
run_case fail "rejects root as human user" "root" '[]' "agent" ""
run_case fail "rejects admin as human user" "admin" '[]' "agent" ""
run_case fail "rejects human user matching agent_box_user" "agent" '[]' "agent" ""
run_case fail "rejects human user matching keys user" "keys" '[]' "agent" ""
run_case fail "rejects human user matching hostops user" "hostops" '[]' "agent" ""
run_case fail "rejects human user matching guardops user" "guardops" '[]' "agent" ""
run_case fail "rejects human user matching invops user" "invops" '[]' "agent" ""
run_case fail "rejects human user matching runner user" "ghrunner" '[]' "agent" "ghrunner"
run_case fail "rejects human user matching caddy user" "caddy" '[]' "agent" ""
run_case fail "rejects uppercase invalid username" "Owner" '[]' "agent" ""
run_case fail "rejects username starting with digit" "1owner" '[]' "agent" ""
run_case fail "rejects devaddr group on human user" "owner" '["devaddr"]' "agent" ""
run_case fail "rejects wheel group on human user" "owner" '["wheel"]' "agent" ""
run_case fail "rejects sudo group on human user" "owner" '["sudo"]' "agent" ""
run_case fail "rejects adm group on human user" "owner" '["adm"]' "agent" ""
run_case fail "rejects docker group on human user" "owner" '["docker"]' "agent" ""
run_case fail "rejects agent_box_user group on human user" "owner" '["agent"]' "agent" ""
run_case fail "rejects caddy group on human user" "owner" '["caddy"]' "agent" ""
run_case fail "rejects runner group on human user" "owner" '["ghrunner"]' "agent" "ghrunner"
run_case fail "rejects keys group on human user" "owner" '["keys"]' "agent" ""
run_case fail "rejects invalid group name on human user" "owner" '["Bad Group"]' "agent" ""

exit "$fail"
