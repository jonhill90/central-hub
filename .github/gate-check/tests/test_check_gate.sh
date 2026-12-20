#!/usr/bin/env bash
# Test cases for check_gate.py: each breaks a copy of the repo one way and expects the check to
# fail; the unbroken copy must pass. Run from anywhere; the gate workflow runs it.
set -euo pipefail
cd "$(dirname "$0")/../../.."
check=$PWD/.github/gate-check/check_gate.py
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Fail loudly when PyYAML is missing. check_gate.py imports yaml, so without it every run crashes,
# and a crash counts as a failed gate: each expect-fail case would print ok without testing anything.
if ! python3 -c 'import yaml' >/dev/null 2>&1; then
  echo "NOT OK: PyYAML is not importable by $(command -v python3 || printf 'python3'); check_gate.py cannot run and every expect-fail case would pass by accident" >&2
  echo "NOT OK: install PyYAML (pip install pyyaml) or put a python3 that has it first on PATH" >&2
  exit 2
fi

fresh() {
  rm -rf "$work/repo"
  mkdir -p "$work/repo"
  git ls-files -z | xargs -0 cp --parents -t "$work/repo"
  git -C "$work/repo" init -q
  git -C "$work/repo" add -A
}

expect() { # expect pass|fail <name>
  local want=$1 name=$2 got=pass
  git -C "$work/repo" add -A
  python3 "$check" "$work/repo" >"$work/out" 2>&1 || got=fail
  if [ "$got" = "$want" ]; then
    echo "ok: $name"
  else
    echo "NOT OK: $name: expected $want, got $got"
    cat "$work/out"
    failed=1
  fi
}

wf=.github/workflows/docs.yml

fresh
expect pass "the repo as it is"

fresh
sed -i 's/^  pull_request: .*/  pull_request_target:/' "$work/repo/$wf"
expect fail "a pull_request_target trigger"

fresh
sed -i 's/^  contents: read/  contents: write/' "$work/repo/$wf"
expect fail "a write permission at the top"

fresh
sed -i '0,/^    runs-on:/s//    permissions:\n      pull-requests: write\n    runs-on:/' "$work/repo/$wf"
expect fail "a write permission in a job"

gcpwf=.github/workflows/gcp-gke-hermes.yml

fresh
cat > "$work/repo/.github/workflows/dispatch-oidc.yml" <<'YAML'
name: dispatch-oidc
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  deploy:
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      id-token: write
    steps:
      - run: "true"
YAML
expect pass "job-level id-token: write on a workflow_dispatch-only workflow"

fresh
sed -i '0,/^    runs-on:/s//    permissions:\n      id-token: write\n    runs-on:/' "$work/repo/$wf"
expect fail "job-level id-token: write on a pull_request workflow"

fresh
sed -i 's/^  workflow_dispatch:/  workflow_dispatch:\n  push:/' "$work/repo/$gcpwf"
expect fail "job-level id-token: write with a push trigger"

fresh
sed -i 's/^  workflow_dispatch:/  workflow_dispatch:\n  pull_request:/' "$work/repo/$gcpwf"
expect fail "job-level id-token: write with a pull_request trigger"

fresh
sed -i 's/^  contents: read/  contents: read\n  id-token: write/' "$work/repo/$gcpwf"
expect fail "id-token: write at the top of a workflow_dispatch-only workflow"

fresh
sed -i 's/^      id-token: write/      contents: write/' "$work/repo/$gcpwf"
expect fail "another write scope in a job on a workflow_dispatch-only workflow"

# A job that calls a reusable workflow is not covered by the id-token exception: a local callee
# (`uses: ./local.yml`) sits outside .github/workflows, so this gate never reads its permissions.
fresh
cat > "$work/repo/local.yml" <<'YAML'
name: local-callee
on:
  workflow_call:
permissions:
  contents: read
jobs:
  run:
    runs-on: ubuntu-24.04
    permissions:
      contents: read
      id-token: write
    steps:
      - run: "true"
YAML
cat > "$work/repo/.github/workflows/dispatch-local-callee.yml" <<'YAML'
name: dispatch-local-callee
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  deploy:
    uses: ./local.yml
    permissions:
      contents: read
      id-token: write
YAML
expect fail "job-level id-token: write in a job that calls a local reusable workflow"

fresh
cat > "$work/repo/.github/workflows/dispatch-local-callee.yml" <<'YAML'
name: dispatch-local-callee
on:
  workflow_dispatch:
permissions:
  contents: read
jobs:
  deploy:
    uses: ./local.yml
    permissions:
      contents: read
YAML
expect pass "a dispatch-only job that calls a local reusable workflow with read-only permissions"

fresh
sed -i '0,/          persist-credentials: false/s//          persist-credentials: true/' "$work/repo/$wf"
expect fail "a checkout that keeps its token"

fresh
sed -i '0,/actions\/checkout@[0-9a-f]\{40\}/s//actions\/checkout@v7/' "$work/repo/$wf"
expect fail "an action pinned to a tag"

fresh
sed -i '0,/        env:/s//        env:\n          TOKEN: ${{ secrets.SOME_TOKEN }}/' "$work/repo/$wf"
expect fail "a secret read"

fresh
printf 'apiVersion: image.toolkit.fluxcd.io/v1\nkind: ImageUpdateAutomation\n' > "$work/repo/hosts/ansible/roles/k8s_gitops/templates/x.yaml.j2"
expect fail "a Flux image automation object (item 6)"

fresh
printf 'url: https://example.invalid/argocd-image-updater/install.yaml\n' > "$work/repo/hosts/ansible/roles/k8s_gitops/templates/y.yml"
expect fail "the Argo CD Image Updater (item 6)"

fresh
sed -i "0,/        env:/s//        env:\n          TOKEN: \${{ secrets['SOME_TOKEN'] }}/" "$work/repo/$wf"
expect fail "a secret read by index"

fresh
sed -i '0,/        env:/s//        env:\n          ALL: ${{ toJSON(secrets) }}/' "$work/repo/$wf"
expect fail "every secret read at once"

fresh
printf 'apiVersion: image.toolkit.fluxcd.io/v1\nkind: "ImagePolicy"\n' > "$work/repo/hosts/ansible/roles/k8s_gitops/templates/z.yaml.j2"
expect fail "a quoted image automation kind (item 6)"

exit $failed
