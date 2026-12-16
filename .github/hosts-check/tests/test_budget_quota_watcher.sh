#!/usr/bin/env bash
# Test harness for hosts/ansible/roles/agent_box/files/budget-quota-watcher.py (OPS-02).
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$PWD
script="$root/hosts/ansible/roles/agent_box/files/budget-quota-watcher.py"
tests="$root/.github/hosts-check/tests/test_budget_quota_watcher.py"

if python3 -c "import pytest" >/dev/null 2>&1; then
  python3 -m pytest -q "$tests"
else
  python3 -m unittest -v "$tests"
fi

# CLI smoke check: 0% OK exits 0, 90% KILL_SWITCH exits 2 and writes sentinel
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/ok.json" <<'JSON'
{"data":{"label":"sk-or-v1-741...439","usage_monthly":0.05,"limit":5.0,"limit_remaining":4.95,"limit_reset":"monthly"}}
JSON
out_ok=$(python3 "$script" --openrouter-receipt "$tmp/ok.json" --sentinel-file "$tmp/pause.json")
python3 - "$out_ok" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["overall_status"] == "OK" and d["sentinel_written"] is False
PY

cat > "$tmp/kill.json" <<'JSON'
{"data":{"label":"sk-or-v1-741...439","usage_monthly":4.55,"limit":5.0,"limit_remaining":0.45,"limit_reset":"monthly"}}
JSON
rc=0
out_kill=$(python3 "$script" --openrouter-receipt "$tmp/kill.json" --sentinel-file "$tmp/pause.json") || rc=$?
if [[ "$rc" -ne 2 ]]; then
  echo "FAIL: expected exit 2 on 91% kill-switch, got $rc" >&2
  exit 1
fi
[[ -f "$tmp/pause.json" ]] || { echo "FAIL: auto-pause sentinel file was not written" >&2; exit 1; }
python3 - "$out_kill" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["overall_status"] == "KILL_SWITCH" and d["sentinel_written"] is True
PY

echo "PASS: test_budget_quota_watcher.sh"
