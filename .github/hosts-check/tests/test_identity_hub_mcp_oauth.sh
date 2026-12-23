#!/usr/bin/env bash
# Deterministic regression test for the rendered `hub-mcp` Keycloak client JSON (tasks/clients.yml -> files/client-json.py):
# 1. Default render (device grant enabled) matches explicit `k8s_identity_hub_mcp_device_grant: true` byte for byte.
# 2. Explicit `k8s_identity_hub_mcp_device_grant: false` renders `oauth2.device.authorization.grant.enabled: "false"`
#    (explicit `"false"`, not omitted, so in-place `kcadm` updates via `ensure-client.sh` disable it on a live realm).
# 3. `client-json.py` extracts `hub-mcp` with zero secret env vars and asserts Antigravity's exact HTTPS callback
#    (`https://antigravity.google/oauth-callback`) plus all 3 loopback URIs, `webOrigins: []`, `publicClient: true`,
#    `pkce.code.challenge.method: S256`, `hub-mcp audience`, `groups`, and `realm roles` mappers, and the device grant
#    attribute for both enabled and disabled renders.
# 4. Placeholder parity passes via `realm_to_json.py`.
# Usage: test_identity_hub_mcp_oauth.sh [dir]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: identity-hub-mcp-oauth: $*" >&2; exit 1; }
render() { # <dest> <json>
  if ! (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 -e dest="$1" -e "$2" >/dev/null 2>"$work/err"); then
    cat "$work/err" >&2
    fail "ansible render failed for $1 ($2)"
  fi
}
client_json=$top/hosts/ansible/roles/k8s_identity/files/client-json.py

# 1. Default render and explicit device grant on
render "$out/identity-realm-hub-mcp-oauth.yaml" '{}'
render "$work/device-on.yaml" '{"k8s_identity_hub_mcp_device_grant":true}'
cmp -s "$out/identity-realm-hub-mcp-oauth.yaml" "$work/device-on.yaml" || fail "explicit device grant true differs from default"

# 2. Opt-out render (device grant off)
render "$out/identity-realm-hub-mcp-device-off.yaml" '{"k8s_identity_hub_mcp_device_grant":false}'

# 3. Extract hub-mcp client JSON through files/client-json.py (same path tasks/clients.yml feeds to ensure-client.sh)
#    with an empty environment so any accidental secret placeholder fails immediately.
env -i PATH="$PATH" python3 -I "$client_json" "$out/identity-realm-hub-mcp-oauth.yaml" hub-mcp --check >/dev/null ||
  fail "client-json.py --check failed for hub-mcp"
env -i PATH="$PATH" python3 -I "$client_json" "$out/identity-realm-hub-mcp-oauth.yaml" hub-mcp > "$work/hub-mcp-on.json"
env -i PATH="$PATH" python3 -I "$client_json" "$out/identity-realm-hub-mcp-device-off.yaml" hub-mcp > "$work/hub-mcp-off.json"

python3 -I - "$work/hub-mcp-on.json" "$work/hub-mcp-off.json" "$out/identity-realm-hub-mcp-oauth.yaml" <<'PY' || fail "hub-mcp OAuth client assertions"
import json, sys, yaml

on_client, off_client = (json.load(open(p, encoding="utf-8")) for p in sys.argv[1:3])
realm_doc = yaml.safe_load(open(sys.argv[3], encoding="utf-8"))

want_redirects = [
    "http://127.0.0.1/*",
    "http://[::1]/*",
    "http://localhost/*",
    "https://antigravity.google/oauth-callback",
]

for label, client in (("enabled", on_client), ("disabled", off_client)):
    assert client["clientId"] == "hub-mcp", (label, client.get("clientId"))
    assert client["protocol"] == "openid-connect", (label, client.get("protocol"))
    assert client["publicClient"] is True, (label, client.get("publicClient"))
    assert client["fullScopeAllowed"] is False, (label, client.get("fullScopeAllowed"))
    assert client["standardFlowEnabled"] is True, (label, client.get("standardFlowEnabled"))
    assert client["directAccessGrantsEnabled"] is False, (label, client.get("directAccessGrantsEnabled"))
    assert client["implicitFlowEnabled"] is False, (label, client.get("implicitFlowEnabled"))
    assert client["serviceAccountsEnabled"] is False, (label, client.get("serviceAccountsEnabled"))
    assert client["redirectUris"] == want_redirects, (label, client.get("redirectUris"))
    assert client["webOrigins"] == [], (label, client.get("webOrigins"))
    attrs = client.get("attributes", {})
    assert attrs.get("pkce.code.challenge.method") == "S256", (label, attrs)

    mappers = {m["name"]: m for m in client.get("protocolMappers", [])}
    assert "hub-mcp audience" in mappers, (label, list(mappers))
    aud = mappers["hub-mcp audience"]
    assert aud["protocol"] == "openid-connect", aud
    assert aud["protocolMapper"] == "oidc-audience-mapper", aud
    assert aud["config"]["included.client.audience"] == "hub-mcp", aud
    assert aud["config"]["access.token.claim"] == "true", aud
    assert aud["config"]["id.token.claim"] == "false", aud

    assert "groups" in mappers, (label, list(mappers))
    grp = mappers["groups"]
    assert grp["protocol"] == "openid-connect", grp
    assert grp["protocolMapper"] == "oidc-group-membership-mapper", grp
    assert grp["config"]["claim.name"] == "groups", grp
    assert grp["config"]["full.path"] == "false", grp
    assert grp["config"]["access.token.claim"] == "true", grp
    assert grp["config"]["id.token.claim"] == "true", grp
    assert grp["config"]["userinfo.token.claim"] == "true", grp

    assert "realm roles" in mappers, (label, list(mappers))
    roles = mappers["realm roles"]
    assert roles["protocolMapper"] == "oidc-usermodel-realm-role-mapper", roles
    assert roles["config"]["claim.name"] == "roles", roles

scope_mappings = realm_doc["spec"]["realm"].get("scopeMappings", [])
hub_mcp_scopes = [m for m in scope_mappings if m.get("client") == "hub-mcp"]
assert len(hub_mcp_scopes) == 1, scope_mappings
assert hub_mcp_scopes[0].get("roles") == ["admin", "viewer", "offline_access"], hub_mcp_scopes[0]

assert on_client["attributes"].get("oauth2.device.authorization.grant.enabled") == "true", on_client["attributes"]
assert off_client["attributes"].get("oauth2.device.authorization.grant.enabled") == "false", off_client["attributes"]
PY

# 4. Placeholder parity with proxmox included (same shape as run.sh identity job)
render "$work/proxmox.yaml" '{"k8s_identity_proxmox_hosts":["pve.example.com"]}'
python3 -I "$here/../identity/realm_to_json.py" "$work/proxmox.yaml" "$work/realm.json" >/dev/null ||
  fail "realm_to_json.py refused rendered realm"

echo "identity-hub-mcp-oauth: redirectUris (Antigravity + loopback), PKCE S256, audience/groups mappers, and device grant toggle pass"
