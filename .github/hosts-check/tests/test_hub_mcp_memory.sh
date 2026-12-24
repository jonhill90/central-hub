#!/usr/bin/env bash
# hub-mcp opt-in read-only memory bridge (apps/hub-mcp memory.* -> HUB_MCP_MEMORY_* + /32 tcp:443 NetworkPolicy).
# 1. Live values default memory.enabled=false and memory.confirmed=false (real booleans) with zero memory objects/env/egress.
# 2. enabled=true, confirmed=false renders env vars, optional secret mount, and /32 tcp:443 NetworkPolicy, NO ExternalSecret.
# 3. enabled=true, confirmed=true also renders ExternalSecret <name>-memory-facade-token (secretKey: token).
# 4. Invalid types, confirmed without enabled, bad URLs, non-IPv4, mem0migrations, and bad timeoutSeconds fail closed.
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
mem_on=(--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=198.51.100.10)

# 1. helm lint passes for default, enabled/unconfirmed, and enabled/confirmed.
helm lint --quiet "$chart" "${base[@]}" || fail "helm lint default"
helm lint --quiet "$chart" "${base[@]}" "${mem_on[@]}" || fail "helm lint enabled unconfirmed"
helm lint --quiet "$chart" "${base[@]}" "${mem_on[@]}" --set memory.confirmed=true || fail "helm lint enabled confirmed"

# 2. Render all three modes.
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" > "$work/default.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" "${mem_on[@]}" \
  > "$out/app-c1-hub-mcp-memory-unconfirmed.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" "${mem_on[@]}" --set memory.confirmed=true \
  > "$out/app-c1-hub-mcp-memory-confirmed.yaml"

python3 -I -B - "$chart/values.yaml" "$work/default.yaml" \
  "$out/app-c1-hub-mcp-memory-unconfirmed.yaml" "$out/app-c1-hub-mcp-memory-confirmed.yaml" <<'PY' || fail "manifest assertions"
import sys
from pathlib import Path
import yaml

vals = yaml.safe_load(Path(sys.argv[1]).read_text())
assert vals["memory"]["enabled"] is False, vals["memory"]
assert vals["memory"]["confirmed"] is False, vals["memory"]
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

def egress_cidrs(docs):
    np = [d for d in docs if d["kind"] == "NetworkPolicy" and d["metadata"]["name"] == "hub-mcp-egress"][0]
    rules = []
    for r in np["spec"]["egress"]:
        for t in r.get("to", []):
            if "ipBlock" in t:
                rules.append((t["ipBlock"]["cidr"], "except" in t["ipBlock"], r.get("ports", [])))
    return rules

def ext_secrets(docs):
    return [d["metadata"]["name"] for d in docs if d["kind"] == "ExternalSecret"]

# Default: zero memory env, zero memory volume, zero /32 egress, zero memory ExternalSecret.
d_off = load_docs(sys.argv[2])
srv_off, _, pod_off = server_container(d_off)
assert not any(e["name"].startswith("HUB_MCP_MEMORY_") for e in srv_off["env"])
assert not any(v["name"] == "memory-facade-token" for v in pod_off["volumes"])
assert "hub-mcp-memory-facade-token" not in ext_secrets(d_off)
assert not any(c == "198.51.100.10/32" for c, _, _ in egress_cidrs(d_off))

# Enabled, unconfirmed: env + mount + narrow /32:443 rule, NO ExternalSecret.
d_unc = load_docs(sys.argv[3])
srv_unc, others_unc, pod_unc = server_container(d_unc)
env_unc = {e["name"]: e.get("value") for e in srv_unc["env"]}
assert env_unc["HUB_MCP_MEMORY_ENABLED"] == "1"
assert env_unc["HUB_MCP_MEMORY_UPSTREAM_URL"] == "https://memory.example.com"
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
assert ("198.51.100.10/32", False, [{"protocol": "TCP", "port": 443}]) in egress_cidrs(d_unc)
assert "hub-mcp-memory-facade-token" not in ext_secrets(d_unc)

# Enabled, confirmed: adds ExternalSecret reading memory-facade-token from c1/hub-mcp.
d_cnf = load_docs(sys.argv[4])
assert "hub-mcp-memory-facade-token" in ext_secrets(d_cnf)
es = [d for d in d_cnf if d["kind"] == "ExternalSecret" and d["metadata"]["name"] == "hub-mcp-memory-facade-token"][0]
assert es["spec"]["data"][0]["secretKey"] == "token"
assert es["spec"]["data"][0]["remoteRef"] == {"key": "c1/hub-mcp", "property": "memory-facade-token"}
PY

# 3. Fail-closed negative cases.
bad_cases=(
  "--set-string memory.enabled=true"
  "--set-string memory.confirmed=false"
  "--set memory.confirmed=true"
  "--set auth.confirmed=false --set-string memory.enabled=false"
  "--set memory.enabled=true --set memory.upstreamURL=http://memory.example.com --set memory.vpsTailnetIp=198.51.100.10"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com/path --set memory.vpsTailnetIp=198.51.100.10"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=100.64.0.0/10"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=999.1.1.1"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=198.51.100.10 --set memory.collections=hermes_default\,mem0migrations"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=198.51.100.10 --set memory.timeoutSeconds=11"
  "--set memory.enabled=true --set memory.upstreamURL=https://memory.example.com --set memory.vpsTailnetIp=198.51.100.10 --set memory.timeoutSeconds=0"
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

echo "test_hub_mcp_memory: ok (default/unconfirmed/confirmed renders + 11 fail-closed guards)"
