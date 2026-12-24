#!/usr/bin/env bash
# hub-mcp opt-in read-only memory bridge (apps/hub-mcp memory.* -> HUB_MCP_MEMORY_* + vps-egress NetworkPolicy).
# 1. Live values default memory.enabled=false and memory.confirmed=false (real booleans) with zero memory objects/env/egress.
# 2. enabled=true, confirmed=false renders env vars (incl. HUB_MCP_MEMORY_PROXY_URL), optional secret mount, and
#    vps-egress pod-to-pod NetworkPolicy egress rule, NO ExternalSecret.
# 3. enabled=true, confirmed=true also renders ExternalSecret <name>-memory-facade-token (secretKey: token).
# 4. Positive override memory.timeoutSeconds=5 renders "5" (verifying int/int64/whole float64 handling).
# 5. Invalid types, confirmed without enabled, bad URLs (incl. :8443), bad proxy URL/name/port, mem0migrations, and
#    bad timeoutSeconds (0, 11, 2.5, quoted "5") fail closed.
# Usage: test_hub_mcp_memory.sh [dir]   writes enabled/confirmed renders into dir for kubeconform.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
mkdir -p "$out"
fail() { echo "FAIL: hub-mcp memory: $*" >&2; exit 1; }

chart=$top/hosts/kubernetes/home/c1/apps/hub-mcp
base=(--set auth.issuer=https://sso.example.com/realms/lab --set auth.publicURL=https://mcp.example.com)
mem_on=(--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com)

# 1. helm lint passes for default, enabled/unconfirmed, and enabled/confirmed.
helm lint --quiet "$chart" "${base[@]}" || fail "helm lint default"
helm lint --quiet "$chart" "${base[@]}" "${mem_on[@]}" || fail "helm lint enabled unconfirmed"
helm lint --quiet "$chart" "${base[@]}" "${mem_on[@]}" --set memory.confirmed=true || fail "helm lint enabled confirmed"

# 2. Render default, unconfirmed, confirmed, and timeoutSeconds=5 override modes.
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" > "$work/default.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" "${mem_on[@]}" \
  > "$out/app-c1-hub-mcp-memory-unconfirmed.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" "${mem_on[@]}" --set memory.confirmed=true \
  > "$out/app-c1-hub-mcp-memory-confirmed.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" "${mem_on[@]}" --set memory.timeoutSeconds=5 \
  > "$work/timeout5.yaml"

python3 -I -B - "$chart/values.yaml" "$work/default.yaml" \
  "$out/app-c1-hub-mcp-memory-unconfirmed.yaml" "$out/app-c1-hub-mcp-memory-confirmed.yaml" \
  "$work/timeout5.yaml" <<'PY' || fail "manifest assertions"
import sys
from pathlib import Path
import yaml

vals = yaml.safe_load(Path(sys.argv[1]).read_text())
assert vals["memory"]["enabled"] is False, vals["memory"]
assert vals["memory"]["confirmed"] is False, vals["memory"]
assert vals["memory"]["proxy"] == {
    "name": "vps-egress",
    "namespace": "vps-egress",
    "port": 1056,
    "proxyURL": "http://vps-egress.vps-egress.svc.cluster.local:1056",
}, vals["memory"]["proxy"]
assert "shared_cross_harness" in vals["memory"]["collections"].split(","), vals["memory"]
assert "mem0migrations" not in vals["memory"]["collections"], vals["memory"]

def load_docs(path):
    return [d for d in yaml.safe_load_all(Path(path).read_text()) if d]

def server_container(docs):
    dep = [d for d in docs if d["kind"] == "Deployment"][0]
    pod = dep["spec"]["template"]["spec"]
    srv = [c for c in pod["containers"] if c["name"] == "hub-mcp"][0]
    others = [c for c in pod.get("initContainers", []) + pod["containers"] if c["name"] != "hub-mcp"]
    return srv, others, pod

def egress_rules(docs):
    np = [d for d in docs if d["kind"] == "NetworkPolicy" and d["metadata"]["name"] == "hub-mcp-egress"][0]
    return np["spec"]["egress"]

def ext_secrets(docs):
    return [d["metadata"]["name"] for d in docs if d["kind"] == "ExternalSecret"]

proxy_rule = {
    "to": [{
        "namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "vps-egress"}},
        "podSelector": {"matchLabels": {"app.kubernetes.io/name": "vps-egress"}},
    }],
    "ports": [{"protocol": "TCP", "port": 1056}],
}

# Default: zero memory env, zero memory volume, zero vps-egress rule, zero memory ExternalSecret.
d_off = load_docs(sys.argv[2])
srv_off, _, pod_off = server_container(d_off)
assert not any(e["name"].startswith("HUB_MCP_MEMORY_") for e in srv_off["env"])
assert not any(v["name"] == "memory-facade-token" for v in pod_off["volumes"])
assert "hub-mcp-memory-facade-token" not in ext_secrets(d_off)
assert proxy_rule not in egress_rules(d_off)

# Enabled, unconfirmed: env + mount + vps-egress pod-to-pod rule, NO ExternalSecret.
d_unc = load_docs(sys.argv[3])
srv_unc, others_unc, pod_unc = server_container(d_unc)
env_unc = {e["name"]: e.get("value") for e in srv_unc["env"]}
assert env_unc["HUB_MCP_MEMORY_ENABLED"] == "1"
assert env_unc["HUB_MCP_MEMORY_UPSTREAM_URL"] == "https://memory.example.com"
assert env_unc["HUB_MCP_MEMORY_PROXY_URL"] == "http://vps-egress.vps-egress.svc.cluster.local:1056"
assert env_unc["HUB_MCP_MEMORY_TOKEN_FILE"] == "/run/secrets/memory-facade/token"
assert env_unc["HUB_MCP_MEMORY_TIMEOUT_SECONDS"] == "8"
assert "shared_cross_harness" in env_unc["HUB_MCP_MEMORY_COLLECTIONS"].split(",")
assert "mem0migrations" not in env_unc["HUB_MCP_MEMORY_COLLECTIONS"]
for c in others_unc:
    assert not any(e["name"].startswith("HUB_MCP_MEMORY_") for e in c.get("env", []))
assert any(m["name"] == "memory-facade-token" and m["mountPath"] == "/run/secrets/memory-facade" and m["readOnly"]
           for m in srv_unc["volumeMounts"])
vol = [v for v in pod_unc["volumes"] if v["name"] == "memory-facade-token"][0]
assert vol["secret"]["optional"] is True and vol["secret"]["defaultMode"] == 256  # 0400 octal
assert proxy_rule in egress_rules(d_unc)
assert "hub-mcp-memory-facade-token" not in ext_secrets(d_unc)

# Enabled, confirmed: adds ExternalSecret reading memory-facade-token from c1/hub-mcp.
d_cnf = load_docs(sys.argv[4])
assert "hub-mcp-memory-facade-token" in ext_secrets(d_cnf)
es = [d for d in d_cnf if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "hub-mcp-memory-facade-token"][0]
assert es["spec"]["data"][0]["secretKey"] == "token"
assert es["spec"]["data"][0]["remoteRef"] == {"key": "c1/hub-mcp", "property": "memory-facade-token"}

# Positive override: --set memory.timeoutSeconds=5 passes int/int64/whole float64 check.
d_t5 = load_docs(sys.argv[5])
srv_t5, _, _ = server_container(d_t5)
env_t5 = {e["name"]: e.get("value") for e in srv_t5["env"]}
assert env_t5["HUB_MCP_MEMORY_TIMEOUT_SECONDS"] == "5", env_t5["HUB_MCP_MEMORY_TIMEOUT_SECONDS"]
PY

# 3. Fail-closed negative cases.
bad_cases=(
  "--set-string memory.enabled=true"
  "--set-string memory.confirmed=false"
  "--set memory.confirmed=true"
  "--set auth.confirmed=false --set-string memory.enabled=false"
  "--set memory.enabled=true --set memory.upstreamURL=http://memory.example.com"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com/path"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.test:8443"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.proxy.proxyURL=http://vps-egress.vps-egress.svc:1056"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.proxy.proxyURL=http://evil.vps-egress.svc.cluster.local:1056"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.proxy.name=BAD_NAME"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.proxy.port=0"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.collections=hermes_default\,mem0migrations"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.timeoutSeconds=11"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.timeoutSeconds=0"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.timeoutSeconds=2.5"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set-string memory.timeoutSeconds=5"
)
for bad in "${bad_cases[@]}"; do
  # shellcheck disable=SC2086 # $bad is intentionally split into helm flags
  if err=$(helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" $bad 2>&1); then
    fail "expected failure for: $bad"
  fi
  if [[ $err != *"memory."* ]]; then
    fail "failed for wrong reason on ($bad): $err"
  fi
done

echo "test_hub_mcp_memory: ok (default/unconfirmed/confirmed/timeout5 renders + ${#bad_cases[@]} fail-closed guards)"
