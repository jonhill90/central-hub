#!/usr/bin/env bash
# loop-engine's workbench vault in OpenBao (secretVault.backend openbao; app spec 0045's OpenBaoVault), off on c1.
# 1. c1's live values (backend k8s-secret) render no OpenBao variable, mount or egress rule, and openbao-store's default
#    `clients` ([]) renders no openbao-clients policy.
# 2. backend openbao (with every other switch off): the server container gets exactly the seven LOOP_ENGINE_VAULT_* variables
#    the app reads (backend, address, CA file, role, auth mount, KV mount, prefix) and none of the k8s-secret ones; the pod
#    mounts its ServiceAccount token (the OpenBao login) and ConfigMap openbao-ca's ca.crt read-only, not optional; the
#    NetworkPolicy gets one egress rule to the store's server pods on 8200; no vault Secret, Role, RoleBinding or API server
#    egress renders. liveWorkbench may rest on it alone. With c1's other live switches on, only the vault part changes.
# 3. Refused: an http or path-bearing address, a role or mount with a /, a prefix of 9 segments or with .., no CA ConfigMap,
#    the release's own namespace as the store's, a port of 0 or a quoted one, and backend file.
# 4. openbao-store `clients` [{loop-engine, loop-engine}] renders one NetworkPolicy that lets only those pods reach 8200 of
#    OpenBao's server pods; a client in agent-boxes, hub-agents, default or the store's own namespace, or a bad name, is refused.
# 5. Across the two charts: loop-engine's values on backend openbao need openbao-store's clients to list it (checked on
#    this tree and on a copy that turns the backend on without it).
# Usage: test_loop_engine_openbao_vault.sh [dir]   writes the "on" renders into dir (run.sh passes its rendered folder, so
# kubeconform checks them too); a temp folder otherwise.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
fail() { echo "FAIL: loop-engine openbao vault: $*" >&2; exit 1; }

check_pair() { # <apps dir>: loop-engine on backend openbao needs openbao-store's clients to list it
  python3 - "$1" <<'PY'
import sys, yaml
apps = sys.argv[1]
le = yaml.safe_load(open(f"{apps}/loop-engine/values.yaml"))
store = yaml.safe_load(open(f"{apps}/openbao-store/values.yaml"))
if le["secretVault"]["backend"] == "openbao":
    want = {"namespace": "loop-engine", "name": le["name"]}
    if want not in (store.get("clients") or []):
        sys.exit(f"loop-engine's secretVault is openbao, but openbao-store's clients does not list {want}")
PY
}

c1=$top/hosts/kubernetes/home/c1
chart=$c1/apps/loop-engine
store=$c1/apps/openbao-store
off=(--set secretVault.backend=disabled --set liveWorkbench.enabled=false --set liveBoxes.enabled=false
  --set liveBoxes.boxTokens=false --set liveBoxes.tty=off --set paperclip.enabled=false
  --set scheduler.enabled=false --set starterSeed.enabled=false --set workerToken.enabled=false --set workerRoute.enabled=false)
# The zone, as the root Application passes it (c1's live workerRoute needs it).
le() { helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com "$@"; }

# 1
le > "$out/loop-engine-live.yaml"
if grep -qE 'LOOP_ENGINE_VAULT_(ADDR|ROLE|CA_FILE|KV_MOUNT|AUTH_MOUNT|PREFIX)|openbao-ca|component: server' "$out/loop-engine-live.yaml"; then
  fail "c1's live values render a part of the OpenBao vault"
fi
helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 > "$work/store-default.yaml"
if grep -q 'name: openbao-clients' "$work/store-default.yaml"; then fail "openbao-store's default renders openbao-clients"; fi

# 2
le "${off[@]}" > "$work/base.yaml"
le "${off[@]}" --set secretVault.backend=openbao > "$out/loop-engine-openbao-vault.yaml"
le "${off[@]}" --set secretVault.backend=openbao --set liveWorkbench.enabled=true > "$work/live.yaml" ||
  fail "liveWorkbench refused with the OpenBao vault as its only key source"
python3 - "$work/base.yaml" "$out/loop-engine-openbao-vault.yaml" <<'PY' || fail "backend openbao"
import sys, yaml
base, bao = ([d for d in yaml.safe_load_all(open(p)) if d] for p in sys.argv[1:3])
key = lambda d: (d["kind"], d["metadata"]["name"])
b, o = {key(d): d for d in base}, {key(d): d for d in bao}
assert set(o) == set(b), f"objects added or gone: {sorted(set(o) ^ set(b))}"
for k in b:
    if k not in {("Deployment", "loop-engine"), ("NetworkPolicy", "loop-engine")}:
        assert b[k] == o[k], f"{k} changed"
pod = o[("Deployment", "loop-engine")]["spec"]["template"]["spec"]
assert pod["automountServiceAccountToken"] is True
server = next(c for c in pod["containers"] if c["name"] == "loop-engine")
env = {e["name"]: e.get("value") for e in server["env"]}
benv = {e["name"] for e in next(c for c in b[("Deployment", "loop-engine")]["spec"]["template"]["spec"]["containers"])["env"]}
new = {k: v for k, v in env.items() if k not in benv}
assert new == {
    "LOOP_ENGINE_VAULT_BACKEND": "openbao",
    "LOOP_ENGINE_VAULT_ADDR": "https://openbao.openbao.svc:8200",
    "LOOP_ENGINE_VAULT_CA_FILE": "/var/run/loop-engine/openbao-ca/ca.crt",
    "LOOP_ENGINE_VAULT_ROLE": "loop-engine",
    "LOOP_ENGINE_VAULT_AUTH_MOUNT": "kubernetes",
    "LOOP_ENGINE_VAULT_KV_MOUNT": "kv",
    "LOOP_ENGINE_VAULT_PREFIX": "c1/workbench",
}, new
assert not any(k.startswith("LOOP_ENGINE_VAULT_K8S") for k in env)
mounts = {m["name"]: m for m in server["volumeMounts"]}
assert mounts["openbao-ca"] == {"name": "openbao-ca", "mountPath": "/var/run/loop-engine/openbao-ca", "readOnly": True}
vol = next(v for v in pod["volumes"] if v["name"] == "openbao-ca")
assert vol["configMap"] == {"name": "openbao-ca", "items": [{"key": "ca.crt", "path": "ca.crt"}]}, vol
assert "optional" not in vol["configMap"]
for c in pod["initContainers"]:
    assert not any(m["name"] == "openbao-ca" for m in c.get("volumeMounts", [])), c["name"]
np_b, np_o = b[("NetworkPolicy", "loop-engine")]["spec"], o[("NetworkPolicy", "loop-engine")]["spec"]
assert np_o["ingress"] == np_b["ingress"]
added = [r for r in np_o["egress"] if r not in np_b["egress"]]
assert added == [{"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "openbao"}},
                          "podSelector": {"matchLabels": {"app.kubernetes.io/name": "openbao", "component": "server"}}}],
                  "ports": [{"protocol": "TCP", "port": 8200}]}], added
assert len(np_o["egress"]) == len(np_b["egress"]) + 1
PY
if grep -qE 'kind: (Role|RoleBinding|CiliumNetworkPolicy)$|name: workbench-secrets' "$out/loop-engine-openbao-vault.yaml"; then
  fail "backend openbao renders a vault Secret, a Role or API server egress"
fi
# With c1's other live switches on, backend openbao changes only the vault's own part: no workbench-secrets or its Role.
le --set secretVault.backend=openbao > "$work/live-bao.yaml"
if grep -qE 'name: (workbench-secrets|loop-engine-vault)$' "$work/live-bao.yaml"; then
  fail "backend openbao with c1's live switches still renders the k8s-secret vault"
fi
grep -q 'name: loop-engine-boxes' "$work/live-bao.yaml" || fail "backend openbao dropped liveBoxes' Role"

# 3
refused() { # <what> <args...>
  local what=$1; shift
  if le "${off[@]}" --set secretVault.backend=openbao "$@" >/dev/null 2>&1; then fail "took $what"; fi
}
refused "an http address" --set secretVault.openbao.address=http://openbao.openbao.svc:8200
refused "an address with a path" --set secretVault.openbao.address=https://openbao.openbao.svc:8200/v1
refused "a role with a /" --set secretVault.openbao.role=a/b
refused "a KV mount with a /" --set secretVault.openbao.kvMount=kv/x
refused "an auth mount with a /" --set secretVault.openbao.authMount=auth/x
refused "a prefix of 9 segments" --set secretVault.openbao.prefix=a/b/c/d/e/f/g/h/i
refused "a prefix with .." --set secretVault.openbao.prefix=c1/../x
refused "no CA ConfigMap" --set secretVault.openbao.caConfigMap=
refused "the release's own namespace as the store's" --set secretVault.openbao.namespace=loop-engine
refused "port 0" --set secretVault.openbao.port=0
refused "a quoted port" --set-string secretVault.openbao.port=8200
if le "${off[@]}" --set secretVault.backend=file >/dev/null 2>&1; then fail "took backend file"; fi

# 4
helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 \
  --set 'clients[0].namespace=loop-engine' --set 'clients[0].name=loop-engine' > "$out/openbao-store-clients.yaml"
python3 - "$work/store-default.yaml" "$out/openbao-store-clients.yaml" <<'PY' || fail "openbao-store clients"
import sys, yaml
base, on = ([d for d in yaml.safe_load_all(open(p)) if d] for p in sys.argv[1:3])
new = [d for d in on if d not in base]
assert len(new) == 1 and new[0]["kind"] == "NetworkPolicy" and new[0]["metadata"]["name"] == "openbao-clients", new
spec = new[0]["spec"]
assert spec["podSelector"]["matchLabels"] == {"app.kubernetes.io/name": "openbao", "app.kubernetes.io/instance": "openbao",
                                              "component": "server"}
assert spec["policyTypes"] == ["Ingress"] and "egress" not in spec
assert spec["ingress"] == [{"from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "loop-engine"}},
                                      "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}}}],
                            "ports": [{"protocol": "TCP", "port": 8200}]}], spec["ingress"]
PY
for ns in agent-boxes hub-agents default openbao "Bad_NS"; do
  if helm template openbao-store "$store" --namespace openbao --set sealNode=node-1 \
    --set "clients[0].namespace=$ns" --set 'clients[0].name=x' >/dev/null 2>&1; then
    fail "openbao-store took a client in namespace $ns"
  fi
done

# 5
check_pair "$c1/apps" || fail "this tree's loop-engine and openbao-store values disagree"
mkdir -p "$work/apps" && cp -R "$c1/apps/loop-engine" "$c1/apps/openbao-store" "$work/apps/"
sed -i.bak 's/^  backend: k8s-secret$/  backend: openbao/' "$work/apps/loop-engine/values.yaml"
grep -q '^  backend: openbao$' "$work/apps/loop-engine/values.yaml" || fail "could not turn the copy's backend on"
if check_pair "$work/apps" 2>/dev/null; then fail "backend openbao passed without openbao-store's clients listing loop-engine"; fi
printf '%s\n' '- {namespace: loop-engine, name: loop-engine}' > "$work/c"
sed -i.bak 's/^clients: \[\]$/clients:/' "$work/apps/openbao-store/values.yaml" && cat "$work/c" >> "$work/apps/openbao-store/values.yaml"
check_pair "$work/apps" || fail "backend openbao refused with openbao-store's clients listing loop-engine"
echo "loop-engine openbao vault: off on c1, the exact variables, mount and egress when on, refusals, and the store's clients"
