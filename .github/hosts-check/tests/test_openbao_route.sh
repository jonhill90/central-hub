#!/usr/bin/env bash
# The store's web UI sign-in on Gateway apps (root value openbaoRoute; apps/openbao-store, templates/route.yaml), end to end.
# 1. Off: the root as on c1 (no store in the cluster) makes no openbao-store Application, and with the store on but the route
#    off it passes no `route`; the chart with route false renders the same objects as its default and no HTTPRoute,
#    BackendTLSPolicy or CiliumNetworkPolicy. The root refuses openbaoRoute true without openbaoInCluster.
# 2. On: the root passes route "true" and the zone to openbao-store; the chart renders exactly two HTTPRoutes, one
#    BackendTLSPolicy and one CiliumNetworkPolicy, nothing else new: HTTPS on https-short for openbao.<zone> and
#    vault.<zone> to Service openbao on 8200 only, plain HTTP on http-short only as a 301 to https, TLS to OpenBao checked
#    against ConfigMap openbao-ca-bundle for openbao.openbao.svc, and Cilium's ingress identity let in to 8200 of OpenBao's
#    server pods only (not 8201, Raft).
# 3. OIDC: realm.yaml.j2's client openbao (k8s_identity_openbao_hosts, default openbao.<zone>) is confidential with the
#    code flow only, its secret a placeholder, and its callbacks are the UI's OIDC callback on a name the route serves,
#    plus the CLI's loopback one.
# 4. Refused: route true with no zone, no names, a name that is not one DNS label, or a CA ConfigMap or Gateway that is
#    not a Kubernetes name.
# Usage: test_openbao_route.sh [dir]   writes the "on" renders into dir (run.sh passes its rendered folder, so kubeconform
# checks them too); a temp folder otherwise.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: openbao-route: $*" >&2; exit 1; }
c1=$top/hosts/kubernetes/home/c1
store=$c1/apps/openbao-store
rootargs=(--set zone=example.com --set gatewayAddress=192.0.2.10)

# 1
helm template root "$c1/root" "${rootargs[@]}" > "$work/root.yaml"
if grep -q '^  name: openbao-store$' "$work/root.yaml"; then fail "the root as on c1 makes openbao-store"; fi
helm template root "$c1/root" "${rootargs[@]}" --set openbaoInCluster=true --set openbaoSealNode=node-1 > "$work/root-store.yaml"
helm template root "$c1/root" "${rootargs[@]}" --set openbaoInCluster=true --set openbaoSealNode=node-1 \
  --set openbaoRoute=true > "$out/root-openbao-route.yaml"
if helm template root "$c1/root" "${rootargs[@]}" --set openbaoRoute=true >/dev/null 2>&1; then
  fail "the root took openbaoRoute true without the store in the cluster"
fi
python3 - "$work/root-store.yaml" "$out/root-openbao-route.yaml" <<'PY' || fail "the root's openbao-store parameters"
import sys, yaml
def store(p):
    app = next(d for d in yaml.safe_load_all(open(p)) if d and d["kind"] == "Application" and d["metadata"]["name"] == "openbao-store")
    return {x["name"]: x["value"] for x in app["spec"]["source"]["helm"].get("parameters", [])}
off, on = store(sys.argv[1]), store(sys.argv[2])
assert "route" not in off, off
assert on.get("route") == "true" and on.get("zone") == "example.com", on
assert {k: v for k, v in on.items() if k != "route"} == off, (off, on)
PY
helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 --set zone=example.com > "$work/default.yaml"
helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 --set zone=example.com --set route=false \
  > "$work/off.yaml"
cmp -s "$work/default.yaml" "$work/off.yaml" || fail "route false renders differently from the default"
if grep -qE '^kind: (HTTPRoute|BackendTLSPolicy|CiliumNetworkPolicy)$' "$work/off.yaml"; then fail "route false renders a route or policy"; fi

# 2
helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 --set zone=example.com --set route=true \
  > "$out/openbao-store-route.yaml"
python3 - "$work/off.yaml" "$out/openbao-store-route.yaml" <<'PY' || fail "route true"
import sys, yaml
off, on = ([d for d in yaml.safe_load_all(open(p)) if d] for p in sys.argv[1:3])
new = [d for d in on if d not in off]
assert all(d in on for d in off), "route true changed an object the default has"
kinds = sorted((d["kind"], d["metadata"]["name"]) for d in new)
assert kinds == [("BackendTLSPolicy", "openbao-ui"), ("CiliumNetworkPolicy", "openbao-ui-ingress"),
                 ("HTTPRoute", "openbao-ui"), ("HTTPRoute", "openbao-ui-redirect")], kinds
by = {(d["kind"], d["metadata"]["name"]): d for d in new}
names = ["openbao.example.com", "vault.example.com"]
https = by[("HTTPRoute", "openbao-ui")]["spec"]
assert https["parentRefs"] == [{"name": "apps", "namespace": "gateway", "sectionName": "https-short"}], https["parentRefs"]
assert https["hostnames"] == names, https["hostnames"]
assert https["rules"] == [{"matches": [{"path": {"type": "PathPrefix", "value": "/"}}],
                           "backendRefs": [{"name": "openbao", "port": 8200}]}], https["rules"]
http = by[("HTTPRoute", "openbao-ui-redirect")]["spec"]
assert http["parentRefs"] == [{"name": "apps", "namespace": "gateway", "sectionName": "http-short"}]
assert http["hostnames"] == names
assert http["rules"] == [{"filters": [{"type": "RequestRedirect", "requestRedirect": {"scheme": "https", "statusCode": 301}}]}]
tls = by[("BackendTLSPolicy", "openbao-ui")]["spec"]
assert tls["targetRefs"] == [{"group": "", "kind": "Service", "name": "openbao"}]
assert tls["validation"] == {"caCertificateRefs": [{"group": "", "kind": "ConfigMap", "name": "openbao-ca-bundle"}],
                             "hostname": "openbao.openbao.svc"}, tls["validation"]
cnp = by[("CiliumNetworkPolicy", "openbao-ui-ingress")]["spec"]
assert cnp["endpointSelector"] == {"matchLabels": {"app.kubernetes.io/name": "openbao", "app.kubernetes.io/instance": "openbao",
                                                   "component": "server"}}
assert cnp["ingress"] == [{"fromEntities": ["ingress"], "toPorts": [{"ports": [{"port": "8200", "protocol": "TCP"}]}]}]
assert "egress" not in cnp
PY

# 3
(cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, "$here/../manifests/render.yml" \
  -e role=k8s_identity -e template=realm.yaml.j2 -e dest="$out/identity-realm-openbao.yaml" -e k8s_identity_zone=example.com >/dev/null)
python3 - "$out/identity-realm-openbao.yaml" "$out/openbao-store-route.yaml" <<'PY' || fail "the openbao client and the route"
import sys, yaml
realm = yaml.safe_load(open(sys.argv[1]))["spec"]["realm"]
client = next(c for c in realm["clients"] if c["clientId"] == "openbao")
route = next(d for d in yaml.safe_load_all(open(sys.argv[2])) if d and d["kind"] == "HTTPRoute" and d["metadata"]["name"] == "openbao-ui")
served = set(route["spec"]["hostnames"])
assert client["publicClient"] is False and client["clientAuthenticatorType"] == "client-secret"
assert client["secret"] == "${OPENBAO_CLIENT_SECRET}", "the openbao client's secret is not a placeholder"
assert client["standardFlowEnabled"] is True and not client["implicitFlowEnabled"] and not client["directAccessGrantsEnabled"]
assert client["rootUrl"] == "https://openbao.example.com" and client["baseUrl"] == "/ui/"
ui = [u for u in client["redirectUris"] if u.startswith("https://")]
assert ui == ["https://openbao.example.com/ui/vault/auth/oidc/oidc/callback"], client["redirectUris"]
assert all(u.split("/")[2] in served for u in ui), (ui, served)
assert set(client["redirectUris"]) - set(ui) == {"http://localhost:8250/oidc/callback"}, client["redirectUris"]
assert client["webOrigins"] == ["https://openbao.example.com"]
PY

# 4
refused() { # <what> <args...>
  local what=$1; shift
  if helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 --set route=true "$@" >/dev/null 2>&1; then
    fail "openbao-store took route true with $what"
  fi
}
refused "no zone"
refused "no names" --set zone=example.com --set 'routeNames=null'
refused "a dotted name" --set zone=example.com --set 'routeNames[0]=a.b'
refused "an upper-case name" --set zone=example.com --set 'routeNames[0]=Vault'
refused "a bad CA ConfigMap" --set zone=example.com --set caConfigMap=Bad_CA
refused "no CA ConfigMap" --set zone=example.com --set caConfigMap=
refused "a bad Gateway" --set zone=example.com --set gateway.name=Apps
echo "openbao-route: nothing new when off; the exact routes, backend TLS and ingress policy when on; the openbao client's callback on a routed name; refusals"
