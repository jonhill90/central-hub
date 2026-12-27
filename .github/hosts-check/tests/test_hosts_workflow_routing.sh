#!/usr/bin/env bash
# Regression test for .github/workflows/hosts.yml routing:
# - run_identity is strictly fail-closed: ONLY skips Keycloak Docker job when every changed file
#   is in the explicit K8s pin/docs allowlist.
# - manifests is sharded into 3 parallel manifests-shard jobs joined by an aggregate `manifests` job.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
wf="$root/.github/workflows/hosts.yml"

python3 - "$wf" <<'PY'
import re, sys, yaml

data = yaml.safe_load(open(sys.argv[1]))
jobs = data["jobs"]

# 1. Verify changes job exposes run_identity and identity job gates on it.
assert "run_identity" in jobs["changes"]["outputs"], "changes.outputs missing run_identity"
assert jobs["identity"]["if"] == "${{ needs.changes.outputs.run_identity == 'true' }}", (
    f"identity.if unexpected: {jobs['identity'].get('if')}"
)

# 2. Verify manifests-shard (1..3) -> aggregate manifests join job.
ms = jobs["manifests-shard"]
assert ms["strategy"]["matrix"]["shard"] == [1, 2, 3], "manifests-shard matrix must be [1, 2, 3]"
assert ms["if"] == "${{ needs.changes.outputs.run_k8s == 'true' }}"
m_join = jobs["manifests"]
assert m_join["needs"] == ["changes", "manifests-shard"], f"manifests.needs unexpected: {m_join['needs']}"
assert m_join["if"] == "${{ always() }}"

# 3. Extract identity_allow regex directly from hosts.yml and test cases.
diff_step = next(s for s in jobs["changes"]["steps"] if s.get("id") == "diff")
m = re.search(r"identity_allow='([^']+)'", diff_step["run"])
assert m, "identity_allow regex not found in changes diff step"
pattern = re.compile(m.group(1))

def should_run_identity(files):
    # Fail-closed: run_identity=true if ANY file fails to match identity_allow.
    return any(not pattern.search(f) for f in files)

# Cases that MUST skip identity (run_identity=false)
skip_cases = [
    ["hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/loop-engine/values.yaml"],
    [".github/hosts-check/tests/test_loop_engine_chart.sh"],
    ["docs/decisions/D-0001-example.md"],
    ["README.md"],
    [
        "hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml",
        "hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml",
        "hosts/kubernetes/home/c1/apps/loop-engine/values.yaml",
        ".github/hosts-check/tests/test_loop_engine_chart.sh",
        "docs/runbooks/example.md",
    ],
]
for files in skip_cases:
    got = should_run_identity(files)
    assert got is False, f"expected run_identity=false for {files}, got {got}"
    print(f"ok   skip  {files}")

# Cases that MUST run identity (run_identity=true)
run_cases = [
    ["hosts/kubernetes/home/c1/apps/keycloak/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/lldap/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/gateway/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/openbao-store/values.yaml"],
    ["hosts/kubernetes/home/c1/apps/secret-store/values.yaml"],
    ["hosts/ansible/roles/k8s_identity/templates/realm.yaml.j2"],
    [".github/hosts-check/identity/test_realm.sh"],
    [".github/hosts-check/tests/test_sso_realm.sh"],
    [".github/hosts-check/tests/test_auth_policy.sh"],
    [".github/hosts-check/run.sh"],
    [".github/workflows/hosts.yml"],
    ["some/unknown/file.yaml"],
    [
        "hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml",
        "hosts/kubernetes/home/c1/apps/keycloak/values.yaml",
    ],
]
for files in run_cases:
    got = should_run_identity(files)
    assert got is True, f"expected run_identity=true for {files}, got {got}"
    print(f"ok   run   {files}")

print(f"PASS: {len(skip_cases)} skip + {len(run_cases)} run cases verified")
PY
