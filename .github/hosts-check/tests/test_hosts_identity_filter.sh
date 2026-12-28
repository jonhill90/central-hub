#!/usr/bin/env bash
# Regression test: verify the fail-closed identity_allow/identity_deny filter in .github/workflows/hosts.yml.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
workflow="$repo_root/.github/workflows/hosts.yml"

block=$(python3 - "$workflow" <<'PY'
import sys, yaml
with open(sys.argv[1], encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)
run = doc["jobs"]["changes"]["steps"][1]["run"]
start = run.index("identity_allow=")
end = run.index("run_ansible=")
print(run[start:end])
PY
)

eval_case() {
  local name=$1 expected=$2 files=$3 hm_diff=${4:-}
  local got
  got=$(
    # shellcheck disable=SC2034
    BASE=base HEAD=head
    files="$files"
    git() { printf '%s\n' "$hm_diff"; }
    run_identity=""
    eval "$block"
    printf '%s' "$run_identity"
  )
  if [ "$got" != "$expected" ]; then
    echo "FAIL: $name: expected run_identity=$expected, got $got" >&2
    exit 1
  fi
  echo "PASS: $name -> run_identity=$got"
}

eval_case "agent_box defaults" false "hosts/ansible/roles/agent_box/defaults/main.yml"
eval_case "agent_box identity path denied" true "hosts/ansible/roles/agent_box/tasks/oauth_setup.yml"
eval_case "loop-engine values" false "hosts/kubernetes/home/c1/apps/loop-engine/values.yaml"
eval_case "loop-engine template" false "hosts/kubernetes/home/c1/apps/loop-engine/templates/deployment.yaml"
eval_case "hosts_venv_cache test" false ".github/hosts-check/tests/test_hosts_venv_cache.sh"
eval_case "identity values" true "hosts/kubernetes/home/c1/apps/identity/values.yaml"
eval_case "k8s_identity role" true "hosts/ansible/roles/k8s_identity/tasks/main.yml"
eval_case "hub-mcp pin-only edit" false "hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml" $'--- a/x\n+++ b/x\n-  tag: "v1"\n+  tag: "v2"'
eval_case "hub-mcp non-pin edit" true "hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml" $'--- a/x\n+++ b/x\n-  authEnabled: false\n+  authEnabled: true'
eval_case "hub-mcp ttag literal-t bypass rejected" true "hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml" $'--- a/x\n+++ b/x\n+ttag: example'
eval_case "central-hub-app commit pin-only edit" false "hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml" $'--- a/x\n+++ b/x\n-  commit: "aaa"\n+  commit: "bbb"'
eval_case "central-hub-app auth block edit" true "hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml" $'--- a/x\n+++ b/x\n-  auth:\n+  auth:\n+    enabled: false'
eval_case "unknown file fail-closed" true "hosts/mystery/foo.yml"
