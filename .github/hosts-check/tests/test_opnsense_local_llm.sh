#!/usr/bin/env bash
# The opnsense_lab role's local LLM HTTPS rule (tasks/local_llm.yml), offline (no firewall, no API):
#   1. With the real VLAN file and dev as the box's VLAN, the check passes at sequence 19: no other rule the role
#      numbers uses it, nor the app access, backup target, store admin or Proxmox web rules in use, and it sits
#      below dev's first rule (90).
#   2. With opnsense_lab_local_llm unset, the check skips cleanly so existing inventories do not fail.
#   3. The check fails for: a source or address that is not one IPv4 address, source == address, a lab VLAN .1
#      firewall gateway address (derived from the VLAN file), a Proxmox host address (from proxmox_web,
#      backup_target.host, or agent_box Proxmox API), a source or VLAN that disagrees with opnsense_lab_agent_box,
#      a VLAN tag not in the file, and a sequence another rule uses (5, a management pass; 1, an agent box target;
#      11, an app access rule; 13, a backup target rule; 15, store admin; 16, Proxmox web; 17, a backup target
#      extra source; 90, dev's own first rule) or not below the VLAN's first rule.
#   4. The agent box, app access, backup target, store admin and Proxmox web checks refuse the local LLM rule's
#      sequence while it is set.
#   5. The rule task opens tcp 443 only, from the box's /32 to the local LLM host's /32, on the box's VLAN, and the
#      rule is removed while the input is unset.
# Usage: .github/hosts-check/tests/test_opnsense_local_llm.sh   (needs ansible-core)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/opnsense_lab
vlan_file=$root/hosts/ansible/inventories/home/group_vars/all/vlans.yml
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

cat > "$w/settings.yml" <<'YML'
opnsense_lab_vlan_settings:
  prod: { ifname: opt1, dhcp: true, bootstrap: false }
  qa: { ifname: opt2, dhcp: false, bootstrap: false }
  dev: { ifname: opt3, dhcp: true, bootstrap: false }
  mgmt: { ifname: lan, dhcp: false, bootstrap: true }
  tenant: { ifname: opt4, dhcp: true, bootstrap: false, mgmt_pass: false }
opnsense_lab_mgmt_tag: 50
opnsense_lab_agent_box:
  source: 192.0.2.10
  vlan: 30
  targets:
    - { name: Proxmox API, address: 192.0.2.50, port: 8006 }
    - { name: c1 API, address: 192.0.2.20, port: 6443 }
YML
good='{"opnsense_lab_app_access": {"vlan": 30, "gateway": "192.0.2.230", "sources": [{"name": "agent box", "address": "192.0.2.10"}]}, "opnsense_lab_backup_target": {"vlan": 10, "host": "192.0.2.51", "sources": [{"name": "prod node 200", "address": "192.0.2.20"}, {"name": "prod node 201", "address": "192.0.2.21"}]}, "opnsense_lab_store_admin": {"vlan": 30, "source": "192.0.2.10", "address": "192.0.2.231"}, "opnsense_lab_proxmox_web": {"vlan": 30, "source": "192.0.2.10", "address": "192.0.2.52"}, "opnsense_lab_local_llm": {"vlan": 30, "source": "192.0.2.10", "address": "192.0.2.30"}}'

play() { # file, checks file
  cat > "$w/$1" <<YML
- hosts: localhost
  connection: local
  gather_facts: false
  vars_files: ["$vlan_file", "$w/settings.yml", "$role/defaults/main.yml", "$role/vars/main.yml"]
  tasks:
    - ansible.builtin.import_tasks: "$role/tasks/$2"
YML
}
play check.yml local_llm_checks.yml
play agent.yml agent_box_checks.yml
play app.yml app_access_checks.yml
play backup.yml backup_target_checks.yml
play store.yml store_admin_checks.yml
play pve.yml proxmox_web_checks.yml
cat >> "$w/check.yml" <<YML
    - ansible.builtin.copy:
        content: "{{ {'numbered': opnsense_lab_numbered_sequences, 'first': opnsense_lab_local_llm_first_vlan_rule | int, 'seq': opnsense_lab_local_llm_sequence} | to_json }}"
        dest: "$w/seq.json"
        mode: "0600"
YML
run() { ANSIBLE_LOCALHOST_WARNING=False ansible-playbook -i localhost, -e ansible_python_interpreter=auto_silent "$w/$1" -e "$2" >"$w/out" 2>&1; }

if run check.yml "{}"; then
  ok "unset opnsense_lab_local_llm skips the check cleanly"
else
  bad "unset opnsense_lab_local_llm failed the check"; cat "$w/out"
fi

if run check.yml "$good"; then
  ok "the local LLM rule at sequence 19 passes the check beside every other opt-in rule"
  if python3 -I - "$w/seq.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["seq"] == 19 and 19 not in d["numbered"], d
assert {1, 2, 5, 6, 7, 10, 90}.issubset(d["numbered"]), d
assert d["first"] == 90, d
PY
  then
    ok "the role's numbered sequences don't hold 19, and dev's first rule is 90"
  else
    bad "numbered sequences or dev's first rule are not as expected"
  fi
else bad "the good input fails the check"; cat "$w/out"; fi

refuse() { # description, play, message, extra vars JSON
  if run "$2" "$4"; then bad "$1 (the check passed)"; elif grep -q "$3" "$w/out"; then ok "$1"; else bad "$1 (failed some other way)"; cat "$w/out"; fi
}
sub() { python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); exec(sys.argv[2]); print(json.dumps(d))' "$good" "$1"; }
gw=$(python3 -I -c 'import sys, yaml; v=yaml.safe_load(open(sys.argv[1]))["lab_vlans"][0]; print(v["cidr"].split("/")[0].rsplit(".", 1)[0] + ".1")' "$vlan_file")
m="opnsense_lab_local_llm needs"
refuse "a source with a prefix is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["source"]="192.0.2.10/32"')"
refuse "a source other than the configured agent box is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["source"]="192.0.2.99"')"
refuse "a VLAN other than the configured agent box VLAN is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["vlan"]=10')"
refuse "an address that is not an IPv4 address is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="llm.example.com"')"
refuse "an address with a two-digit leading-zero octet is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.05"')"
refuse "a source with a two-digit leading-zero octet is refused" check.yml "$m" "$(sub 'd["opnsense_lab_agent_box"]={"source":"192.0.2.01","vlan":30,"targets":[]}; d["opnsense_lab_local_llm"]["source"]="192.0.2.01"')"
refuse "an address with a trailing newline is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.30\n"')"
refuse "an address range is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.0/24"')"
refuse "an address equal to source is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.10"')"
refuse "a lab VLAN .1 firewall gateway address is refused" check.yml "$m" "$(sub "d['opnsense_lab_local_llm']['address']='$gw'")"
refuse "the Proxmox API target address is refused even when proxmox_web and backup_target are unset" check.yml "$m" '{"opnsense_lab_local_llm": {"vlan": 30, "source": "192.0.2.10", "address": "192.0.2.50"}}'
refuse "the backup_target Proxmox host address is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.51"')"
refuse "the proxmox_web Proxmox host address is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["address"]="192.0.2.52"')"
refuse "a VLAN tag not in the file is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm"]["vlan"]=99')"
refuse "a management pass sequence is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=5')"
refuse "an agent box sequence is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=1')"
refuse "an app access sequence in use is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=11')"
refuse "a backup target sequence in use is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=13')"
refuse "a backup target extra-source sequence in use is refused" check.yml "$m" "$(sub 'd["opnsense_lab_backup_target_extra_sources"]=[{"name":"dev worker","address":"192.0.2.12","vlan":30}]; d["opnsense_lab_local_llm_sequence"]=17')"
refuse "the store admin sequence is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=15')"
refuse "the Proxmox web sequence is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=16')"
refuse "dev's own first rule's sequence is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=90')"
refuse "a sequence not below the VLAN's first rule is refused" check.yml "$m" "$(sub 'd["opnsense_lab_local_llm_sequence"]=91')"
refuse "the agent box check refuses the local LLM sequence" agent.yml "opnsense_lab_agent_box takes" "$(sub 'd["opnsense_lab_local_llm_sequence"]=1')"
refuse "the app access check refuses the local LLM sequence" app.yml "opnsense_lab_app_access needs" "$(sub 'd["opnsense_lab_local_llm_sequence"]=11')"
refuse "the backup target check refuses the local LLM sequence" backup.yml "opnsense_lab_backup_target needs" "$(sub 'd["opnsense_lab_local_llm_sequence"]=13')"
refuse "the store admin check refuses the local LLM sequence" store.yml "opnsense_lab_store_admin needs" "$(sub 'd["opnsense_lab_store_admin_sequence"]=19')"
refuse "the Proxmox web check refuses the local LLM sequence" pve.yml "opnsense_lab_proxmox_web needs" "$(sub 'd["opnsense_lab_proxmox_web_sequence"]=19')"
if run agent.yml "$good" && run app.yml "$good" && run backup.yml "$good" && run store.yml "$good" && run pve.yml "$good"; then
  ok "the agent box, app access, backup target, store admin and Proxmox web checks pass beside the local LLM rule at 19"
else
  bad "one of the sibling rule checks fails beside the local LLM rule"; cat "$w/out"
fi

# The rule as written: tcp 443 only, /32 at both ends, the box's VLAN, pass, quick; removed while unset.
if python3 -I - "$role/tasks/local_llm.yml" <<'PY'
import sys, yaml
tasks = yaml.safe_load(open(sys.argv[1]))
t = next(t for t in tasks if t.get("name") == "Agent box to the local LLM host on 443")
r = t["oxlorg.opnsense.rule"]
assert r["action"] == "pass" and r["quick"] is True and r["direction"] == "in", r
assert r["ip_protocol"] == "inet" and r["protocol"] == "TCP" and r["destination_port"] == "443", r
assert r["source_net"] == "{{ opnsense_lab_local_llm.source }}/32", r
assert r["destination_net"] == "{{ opnsense_lab_local_llm.address }}/32", r
assert r["sequence"] == "{{ opnsense_lab_local_llm_sequence }}", r
assert "opnsense_lab_local_llm.vlan" in r["interface"][0], r
assert t["when"] == "opnsense_lab_local_llm is defined", t
g = next(t for t in tasks if t.get("name") == "No local LLM rule when its input is unset")
gone = g["oxlorg.opnsense.rule"]
assert gone["state"] == "absent" and gone["description"] == r["description"], gone
assert g["when"] == "opnsense_lab_local_llm is not defined", g
PY
then
  ok "the rule opens tcp 443 only, from the box's /32 to the local LLM host's /32, and is removed while unset"
else
  bad "the rule task is not as narrow as it should be"
fi

if [[ $fail -eq 0 ]]; then
  echo "opnsense local LLM: all checks passed"
else
  echo "opnsense local LLM: a check failed"
  exit 1
fi
