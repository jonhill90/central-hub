#!/usr/bin/env bash
# Opt-in least-privilege VPS agent user (k8s_identity_vps_agent_enabled) and hub-mcp device grant toggle
# (k8s_identity_hub_mcp_device_grant) in realm.yaml.j2, rendered as role k8s_identity renders it.
# 1. Default (agent-vps false, device grant true): no agent-vps user, no PASSWORD_AGENT_VPS placeholder;
#    oauth2.device.authorization.grant.enabled="true" on hub-mcp; byte-for-byte identical to setting
#    k8s_identity_vps_agent_enabled=false and k8s_identity_hub_mcp_device_grant=true explicitly.
#    Setting k8s_identity_hub_mcp_device_grant=false explicitly sets oauth2.device.authorization.grant.enabled="false"
#    so in-place kcadm client updates disable it cleanly on a live realm.
# 2. Both enabled: adds one user `agent-vps` in group `/lab-viewers` only (never lab-admins, no TOTP credential,
#    password placeholder ${PASSWORD_AGENT_VPS} declared in realm-lab-secrets), keeps
#    oauth2.device.authorization.grant.enabled="true" on client hub-mcp while preserving PKCE S256 and public
#    loopback + Antigravity callback flags, and passes realm_to_json.py placeholder parity.
# 3. Invalid or colliding k8s_identity_vps_agent_username values are refused at render time.
# Usage: test_identity_vps_agent.sh [dir]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: identity-vps-agent: $*" >&2; exit 1; }
render() { # <dest> <json>
  (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 -e dest="$1" -e "$2" >/dev/null 2>"$work/err")
}

# 1. Default render (agent-vps off, hub-mcp device grant on) and explicit device-grant opt-out
render "$out/identity-realm-vps-agent-off.yaml" '{}'
render "$work/explicit-default.yaml" '{"k8s_identity_vps_agent_enabled":false,"k8s_identity_hub_mcp_device_grant":true}'
cmp -s "$out/identity-realm-vps-agent-off.yaml" "$work/explicit-default.yaml" || fail "explicit default renders differently from default"
if grep -qE 'agent-vps|PASSWORD_AGENT_VPS' "$out/identity-realm-vps-agent-off.yaml"; then
  fail "default realm should not include agent-vps"
fi
if ! grep -qE 'oauth2\.device\.authorization\.grant\.enabled: "true"' "$out/identity-realm-vps-agent-off.yaml"; then
  fail "default realm should enable hub-mcp device grant"
fi
render "$work/device-off.yaml" '{"k8s_identity_vps_agent_enabled":false,"k8s_identity_hub_mcp_device_grant":false}'
if grep -qE 'agent-vps|PASSWORD_AGENT_VPS' "$work/device-off.yaml"; then
  fail "explicit false should omit agent-vps"
fi
if ! grep -qE 'oauth2\.device\.authorization\.grant\.enabled: "false"' "$work/device-off.yaml"; then
  fail "explicit false should set hub-mcp device grant to false"
fi

# 2. Opt-in enabled
on='{"k8s_identity_vps_agent_enabled":true,"k8s_identity_hub_mcp_device_grant":true}'
render "$out/identity-realm-vps-agent-on.yaml" "$on"
render "$work/proxmox-on.yaml" '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_hub_mcp_device_grant":true,"k8s_identity_proxmox_hosts":["pve.example.com"]}'
python3 "$here/../identity/realm_to_json.py" "$work/proxmox-on.yaml" "$work/realm.json" >/dev/null ||
  fail "realm_to_json.py refused the opt-in realm"

python3 - "$out/identity-realm-vps-agent-on.yaml" "$out/identity-realm-vps-agent-off.yaml" "$work/device-off.yaml" <<'PY' || fail "opt-in assertions"
import copy, sys, yaml

doc, default_doc, device_off = (yaml.safe_load(open(p)) for p in sys.argv[1:4])
users = doc["spec"]["realm"]["users"]
vps = [u for u in users if u["username"] == "agent-vps"]
assert len(vps) == 1, f"expected 1 agent-vps user, got {len(vps)}"
u = vps[0]
assert u["enabled"] is True
assert u["groups"] == ["/lab-viewers"], f"must be strictly lab-viewers only, got {u['groups']}"
assert [c["type"] for c in u["credentials"]] == ["password"], f"must have password only (no OTP): {u['credentials']}"
assert u["credentials"][0]["value"] == "${PASSWORD_AGENT_VPS}"
assert u["credentials"][0]["temporary"] is False

new_ph = {k: v for k, v in doc["spec"]["placeholders"].items() if k not in default_doc["spec"]["placeholders"]}
assert list(new_ph.keys()) == ["PASSWORD_AGENT_VPS"], f"unexpected new placeholders: {sorted(new_ph)}"
assert new_ph["PASSWORD_AGENT_VPS"] == {"secret": {"name": "realm-lab-secrets", "key": "PASSWORD_AGENT_VPS"}}
assert "TOTP_AGENT_VPS" not in doc["spec"]["placeholders"]

clients = {c["clientId"]: c for c in doc["spec"]["realm"]["clients"]}
mcp = clients["hub-mcp"]
assert mcp["publicClient"] is True
assert mcp["standardFlowEnabled"] is True
assert mcp["directAccessGrantsEnabled"] is False
assert mcp["implicitFlowEnabled"] is False
assert mcp["serviceAccountsEnabled"] is False
assert mcp["redirectUris"] == [
    "http://127.0.0.1/*",
    "http://[::1]/*",
    "http://localhost/*",
    "https://antigravity.google/oauth-callback",
]
assert mcp["webOrigins"] == []
assert mcp["attributes"]["pkce.code.challenge.method"] == "S256"
assert mcp["attributes"]["oauth2.device.authorization.grant.enabled"] == "true"

# Verify enabling agent-vps changed nothing else compared to default render
doc["spec"]["realm"]["users"] = [x for x in doc["spec"]["realm"]["users"] if x["username"] != "agent-vps"]
del doc["spec"]["placeholders"]["PASSWORD_AGENT_VPS"]
assert doc == default_doc, "opt-in agent-vps flag changed unexpected fields outside agent-vps"

# Verify disabling device grant changes only that single attribute to "false"
default_no_device = copy.deepcopy(default_doc)
default_mcp = {c["clientId"]: c for c in default_no_device["spec"]["realm"]["clients"]}["hub-mcp"]
default_mcp["attributes"]["oauth2.device.authorization.grant.enabled"] = "false"
assert default_no_device == device_off, "k8s_identity_hub_mcp_device_grant=false changed unexpected fields"
PY

# 3. Bad or colliding usernames (including normalized PASSWORD_* key collisions) refused at render time
for bad in \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":""}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"BadUser"}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"../escape"}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"owner"}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"signin-test","k8s_identity_extra_users":[{"username":"signin-test","groups":["lab-admins"]}]}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"agent-vps","k8s_identity_extra_users":[{"username":"agent_vps","groups":["lab-admins"]}]}' \
  '{"k8s_identity_vps_agent_enabled":true,"k8s_identity_vps_agent_username":"agent.vps","k8s_identity_extra_users":[{"username":"agent-vps","groups":["lab-viewers"]}]}'; do
  if render "$work/bad.yaml" "$bad"; then
    fail "rendered invalid config: $bad"
  fi
done

echo "identity-vps-agent: off by default; opt-in adds lab-viewers-only agent-vps and hub-mcp device grant; bad/colliding usernames refused"
