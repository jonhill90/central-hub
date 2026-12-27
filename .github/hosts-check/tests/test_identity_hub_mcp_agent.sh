#!/usr/bin/env bash
# Deterministic regression test for the opt-in M2M Keycloak client `hub-mcp-agent`
# (`k8s_identity_hub_mcp_agent_enabled`) in role `k8s_identity`:
# 1. Default render (disabled): no `hub-mcp-agent` client and no `HUB_MCP_AGENT_CLIENT_SECRET` placeholder.
# 2. Enabled render: `hub-mcp-agent` is confidential, `serviceAccountsEnabled: true`, `client_credentials` only
#    (`standardFlowEnabled`, `directAccessGrantsEnabled`, `implicitFlowEnabled` all false), secret sourced
#    strictly via `${HUB_MCP_AGENT_CLIENT_SECRET}` placeholder in `realm-lab-secrets` (never hardcoded),
#    minimal `scopeMappings` (`[viewer]`), and `hub-mcp audience` mapper targeting `hub-mcp`.
# 3. `client-json.py` accepts `hub-mcp-agent` when `HUB_MCP_AGENT_CLIENT_SECRET` is provided via env.
# 4. Placeholder parity passes via `realm_to_json.py`.
# Usage: test_identity_hub_mcp_agent.sh [dir]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: identity-hub-mcp-agent: $*" >&2; exit 1; }
render() { # <dest> <json>
  if ! (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 -e dest="$1" -e "$2" >/dev/null 2>"$work/err"); then
    cat "$work/err" >&2
    fail "ansible render failed for $1 ($2)"
  fi
}
client_json=$top/hosts/ansible/roles/k8s_identity/files/client-json.py

# 1. Default render (disabled)
render "$out/identity-realm-hub-mcp-agent-off.yaml" '{}'
if grep -qE 'hub-mcp-agent|HUB_MCP_AGENT_CLIENT_SECRET' "$out/identity-realm-hub-mcp-agent-off.yaml"; then
  fail "default realm should not include hub-mcp-agent or HUB_MCP_AGENT_CLIENT_SECRET"
fi

# 2. Enabled render
render "$out/identity-realm-hub-mcp-agent-on.yaml" '{"k8s_identity_hub_mcp_agent_enabled":true}'

# 3. Extract hub-mcp-agent JSON via client-json.py with env secret (must fail without it, pass with it)
if env -i PATH="$PATH" python3 -I "$client_json" "$out/identity-realm-hub-mcp-agent-on.yaml" hub-mcp-agent --check >/dev/null 2>&1; then
  fail "client-json.py --check should fail when HUB_MCP_AGENT_CLIENT_SECRET is unset"
fi
env -i PATH="$PATH" HUB_MCP_AGENT_CLIENT_SECRET="dummy-test-secret" python3 -I "$client_json" "$out/identity-realm-hub-mcp-agent-on.yaml" hub-mcp-agent --check >/dev/null ||
  fail "client-json.py --check failed for hub-mcp-agent"

python3 -I - "$out/identity-realm-hub-mcp-agent-on.yaml" "$out/identity-realm-hub-mcp-agent-off.yaml" <<'PY' || fail "hub-mcp-agent assertions"
import sys, yaml

on_doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
off_doc = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))

assert on_doc["spec"]["placeholders"]["HUB_MCP_AGENT_CLIENT_SECRET"] == {
    "secret": {"name": "realm-lab-secrets", "key": "HUB_MCP_AGENT_CLIENT_SECRET"}
}
assert "HUB_MCP_AGENT_CLIENT_SECRET" not in off_doc["spec"]["placeholders"]

clients = {c["clientId"]: c for c in on_doc["spec"]["realm"]["clients"]}
agent = clients["hub-mcp-agent"]
assert agent["protocol"] == "openid-connect"
assert agent["publicClient"] is False
assert agent["clientAuthenticatorType"] == "client-secret"
assert agent["secret"] == "${HUB_MCP_AGENT_CLIENT_SECRET}"
assert agent["fullScopeAllowed"] is False
assert agent["standardFlowEnabled"] is False
assert agent["directAccessGrantsEnabled"] is False
assert agent["implicitFlowEnabled"] is False
assert agent["serviceAccountsEnabled"] is True
assert agent["redirectUris"] == []
assert agent["webOrigins"] == []

mappers = {m["name"]: m for m in agent.get("protocolMappers", [])}
assert "hub-mcp audience" in mappers
aud = mappers["hub-mcp audience"]
assert aud["protocolMapper"] == "oidc-audience-mapper"
assert aud["config"]["included.client.audience"] == "hub-mcp"
assert aud["config"]["access.token.claim"] == "true"
assert aud["config"]["id.token.claim"] == "false"

scope_mappings = on_doc["spec"]["realm"].get("scopeMappings", [])
agent_scopes = [m for m in scope_mappings if m.get("client") == "hub-mcp-agent"]
assert agent_scopes == [{"client": "hub-mcp-agent", "roles": ["viewer"]}], agent_scopes

users_on = {u["username"]: u for u in on_doc["spec"]["realm"].get("users", [])}
users_off = {u["username"]: u for u in off_doc["spec"]["realm"].get("users", [])}
assert "service-account-hub-mcp-agent" not in users_off
sa = users_on["service-account-hub-mcp-agent"]
assert sa["serviceAccountClientId"] == "hub-mcp-agent"
assert sa["enabled"] is True
assert sa["groups"] == ["/lab-viewers"]
assert sa["realmRoles"] == ["viewer"]
PY

# 4. Placeholder parity with proxmox included
render "$work/proxmox-on.yaml" '{"k8s_identity_hub_mcp_agent_enabled":true,"k8s_identity_proxmox_hosts":["pve.example.com"]}'
python3 -I "$here/../identity/realm_to_json.py" "$work/proxmox-on.yaml" "$work/realm.json" >/dev/null ||
  fail "realm_to_json.py refused rendered realm with hub-mcp-agent"

echo "identity-hub-mcp-agent: off by default; opt-in confidential M2M client, ExternalSecret placeholder, minimal viewer scope, and audience mapper pass"
