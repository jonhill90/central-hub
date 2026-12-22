#!/usr/bin/env bash
# The agent box's hermes-c1-ops wrapper (hosts/ansible/roles/agent_box/files/hermes-c1-ops.sh):
# all ten named actions pass with their exact fixed kubectl command, and every bad action,
# flag, extra argument, pilot PVC, path traversal, cross-namespace call and secrets verb is
# refused before kubectl runs. Runs a copy with a fake kubectl that prints its arguments.
set -euo pipefail
src=$(cd "$(dirname "$0")/../../.." && pwd)/hosts/ansible/roles/agent_box/files/hermes-c1-ops.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/work" "$t/manifests"
printf 'apiVersion: v1\nkind: Config\n' > "$t/config"
printf '# drill manifest placeholder\n' > "$t/manifests/import-pod-c1-drill.yaml"
printf '# restore manifest placeholder\n' > "$t/manifests/restore-c1-backup-pod.yaml"
printf '#!/bin/sh\necho "kubectl $*"\n' > "$t/kubectl"
chmod +x "$t/kubectl"
sed -e "s|^work=.*|work=$t/work|" \
    -e "s|^config=.*|config=$t/config|" \
    -e "s|^manifests=.*|manifests=$t/manifests|" \
    -e "s|^kubectl=.*|kubectl=$t/kubectl|" "$src" > "$t/hermes-c1-ops.sh"
fail=0
passes=0
refusals=0
kp="kubectl --kubeconfig $t/config --request-timeout"
pass() { # label expected-command args...
  local label=$1 exp=$2 out
  shift 2
  if out=$(bash "$t/hermes-c1-ops.sh" "$@" 2>&1) && [[ $out == "$exp" ]]; then
    echo "ok   passes: $label"
    passes=$((passes + 1))
  else
    echo "FAIL should pass: $label -> $out"
    fail=1
  fi
}
pass_contains() { # label expected-substring args...
  local label=$1 needle=$2 out
  shift 2
  if out=$(bash "$t/hermes-c1-ops.sh" "$@" 2>&1) && [[ $out == *"$needle"* && $out == kubectl* ]]; then
    echo "ok   passes: $label"
    passes=$((passes + 1))
  else
    echo "FAIL should pass: $label -> ${out:0:200}"
    fail=1
  fi
}
refuse() { # label args...
  local label=$1 out
  shift
  if out=$(bash "$t/hermes-c1-ops.sh" "$@" 2>&1); then
    echo "FAIL should refuse: $label -> $out"
    fail=1
  elif [[ $out == kubectl* ]]; then
    echo "FAIL ran kubectl: $label"
    fail=1
  else
    echo "ok   refuses: $label"
    refusals=$((refusals + 1))
  fi
}

# --- all ten valid actions ---------------------------------------------------------------
pass status "$kp=30s get pods,pvc,deploy,cronjob,job -n hermes-agent -o wide" status
pass apply-drill "$kp=60s apply -n hermes-agent -f $t/manifests/import-pod-c1-drill.yaml" apply-drill
pass exec-import "$kp=600s exec -i -n hermes-agent hermes-move-import -- python3 -I /opt/move/import_main.py --extract - --home /opt/data" exec-import
pass apply-restore "$kp=60s apply -n hermes-agent -f $t/manifests/restore-c1-backup-pod.yaml" apply-restore
pass exec-restore "$kp=600s exec -n hermes-agent hermes-restore-drill -- python3 -I /opt/move/restore_main.py --source /opt/source/backups/20261222T031500Z --home /opt/data" exec-restore 20261222T031500Z
pass exec-smoke "$kp=600s exec -n hermes-agent hermes-move-import -- python3 -I /opt/move/import_main.py --role smoke --home /opt/data" exec-smoke
pass_contains inference-probe "$kp=60s exec -n hermes-agent deploy/hermes-agent -- python3 -I -c " inference-probe
pass cleanup-drill "$kp=60s delete -n hermes-agent pod/hermes-move-import configmap/hermes-move-import pvc/hermes-agent-drill --ignore-not-found" cleanup-drill
pass cleanup-restore "$kp=60s delete -n hermes-agent pod/hermes-restore-drill configmap/hermes-restore pvc/hermes-agent-restore --ignore-not-found" cleanup-restore
pass logs "$kp=30s logs -n hermes-agent hermes-restore-drill --tail=200" logs hermes-restore-drill
pass logs-real-pod "$kp=30s logs -n hermes-agent hermes-agent-7c9d8f-abcde --tail=200" logs hermes-agent-7c9d8f-abcde
p63="a$(printf 'b%.0s' {1..62})"
p64="a$p63"
pass logs-63-chars "$kp=30s logs -n hermes-agent $p63 --tail=200" logs "$p63"

# The inference probe must read the key inside the pod, send a fixed allowlisted model, and never echo keys, env fallbacks, or raw model strings.
probe_src=$(bash -c 'sed -n "/^    probe=\$(cat <<.PY./,/^PY$/p" "$1"' _ "$t/hermes-c1-ops.sh")
if [[ $probe_src == *'os.environ.get("OPENROUTER_API_KEY")'* ]] \
   && [[ $probe_src == *'PROBE_MODEL = "deepseek/deepseek-v4.1-flash-1214"'* ]] \
   && [[ $probe_src == *'print(f"inference-probe: status={status} model_matched={matched_str} latency_ms={latency}")'* ]] \
   && [[ $probe_src != *"OPENROUTER_MODEL"* && $probe_src != *"print(key"* && $probe_src != *"print(value"* && $probe_src != *"print(os.environ"* && $probe_src != *"print(headers"* && $probe_src != *"print(raw"* ]]; then
  echo "ok   inference-probe reads the key in-pod and prints only status, model_matched and latency"
  passes=$((passes + 1))
else
  echo "FAIL inference-probe script leaks or misses the status/model_matched/latency output"
  fail=1
fi

# Regression test: execute the exact inference-probe payload emitted by hermes-c1-ops.sh against mocked OpenRouter JSON responses.
cat > "$t/kubectl-probe" <<'SH'
#!/bin/sh
# Capture the -c payload passed to python3 -I -c <probe>.
while [ $# -gt 0 ]; do
  if [ "$1" = "-c" ]; then
    printf '%s' "$2"
    exit 0
  fi
  shift
done
exit 1
SH
chmod +x "$t/kubectl-probe"
sed -e "s|^work=.*|work=$t/work|" \
    -e "s|^config=.*|config=$t/config|" \
    -e "s|^manifests=.*|manifests=$t/manifests|" \
    -e "s|^kubectl=.*|kubectl=$t/kubectl-probe|" "$src" > "$t/hermes-c1-ops-probe.sh"
extracted_probe=$(bash "$t/hermes-c1-ops-probe.sh" inference-probe)
if python3 -I - "$extracted_probe" <<'PY'
import io
import json
import os
import re
import sys
import unittest.mock
import contextlib

probe_code = sys.argv[1]

class FakeResp:
    def __init__(self, status, payload):
        self.status = status
        self._data = json.dumps(payload).encode("utf-8")
    def read(self, n=-1):
        return self._data[:n] if n >= 0 else self._data
    def __enter__(self):
        return self
    def __exit__(self, *args):
        return False

cases = [
    ({"model": "sk-or-v1-SYNTHETIC-CREDENTIAL-MARKER"}, "false", ["sk-", "SYNTHETIC-CREDENTIAL-MARKER", "SECRET-KEY-MARKER", "ENV-FALLBACK-MARKER"]),
    ({"model": "deepseek/deepseek-v4.1-flash-1214"}, "true", ["sk-", "SECRET-KEY-MARKER", "ENV-FALLBACK-MARKER"]),
    ({"model": "anthropic/claude-3.5-sonnet"}, "false", ["anthropic/claude-3.5-sonnet", "sk-"]),
]
for payload, expected_matched, forbidden in cases:
    buf = io.StringIO()
    with unittest.mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "sk-or-v1-SECRET-KEY-MARKER", "OPENROUTER_MODEL": "sk-or-v1-ENV-FALLBACK-MARKER"}), \
         unittest.mock.patch("urllib.request.urlopen", return_value=FakeResp(200, payload)), \
         contextlib.redirect_stdout(buf):
        try:
            exec(compile(probe_code, "<inference-probe>", "exec"), {"__name__": "__main__"})
        except SystemExit as exc:
            assert exc.code == 0, f"unexpected exit code {exc.code}"
    out = buf.getvalue().strip()
    assert re.fullmatch(rf"inference-probe: status=200 model_matched={expected_matched} latency_ms=[0-9]+", out), f"bad output: {out!r}"
    for marker in forbidden:
        assert marker not in out, f"forbidden marker {marker!r} leaked in {out!r}"

# Failure cases: missing OPENROUTER_API_KEY and request error must both exit 1 with sentinel status=0.
buf = io.StringIO()
env_no_key = {k: v for k, v in os.environ.items() if k != "OPENROUTER_API_KEY"}
with unittest.mock.patch.dict(os.environ, env_no_key, clear=True), \
     contextlib.redirect_stdout(buf):
    rc = None
    try:
        exec(compile(probe_code, "<inference-probe>", "exec"), {"__name__": "__main__"})
    except SystemExit as exc:
        rc = exc.code
assert rc == 1, f"missing key expected exit 1, got {rc}"
out = buf.getvalue().strip()
assert re.fullmatch(r"inference-probe: status=0 model_matched=false latency_ms=[0-9]+", out), f"missing key bad output: {out!r}"

buf = io.StringIO()
with unittest.mock.patch.dict(os.environ, {"OPENROUTER_API_KEY": "sk-or-v1-SECRET-KEY-MARKER"}), \
     unittest.mock.patch("urllib.request.urlopen", side_effect=OSError("network down sk-or-v1-ERR-LEAK")), \
     contextlib.redirect_stdout(buf):
    rc = None
    try:
        exec(compile(probe_code, "<inference-probe>", "exec"), {"__name__": "__main__"})
    except SystemExit as exc:
        rc = exc.code
assert rc == 1, f"request error expected exit 1, got {rc}"
out = buf.getvalue().strip()
assert re.fullmatch(r"inference-probe: status=0 model_matched=false latency_ms=[0-9]+", out), f"request error bad output: {out!r}"
assert "sk-" not in out and "network down" not in out, f"leaked error text in {out!r}"
PY
then
  echo "ok   inference-probe regression: mocked credential marker and env fallback are never printed"
  passes=$((passes + 1))
else
  echo "FAIL inference-probe regression test failed"
  fail=1
fi

# --- refusals ----------------------------------------------------------------------------
refuse "no arguments"
for bad in delete secrets get-secrets secret delete-secret cleanup-secrets shell apply exec patch edit run auth version get describe; do
  refuse "unknown action '$bad'" "$bad"
done

refuse "flag -n on status" status -n kube-system
refuse "flag --namespace on status" status --namespace=hermes-agent
refuse "flag --kubeconfig on status" status --kubeconfig /etc/agent-keys/x
refuse "flag -f on apply-drill" apply-drill -f /etc/agent-keys/x
refuse "flag --server on apply-drill" apply-drill --server https://example.invalid
refuse "flag --token on inference-probe" inference-probe --token abc
refuse "flag -n on logs before pod" logs -n hermes-agent hermes-restore-drill
refuse "flag --namespace on logs after pod" logs hermes-restore-drill --namespace kube-system
refuse "flag --tail on logs" logs hermes-restore-drill --tail=10
refuse "flag -p on logs" logs -p hermes-restore-drill
refuse "flag -n on exec-restore" exec-restore -n kube-system 20261222T031500Z
refuse "flag --all on exec-restore" exec-restore --all

refuse "extra arg on status" status extra
refuse "extra arg on apply-drill" apply-drill extra
refuse "extra arg on exec-import" exec-import extra
refuse "extra arg on apply-restore" apply-restore extra
refuse "two stamps on exec-restore" exec-restore 20261222T031500Z 20261222T031501Z
refuse "extra arg on exec-smoke" exec-smoke extra
refuse "extra arg on inference-probe" inference-probe extra
refuse "extra arg on cleanup-drill" cleanup-drill extra
refuse "extra arg on cleanup-restore" cleanup-restore extra
refuse "no pod on logs" logs
refuse "two pods on logs" logs hermes-restore-drill hermes-move-import

refuse "exec-restore without stamp" exec-restore
refuse "exec-restore short stamp" exec-restore 20261222T03150Z
refuse "exec-restore missing Z" exec-restore 20261222T031500
refuse "exec-restore dashed stamp" exec-restore 2026-12-22T03-15-00Z
refuse "exec-restore lowercase t" exec-restore 20261222t031500Z
refuse "exec-restore lowercase z" exec-restore 20261222T031500z
refuse "exec-restore extra Z" exec-restore 20261222T031500ZZ
refuse "exec-restore seven-digit stamp" exec-restore 2026122T031500Z
refuse "exec-restore traversal stamp" exec-restore ../../20261222T031500Z
refuse "exec-restore slash stamp" exec-restore 20261222T031500Z/../../x
refuse "exec-restore empty stamp" exec-restore ""

refuse "pilot PVC hermes-agent as cleanup-drill arg" cleanup-drill hermes-agent
refuse "pilot PVC pvc/hermes-agent as cleanup-drill arg" cleanup-drill pvc/hermes-agent
refuse "live PVC hermes-agent-live as cleanup-restore arg" cleanup-restore hermes-agent-live
refuse "live PVC pvc/hermes-agent-live as cleanup-restore arg" cleanup-restore pvc/hermes-agent-live
refuse "pilot PVC as unknown delete target" delete pvc/hermes-agent
refuse "live PVC as unknown delete target" delete pvc/hermes-agent-live
refuse "pilot PVC as logs pod" logs hermes-agent
refuse "live PVC as logs pod" logs hermes-agent-live
refuse "chart ConfigMap hermes-agent-config as arg" cleanup-restore hermes-agent-config

refuse "path traversal logs ../x" logs ../x
refuse "path traversal logs a/b" logs a/b
refuse "absolute path logs /etc/passwd" logs /etc/passwd
refuse "dotdot inside logs pod" logs hermes..restore
refuse "uppercase in logs pod" logs Hermes-Restore
refuse "underscore in logs pod" logs hermes_restore
refuse "dot in logs pod" logs hermes.restore
refuse "leading dash in logs pod" logs -hermes
refuse "64-char logs pod" logs "$p64"

refuse "cross-namespace -n on status" status -n kube-system
refuse "cross-namespace slash pod on logs" logs kube-system/hermes-restore-drill
refuse "cross-namespace path on exec-restore" exec-restore kube-system/20261222T031500Z

# --- missing kubeconfig refuses before kubectl --------------------------------------------
sed -e "s|^work=.*|work=$t/work|" \
    -e "s|^config=.*|config=$t/missing.kubeconfig|" \
    -e "s|^manifests=.*|manifests=$t/manifests|" \
    -e "s|^kubectl=.*|kubectl=$t/kubectl|" "$src" > "$t/hermes-c1-ops-noconfig.sh"
out=$(bash "$t/hermes-c1-ops-noconfig.sh" status 2>&1) && { echo "FAIL status ran without a kubeconfig"; fail=1; } || {
  if [[ $out == kubectl* ]]; then echo "FAIL ran kubectl without a kubeconfig"; fail=1; else echo "ok   refuses: status without kubeconfig"; refusals=$((refusals + 1)); fi
}

# --- source uses root-owned libexec manifests and agent_box installs them -----------------
if grep -q '^manifests=/usr/local/libexec/agent-box/hermes-c1-ops-manifests$' "$src"; then
  echo "ok   hermes-c1-ops.sh reads manifests from /usr/local/libexec/agent-box/hermes-c1-ops-manifests"
  passes=$((passes + 1))
else
  echo "FAIL hermes-c1-ops.sh manifests= path is not root-owned libexec"
  fail=1
fi

repo_root=$(cd "$(dirname "$0")/../../.." && pwd)
if command -v ansible-playbook >/dev/null 2>&1; then
  mkdir -p "$t/repo/hosts/ansible/playbooks" "$t/repo/hosts/kubernetes/home/c1/apps/hermes-agent/move"
  cp "$repo_root/hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml" \
     "$repo_root/hosts/kubernetes/home/c1/apps/hermes-agent/move/restore-c1-backup-pod.yaml" \
     "$t/repo/hosts/kubernetes/home/c1/apps/hermes-agent/move/"
  python3 -I - "$repo_root/hosts/ansible/roles/agent_box/tasks/main.yml" "$t/repo/hosts/ansible/playbooks/install.yml" "$t/ansible-libexec" <<'PY'
import sys, yaml
tasks = yaml.safe_load(open(sys.argv[1]))
pick = lambda prefix: next(x for x in tasks if x.get("name", "").startswith(prefix))
chosen = [
    pick("Wrapper folder, root's"),
    pick("Manifest folder for hermes-c1-ops"),
    pick("Reviewed c1 drill and restore manifests for hermes-c1-ops"),
]
for x in chosen:
    for mod in ("ansible.builtin.file", "ansible.builtin.copy"):
        if mod in x:
            x[mod].pop("owner", None)
            x[mod].pop("group", None)
    x.pop("tags", None)
yaml.safe_dump([{"hosts": "localhost", "gather_facts": False, "vars": {"agent_box_libexec_dir": sys.argv[3]}, "tasks": chosen}], open(sys.argv[2], "w"))
PY
  if ansible-playbook -c local -i localhost, --check "$t/repo/hosts/ansible/playbooks/install.yml" >"$t/ansible-check.log" 2>&1 \
     && ansible-playbook -c local -i localhost, "$t/repo/hosts/ansible/playbooks/install.yml" >"$t/ansible-apply.log" 2>&1 \
     && [[ "$(stat -f %Lp "$t/ansible-libexec/hermes-c1-ops-manifests/import-pod-c1-drill.yaml" 2>/dev/null || stat -c %a "$t/ansible-libexec/hermes-c1-ops-manifests/import-pod-c1-drill.yaml")" == "644" ]] \
     && [[ "$(stat -f %Lp "$t/ansible-libexec/hermes-c1-ops-manifests/restore-c1-backup-pod.yaml" 2>/dev/null || stat -c %a "$t/ansible-libexec/hermes-c1-ops-manifests/restore-c1-backup-pod.yaml")" == "644" ]] \
     && cmp -s "$t/ansible-libexec/hermes-c1-ops-manifests/import-pod-c1-drill.yaml" "$repo_root/hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml" \
     && cmp -s "$t/ansible-libexec/hermes-c1-ops-manifests/restore-c1-backup-pod.yaml" "$repo_root/hosts/kubernetes/home/c1/apps/hermes-agent/move/restore-c1-backup-pod.yaml"; then
    echo "ok   agent_box installs both manifests into hermes-c1-ops-manifests (mode 0644)"
    passes=$((passes + 1))
  else
    echo "FAIL agent_box manifest install check failed: $(tail -5 "$t/ansible-check.log" "$t/ansible-apply.log")"
    fail=1
  fi
fi

echo "hermes-c1-ops: $passes passed, $refusals refused"
exit $fail
