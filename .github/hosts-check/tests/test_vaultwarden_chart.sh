#!/usr/bin/env bash
# Vaultwarden on c1 (apps/vaultwarden), its live values as the root passes them.
# 1. The root makes Application vaultwarden (namespace vaultwarden, the local chart, autoSync, the zone; gateway.https
#    only when the Gateway has no HTTPS listeners).
# 2. The image is the pinned 1.37.5-alpine multi-arch index digest; the pod runs non-root (uid and gid 1000, fsGroup 1000,
#    RuntimeDefault seccomp), no privilege escalation, every capability dropped, no ServiceAccount token, in a namespace
#    under restricted Pod Security; probes on /alive at 8080; a 2Gi data claim at /data that Argo CD never deletes.
# 3. Signups are off (SIGNUPS_ALLOWED "false"), invitations on, no password hints, DOMAIN https://vault.<zone>; the admin
#    token comes from Secret vaultwarden-admin (made in the cluster, CreatedOnce), and admin.enabled false drops both.
# 4. The NetworkPolicy selects the pod for ingress and egress: in only from namespace gateway on 8080, out only to
#    kube-dns on 53; the CiliumNetworkPolicy lets only the Gateway's "ingress" identity in, on 8080, and nothing out.
# 5. The routes: HTTPS on https and https-short for vault.apps.c1.prod.<zone> and vault.<zone> to Service vaultwarden on
#    8080, and plain HTTP on http and http-short only as a 301 to https.
# 6. Refused: no zone.
# Usage: test_vaultwarden_chart.sh [dir]   writes the render into dir (run.sh passes its rendered folder, so kubeconform
# checks it too); a temp folder otherwise.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: vaultwarden: $*" >&2; exit 1; }
c1=$top/hosts/kubernetes/home/c1
chart=$c1/apps/vaultwarden
digest=sha256:bbe684a02d6b0db54256ff88eac9754f4519284a7b26314afc241fd7d0918191

# 1
helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 > "$work/root.yaml"
helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 --set gatewayHttps=false > "$work/root-http.yaml"
python3 - "$work/root.yaml" "$work/root-http.yaml" <<'PY' || fail "the root's vaultwarden Application"
import sys, yaml
def app(p):
    return next(d for d in yaml.safe_load_all(open(p)) if d and d["kind"] == "Application" and d["metadata"]["name"] == "vaultwarden")
a, h = app(sys.argv[1]), app(sys.argv[2])
src = a["spec"]["source"]
assert src["path"].endswith("/apps/vaultwarden"), src["path"]
assert a["spec"]["destination"]["namespace"] == "vaultwarden"
params = lambda x: {p["name"]: p["value"] for p in x["spec"]["source"]["helm"]["parameters"]}
# The Gateway's HTTPS listeners on (c1): only the zone; off: gateway.https "false" too.
assert params(a) == {"zone": "example.com"}, params(a)
assert params(h) == {"zone": "example.com", "gateway.https": "false"}, params(h)
assert "automated" in a["spec"]["syncPolicy"], a["spec"]["syncPolicy"]
PY

helm template vaultwarden "$chart" --namespace vaultwarden --set zone=example.com > "$out/app-vaultwarden.yaml"
helm template vaultwarden "$chart" --namespace vaultwarden --set zone=example.com --set admin.enabled=false > "$work/noadmin.yaml"
python3 - "$out/app-vaultwarden.yaml" "$work/noadmin.yaml" "$digest" <<'PY' || fail "the render"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
noadmin = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
digest = sys.argv[3]
by = {(d["kind"], d["metadata"]["name"]): d for d in docs}
assert sorted(by) == [("CiliumNetworkPolicy", "vaultwarden-from-gateway"), ("Deployment", "vaultwarden"),
                      ("ExternalSecret", "vaultwarden-admin"), ("HTTPRoute", "vaultwarden"), ("HTTPRoute", "vaultwarden-redirect"),
                      ("Namespace", "vaultwarden"), ("NetworkPolicy", "vaultwarden"), ("Password", "vaultwarden-admin"),
                      ("PersistentVolumeClaim", "vaultwarden-data"), ("Service", "vaultwarden")], sorted(by)

# 2
ns = by[("Namespace", "vaultwarden")]["metadata"]
assert ns["labels"]["pod-security.kubernetes.io/enforce"] == "restricted"
pod = by[("Deployment", "vaultwarden")]["spec"]["template"]["spec"]
assert pod["automountServiceAccountToken"] is False
assert pod["securityContext"] == {"runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000, "fsGroup": 1000,
                                  "seccompProfile": {"type": "RuntimeDefault"}}, pod["securityContext"]
[c] = pod["containers"]
assert c["image"] == "docker.io/vaultwarden/server:1.37.5-alpine@" + digest, c["image"]
assert c["securityContext"] == {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}}, c["securityContext"]
assert c["ports"] == [{"name": "http", "containerPort": 8080}]
for p in ("startupProbe", "readinessProbe", "livenessProbe"):
    assert c[p]["httpGet"] == {"path": "/alive", "port": "http"}, (p, c[p])
assert c["resources"] == {"requests": {"cpu": "25m", "memory": "128Mi"}, "limits": {"memory": "512Mi"}}, c["resources"]
assert c["volumeMounts"] == [{"name": "data", "mountPath": "/data"}]
pvc = by[("PersistentVolumeClaim", "vaultwarden-data")]
assert pvc["spec"]["resources"]["requests"]["storage"] == "2Gi" and "storageClassName" not in pvc["spec"]
assert pvc["metadata"]["annotations"]["argocd.argoproj.io/sync-options"] == "Delete=false"
assert by[("Service", "vaultwarden")]["spec"]["ports"] == [{"name": "http", "port": 8080, "targetPort": "http"}]

# 3
env = {e["name"]: e for e in c["env"]}
val = {k: e.get("value") for k, e in env.items()}
assert val["SIGNUPS_ALLOWED"] == "false", val
assert val["INVITATIONS_ALLOWED"] == "true" and val["SHOW_PASSWORD_HINT"] == "false"
assert val["ROCKET_PORT"] == "8080" and val["DOMAIN"] == "https://vault.example.com", val
assert val["EXTENDED_LOGGING"] == "true" and val["LOG_LEVEL"] == "warn" and val["DISABLE_ICON_DOWNLOAD"] == "true"
assert env["ADMIN_TOKEN"]["valueFrom"] == {"secretKeyRef": {"name": "vaultwarden-admin", "key": "token"}}, env["ADMIN_TOKEN"]
es = by[("ExternalSecret", "vaultwarden-admin")]["spec"]
assert es["refreshPolicy"] == "CreatedOnce" and "secretStoreRef" not in es, es
assert es["dataFrom"][0]["sourceRef"]["generatorRef"]["name"] == "vaultwarden-admin"
nb = {(d["kind"], d["metadata"]["name"]) for d in noadmin}
assert nb == set(by) - {("ExternalSecret", "vaultwarden-admin"), ("Password", "vaultwarden-admin")}, nb
nc = next(d for d in noadmin if d["kind"] == "Deployment")["spec"]["template"]["spec"]["containers"][0]
assert "ADMIN_TOKEN" not in {e["name"] for e in nc["env"]}

# 4
np = by[("NetworkPolicy", "vaultwarden")]["spec"]
assert np["podSelector"] == {"matchLabels": {"app.kubernetes.io/name": "vaultwarden"}}
assert np["policyTypes"] == ["Ingress", "Egress"]
assert np["ingress"] == [{"from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "gateway"}}}],
                          "ports": [{"protocol": "TCP", "port": 8080}]}], np["ingress"]
assert np["egress"] == [{"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
                                 "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}}}],
                         "ports": [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}]}], np["egress"]
cnp = by[("CiliumNetworkPolicy", "vaultwarden-from-gateway")]["spec"]
assert cnp == {"endpointSelector": {"matchLabels": {"app.kubernetes.io/name": "vaultwarden"}},
               "ingress": [{"fromEntities": ["ingress"], "toPorts": [{"ports": [{"port": "8080", "protocol": "TCP"}]}]}]}, cnp

# 5
names = ["vault.apps.c1.prod.example.com", "vault.example.com"]
https = by[("HTTPRoute", "vaultwarden")]["spec"]
assert https["parentRefs"] == [{"name": "apps", "namespace": "gateway", "sectionName": "https"},
                               {"name": "apps", "namespace": "gateway", "sectionName": "https-short"}], https["parentRefs"]
assert https["hostnames"] == names, https["hostnames"]
assert https["rules"] == [{"matches": [{"path": {"type": "PathPrefix", "value": "/"}}],
                           "backendRefs": [{"name": "vaultwarden", "port": 8080}]}], https["rules"]
http = by[("HTTPRoute", "vaultwarden-redirect")]["spec"]
assert http["parentRefs"] == [{"name": "apps", "namespace": "gateway", "sectionName": "http"},
                              {"name": "apps", "namespace": "gateway", "sectionName": "http-short"}], http["parentRefs"]
assert http["hostnames"] == names
assert http["rules"] == [{"filters": [{"type": "RequestRedirect", "requestRedirect": {"scheme": "https", "statusCode": 301}}]}]
PY

# The openbao-store route no longer claims vault.<zone>, so the two never split one name.
helm template openbao-store "$c1/apps/openbao-store" --namespace openbao --set sealNode=node-1 --set zone=example.com \
  --set route=true > "$work/store.yaml"
if grep -q -- '- vault.example.com$' "$work/store.yaml"; then fail "openbao-store's route still claims vault.example.com"; fi

# 6
if helm template vaultwarden "$chart" --namespace vaultwarden >/dev/null 2>&1; then fail "rendered with no zone"; fi
echo "vaultwarden: the root's Application, the digest pin, non-root, signups off, the admin token, both network policies, the routes"
