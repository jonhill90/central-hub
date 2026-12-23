#!/usr/bin/env bash
# LLDAP directory on c1 (apps/lldap, D-0039), double-gated off until dev rehearsal passes (D-0039 rule 6).
# 1. Default root render omits Application lldap and does not add namespace identity to AppProject c1.
# 2. Enabled root render (lldapEnabled=true) creates Application lldap in namespace identity with prune false;
#    with openbaoInCluster=true and appSecretsStore=openbao it also passes secrets.store=openbao.
# 3. Chart helm lint passes; default chart render (confirmed=false) renders only ServiceAccount lldap.
# 4. Confirmed chart render (confirmed=true) without openbao renders ServiceAccount, local-path PVC (Delete=false,
#    keep), Deployment (digest-pinned v0.6.4-alpine-rootless, restricted non-root SecurityContext, readOnlyRootFilesystem,
#    enableServiceLinks false, automountServiceAccountToken false, /data + /tmp mounts), ClusterIP-only Service
#    (3890 + 17170, no 6360, no HTTPRoute/Ingress/LoadBalancer), and narrow NetworkPolicy (lldap pods only, ingress from
#    Keycloak in identity on 3890 only, egress to kube-dns on 53 only) — and no ExternalSecret.
# 5. Confirmed chart render with secrets.store=openbao adds ExternalSecret lldap-secrets reading c1/lldap
#    (LLDAP_JWT_SECRET, LLDAP_KEY_SEED, LLDAP_LDAP_USER_PASS) from ClusterSecretStore openbao.
# 6. Confirmed chart render with ldaps.enabled=true, ldaps.secretName=lldap-tls and networkPolicy.opnsenseCidrs mounts
#    the TLS Secret read-only, enables LDAPS env vars and port 6360 on Container/Service/NetworkPolicy, and restricts
#    OPNsense /32 CIDR ingress to LDAPS 6360 only (never 3890 or 17170).
# 7. Fail-closed validation refuses quoted booleans, store c1/other, unpinned image, invalid ports, missing ldaps Secret,
#    opnsenseCidrs without ldaps.enabled, and non-/32 or 0.0.0.0/32 CIDRs.
# Usage: test_lldap_chart.sh [dir]   writes enabled renders into dir (run.sh passes its rendered folder for kubeconform).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
mkdir -p "$out"
fail() { echo "FAIL: lldap: $*" >&2; exit 1; }
c1=$top/hosts/kubernetes/home/c1
chart=$c1/apps/lldap
digest=sha256:98f9d3d5f73e8390fdb4a01bb571e3aa8a0b317724e7641f4bbb5f4219e37e58

# 1 & 2: root renders
helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 > "$work/root-off.yaml"
helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 \
  --set lldapEnabled=true > "$out/root-c1-lldap.yaml"
helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 \
  --set lldapEnabled=true --set openbaoInCluster=true --set appSecretsStore=openbao > "$out/root-c1-lldap-openbao.yaml"

python3 -I - "$work/root-off.yaml" "$out/root-c1-lldap.yaml" "$out/root-c1-lldap-openbao.yaml" <<'PY' || fail "root Application checks"
import sys, yaml

def docs(p):
    return [d for d in yaml.safe_load_all(open(p)) if d]

def project_namespaces(ds):
    proj = next(d for d in ds if d["kind"] == "AppProject")
    return {x["namespace"] for x in proj["spec"]["destinations"]}

def apps(ds):
    return {d["metadata"]["name"]: d for d in ds if d["kind"] == "Application"}

off, on, bao = docs(sys.argv[1]), docs(sys.argv[2]), docs(sys.argv[3])
assert "lldap" not in apps(off), "lldap must be omitted when lldapEnabled is false"
assert "identity" not in project_namespaces(off), "identity must not be added to AppProject c1 when lldapEnabled is false"

assert "lldap" in apps(on) and "identity" in project_namespaces(on)
a = apps(on)["lldap"]
assert a["spec"]["destination"]["namespace"] == "identity", a["spec"]["destination"]
assert a["spec"]["source"]["path"] == "hosts/kubernetes/home/c1/apps/lldap", a["spec"]["source"]
assert a["spec"]["syncPolicy"]["automated"] == {"selfHeal": True, "prune": False}, a["spec"]["syncPolicy"]
assert "parameters" not in (a["spec"]["source"].get("helm") or {}), a["spec"]["source"]

ab = apps(bao)["lldap"]
params = {p["name"]: p["value"] for p in ab["spec"]["source"]["helm"]["parameters"]}
assert params == {"secrets.store": "openbao"}, params
PY

if helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 \
  --set-string lldapEnabled=true > /dev/null 2>&1; then
  fail "root rendered with quoted string lldapEnabled"
fi

# 3: chart lint and default render (confirmed=false)
helm lint --quiet "$chart"
helm lint --quiet "$chart" --set confirmed=true --set secrets.store=openbao
helm lint --quiet "$chart" --set confirmed=true --set secrets.store=openbao \
  --set ldaps.enabled=true --set ldaps.secretName=lldap-tls --set 'networkPolicy.opnsenseCidrs={192.0.2.1/32}'

helm template lldap "$chart" --namespace identity > "$work/chart-off.yaml"
# 4, 5, 6: confirmed renders (written to $out so run.sh passes them through kubeconform -strict)
helm template lldap "$chart" --namespace identity --set confirmed=true > "$out/app-c1-lldap-on.yaml"
helm template lldap "$chart" --namespace identity --set confirmed=true \
  --set secrets.store=openbao > "$out/app-c1-lldap-openbao.yaml"
helm template lldap "$chart" --namespace identity --set confirmed=true \
  --set secrets.store=openbao --set ldaps.enabled=true --set ldaps.secretName=lldap-tls \
  --set 'networkPolicy.opnsenseCidrs={192.0.2.1/32}' > "$out/app-c1-lldap-ldaps.yaml"

python3 -I - "$work/chart-off.yaml" "$out/app-c1-lldap-on.yaml" "$out/app-c1-lldap-openbao.yaml" \
  "$out/app-c1-lldap-ldaps.yaml" "$digest" <<'PY' || fail "chart render checks"
import sys, yaml

def load(p):
    ds = [d for d in yaml.safe_load_all(open(p)) if d]
    by = {(d["kind"], d["metadata"]["name"]): d for d in ds}
    assert len(by) == len(ds), "duplicate (kind, name) rendered"
    return by

off, on, bao, ldaps = (load(p) for p in sys.argv[1:5])
digest = sys.argv[5]

# 3: confirmed=false renders only ServiceAccount
assert sorted(off) == [("ServiceAccount", "lldap")], sorted(off)
assert off[("ServiceAccount", "lldap")]["automountServiceAccountToken"] is False

# 4: confirmed=true without openbao
want_on = [
    ("Deployment", "lldap"),
    ("NetworkPolicy", "lldap"),
    ("PersistentVolumeClaim", "lldap-data"),
    ("Service", "lldap"),
    ("ServiceAccount", "lldap"),
]
assert sorted(on) == want_on, sorted(on)
for forbidden in ("Namespace", "HTTPRoute", "Ingress", "TLSRoute", "ExternalSecret"):
    assert not any(k == forbidden for k, _ in on), forbidden

pvc = on[("PersistentVolumeClaim", "lldap-data")]
assert pvc["spec"]["storageClassName"] == "local-path", pvc["spec"]
assert pvc["spec"]["accessModes"] == ["ReadWriteOnce"], pvc["spec"]
assert pvc["spec"]["resources"]["requests"]["storage"] == "512Mi", pvc["spec"]
assert pvc["metadata"]["annotations"]["argocd.argoproj.io/sync-options"] == "Delete=false"
assert pvc["metadata"]["annotations"]["helm.sh/resource-policy"] == "keep"

dep = on[("Deployment", "lldap")]
assert dep["spec"]["replicas"] == 1 and dep["spec"]["strategy"] == {"type": "Recreate"}
pod = dep["spec"]["template"]["spec"]
assert pod["serviceAccountName"] == "lldap"
assert pod["automountServiceAccountToken"] is False
assert pod["enableServiceLinks"] is False
assert pod["securityContext"] == {
    "runAsNonRoot": True,
    "runAsUser": 1000,
    "runAsGroup": 1000,
    "fsGroup": 1000,
    "seccompProfile": {"type": "RuntimeDefault"},
}, pod["securityContext"]

[c] = pod["containers"]
assert c["image"] == f"docker.io/lldap/lldap:v0.6.4-alpine-rootless@{digest}", c["image"]
assert c["securityContext"] == {
    "allowPrivilegeEscalation": False,
    "readOnlyRootFilesystem": True,
    "capabilities": {"drop": ["ALL"]},
}, c["securityContext"]
assert c["ports"] == [
    {"name": "ldap", "containerPort": 3890},
    {"name": "http", "containerPort": 17170},
], c["ports"]
env = {e["name"]: e for e in c["env"]}
for k in ("LLDAP_JWT_SECRET", "LLDAP_KEY_SEED", "LLDAP_LDAP_USER_PASS"):
    assert env[k]["valueFrom"] == {"secretKeyRef": {"name": "lldap-secrets", "key": k}}, env[k]
assert env["LLDAP_DATABASE_URL"]["value"] == "sqlite:///data/users.db?mode=rwc"
assert "LLDAP_LDAPS_OPTIONS__ENABLED" not in env
assert {m["name"]: m["mountPath"] for m in c["volumeMounts"]} == {"data": "/data", "tmp": "/tmp"}

svc = on[("Service", "lldap")]["spec"]
assert svc["type"] == "ClusterIP", svc
assert svc["ports"] == [
    {"name": "ldap", "port": 3890, "targetPort": "ldap"},
    {"name": "http", "port": 17170, "targetPort": "http"},
], svc["ports"]

np = on[("NetworkPolicy", "lldap")]["spec"]
assert np["podSelector"] == {"matchLabels": {"app.kubernetes.io/name": "lldap"}}, np["podSelector"]
assert np["policyTypes"] == ["Ingress", "Egress"]
assert np["ingress"] == [{
    "from": [{
        "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "identity"}},
        "podSelector": {"matchLabels": {
            "app": "keycloak",
            "app.kubernetes.io/instance": "sso",
            "app.kubernetes.io/managed-by": "keycloak-operator",
        }},
    }],
    "ports": [{"protocol": "TCP", "port": 3890}],
}], np["ingress"]
assert np["egress"] == [{
    "to": [{
        "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
        "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}},
    }],
    "ports": [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}],
}], np["egress"]

# 5: secrets.store=openbao adds ExternalSecret reading c1/lldap from ClusterSecretStore openbao
assert sorted(bao) == sorted(want_on + [("ExternalSecret", "lldap-secrets")]), sorted(bao)
es = bao[("ExternalSecret", "lldap-secrets")]["spec"]
assert es["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "openbao"}, es["secretStoreRef"]
assert es["target"] == {"name": "lldap-secrets", "creationPolicy": "Owner", "deletionPolicy": "Retain"}, es["target"]
assert es["data"] == [
    {"secretKey": "LLDAP_JWT_SECRET", "remoteRef": {"key": "c1/lldap", "property": "LLDAP_JWT_SECRET"}},
    {"secretKey": "LLDAP_KEY_SEED", "remoteRef": {"key": "c1/lldap", "property": "LLDAP_KEY_SEED"}},
    {"secretKey": "LLDAP_LDAP_USER_PASS", "remoteRef": {"key": "c1/lldap", "property": "LLDAP_LDAP_USER_PASS"}},
], es["data"]

# 6: ldaps.enabled=true + opnsenseCidrs
assert sorted(ldaps) == sorted(bao), sorted(ldaps)
lpod = ldaps[("Deployment", "lldap")]["spec"]["template"]["spec"]
[lc] = lpod["containers"]
assert lc["ports"] == [
    {"name": "ldap", "containerPort": 3890},
    {"name": "ldaps", "containerPort": 6360},
    {"name": "http", "containerPort": 17170},
], lc["ports"]
lenv = {e["name"]: e.get("value") for e in lc["env"]}
assert lenv["LLDAP_LDAPS_OPTIONS__ENABLED"] == "true"
assert lenv["LLDAP_LDAPS_OPTIONS__PORT"] == "6360"
assert lenv["LLDAP_LDAPS_OPTIONS__CERT_FILE"] == "/var/run/lldap/tls/tls.crt"
assert lenv["LLDAP_LDAPS_OPTIONS__KEY_FILE"] == "/var/run/lldap/tls/tls.key"
assert any(m == {"name": "tls", "mountPath": "/var/run/lldap/tls", "readOnly": True} for m in lc["volumeMounts"])
assert any(v == {"name": "tls", "secret": {"secretName": "lldap-tls", "defaultMode": 0o440}} for v in lpod["volumes"])

lsvc = ldaps[("Service", "lldap")]["spec"]
assert lsvc["type"] == "ClusterIP"
assert lsvc["ports"] == [
    {"name": "ldap", "port": 3890, "targetPort": "ldap"},
    {"name": "ldaps", "port": 6360, "targetPort": "ldaps"},
    {"name": "http", "port": 17170, "targetPort": "http"},
], lsvc["ports"]

lnp = ldaps[("NetworkPolicy", "lldap")]["spec"]
assert len(lnp["ingress"]) == 2, lnp["ingress"]
assert lnp["ingress"][0]["ports"] == [{"protocol": "TCP", "port": 3890}, {"protocol": "TCP", "port": 6360}]
assert lnp["ingress"][1] == {
    "from": [{"ipBlock": {"cidr": "192.0.2.1/32"}}],
    "ports": [{"protocol": "TCP", "port": 6360}],
}, lnp["ingress"][1]
PY

# 7: valid CLI integer port override (--set parses int64) and fail-closed validation cases
helm template lldap "$chart" --namespace identity --set confirmed=true --set ports.ldap=3891 > /dev/null

for case in \
  "--set-string confirmed=true|confirmed must be a real boolean" \
  "--set-string ldaps.enabled=true|ldaps.enabled must be a real boolean" \
  "--set confirmed=true --set secrets.store=c1|secrets.store must be empty or openbao" \
  "--set confirmed=true --set secrets.store=other|secrets.store must be empty or openbao" \
  "--set confirmed=true --set secrets.store=openbao --set secrets.key=dev/lldap|secrets.key must be under c1/" \
  "--set confirmed=true --set image=docker.io/lldap/lldap:v0.6.4-alpine-rootless|image must be pinned by an explicit @sha256 digest" \
  "--set confirmed=true --set ports.ldap=389|ports.ldap must be an unprivileged integer port from 1024 to 65535" \
  "--set confirmed=true --set ports.ldap=17170|ports.ldap, ports.ldaps and ports.http must be distinct" \
  "--set confirmed=true --set-string ports.ldap=3890|ports.ldap must be an unprivileged integer port from 1024 to 65535" \
  "--set confirmed=true --set storage.className=|storage.className must be set" \
  "--set confirmed=true --set ldaps.enabled=true|ldaps.enabled true needs ldaps.secretName" \
  "--set confirmed=true --set networkPolicy.opnsenseCidrs={192.0.2.1/32}|networkPolicy.opnsenseCidrs requires ldaps.enabled true" \
  "--set confirmed=true --set ldaps.enabled=true --set ldaps.secretName=lldap-tls --set networkPolicy.opnsenseCidrs={192.0.2.0/24}|must be a non-zero IPv4 /32 CIDR" \
  "--set confirmed=true --set ldaps.enabled=true --set ldaps.secretName=lldap-tls --set networkPolicy.opnsenseCidrs={0.0.0.0/32}|must be a non-zero IPv4 /32 CIDR"; do
  bad=${case%%|*}
  want=${case#*|}
  # shellcheck disable=SC2086 # $bad is intentionally split into helm flags
  if err=$(helm template lldap "$chart" --namespace identity $bad 2>&1 > /dev/null); then
    fail "should not render with: $bad"
  fi
  if [[ $err != *"$want"* ]]; then
    fail "$bad refused for unexpected reason: $err"
  fi
done

echo "lldap: double-gated root, digest-pinned rootless pod, local-path PVC, OpenBao ExternalSecret, ClusterIP Service, narrow NetworkPolicy, fail-closed checks"
