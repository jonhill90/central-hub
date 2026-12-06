#!/usr/bin/env bash
# A real `tofu plan` of hosts/terraform/home/vps-rehearsal (D-0046 rule 12, docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md),
# beside the mocked `tofu test` the terraform job runs for every folder. The real bpg/proxmox provider from the
# folder's lock file is loaded and configured with a stand-in endpoint and token that resolve nowhere, so a plan that
# tried to call the API would fail. In a copy, with a local state file in the test's own folder:
#   1. tofu validate passes.
#   2. home.tfvars.example as written (vps_rehearsal_enabled = false) plans no change: no resource, no API call.
#   3. The same values with vps_rehearsal_enabled = true plan exactly one create, VM 260 on VNet dev, 8192 MiB,
#      80 GB, a full clone of template 9000, never started with the host, and nothing else.
#   4. vnet = "prod" is refused by the variable's own validation before any plan.
# Usage: .github/hosts-check/tests/test_vps_rehearsal_plan.sh   (needs tofu on PATH, or TOOLS=<dir> holding it, and python3)
# TOFU_PLUGIN_DIR=<dir> reads providers from that folder instead of the registry, as run.sh does.
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
[ -n "${TOOLS:-}" ] && PATH="$TOOLS:$PATH"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# The folder at the same depth as in the repo, so its relative vlans_file path reads the shared VLAN file.
copy=$t/hosts/terraform/home/vps-rehearsal
mkdir -p "$copy" "$t/hosts/ansible/inventories"
cp -r "$root/hosts/terraform/home/vps-rehearsal/." "$copy"
cp -r "$root/hosts/ansible/inventories/." "$t/hosts/ansible/inventories"
rm -rf "$copy/.terraform" "$copy/tests"
# The folder's backend is an empty local block, filled at init on the owner's Mac; here the state is the test's own.
printf 'terraform {\n  backend "local" {\n    path = "%s/rehearsal.tfstate"\n  }\n}\n' "$t" > "$copy/backend_override.tf"
init_args=(-input=false -no-color)
if [ -n "${TOFU_PLUGIN_DIR:-}" ]; then init_args+=(-plugin-dir="$TOFU_PLUGIN_DIR"); rm -f "$copy/.terraform.lock.hcl"; fi
# The provider registry serves checksums from GitHub releases, which can return 504 for a while (run.sh does the same).
for try in 1 2 3 4 5; do
  (cd "$copy" && tofu init "${init_args[@]}" > "$t/init.log" 2>&1) && break
  [ "$try" = 5 ] && { cat "$t/init.log"; echo "FAIL tofu init"; exit 1; }
  sleep $((try * 15))
done

# The stand-in endpoint: a name under .invalid (RFC 6761), which never resolves. Built from parts, so the components
# scanner doesn't read it as a source. The token has Proxmox's shape and no real value.
scheme=https
export PROXMOX_VE_ENDPOINT="$scheme://pve.invalid:8006/"
export PROXMOX_VE_API_TOKEN="ci@pve!plan=00000000-0000-0000-0000-000000000000"
export TF_IN_AUTOMATION=1

if (cd "$copy" && tofu validate -no-color > "$t/validate.log" 2>&1); then ok "tofu validate passes with the real provider"
else bad "tofu validate: $(cat "$t/validate.log")"; fi

plan() { # <name> [extra args...]: plan into $t/<name>.plan and its JSON into $t/<name>.json; rc of the plan
  local name=$1; shift
  (cd "$copy" && tofu plan -input=false -lock=false -no-color -var-file=home.tfvars.example -out="$t/$name.plan" "$@" \
    > "$t/$name.log" 2>&1) || return $?
  (cd "$copy" && tofu show -json "$t/$name.plan" > "$t/$name.json")
}

if plan off; then
  if python3 -I - "$t/off.json" <<'P'
import json, sys
p = json.load(open(sys.argv[1]))
changes = [c for c in p.get("resource_changes", []) if c["change"]["actions"] != ["no-op"]]
assert p["variables"]["vps_rehearsal_enabled"]["value"] is False, "the example must keep the VM off"
assert not changes, changes
assert not p.get("planned_values", {}).get("root_module", {}).get("resources"), "no resource planned"
P
  then ok "home.tfvars.example as written (off) plans no change, with no call to the stand-in endpoint"
  else bad "the off plan: $(cat "$t/off.log")"; fi
else bad "tofu plan (off) failed: $(cat "$t/off.log")"; fi

if plan on -var vps_rehearsal_enabled=true; then
  if python3 -I - "$t/on.json" <<'P'
import json, sys
p = json.load(open(sys.argv[1]))
changes = [c for c in p.get("resource_changes", []) if c["change"]["actions"] != ["no-op"]]
assert len(changes) == 1, [c["address"] for c in changes]
c = changes[0]
assert c["address"] == "proxmox_virtual_environment_vm.rehearsal[0]" and c["change"]["actions"] == ["create"], c["address"]
a = c["change"]["after"]
assert a["vm_id"] == 260 and a["pool_id"] == "dev" and a["on_boot"] is False, (a["vm_id"], a["pool_id"], a["on_boot"])
assert [n["bridge"] for n in a["network_device"]] == ["dev"], a["network_device"]
assert a["memory"][0]["dedicated"] == 8192 and a["memory"][0]["floating"] == 0, a["memory"]
assert a["disk"][0]["size"] == 80, a["disk"]
assert a["clone"][0]["vm_id"] == 9000 and a["clone"][0]["full"] is True, a["clone"]
assert "vps-rehearsal" in a["tags"], a["tags"]
P
  then ok "vps_rehearsal_enabled = true plans exactly one create: VM 260 on dev, 8192 MiB, 80 GB, a full clone of 9000, off at boot"
  else bad "the on plan: $(cat "$t/on.log")"; fi
else bad "tofu plan (on) failed: $(cat "$t/on.log")"; fi

if plan prod -var vps_rehearsal_enabled=true -var vnet=prod; then bad "vnet prod was planned"
elif grep -q "Invalid value for variable" "$t/prod.log"; then ok "vnet = \"prod\" is refused by the variable's validation"
else bad "vnet prod failed for another reason: $(cat "$t/prod.log")"; fi

if grep -rq "pve.invalid" "$t/off.log" "$t/on.log"; then bad "a plan named the stand-in endpoint, so it tried to reach it"
else ok "neither plan tried to reach the Proxmox API"; fi

exit $fail
