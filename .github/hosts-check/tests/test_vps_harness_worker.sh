#!/usr/bin/env bash
# Deterministic test suite for vps-harness-worker.py and its opt-in Ansible/systemd wiring.
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$t"' EXIT

python3 -m py_compile hosts/ansible/roles/vps_app_host/files/vps-harness-worker.py || exit 1

python3 -I - hosts/ansible/roles/vps_app_host "$t" <<'P'
import http.server
import importlib.util
import json
import os
import sys
import threading
from pathlib import Path

import yaml

role, t = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("vps_worker", role / "files/vps-harness-worker.py")
w = importlib.util.module_from_spec(spec)
sys.modules["vps_worker"] = w
spec.loader.exec_module(w)

fail = 0
def check(cond, msg, detail=""):
    global fail
    if cond:
        print(f"ok   {msg}")
    else:
        fail = 1
        print(f"FAIL {msg}: {detail}")

TOKEN = "test-worker-token-super-secret-123456"
tok_file = t / "worker.token"
tok_file.write_text(TOKEN)
os.chmod(tok_file, 0o600)

stub_docker = t / "stub-docker"
args_log = t / "docker-args.jsonl"
stub_docker.write_text(f"""#!/usr/bin/env python3
import json, sys
with open({str(args_log)!r}, "a", encoding="utf-8") as f:
    f.write(json.dumps({{"argv": sys.argv[1:], "stdin": sys.stdin.read()}}) + "\\n")
print("ok-from-stub token=" + {TOKEN!r})
""")
os.chmod(stub_docker, 0o755)

events = []
jobs = [
    {"job_id": "job-1", "harness": "hermes", "prompt_text": "hello hermes", "context": {"model_hint": "local/qwen4"}},
    {"job_id": "job-2", "harness": "openclaw", "prompt_text": "hello openclaw", "context": {"model_hint": "deepseek-v4"}},
    {"job_id": "job-3", "harness": "hermes", "prompt_text": "bad model", "context": {"model_hint": "--evil"}},
    {"job_id": "job-4", "harness": "openclaw", "prompt_text": "bad space model", "context": {"model_hint": " --evil"}},
]

class MockHub(http.server.BaseHTTPRequestHandler):
    def _send(self, code, obj=None):
        data = json.dumps(obj).encode("utf-8") if obj is not None else b""
        self.send_response(code)
        if obj is not None:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data:
            self.wfile.write(data)

    def do_POST(self):
        auth = self.headers.get("Authorization", "")
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode("utf-8")
        body = json.loads(raw) if raw else {}
        events.append((self.path, auth, body))
        if auth != f"Bearer {TOKEN}":
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == "/workbench/harness/workers/register":
            self._send(200, {"ok": True})
            return
        if self.path == "/workbench/harness/poll":
            if jobs:
                self._send(200, {"job": jobs.pop(0)})
            else:
                self._send(204)
            return
        if self.path.endswith("/heartbeat"):
            self._send(200, {"ok": True})
            return
        if self.path.endswith("/complete"):
            self._send(200, {"ok": True})
            return
        self._send(404, {"error": "not_found"})

    def log_message(self, *a):
        pass

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockHub)
threading.Thread(target=srv.serve_forever, daemon=True).start()
hub_url = f"http://127.0.0.1:{srv.server_address[1]}"

rc = w.main([
    "--hub-url", hub_url,
    "--allow-loopback-http",
    "--token-file", str(tok_file),
    "--worker-id", "vps-palapapps01",
    "--harnesses", "hermes,openclaw",
    "--host-label", "palapapps01",
    "--docker-bin", str(stub_docker),
    "--poll-interval", "0.2",
    "--max-jobs", "4",
])
srv.shutdown()

check(rc == 0, "worker exits 0 after max-jobs", rc)
calls = [json.loads(line) for line in args_log.read_text().splitlines()]
check(len(calls) == 2, "only valid jobs invoked docker exec (dash-bypass rejected)", len(calls))
check(calls[0]["argv"] == ["exec", "-i", "-u", "hermes", "hermes", "hermes", "chat", "--query-file", "-", "--oneshot", "-Q", "--model", "local/qwen4"]
      and calls[0]["stdin"] == "hello hermes", "hermes argv and stdin exact match", calls[0])
check(calls[1]["argv"] == ["exec", "-i", "-u", "openclaw", "openclaw", "openclaw", "agent", "exec", "--message-file", "-", "--no-auth-env-only", "--model", "deepseek-v4"]
      and calls[1]["stdin"] == "hello openclaw", "openclaw argv and stdin exact match", calls[1])

completes = {p.split("/")[4]: b for p, _, b in events if p.endswith("/complete")}
check(completes["job-1"]["status"] == "completed" and TOKEN not in json.dumps(completes["job-1"]),
      "job-1 completed with token redacted", completes.get("job-1"))
check(completes["job-2"]["status"] == "completed" and TOKEN not in json.dumps(completes["job-2"]),
      "job-2 completed with token redacted", completes.get("job-2"))
check(completes["job-3"]["status"] == "failed" and "model_hint" in completes["job-3"]["error_text"],
      "job-3 --evil model_hint rejected", completes.get("job-3"))
check(completes["job-4"]["status"] == "failed" and "model_hint" in completes["job-4"]["error_text"],
      "job-4 leading-space --evil model_hint rejected", completes.get("job-4"))
for p, _, b in events:
    check(TOKEN not in json.dumps(b), f"token never echoed in HTTP body for {p}")

defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
check(defaults.get("vps_app_host_harness_worker_enabled") is False, "defaults have harness_worker_enabled: false")
check(defaults.get("vps_app_host_harness_worker_hub_url") == "", "defaults have empty harness_worker_hub_url")
tmpl = (role / "templates/central-hub-vps-harness-worker.service.j2").read_text()
check("ConditionPathExists={{ vps_app_host_harness_worker_token_file }}" in tmpl, "unit has ConditionPathExists")
check("MemoryMax=256M" in tmpl, "unit has MemoryMax=256M")
check("NoNewPrivileges=yes" in tmpl and "PrivateTmp=yes" in tmpl and "UMask=0077" in tmpl, "unit has hardening flags")
check("--allow-loopback-http" not in tmpl, "unit does not enable --allow-loopback-http")

# (a) D-0046 rule 3 port enforcement
for bad_url in ("https://example.invalid:8443", "https://example.invalid:80", "http://127.0.0.1:8080"):
    try:
        w.validate_hub_url(bad_url)
        check(False, f"rejected {bad_url}", "unexpectedly accepted")
    except w.WorkerError:
        check(True, f"rejected {bad_url}")
for ok_url in ("https://example.invalid", "https://example.invalid:443"):
    try:
        w.validate_hub_url(ok_url)
        check(True, f"accepted {ok_url}")
    except w.WorkerError as exc:
        check(False, f"accepted {ok_url}", str(exc))

# (b) JSON secret redaction
redacted = w.redact_secrets(json.dumps({"password": "synthetic12345", "api_key": "abc999", "ok": "visible"}))
check("synthetic12345" not in redacted and "abc999" not in redacted and "visible" in redacted,
      "JSON secrets redacted", redacted)

# (c) Streaming combined byte-bounded multi-byte output capture
stub_mb = t / "stub-multibyte"
stub_mb.write_text("""#!/usr/bin/env python3
import sys
sys.stdout.write("é" * 65536)
sys.stderr.write("é" * 1024)
""")
os.chmod(stub_mb, 0o755)
mb_worker = w.VPSHarnessWorker(
    w.HubClient("https://example.invalid", TOKEN), TOKEN, "vps-palapapps01", ["hermes"],
    docker_bin=str(stub_mb),
)
st, res, err = mb_worker._execute({"harness": "hermes", "prompt_text": "hi"})
total_bytes = len((res or "").encode("utf-8")) + len((err or "").encode("utf-8"))
check(st == "completed" and total_bytes <= 65536, "multi-byte combined output capped at 65536 bytes", total_bytes)

print("PASS" if not fail else "FAILED")
sys.exit(fail)
P
