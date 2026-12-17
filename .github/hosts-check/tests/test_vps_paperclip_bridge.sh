#!/usr/bin/env bash
# Deterministic test suite for the Paperclip localhost delegation, diagnostics, and audited routine-control bridge.
# Verifies sanitized GET /agents, GET /routines, GET /issues/<uuid>/runs (client-side issueId filtering),
# GET /visibility, opt-in allowlisted POST /routines/<uuid>/pause|resume with 0600 O_NOFOLLOW JSONL audit log,
# fail-closed denial on unlisted routines or symlinked audit paths, and systemd container-exec template rendering.
# Usage: .github/hosts-check/tests/test_vps_paperclip_bridge.sh   (needs python3 with PyYAML)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$t"' EXIT

python3 -I - hosts/ansible/roles/vps_app_host "$t" <<'P'
import http.server
import importlib.util
import json
import os
import stat
import sys
import threading
import urllib.error
import urllib.request
from pathlib import Path

import yaml

role, t = Path(sys.argv[1]), Path(sys.argv[2])
spec = importlib.util.spec_from_file_location("bridge", role / "files/paperclip-delegation-bridge.py")
bridge = importlib.util.module_from_spec(spec)
sys.modules["bridge"] = bridge
spec.loader.exec_module(bridge)

fail = 0
def check(cond, msg, detail=""):
    global fail
    if cond:
        print(f"ok   {msg}")
    else:
        fail = 1
        print(f"FAIL {msg}: {detail}")

COMPANY = "11111111-1111-4111-8111-111111111111"
PROJECT = "22222222-2222-4222-8222-222222222222"
AGENT_VERIFIER = "33333333-3333-4333-8333-333333333333"
ISSUE_A = "44444444-4444-4444-8444-444444444444"
ISSUE_OTHER = "55555555-5555-4555-8555-555555555555"
ROUTINE_ALLOWED = "66666666-6666-4666-8666-666666666666"
ROUTINE_DENIED = "77777777-7777-4777-8777-777777777777"
TRIGGER_SCHED = "88888888-8888-4888-8888-888888888888"

ORCH_TOK = "orch-token-for-mock-test"
VERIFIER_TOK = "verifier-token-for-mock-test"

patches = []
routine_state = {"status": "active", "trigger_enabled": True}

class MockPaperclip(http.server.BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {ORCH_TOK}":
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == f"/api/companies/{COMPANY}/agents":
            self._send(200, [{
                "id": AGENT_VERIFIER,
                "name": "Hermes Verifier",
                "role": "qa",
                "status": "idle",
                "adapterType": "hermes_gateway",
                "adapterConfig": {
                    "profile": "verifier",
                    "apiKey": "SUPER_SECRET_DO_NOT_LEAK_1234567890",
                    "url": "http://hermes-worker:8642/p/verifier",
                },
                "lastHeartbeatAt": "2026-12-17T21:00:00Z",
                "errorReason": None,
            }])
            return
        if self.path == f"/api/companies/{COMPANY}/routines":
            self._send(200, [{
                "id": ROUTINE_ALLOWED,
                "companyId": COMPANY,
                "title": "Task Watchdog",
                "status": routine_state["status"],
                "concurrencyPolicy": "skip_if_active",
                "assigneeAgentId": AGENT_VERIFIER,
                "updatedAt": "2026-12-17T21:00:00Z",
                "env": {"SECRET_ENV": "MUST_NOT_APPEAR"},
                "triggers": [{
                    "id": TRIGGER_SCHED,
                    "kind": "schedule",
                    "enabled": routine_state["trigger_enabled"],
                    "cronExpression": "15,45 * * * *",
                    "timezone": "America/New_York",
                    "nextRunAt": "2026-12-17T21:15:00Z",
                    "lastFiredAt": "2026-12-17T20:00:00Z",
                }],
            }])
            return
        if self.path == f"/api/routines/{ROUTINE_ALLOWED}":
            self._send(200, {
                "id": ROUTINE_ALLOWED,
                "companyId": COMPANY,
                "title": "Task Watchdog",
                "status": routine_state["status"],
                "concurrencyPolicy": "skip_if_active",
                "assigneeAgentId": AGENT_VERIFIER,
                "triggers": [{"id": TRIGGER_SCHED, "kind": "schedule", "enabled": routine_state["trigger_enabled"]}],
            })
            return
        if self.path == f"/api/issues/{ISSUE_A}":
            self._send(200, {"id": ISSUE_A, "companyId": COMPANY, "identifier": "HIL-130", "status": "done", "title": "Check"})
            return
        if self.path.startswith(f"/api/companies/{COMPANY}/issues?"):
            self._send(200, [
                {"id": ISSUE_A, "identifier": "HIL-16", "status": "in_progress", "title": "Active", "assigneeAgentId": AGENT_VERIFIER, "updatedAt": "2026-12-17T10:00:00Z", "parentId": None},
                {"id": ISSUE_OTHER, "identifier": "HIL-33", "status": "blocked", "title": "Waiting", "assigneeAgentId": AGENT_VERIFIER, "updatedAt": "2026-12-17T10:00:00Z", "parentId": None},
            ])
            return
        if self.path.startswith(f"/api/companies/{COMPANY}/heartbeat-runs"):
            # Intentionally return runs for BOTH ISSUE_A and ISSUE_OTHER to prove client-side issueId filtering!
            self._send(200, [
                {"id": "run-match", "status": "succeeded", "agentId": AGENT_VERIFIER, "invocationSource": "assignment",
                 "errorCode": None, "error": None, "exitCode": 0, "startedAt": "2026-12-17T21:02:00Z",
                 "finishedAt": "2026-12-17T21:03:00Z", "createdAt": "2026-12-17T21:02:00Z",
                 "inputTokens": 100, "outputTokens": 50, "costUsd": 0.0,
                 "contextSnapshot": {"issueId": ISSUE_A, "prompt": "DO_NOT_RETURN_RAW_SNAPSHOT"}},
                {"id": "run-other", "status": "failed", "agentId": AGENT_VERIFIER, "invocationSource": "assignment",
                 "errorCode": "boom", "error": "wrong issue", "exitCode": 1,
                 "contextSnapshot": {"issueId": ISSUE_OTHER}},
            ])
            return
        self._send(404, {"error": "not_found"})

    def do_PATCH(self):
        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {VERIFIER_TOK}":
            self._send(403, {"error": "must use assignee verifier token"})
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode("utf-8"))
        patches.append((self.path, body))
        if self.path == f"/api/routines/{ROUTINE_ALLOWED}":
            routine_state["status"] = body["status"]
            self._send(200, {"id": ROUTINE_ALLOWED, "status": body["status"], "concurrencyPolicy": "skip_if_active"})
            return
        if self.path == f"/api/routine-triggers/{TRIGGER_SCHED}":
            routine_state["trigger_enabled"] = body["enabled"]
            self._send(200, {"id": TRIGGER_SCHED, "enabled": body["enabled"]})
            return
        self._send(404, {"error": "not_found"})

    def log_message(self, *a):
        pass

mock_srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), MockPaperclip)
threading.Thread(target=mock_srv.serve_forever, daemon=True).start()
api_url = f"http://127.0.0.1:{mock_srv.server_address[1]}"

orch_f = t / "orch.tok"
orch_f.write_text(ORCH_TOK)
os.chmod(orch_f, 0o600)
ver_f = t / "ver.tok"
ver_f.write_text(VERIFIER_TOK)
os.chmod(ver_f, 0o600)
audit_f = t / "state" / "bridge-audit.jsonl"

cfg = bridge.BridgeConfig(
    api_url=api_url,
    company_id=COMPANY,
    token_file=orch_f,
    allowed_projects=frozenset({PROJECT}),
    allowed_agents=frozenset({AGENT_VERIFIER}),
    bind_host="127.0.0.1",
    bind_port=0,
    agent_token_files=((AGENT_VERIFIER, ver_f),),
    allowed_routine_controls=frozenset({ROUTINE_ALLOWED}),
    audit_log_path=audit_f,
)
srv = bridge.create_server(cfg)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv.server_address[1]}"

def call(method, path, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))

code, body = call("GET", "/agents")
raw_agents = json.dumps(body)
check(code == 200 and body["count"] == 1 and body["agents"][0]["profile"] == "verifier"
      and "SUPER_SECRET" not in raw_agents and "adapterConfig" not in raw_agents and "apiKey" not in raw_agents,
      "GET /agents returns sanitized agent profile and strips adapterConfig/apiKey", body)

code, body = call("GET", "/routines")
raw_routines = json.dumps(body)
check(code == 200 and body["count"] == 1 and body["routines"][0]["triggers"][0]["cronExpression"] == "15,45 * * * *"
      and "MUST_NOT_APPEAR" not in raw_routines,
      "GET /routines returns sanitized routine + triggers without env secrets", body)

code, body = call("GET", f"/issues/{ISSUE_A}/runs")
raw_runs = json.dumps(body)
check(code == 200 and body["count"] == 1 and body["runs"][0]["id"] == "run-match"
      and "DO_NOT_RETURN_RAW_SNAPSHOT" not in raw_runs,
      "GET /issues/<uuid>/runs filters strictly to matching issueId and omits raw contextSnapshot", body)

code, body = call("GET", "/visibility")
check(code == 200 and body["agents_by_status"] == {"idle": 1}
      and body["open_issues_by_status"] == {"blocked": 1, "in_progress": 1}
      and len(body["in_progress_issues"]) == 1 and len(body["blocked_issues"]) == 1
      and len(body["routines"]) == 1,
      "GET /visibility returns aggregated agents, open issues, and routines", body)

# Fail closed on unlisted routine
code, body = call("POST", f"/routines/{ROUTINE_DENIED}/pause", {"callerProfile": "architect", "reason": "test"})
check(code == 403 and body.get("error") == "routine_control_not_allowed",
      "POST /routines/<unlisted>/pause fails closed with 403", body)

# Require reason & callerProfile
code, body = call("POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "  "})
check(code == 400 and body.get("error") == "reason_required", "routine pause requires non-empty reason", body)

# Pause allowed routine -> patches routine + schedule trigger using assignee verifier token & writes 0600 audit log
code, body = call("POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "Incident containment"})
check(code == 200 and body["status"] == "paused" and body["triggersUpdated"] == 1 and body["audited"] is True,
      "POST /routines/<allowed>/pause pauses routine, disables schedule trigger, and audits", body)
check(routine_state["status"] == "paused" and routine_state["trigger_enabled"] is False,
      "upstream routine paused and schedule trigger disabled via assignee verifier token", patches)
check(audit_f.is_file() and stat.S_IMODE(audit_f.stat().st_mode) == 0o600,
      "audit log is created 0600", oct(audit_f.stat().st_mode) if audit_f.exists() else "missing")
rec = json.loads(audit_f.read_text().strip().splitlines()[-1])
check(rec["action"] == "pause" and rec["caller_profile"] == "architect" and rec["reason"] == "Incident containment",
      "audit log records action, caller_profile, and reason", rec)

# Resume allowed routine
code, body = call("POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "Verified recovery"})
check(code == 200 and body["status"] == "active" and body["triggersUpdated"] == 1 and routine_state["trigger_enabled"] is True,
      "POST /routines/<allowed>/resume reactivates routine and schedule trigger", body)

# Symlinked audit log fails closed BEFORE mutating upstream
srv.shutdown()
evil_target = t / "keep.txt"
evil_target.write_text("untouched")
evil_audit = t / "evil-audit.jsonl"
evil_audit.symlink_to(evil_target)
cfg_evil = bridge.BridgeConfig(
    api_url=api_url, company_id=COMPANY, token_file=orch_f,
    allowed_projects=frozenset({PROJECT}), allowed_agents=frozenset({AGENT_VERIFIER}),
    bind_host="127.0.0.1", bind_port=0,
    agent_token_files=((AGENT_VERIFIER, ver_f),),
    allowed_routine_controls=frozenset({ROUTINE_ALLOWED}),
    audit_log_path=evil_audit,
)
srv2 = bridge.create_server(cfg_evil)
threading.Thread(target=srv2.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv2.server_address[1]}"
before_patches = len(patches)
code, body = call("POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "symlink test"})
check(code == 500 and body.get("error") == "audit_log_unavailable"
      and len(patches) == before_patches and evil_target.read_text() == "untouched",
      "symlinked audit log fails closed BEFORE calling upstream PATCH and leaves target untouched", (code, body))
srv2.shutdown()
mock_srv.shutdown()

# Role defaults, argument_specs, and container-exec systemd template check
defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
specs = yaml.safe_load((role / "meta/argument_specs.yml").read_text())["argument_specs"]["main"]["options"]
check(defaults["vps_app_host_paperclip_bridge_allowed_routine_controls"] == []
      and defaults["vps_app_host_paperclip_bridge_container"] == "",
      "routine controls and container-exec default empty/off")
check(all(k in specs for k in defaults if k.startswith("vps_app_host_paperclip_bridge_")),
      "every paperclip_bridge variable has an argument_spec")
tmpl = (role / "templates/paperclip-delegation-bridge.service.j2").read_text()
check("docker exec -u hermes" in tmpl and "Restart=always" in tmpl and "StartLimitIntervalSec=0" in tmpl,
      "systemd template supports container-netns supervision with Restart=always")

print("PASS" if not fail else "FAILED")
sys.exit(fail)
P
