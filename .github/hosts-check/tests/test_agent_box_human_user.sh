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
#   6. Harness worker token ownership & restart-on-change: worker-token is chowned/chmodded to
#      agent_box_user 0600 only when present (never read or created when absent), and
#      central-hub-harness-worker.service restarts when its unit or token ownership changes while
#      staying idempotent (`started`) on unchanged passes.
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

env = jinja2.Environment(loader=jinja2.FileSystemLoader(role + "/templates"), trim_blocks=True)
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
system_unit = env.get_template("central-hub-harness-worker.service.j2")
worker_vars = dict(
    agent_box_harness_worker_push_pack_telemetry=defaults["agent_box_harness_worker_push_pack_telemetry"],
    agent_box_harness_worker_auth_broker=defaults["agent_box_harness_worker_auth_broker"],
    agent_box_harness_worker_commit="0" * 40,
    agent_box_harness_worker_dir="/var/lib/agent-box-harness-worker",
    agent_box_harness_worker_home="/home/agent",
    agent_box_harness_worker_hub_url="https://hub.example.invalid",
    agent_box_harness_worker_id="agent-box-1",
    agent_box_harness_worker_harnesses=["claude-acpx"],
    agent_box_harness_worker_extra_harnesses=defaults["agent_box_harness_worker_extra_harnesses"],
    agent_box_user="agent",
    agent_box_front_dir="/usr/local/bin",
    agent_box_libexec_dir="/usr/local/libexec/agent-box",
)
svc = system_unit.render(worker_vars)
assert "--harnesses claude-acpx,antigravity,claude-code,codex --host-label agent-box --push-pack-telemetry --auth-broker\n" in svc
assert "User=agent" in svc and "Group=agent" in svc and "Environment=HOME=/home/agent" in svc
assert "User=claude" not in svc and "/home/claude" not in svc
assert "Environment=PATH=/home/agent/.local/bin:/usr/local/bin:/usr/bin" in svc
assert "--push-pack-telemetry" in svc
assert "--auth-broker" in svc
assert "\nKillSignal=SIGTERM\n" in svc
svc_no_broker = system_unit.render(dict(defaults, agent_box_harness_worker_push_pack_telemetry=False, agent_box_harness_worker_auth_broker=False))
assert "--harnesses claude-acpx,codex-acpx,antigravity,claude-code,codex --host-label agent-box\n" in svc_no_broker
assert "--push-pack-telemetry" not in svc_no_broker
assert "--auth-broker" not in svc_no_broker
assert "\nKillSignal=SIGTERM\n" in svc_no_broker
for key in ("agent_box_harness_worker_commit", "agent_box_hub_app_commit", "agent_box_harness_worker_push_pack_telemetry", "agent_box_harness_worker_auth_broker"):
    assert defaults[key] == specs[key]["default"]

assert defaults["agent_box_studio_worker_enabled"] is specs["agent_box_studio_worker_enabled"]["default"] is True
assert defaults["agent_box_harness_worker_extra_harnesses"] == specs["agent_box_harness_worker_extra_harnesses"]["default"]
tasks_list = yaml.safe_load(open(role + "/tasks/main.yml"))
hw_assert = next(x for x in tasks_list if x.get("name") == "The harness worker's settings hold")
assert set(hw_assert["vars"]["agent_box_allowed_harnesses"]) == {
    "claude-acpx", "codex-acpx", "gemini-acpx", "antigravity", "claude-code", "codex", "hermes", "openclaw"
}
for opt_h in ("hermes", "openclaw"):
    assert opt_h in specs["agent_box_harness_worker_harnesses"]["description"]
svc_with_opt = system_unit.render(dict(worker_vars, agent_box_harness_worker_extra_harnesses=["antigravity", "hermes", "openclaw"]))
assert "--harnesses claude-acpx,antigravity,hermes,openclaw " in svc_with_opt
studio_template = env.get_template("central-hub-studio-worker.service.j2")
studio = studio_template.render(worker_vars)
directory = worker_vars["agent_box_harness_worker_dir"]
wt, = re.findall(r"^ExecStart=.* --workdir (\S+)", studio, re.MULTILINE)
assert re.fullmatch(r"/(?:private/)?tmp/wt-[\w.-]+", wt)
assert wt == "/tmp/wt-studio"
assert "PrivateTmp=yes" in studio
assert studio.count("ExecStart=") == 1
assert (f"ExecStart=/usr/bin/env -C {wt} /usr/bin/python3 -m loop_engine worker --studio --workdir {wt} "
        f"--hub-url https://hub.example.invalid --token-file {directory}/worker-token "
        "--worker-id agent-box-1-studio --harnesses antigravity --host-label agent-box\nKillSignal=SIGTERM\n") in studio
assert re.findall(r"https?://([^/\s]+)", studio) == ["github.com", "hub.example.invalid"]
def worker_settings(unit):
    return [line for line in unit.splitlines() if line.startswith(
        ("ConditionPathExists=", "User=", "Group=", "WorkingDirectory=", "Environment="))]

assert worker_settings(studio) == worker_settings(svc)
assert studio.split("KillSignal=")[1] == svc.split("KillSignal=")[1]

# Hub units use the user manager and separate private inputs.
for switch in ("agent_box_hub_worker_enabled", "agent_box_hub_probe_enabled"):
    assert defaults[switch] is specs[switch]["default"] is False
for name in ("hub-harness-worker", "hub-pack-probe"):
    context = dict(defaults, agent_box_client={"name": name}, agent_box_caddy_zone="example.invalid")
    unit = env.get_template(name + ".service.j2").render(context)
    assert "User=" not in unit and "Group=" not in unit
    assert "EnvironmentFile=%h/.config/central-hub/" + name + ".env" in unit
    assert "https://loop-worker.apps.c1.prod.example.invalid" in unit
    assert "--token-file %h/.config/central-hub/worker-token" in unit
    assert "ProtectHome=read-only" in unit and "ProtectSystem=strict" in unit
    if name == "hub-harness-worker":
        import shlex, shutil, subprocess, tempfile
        from pathlib import Path

        assert "PrivateTmp=yes" in unit
        assert "ReadWritePaths=%h/.gemini %h/.config %h/.cache %h/.claude %h/.codex" in unit
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "source.git"
            tree = Path(tmp) / "wt-hub"
            def git(path, *args):
                return subprocess.check_output(["git", "-C", path, *args], text=True).strip()

            seed = Path(tmp) / "central-hub-app"
            git(tmp, "init", "-q", str(seed))
            git(seed, "-c", "user.name=test", "-c", "user.email=test@example.invalid",
                "commit", "--no-gpg-sign", "--allow-empty", "-qm", "base")
            rendered = studio_template.render(worker_vars, agent_box_libexec_dir=tmp, agent_box_harness_worker_dir=tmp)
            setup = [shlex.split(line.split("=", 1)[1]) for line in rendered.splitlines() if line.startswith("ExecStartPre=")]
            studio_tree = Path(tmp) / "wt-studio"
            bare = "/tmp/studio-bare.git"
            assert len(setup) == 4
            assert setup[0] == ["/usr/bin/rm", "-rf", "--", wt, bare]
            assert setup[-1] == ["/usr/bin/git", "-C", bare, "worktree", "add", "-B", "feat/studio-edit", wt, "HEAD"]
            # Keep the service's private /tmp paths inside the fixture.
            paths = {wt: str(studio_tree), bare: str(Path(tmp) / "studio-bare.git")}
            for detached in (False, True, True):
                if detached and git(seed, "branch", "--show-current"):
                    git(seed, "branch", "feat/studio-edit")
                    git(seed, "checkout", "-q", "--detach")
                    git(seed, "-c", "user.name=test", "-c", "user.email=test@example.invalid",
                        "commit", "--no-gpg-sign", "--allow-empty", "-qm", "detached pin")
                for exe, *args in setup:
                    subprocess.run([shutil.which(Path(exe).name), *(paths.get(arg, arg) for arg in args)], check=True)
                assert git(studio_tree, "branch", "--show-current") == "feat/studio-edit"
                assert git(studio_tree, "remote", "get-url", "origin") == "https://github.com/jonhill90/central-hub-app.git"
                assert git(studio_tree, "rev-parse", "HEAD") == git(seed, "rev-parse", "HEAD")
                assert not git(studio_tree, "status", "--porcelain")
                (studio_tree / "stale").touch()
            git(seed, "branch", "-D", "feat/studio-edit")
            git(tmp, "clone", "-q", "--bare", str(seed), str(source))
            rendered = env.get_template(name + ".service.j2").render(context, agent_box_hub_worker_source=str(source))
            # Map the unit's private /tmp to the fixture before running its checkout commands.
            commands = [shlex.split(line.split("=", 1)[1]) for line in rendered.splitlines()
                        if line.startswith(("ExecStartPre=/usr/bin/git ", "ExecStartPre=/usr/bin/rm "))]
            assert len(commands) == 4
            for _ in range(2):
                for command in commands:
                    exe = {"/usr/bin/rm": shutil.which("rm") or "/bin/rm",
                           "/usr/bin/git": shutil.which("git") or "git"}.get(command[0], command[0])
                    subprocess.run([exe, *(str(Path(tmp) / Path(arg).name) if arg in ("/tmp/wt-hub", "/tmp/hub-studio.git")
                                    else arg for arg in command[1:])], check=True)
                assert (tree / ".git").is_file()
                assert git(tree, "branch", "--show-current") == "feat/studio-edit"
                assert git(tree, "config", "--get", "remote.origin.url") == "https://github.com/jonhill90/central-hub-app.git"
                assert git(tree, "rev-parse", "HEAD") == git(source, "rev-parse", "HEAD")
                assert not git(tree, "status", "--porcelain")
                (tree / "stale").touch()
        assert "-C /tmp/wt-hub" in unit and "worker --max-jobs 1 --studio --workdir /tmp/wt-hub" in unit
        assert "--harnesses antigravity --host-label" in unit
        assert "--auth-broker" in unit
        assert "Restart=always" in unit.splitlines()
        unit_no_broker = env.get_template(name + ".service.j2").render(
            dict(context, agent_box_hub_worker_auth_broker=False)
        )
        assert "--auth-broker" not in unit_no_broker
        assert "Restart=always" in unit_no_broker.splitlines()
    else:
        assert 'probe-packs --once --api-url "${LOOP_ENGINE_HUB_URL}"' in unit
        assert "--domain example.invalid" in unit

    import os, subprocess, tempfile
    from pathlib import Path
    with tempfile.TemporaryDirectory() as home:
        config = Path(home) / ".config/central-hub"
        config.mkdir(parents=True)
        (config / (name + ".env")).touch(mode=0o600)
        def accepted(url):
            return subprocess.run(
                [sys.executable, "-I", role + "/files/hub-client-check.py", "example.invalid", name],
                env=dict(os.environ, HOME=home, LOOP_ENGINE_HUB_URL=url), capture_output=True
            ).returncode == 0
        gateway = "https://loop-worker.apps.c1.prod.example.invalid"
        assert not accepted(gateway)
        token = config / "worker-token"
        token.touch()
        token.chmod(0o644)
        assert not accepted(gateway)
        token.chmod(0o600)
        assert accepted(gateway) and not accepted(gateway + ".invalid")
timer = env.get_template("hub-pack-probe.timer.j2").render()
assert "OnUnitActiveSec=120s" in timer and "Unit=hub-pack-probe.service" in timer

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

# box-apply reads the loop label when --check omits a new template's destination.
studio_unit = next(x for x in tasks if x.get("register") == "agent_box_studio_worker_unit")
assert studio_unit["loop"] == ["/etc/systemd/system/central-hub-studio-worker.service"]
assert studio_unit["loop_control"]["label"] == studio_unit["ansible.builtin.template"]["dest"] == "{{ item }}"

# 5. self_apply_inventory_vars.yml propagates declared defaults and argument_specs options
self_apply_vars = open(role + "/tasks/self_apply_inventory_vars.yml").read()
assert "defaults/main.yml" in self_apply_vars and "meta/argument_specs.yml" in self_apply_vars
declared = set(defaults.keys()) | set(specs.keys())
assert {"agent_box_user", "agent_box_human_user", "agent_box_human_groups"} <= declared

# 6a. Harness worker token stat/chown and unit restart-on-change task structure
tok_stat = next(x for x in tasks if x.get("name") == "Is the harness worker's token file there")
assert tok_stat["ansible.builtin.stat"]["path"] == "{{ agent_box_harness_worker_dir }}/worker-token"
assert tok_stat["ansible.builtin.stat"]["get_checksum"] is False
assert tok_stat["ansible.builtin.stat"]["get_mime"] is False
assert tok_stat["ansible.builtin.stat"]["get_attributes"] is False
assert tok_stat["register"] == "agent_box_harness_worker_token_file"

tok_file = next(x for x in tasks if x.get("name") == "The harness worker's token file (the session user's, 0600, when present)")
tf = tok_file["ansible.builtin.file"]
assert tf["path"] == "{{ agent_box_harness_worker_dir }}/worker-token"
assert tf["state"] == "file"
assert tf["owner"] == "{{ agent_box_user }}"
assert tf["group"] == "{{ agent_box_user }}"
assert tf["mode"] == "0600"
assert tok_file["no_log"] is True
assert tok_file["register"] == "agent_box_harness_worker_token_owner"
assert "agent_box_harness_worker_token_file.stat.exists | default(false)" in tok_file["when"]
assert "agent_box_harness_worker_token_file.stat.isreg | default(false)" in tok_file["when"]

svc_task = next(x for x in tasks if x.get("name") == "The harness worker on")
st_expr = svc_task["ansible.builtin.systemd_service"]["state"]
# Evaluate Ansible's `is changed` test against mock registered results.
jenv = jinja2.Environment()
jenv.tests["changed"] = lambda obj: bool(obj.get("changed"))
st_tmpl = jenv.from_string(st_expr)
assert st_tmpl.render(agent_box_harness_worker_unit={"changed": True}, agent_box_harness_worker_token_owner={"changed": False}, ansible_check_mode=False) == "restarted"
assert st_tmpl.render(agent_box_harness_worker_unit={"changed": False}, agent_box_harness_worker_token_owner={"changed": True}, ansible_check_mode=False) == "restarted"
assert st_tmpl.render(agent_box_harness_worker_unit={"changed": False}, agent_box_harness_worker_token_owner={"changed": False}, ansible_check_mode=False) == "started"
assert st_tmpl.render(agent_box_harness_worker_unit={"changed": True}, agent_box_harness_worker_token_owner={"changed": True}, ansible_check_mode=True) == "started"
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

# 6b. Run the real harness worker dir/stat/token-file tasks via ansible-playbook against a temp folder:
# absent token is never created; present token is tightened to 0600 without altering content; second pass is changed=0.
mkdir -p "$t/hw"
python3 -I - "$role/tasks/main.yml" "$t/hw-play.yml" "$t/hw" "$(id -un)" "$(id -gn)" <<'PY'
import sys, yaml
tasks_path, out_path, hw_dir, user, group = sys.argv[1:6]
tasks = yaml.safe_load(open(tasks_path))
wanted = [
    "The harness worker's own folder (the session user's, 0700)",
    "Is the harness worker's token file there",
    "The harness worker's token file (the session user's, 0600, when present)",
]
picked = []
for name in wanted:
    task = dict(next(x for x in tasks if x.get("name") == name))
    task.pop("tags", None)
    if "ansible.builtin.file" in task:
        task["ansible.builtin.file"] = dict(task["ansible.builtin.file"])
        task["ansible.builtin.file"]["group"] = group
    picked.append(task)
play = [{
    "hosts": "localhost",
    "connection": "local",
    "gather_facts": False,
    "vars": {
        "agent_box_harness_worker_enabled": True,
        "agent_box_harness_worker_dir": hw_dir,
        "agent_box_user": user,
    },
    "tasks": picked,
}]
yaml.safe_dump(play, open(out_path, "w"), sort_keys=False)
PY
ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/hw-play.yml" >"$t/hw1.out" 2>&1; hw1rc=$?
if [[ $hw1rc -eq 0 && ! -e $t/hw/worker-token ]]; then
  ok "6b. absent worker-token is skipped cleanly and never created"
else
  bad "6b. absent worker-token failed: rc=$hw1rc $(tail -5 "$t/hw1.out")"
fi
printf 'placeholder-token-value\n' > "$t/hw/worker-token"
chmod 0644 "$t/hw/worker-token"
ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/hw-play.yml" >"$t/hw2.out" 2>&1; hw2rc=$?
ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/hw-play.yml" >"$t/hw3.out" 2>&1; hw3rc=$?
mode_after=$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$t/hw/worker-token")
if [[ $hw2rc -eq 0 && $hw3rc -eq 0 && $mode_after == "0o600" &&
      $(cat "$t/hw/worker-token") == "placeholder-token-value" &&
      $(grep -c "changed=1" "$t/hw2.out") -ge 1 && $(grep -c "changed=0" "$t/hw3.out") -ge 1 ]]; then
  ok "6c. present worker-token is set to 0600 without modifying contents and second pass reports changed=0"
else
  bad "6c. rc2=$hw2rc rc3=$hw3rc mode=$mode_after out3=$(tail -4 "$t/hw3.out")"
fi

exit "$fail"
