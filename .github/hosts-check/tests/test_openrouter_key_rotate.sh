#!/usr/bin/env bash
# Test harness for hosts/ansible/roles/agent_box/files/openrouter-key-rotate.py.
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$PWD
script="$root/hosts/ansible/roles/agent_box/files/openrouter-key-rotate.py"
tests="$root/.github/hosts-check/tests/test_openrouter_key_rotate.py"

python3 -m pytest -q "$tests"

# Smoke-test CLI --dry-run (pass) and frontier vendor rejection (fail)
out=$(python3 "$script" --dry-run --limit-usd 5 --limit-reset monthly --allow-model deepseek/deepseek-v4.1-flash-1214)
python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["mode"] == "dry_run" and d["policy_valid"] is True and d["limit_usd"] == 5.0
PY

if python3 "$script" --dry-run --allow-model openrouter/anthropic/claude-haiku-4.5 >/dev/null 2>&1; then
  echo "FAIL: expected frontier vendor model to be rejected" >&2
  exit 1
fi

echo "PASS: test_openrouter_key_rotate.sh"
