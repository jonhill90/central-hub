#!/usr/bin/env bash
# Role vps_app_host's STD-0001 hostname (docs/specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md):
#   1. Read as files: the default is the VPS's palapapps01 (the owner's order of 2026-12-07) and the owner's file is
#      root-only under /etc; both inputs are in the argument specs; the rehearsal playbook sets the name empty and its
#      guard refuses any other; main.yml includes tasks/hostname.yml right after the OS check; the one task that
#      changes the host (ansible.builtin.hostname) runs only once a name passed the STD-0001 check; and no task of the
#      role changes Tailscale (no `tailscale set`, `up`, `login` or `logout`).
#   2. The role's own pattern, as Python's re reads it (Ansible's `match` test): STD-0001's <env>alap<what><nn>, at
#      most 15 characters, accepted; another OS or role code, a dash, a capital, a short "what" or a long name refused.
#   3. Where ansible-playbook is installed: the role's hostname.yml run for real on localhost, with the role's defaults
#      and with its last task (the one that changes the host) left out: the default with no file asks for palapapps01;
#      empty with no file changes nothing; the file is read and trimmed and wins over the default and over an
#      inventory value; an empty file falls back to the variable; a name not in STD-0001's form fails the run.
# Every name here but the default is made up, as STD-0001's own examples are.
# Usage: .github/hosts-check/tests/test_vps_hostname.sh   (needs python3 with yaml; ansible-playbook for part 3)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/vps_app_host
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# 1 and 2
python3 -I - "$role" "$t/probe.yml" <<'P' || fail=1
import ast, re, sys
from pathlib import Path
import yaml

role, probe = Path(sys.argv[1]), Path(sys.argv[2])
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
specs = yaml.safe_load((role / "meta/argument_specs.yml").read_text())["argument_specs"]["main"]["options"]
check(defaults.get("vps_app_host_hostname") == "palapapps01" and defaults.get("vps_app_host_hostname_file") == "/etc/vps-apps/hostname",
      "the hostname is palapapps01 by default and the owner's file is /etc/vps-apps/hostname", defaults.get("vps_app_host_hostname"))
rehearsal = yaml.safe_load((role.parent.parent / "playbooks/vps-app-host-rehearsal.yml").read_text())[0]
guard = rehearsal["pre_tasks"][0]["ansible.builtin.assert"]["that"]
check(rehearsal["vars"].get("vps_app_host_hostname") == "" and "vps_app_host_hostname | length == 0" in guard,
      "the rehearsal playbook sets the hostname empty and its guard refuses any other", rehearsal["vars"])
check(specs.get("vps_app_host_hostname", {}).get("type") == "str" and
      specs.get("vps_app_host_hostname_file", {}).get("type") == "path", "both inputs are in the role's argument specs")

main = yaml.safe_load((role / "tasks/main.yml").read_text())
names = [x.get("ansible.builtin.include_tasks") for x in main]
assert_os = next(i for i, x in enumerate(main) if "AlmaLinux 10" in x.get("name", ""))
check(names.count("hostname.yml") == 1 and names.index("hostname.yml") == assert_os + 1 and
      "when" not in main[assert_os + 1],
      "main.yml includes hostname.yml once, right after the AlmaLinux 10 check, before any package or user", names)

tasks = yaml.safe_load((role / "tasks/hostname.yml").read_text())
changers = [x for x in tasks if "ansible.builtin.hostname" in x]
check(len(changers) == 1 and changers[0] is tasks[-1] and
      changers[0]["ansible.builtin.hostname"] == {"name": "{{ vps_app_host_hostname_want }}", "use": "systemd"} and
      changers[0].get("when") == "vps_app_host_hostname_want | length > 0",
      "one task changes the hostname, the last, and only when a name was asked for", changers)
asserts = [x for x in tasks if "ansible.builtin.assert" in x]
check(len(asserts) == 1 and tasks.index(asserts[0]) < tasks.index(changers[0]) and
      asserts[0].get("when") == "vps_app_host_hostname_want | length > 0",
      "the STD-0001 check runs before it, for every name asked for", asserts)
that = asserts[0]["ansible.builtin.assert"]["that"] if asserts else []
m = re.fullmatch(r"vps_app_host_hostname_want is match\('(.+)'\)", that[0]) if that else None
check(bool(m) and "vps_app_host_hostname_want | length <= 15" in that, "the check is a match on one pattern and a length of 15 or less", that)
pattern = ast.literal_eval("'" + m.group(1) + "'") if m else "^$"
read = [x for x in tasks if "ansible.builtin.slurp" in x]
check(len(read) == 1 and read[0]["ansible.builtin.slurp"]["src"] == "{{ vps_app_host_hostname_file }}" and
      read[0].get("failed_when") is False and read[0].get("when") == "vps_app_host_hostname_file | length > 0",
      "the owner's file is read when configured, and a missing file is no error", read)

texts = {p.name: p.read_text() for p in (role / "tasks").glob("*.yml")}
touched = [n for n, x in texts.items() if re.search(r"tailscale\s+(set|up|login|logout|down)\b", x)]
check(not touched, "no task of the role changes Tailscale's settings or login", touched)

def accepts(name):
    return bool(re.match(pattern, name)) and len(name) <= 15
good = ["palapdemo01", "nalapdemo02", "dalapabc99", "palapdemodemo01"]
badn = ["pubapdemo01", "palcpdemo01", "palwkdemo01", "palap-demo01", "PALAPDEMO01", "palapde01", "palapdemodemox01",
        "xalapdemo01", "palapdemo1", "palapdemo01.example", "demo-node-1", "1alapdemo01", "palapdemo01 ",
        "palapdemo01\n", "\npalapdemo01"]
check(accepts(defaults.get("vps_app_host_hostname", "")), "the default passes the role's own STD-0001 check")
check(all(accepts(n) for n in good), "STD-0001 names for an AlmaLinux app machine are accepted", [n for n in good if not accepts(n)])
check(not any(accepts(n) for n in badn), "names outside STD-0001's <env>alap<what><nn> are refused", [n for n in badn if accepts(n)])

# Part 3's probe: the role's hostname.yml without its last task, so the run changes nothing on this machine.
probe.write_text(yaml.safe_dump(tasks[:-1], sort_keys=False))
(probe.parent / "defaults.yml").write_text(yaml.safe_dump(defaults, sort_keys=False))
sys.exit(fail)
P

# 3
if ! command -v ansible-playbook >/dev/null; then echo "skip part 3: no ansible-playbook"; exit $fail; fi
cat > "$t/play.yml" <<'Y'
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files:
    - defaults.yml
  tasks:
    - ansible.builtin.include_tasks: probe.yml
    - ansible.builtin.debug:
        msg: "want=[{{ vps_app_host_hostname_want }}]"
Y
run() { # <label> <want: a name, empty, or FAIL> [extra args]
  local label=$1 want=$2 out; shift 2
  out=$(cd "$t" && ANSIBLE_NOCOLOR=1 ANSIBLE_LOCALHOST_WARNING=0 ansible-playbook -i localhost, play.yml "$@" 2>&1)
  local rc=$?
  if [ "$want" = FAIL ]; then
    [ $rc -ne 0 ] && grep -q "not STD-0001" <<<"$out" && ok "$label" || bad "$label: rc=$rc $(tail -5 <<<"$out")"
  else
    [ $rc -eq 0 ] && grep -q "want=\[$want\]" <<<"$out" && ok "$label" || bad "$label: rc=$rc $(tail -8 <<<"$out")"
  fi
}
run "ansible: the default with no file asks for palapapps01" palapapps01 -e "vps_app_host_hostname_file=$t/none"
run "ansible: an empty value with no file asks for no hostname" "" -e "vps_app_host_hostname_file=$t/none" -e vps_app_host_hostname=
printf 'palapdemo01\n' > "$t/hostname"
run "ansible: the owner's file is read and trimmed, and wins over the default" palapdemo01 -e "vps_app_host_hostname_file=$t/hostname"
run "ansible: the owner's file wins over an inventory value" palapdemo01 -e "vps_app_host_hostname_file=$t/hostname" -e vps_app_host_hostname=nalapdemo02
printf ' \n' > "$t/blank"
run "ansible: a blank file falls back to the variable" nalapdemo02 -e "vps_app_host_hostname_file=$t/blank" -e vps_app_host_hostname=nalapdemo02
run "ansible: a name not in STD-0001's form fails the run" FAIL -e "vps_app_host_hostname_file=$t/none" -e vps_app_host_hostname=demo-node-1
printf 'pubapdemo01\n' > "$t/bad"
run "ansible: a file naming another OS fails the run" FAIL -e "vps_app_host_hostname_file=$t/bad"
run "ansible: an inventory value with a trailing newline fails the run" FAIL -e '{"vps_app_host_hostname": "palapdemo01\n", "vps_app_host_hostname_file": "/nonexistent"}'
exit $fail
