#!/usr/bin/env bash
# Brokered sign-in in realm.yaml.j2 (role k8s_identity, k8s_identity_identity_providers), rendered as the role renders it.
# 1. Default (no providers): no identityProviders block, no IDP_ placeholder, no realm-<realm>-idp-secrets; the render is
#    the same as with the list written out empty.
# 2. Entra ID, authentik and GitHub: one identityProviders entry each, in order, with providerId oidc, oidc and github;
#    trustEmail and storeToken off; every OIDC one with PKCE S256, signature checks on the provider's JWKS and Entra's v2.0
#    or authentik's application endpoints; each clientSecret is only a ${IDP_<ALIAS>_CLIENT_SECRET} placeholder, read from
#    Secret realm-lab-idp-secrets (key <alias>-client-secret, which the role's ExternalSecret fills from OpenBao, see
#    test_identity_external_secrets.sh case 10) and from no other Secret; realm_to_json.py accepts it (every placeholder
#    used and declared). Realm home names realm-home-idp-secrets.
# 3. Refused at render: an unknown kind, and each kind without its own fields.
# Usage: test_realm_idps.sh [dir]   writes the renders into dir (run.sh passes its rendered folder, so kubeconform checks
# them too); a temp folder otherwise.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: realm-idps: $*" >&2; exit 1; }
render() { # <dest> <json>
  (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 -e dest="$1" -e "$2" >/dev/null 2>"$work/err")
}

# 1
render "$out/identity-realm-idps-none.yaml" '{}'
render "$work/empty.yaml" '{"k8s_identity_identity_providers":[]}'
cmp -s "$out/identity-realm-idps-none.yaml" "$work/empty.yaml" || fail "an empty list renders differently from the default"
if grep -qE 'identityProviders|IDP_|idp-secrets' "$out/identity-realm-idps-none.yaml"; then
  fail "the default realm has a brokered sign-in"
fi

# 2
three='{"k8s_identity_identity_providers":[
  {"alias":"entra","kind":"entra","client_id":"00000000-0000-0000-0000-000000000001","tenant_id":"00000000-0000-0000-0000-0000000000aa"},
  {"alias":"authentik","kind":"authentik","client_id":"hub","url":"https://authentik.example.com/","slug":"hub","display_name":"Home authentik"},
  {"alias":"git-hub","kind":"github","client_id":"Iv1.0123456789abcdef"}]}'
render "$out/identity-realm-idps.yaml" "$three"
render "$work/home.yaml" "$(python3 -c 'import json, sys; d = json.loads(sys.argv[1]); d["k8s_identity_realm"] = "home"; print(json.dumps(d))' "$three")"
# With a proxmox client, as run.sh's identity job renders it: the default realm declares PROXMOX_CLIENT_SECRET for it.
render "$work/proxmox.yaml" "$(python3 -c 'import json, sys; d = json.loads(sys.argv[1]); d["k8s_identity_proxmox_hosts"] = ["pve.example.com"]; print(json.dumps(d))' "$three")"
python3 "$here/../identity/realm_to_json.py" "$work/proxmox.yaml" "$work/realm.json" >/dev/null ||
  fail "realm_to_json.py refused the realm with three providers"
python3 - "$out/identity-realm-idps.yaml" "$out/identity-realm-idps-none.yaml" "$work/home.yaml" <<'PY' || fail "the three providers"
import re, sys, yaml
doc, none, home = (yaml.safe_load(open(p)) for p in sys.argv[1:4])
idps = doc["spec"]["realm"]["identityProviders"]
assert [i["alias"] for i in idps] == ["entra", "authentik", "git-hub"], [i["alias"] for i in idps]
assert [i["providerId"] for i in idps] == ["oidc", "oidc", "github"]
assert [i["displayName"] for i in idps] == ["Microsoft Entra ID", "Home authentik", "GitHub"]
for i in idps:
    c = i["config"]
    assert i["enabled"] is True and i["trustEmail"] is False and i["storeToken"] is False, i["alias"]
    assert i["firstBrokerLoginFlowAlias"] == "first broker login"
    key = "IDP_" + re.sub("[^A-Z0-9]", "_", i["alias"].upper()) + "_CLIENT_SECRET"
    assert c["clientSecret"] == "${" + key + "}", c["clientSecret"]
    ph = doc["spec"]["placeholders"][key]["secret"]
    assert ph == {"name": "realm-lab-idp-secrets", "key": i["alias"] + "-client-secret"}, ph
    if i["providerId"] == "oidc":
        assert c["pkceEnabled"] == "true" and c["pkceMethod"] == "S256", i["alias"]
        assert c["validateSignature"] == "true" and c["useJwksUrl"] == "true", i["alias"]
        assert c["defaultScope"] == "openid profile email"
        for k in ("issuer", "authorizationUrl", "tokenUrl", "jwksUrl", "userInfoUrl"):
            assert c[k].startswith("https://"), (i["alias"], k, c[k])
e = idps[0]["config"]
t = "https://login.microsoftonline.com/00000000-0000-0000-0000-0000000000aa"
assert e["issuer"] == t + "/v2.0" and e["authorizationUrl"] == t + "/oauth2/v2.0/authorize", e
assert e["tokenUrl"] == t + "/oauth2/v2.0/token" and e["jwksUrl"] == t + "/discovery/v2.0/keys", e
a = idps[1]["config"]
assert a["issuer"] == "https://authentik.example.com/application/o/hub/", a["issuer"]
assert a["tokenUrl"] == "https://authentik.example.com/application/o/token/", a["tokenUrl"]
assert a["jwksUrl"] == "https://authentik.example.com/application/o/hub/jwks/", a["jwksUrl"]
assert idps[2]["config"]["clientId"] == "Iv1.0123456789abcdef"
# Only the three placeholders are new, and only they read the new Secret; everything else is the default realm's.
new = {k: v for k, v in doc["spec"]["placeholders"].items() if k not in none["spec"]["placeholders"]}
assert sorted(new) == ["IDP_AUTHENTIK_CLIENT_SECRET", "IDP_ENTRA_CLIENT_SECRET", "IDP_GIT_HUB_CLIENT_SECRET"], sorted(new)
old = {k: v for k, v in doc["spec"]["placeholders"].items() if k in none["spec"]["placeholders"]}
assert old == none["spec"]["placeholders"]
del doc["spec"]["realm"]["identityProviders"]
for k in new:
    del doc["spec"]["placeholders"][k]
assert doc == none, "the providers changed more than their own block and placeholders"
names = {v["secret"]["name"] for v in home["spec"]["placeholders"].values()}
assert names == {"realm-home-secrets", "realm-home-idp-secrets"}, names
PY
if grep -nE 'clientSecret: "[^$]' "$out/identity-realm-idps.yaml"; then fail "a client secret is written into the realm"; fi

# 3
for bad in '{"alias":"x","kind":"saml","client_id":"a"}' '{"alias":"x","kind":"entra","client_id":"a"}' \
  '{"alias":"x","kind":"authentik","client_id":"a","slug":"s"}' '{"alias":"x","kind":"authentik","client_id":"a","url":"https://a"}' \
  '{"alias":"x","kind":"github"}'; do
  if render "$work/bad.yaml" "{\"k8s_identity_identity_providers\":[$bad]}"; then fail "rendered $bad"; fi
done
echo "realm-idps: none by default; Entra ID, authentik and GitHub with their secrets from realm-lab-idp-secrets only; bad items refused"
