#!/usr/bin/env bash
# The VPS rehearsal path (D-0046 rule 12, docs/specs/0011-vps-docker-compose-caddy.md step 4):
#   1. hosts/terraform/home/vps-rehearsal is off by default (vps_rehearsal_enabled false, the VM's count from it), with
#      8 GiB, 80 GB and VNet dev; its tests/*.tftest.hcl plan both ways (CI job terraform).
#   2. playbooks/vps-app-host-rehearsal.yml targets only group vps_app_host_rehearsal and its guard, run for real with
#      ansible-playbook on a local inventory (tag rehearsal_guard: the guard and the role's argument check only), passes podman and
#      docker and refuses another runtime, the production ACME directory, hardening and a host in group vps_app_host.
#   3. The role's own defaults, which the VPS follows, stay podman and the production directory.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
tf=$root/hosts/terraform/home/vps-rehearsal
play=$root/hosts/ansible/playbooks/vps-app-host-rehearsal.yml
defaults=$root/hosts/ansible/roles/vps_app_host/defaults/main.yml
staging=https://acme-staging-v02.api.letsencrypt.org/directory
prod=https://acme-v02.api.letsencrypt.org/directory
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "not ok  $1"; fail=1; }

# 1. Terraform, read from the files.
python3 -I - "$tf/variables.tf" "$tf/main.tf" <<'PY' && ok "home/vps-rehearsal: off by default, count from vps_rehearsal_enabled, 8192 MiB, 80 GB, VNet dev, pool dev and template 9000 only, VM 260" || bad "home/vps-rehearsal's defaults"
import re, sys
v, m = (open(p).read() for p in sys.argv[1:3])
def block(name):
    b = re.search(r'variable "%s" \{(.*?)\n\}' % name, v, re.S)
    assert b, name
    return b.group(1)
assert re.search(r"type\s*=\s*bool\s*\n\s*default\s*=\s*false", block("vps_rehearsal_enabled")), "enabled must default to false"
assert re.search(r"default\s*=\s*8192\b", block("memory_mb")), "memory 8192"
assert re.search(r"default\s*=\s*80\b", block("disk_gb")), "disk 80"
assert 'var.vnet == "dev"' in block("vnet"), "dev only"
assert "var.vm.vm_id == 260" in block("vm"), "VM 260"
assert 'var.pool_id == "dev"' in block("pool_id"), "pool dev only"
assert "var.template_vm_id == 9000" in block("template_vm_id"), "template 9000 only"
assert re.search(r"count\s*=\s*var\.vps_rehearsal_enabled \? 1 : 0", m), "count from the switch"
assert len(re.findall(r'^resource "', m, re.M)) == 1, "one resource only"
assert re.search(r"on_boot\s*=\s*false", m), "never on boot"
assert "dedicated = var.memory_mb" in m and "size         = var.disk_gb" in m, "size from the variables"
PY
if grep -Eq '^vps_rehearsal_enabled[[:space:]]*=[[:space:]]*false' "$tf/home.tfvars.example"; then ok "home.tfvars.example keeps the rehearsal VM off"; else bad "home.tfvars.example must say vps_rehearsal_enabled = false"; fi
if ls "$tf"/tests/*.tftest.hcl >/dev/null 2>&1 && grep -q 'run "off_by_default_plans_no_vm"' "$tf"/tests/*.tftest.hcl; then ok "home/vps-rehearsal has a plan test for the default off"; else bad "home/vps-rehearsal has no plan test for the default off"; fi

# 2. The playbook, read, then its guard run.
if grep -Eq '^  hosts: vps_app_host_rehearsal$' "$play" && [ "$(grep -c '^  hosts:' "$play")" = 1 ]; then ok "the rehearsal playbook targets group vps_app_host_rehearsal only"; else bad "the rehearsal playbook must target vps_app_host_rehearsal only"; fi
if grep -qF "$staging" "$play" && ! grep -qF "$prod" "$play"; then ok "the rehearsal playbook names Let's Encrypt's staging directory and never the production one"; else bad "the rehearsal playbook's ACME directory"; fi
if ! grep -Eiq '(api_?key|token|password|secret)[a-z_]*:' "$play"; then ok "the rehearsal playbook sets no key, token, password or secret (stub provider, no key)"; else bad "the rehearsal playbook sets a credential"; fi

printf '[vps_app_host_rehearsal]\nrehearsal ansible_connection=local ansible_python_interpreter=%s\n' "$(command -v python3)" > "$w/inv.ini"
printf '[vps_app_host_rehearsal]\nrehearsal ansible_connection=local ansible_python_interpreter=%s\n[vps_app_host]\nrehearsal\n' "$(command -v python3)" > "$w/both.ini"
guard() { # <inventory> <extra -e args...>: run only the guard; prints the output, then rc=<n>
  local inv=$1 rc=0; shift
  (cd "$root/hosts/ansible" && ANSIBLE_NOCOLOR=1 ansible-playbook -i "$inv" playbooks/vps-app-host-rehearsal.yml \
    --tags rehearsal_guard -e ansible_become=false "$@") > "$w/out" 2>&1 || rc=$?
  cat "$w/out"; echo "rc=$rc"
}
expect() { # <label> <output> <want rc 0|fail>
  case $3 in
    # Two tasks only: the guard and the role's argument check (tagged always); no role task that changes a host.
    0) [[ $2 == *"rc=0"* ]] && [[ $2 =~ ok=2\ +changed=0\ +unreachable=0\ +failed=0 ]] && ok "$1" || bad "$1: $2" ;;
    fail) [[ $2 != *"rc=0"* ]] && [[ $2 == *"D-0046 rule 12"* ]] && ok "$1" || bad "$1: $2" ;;
  esac
}
expect "guard: the default (podman, staging) passes" "$(guard "$w/inv.ini")" 0
expect "guard: -e vps_rehearsal_runtime=docker passes" "$(guard "$w/inv.ini" -e vps_rehearsal_runtime=docker)" 0
expect "guard: -e vps_rehearsal_runtime=podman passes" "$(guard "$w/inv.ini" -e vps_rehearsal_runtime=podman)" 0
expect "guard: another runtime is refused" "$(guard "$w/inv.ini" -e vps_rehearsal_runtime=lxc)" fail
expect "guard: the production ACME directory is refused" "$(guard "$w/inv.ini" -e vps_app_host_acme_ca=$prod)" fail
expect "guard: a production directory through vps_rehearsal_acme_staging is refused" "$(guard "$w/inv.ini" -e vps_rehearsal_acme_staging=$prod)" fail
expect "guard: hardening is refused" "$(guard "$w/inv.ini" -e vps_app_host_harden=true)" fail
expect "guard: a host in group vps_app_host (the VPS) is refused" "$(guard "$w/both.ini")" fail

# 3. The VPS's own path is unchanged.
if grep -qx 'vps_app_host_runtime: docker' "$defaults" && grep -qx "vps_app_host_acme_ca: $prod" "$defaults"; then ok "the role's defaults, which the VPS follows, are docker (spec 0023) and the production directory"; else bad "the role's defaults changed"; fi
if grep -Eq '^  hosts: vps_app_host$' "$root/hosts/ansible/playbooks/vps-app-host.yml"; then ok "playbooks/vps-app-host.yml still targets vps_app_host only"; else bad "playbooks/vps-app-host.yml's hosts"; fi

[ "$fail" -eq 0 ]
