#!/usr/bin/env bash
# Offline D-0039 LLDAP pre-enablement readiness tests (BUG-LLDAP-01).
# Verifies all 4 D-0039 pre-enablement gaps without touching c1 prod:
# 1. Default realm render (k8s_identity_lldap_federation_enabled=false) has zero UserStorageProvider
#    and preserves local users:; enabled render (enabled=true + otp_verified=true) renders READ_ONLY
#    LLDAP UserStorageProvider + group-ldap-mapper + ${LLDAP_KEYCLOAK_BIND_PASS} placeholder and omits users:.
# 2. D-0039 rule 5 fail-closed check: enabled=true with otp_verified=false fails rendering explicitly.
# 3. Fail-closed validation rejects invalid LDAP URL schemes (http://...) and empty DNs.
# 4. Read-only helm template check on hosts/kubernetes/home/c1/apps/lldap verifies LDAPS (6360) +
#    ldaps.secretName + /32 networkPolicy.opnsenseCidrs renders cleanly while defaults stay double-gated OFF.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: lldap-federation-readiness: $*" >&2; exit 1; }

render() { # <dest> <json>
  (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 \
    -e dest="$1" -e "$2" >"$work/render.err" 2>&1)
}

# Gap 1: default (off) vs enabled (with otp_verified=true) vs enabled + hub-mcp-agent
render "$work/realm-default.yaml" '{}'
render "$work/realm-lldap.yaml" '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true}'
render "$work/realm-lldap-agent.yaml" '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_hub_mcp_agent_enabled":true}'

python3 -I - "$work/realm-default.yaml" "$work/realm-lldap.yaml" "$work/realm-lldap-agent.yaml" <<'PY' || fail "Gap 1 realm federation checks"
import sys, yaml

default_doc = yaml.safe_load(open(sys.argv[1]))
lldap_doc = yaml.safe_load(open(sys.argv[2]))
agent_doc = yaml.safe_load(open(sys.argv[3]))

dr = default_doc["spec"]["realm"]
assert "users" in dr and len(dr["users"]) > 0, "default realm must keep local users"
assert "components" not in dr, "default realm must not render components/UserStorageProvider"
assert "LLDAP_KEYCLOAK_BIND_PASS" not in default_doc["spec"]["placeholders"], (
    "default realm must not add LLDAP_KEYCLOAK_BIND_PASS placeholder"
)

lr = lldap_doc["spec"]["realm"]
assert "users" not in lr, "federated realm without hub-mcp-agent must omit local users (D-0039 rule 2)"
assert "clients" in lr and "roles" in lr and "groups" in lr, "federated realm must keep clients, roles, groups"
# Placeholders come strictly from k8s_identity_value_keys, proving tasks/secrets.yml (Secret + OpenBao) populates it.
assert lldap_doc["spec"]["placeholders"]["LLDAP_KEYCLOAK_BIND_PASS"] == {
    "secret": {"name": "realm-lab-secrets", "key": "LLDAP_KEYCLOAK_BIND_PASS"}
}, lldap_doc["spec"]["placeholders"].get("LLDAP_KEYCLOAK_BIND_PASS")

ar = agent_doc["spec"]["realm"]
assert [u["username"] for u in ar["users"]] == ["service-account-hub-mcp-agent"], ar.get("users")
assert ar["users"][0]["groups"] == ["/lab-viewers"]
assert ar["users"][0]["realmRoles"] == ["viewer"]
assert "LLDAP_KEYCLOAK_BIND_PASS" in agent_doc["spec"]["placeholders"]
assert "HUB_MCP_AGENT_CLIENT_SECRET" in agent_doc["spec"]["placeholders"]

[provider] = lr["components"]["org.keycloak.storage.UserStorageProvider"]
assert provider["providerId"] == "ldap"
cfg = provider["config"]
assert cfg["editMode"] == ["READ_ONLY"], cfg["editMode"]
assert cfg["vendor"] == ["other"], cfg["vendor"]
assert cfg["usernameLDAPAttribute"] == ["uid"]
assert cfg["rdnLDAPAttribute"] == ["uid"]
assert cfg["uuidLDAPAttribute"] == ["entryuuid"]
assert cfg["userObjectClasses"] == ["person"]
assert cfg["connectionUrl"] == ["ldap://lldap.identity.svc.cluster.local:3890"]
assert cfg["usersDn"] == ["ou=people,dc=lab,dc=internal"]
assert cfg["bindDn"] == ["uid=keycloak-bind,ou=people,dc=lab,dc=internal"]
assert cfg["bindCredential"] == ["${LLDAP_KEYCLOAK_BIND_PASS}"]
assert cfg["authType"] == ["simple"]

[mapper] = provider["subComponents"]["org.keycloak.storage.ldap.mappers.LDAPStorageMapper"]
assert mapper["name"] == "group-ldap-mapper"
assert mapper["providerId"] == "group-ldap-mapper"
mc = mapper["config"]
assert mc["groups.dn"] == ["ou=groups,dc=lab,dc=internal"]
assert mc["group.name.ldap.attribute"] == ["cn"]
assert mc["group.object.classes"] == ["groupOfUniqueNames"]
assert mc["membership.ldap.attribute"] == ["uniqueMember"]
assert mc["membership.attribute.type"] == ["DN"]
assert mc["mode"] == ["READ_ONLY"]
assert mc["user.roles.retrieve.strategy"] == ["LOAD_GROUPS_BY_MEMBER_ATTRIBUTE"]
PY

# Gap 2: D-0039 rule 5 fail-closed check (otp_verified=false)
if render "$work/realm-no-otp.yaml" '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":false}'; then
  fail "Gap 2: realm rendered with federation enabled and otp_verified=false"
fi
grep -q "D-0039 rule 5" "$work/render.err" || fail "Gap 2: missing D-0039 rule 5 error: $(cat "$work/render.err")"

# Gap 3: Fail-closed validation on invalid URL schemes/hosts and empty/malformed DNs
for case in \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_url":"http://lldap.identity.svc.cluster.local:3890"}|valid ldap:// or ldaps://' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_url":"ldap://:bad"}|valid ldap:// or ldaps://' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_bind_dn":""}|k8s_identity_lldap_bind_dn must be a valid LDAP DN' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_bind_dn":"invalid"}|k8s_identity_lldap_bind_dn must be a valid LDAP DN' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_users_dn":"  "}|k8s_identity_lldap_users_dn must be a valid LDAP DN' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_users_dn":"not-a-dn"}|k8s_identity_lldap_users_dn must be a valid LDAP DN' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_groups_dn":""}|k8s_identity_lldap_groups_dn must be a valid LDAP DN' \
  '{"k8s_identity_lldap_federation_enabled":true,"k8s_identity_lldap_federation_otp_verified":true,"k8s_identity_lldap_groups_dn":"invalid"}|k8s_identity_lldap_groups_dn must be a valid LDAP DN'; do
  vars=${case%%|*}
  want=${case#*|}
  if render "$work/realm-bad.yaml" "$vars"; then
    fail "Gap 3: should have refused $vars"
  fi
  grep -q "$want" "$work/render.err" || fail "Gap 3: unexpected error for $vars: $(cat "$work/render.err")"
done

# Gap 4: Read-only helm template check on apps/lldap defaults + LDAPS/OPNsense CIDR render
chart="$top/hosts/kubernetes/home/c1/apps/lldap"
python3 -I - "$chart/values.yaml" <<'PY' || fail "Gap 4: default values.yaml must be double-gated OFF"
import sys, yaml
vals = yaml.safe_load(open(sys.argv[1]))
assert vals["confirmed"] is False, vals["confirmed"]
assert vals["ldaps"]["enabled"] is False, vals["ldaps"]
PY
helm template lldap "$chart" --namespace identity --set confirmed=true \
  --set ldaps.enabled=true --set ldaps.secretName=lldap-tls \
  --set 'networkPolicy.opnsenseCidrs={192.0.2.1/32}' > "$work/lldap-ldaps.yaml"
python3 -I - "$work/lldap-ldaps.yaml" <<'PY' || fail "Gap 4: LDAPS + /32 CIDR render checks"
import sys, yaml
docs = {(d["kind"], d["metadata"]["name"]): d for d in yaml.safe_load_all(open(sys.argv[1])) if d}
svc_ports = {p["name"]: p["port"] for p in docs[("Service", "lldap")]["spec"]["ports"]}
assert svc_ports["ldaps"] == 6360, svc_ports
np_ingress = docs[("NetworkPolicy", "lldap")]["spec"]["ingress"]
assert any(
    rule["from"] == [{"ipBlock": {"cidr": "192.0.2.1/32"}}]
    and rule["ports"] == [{"protocol": "TCP", "port": 6360}]
    for rule in np_ingress
), np_ingress
PY

echo "lldap-federation-readiness: Gaps 1-4 (default/federated realm, D-0039 rule 5 gate, URL/DN validation, LDAPS chart check) pass"
