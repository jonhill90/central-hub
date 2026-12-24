#!/usr/bin/env bash
# hub-mcp strict OIDC audience enforcement (apps/hub-mcp auth.strictAudience -> HUB_MCP_STRICT_AUDIENCE).
# 1. Live values default auth.strictAudience to real bool true and render HUB_MCP_STRICT_AUDIENCE="true" on container hub-mcp.
# 2. Explicit --set auth.strictAudience=true matches the live default render byte for byte.
# 3. Explicit --set auth.strictAudience=false (rollback path) renders HUB_MCP_STRICT_AUDIENCE="false" and changes nothing else.
# 4. helm lint passes for default, true, and false; auth.confirmed=false still renders only Namespace and ServiceAccount.
# 5. Non-boolean values (quoted strings, integers, empty, null) fail closed even when auth.confirmed=false.
# Usage: test_hub_mcp_strict_audience.sh [dir]   writes true/false renders into dir for kubeconform.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work}
mkdir -p "$out"
fail() { echo "FAIL: hub-mcp strictAudience: $*" >&2; exit 1; }

chart=$top/hosts/kubernetes/home/c1/apps/hub-mcp
base=(--set auth.issuer=https://sso.example.com/realms/lab --set auth.publicURL=https://mcp.example.com)

# 1. helm lint passes for live default, explicit true, and explicit false.
helm lint --quiet "$chart" "${base[@]}" || fail "helm lint default"
helm lint --quiet "$chart" "${base[@]}" --set auth.strictAudience=true || fail "helm lint true"
helm lint --quiet "$chart" "${base[@]}" --set auth.strictAudience=false || fail "helm lint false"

# 2. Render live default, explicit true, explicit false, and unconfirmed.
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" > "$work/default.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" --set auth.strictAudience=true \
  > "$out/app-c1-hub-mcp-strict-aud-true.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" --set auth.strictAudience=false \
  > "$out/app-c1-hub-mcp-strict-aud-false.yaml"
helm template hub-mcp "$chart" --namespace hub-mcp --set auth.confirmed=false > "$work/unconfirmed.yaml"

cmp -s "$work/default.yaml" "$out/app-c1-hub-mcp-strict-aud-true.yaml" ||
  fail "default render must match explicit auth.strictAudience=true byte for byte"

python3 -I -B - "$chart/values.yaml" "$out/app-c1-hub-mcp-strict-aud-true.yaml" \
  "$out/app-c1-hub-mcp-strict-aud-false.yaml" "$work/unconfirmed.yaml" <<'PY' || fail "manifest assertions"
import copy
import sys
from pathlib import Path
import yaml

vals = yaml.safe_load(Path(sys.argv[1]).read_text())
assert vals["auth"]["strictAudience"] is True, f"values.yaml auth.strictAudience must be real bool True: {vals['auth']!r}"

def load_docs(path):
    return [d for d in yaml.safe_load_all(Path(path).read_text()) if d]

def server_env(docs):
    deps = [d for d in docs if d["kind"] == "Deployment"]
    assert len(deps) == 1, [d["kind"] for d in docs]
    pod = deps[0]["spec"]["template"]["spec"]
    srv = [c for c in pod["containers"] if c["name"] == "hub-mcp"]
    assert len(srv) == 1, [c["name"] for c in pod["containers"]]
    others = [c for c in pod.get("initContainers", []) + pod["containers"] if c["name"] != "hub-mcp"]
    for c in others:
        names = {e["name"] for e in c.get("env", [])}
        assert "HUB_MCP_STRICT_AUDIENCE" not in names, f"unexpected env on {c['name']}"
    return {e["name"]: e.get("value") for e in srv[0]["env"]}

docs_true = load_docs(sys.argv[2])
docs_false = load_docs(sys.argv[3])
docs_off = load_docs(sys.argv[4])

env_true = server_env(docs_true)
env_false = server_env(docs_false)

assert env_true.get("HUB_MCP_OIDC_AUDIENCE") == "hub-mcp", env_true
assert env_true.get("HUB_MCP_STRICT_AUDIENCE") == "true" and isinstance(env_true["HUB_MCP_STRICT_AUDIENCE"], str), env_true
assert env_false.get("HUB_MCP_STRICT_AUDIENCE") == "false" and isinstance(env_false["HUB_MCP_STRICT_AUDIENCE"], str), env_false

# Flipping auth.strictAudience must change only HUB_MCP_STRICT_AUDIENCE and nothing else.
mut = copy.deepcopy(docs_false)
for d in mut:
    if d["kind"] == "Deployment":
        for c in d["spec"]["template"]["spec"]["containers"]:
            if c["name"] == "hub-mcp":
                for e in c["env"]:
                    if e["name"] == "HUB_MCP_STRICT_AUDIENCE":
                        e["value"] = "true"
assert mut == docs_true, "auth.strictAudience toggle changed something other than HUB_MCP_STRICT_AUDIENCE"

# Unconfirmed render stays Namespace + ServiceAccount only.
assert sorted(d["kind"] for d in docs_off) == ["Namespace", "ServiceAccount"], [d["kind"] for d in docs_off]
PY

# 3. Fail-closed validation: reject quoted strings, integers, empty, and null (both confirmed and unconfirmed).
bad_cases=(
  "--set-string auth.strictAudience=true"
  "--set-string auth.strictAudience=false"
  "--set auth.strictAudience=1"
  "--set auth.strictAudience=0"
  "--set auth.strictAudience=yes"
  "--set auth.strictAudience="
  "--set auth.strictAudience=null"
  "--set auth.confirmed=false --set-string auth.strictAudience=true"
)
for bad in "${bad_cases[@]}"; do
  # shellcheck disable=SC2086 # $bad is intentionally split into helm flags
  if err=$(helm template hub-mcp "$chart" --namespace hub-mcp "${base[@]}" $bad 2>&1); then
    fail "expected failure for: $bad"
  fi
  if [[ $err != *"auth.strictAudience"* ]]; then
    fail "failed for wrong reason on ($bad): $err"
  fi
done

echo "test_hub_mcp_strict_audience: ok (default/true/false renders + 8 invalid-type guards)"
