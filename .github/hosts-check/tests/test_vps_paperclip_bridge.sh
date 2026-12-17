#!/usr/bin/env bash
# Deterministic test suite for the Paperclip localhost delegation, diagnostics, and audited routine-control bridge.
# Verifies scalar-only sanitization & secret/canary stripping on GET /agents, /routines, /issues/<uuid>/runs, /visibility;
# fail-closed routine controls (unlisted 403, empty agent_token_files 403, missing audit_log_path 500, FIFO/ancestor-symlink/
# hardlink audit refusal before mutation); intent+outcome retained-fd auditing including partial trigger PATCH failure;
# trigger-state preservation across pause/resume; concurrent serialization; redirect & oversize caps; and Jinja2 unit rendering.
# Usage: .github/hosts-check/tests/test_vps_paperclip_bridge.sh   (needs python3 with PyYAML and Jinja2)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$t"' EXIT

python3 -I - hosts/ansible/roles/vps_app_host "$t" <<'P'
import concurrent.futures
import http.server
import importlib.util
import json
import os
import stat
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

import yaml
try:
    import jinja2
except ImportError:
    jinja2 = None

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
TRIGGER_ENABLED = "88888888-8888-4888-8888-888888888888"
TRIGGER_PRE_DISABLED = "99999999-9999-4999-8999-999999999999"

ORCH_TOK = "orch-token-for-mock-test"
VERIFIER_TOK = "verifier-token-for-mock-test"
CANARY = "CANARY_SECRET_TOKEN_XYZ_999"

patches = []
state_flags = {
    "status": "active",
    "trig_enabled": True,
    "trig_pre_disabled": False,
    "fail_trigger_patch": False,
    "redirect_next": False,
    "oversize_next": False,
    "issue_count": 105,
    "patch_delay_s": 0.0,
}

class MockPaperclip(http.server.BaseHTTPRequestHandler):
    def _send(self, code, obj):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if state_flags["redirect_next"]:
            state_flags["redirect_next"] = False
            self.send_response(302)
            self.send_header("Location", "http://192.0.2.1/evil")
            self.end_headers()
            return
        if state_flags["oversize_next"]:
            state_flags["oversize_next"] = False
            chunk = b'{"x":"' + (b"a" * (bridge.MAX_UPSTREAM_BYTES + 100)) + b'"}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(chunk)))
            self.end_headers()
            self.wfile.write(chunk)
            return
        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {ORCH_TOK}":
            self._send(401, {"error": "unauthorized"})
            return
        if self.path == f"/api/companies/{COMPANY}/agents":
            self._send(200, [{
                "id": AGENT_VERIFIER,
                "name": "Hermes Verifier",
                "role": {"nested": CANARY},
                "status": "idle",
                "adapterType": "hermes_gateway",
                "adapterConfig": {
                    "profile": "verifier",
                    "apiKey": CANARY,
                    "url": "http://hermes-worker:8642/p/verifier",
                },
                "lastHeartbeatAt": "2026-12-17T21:00:00Z",
                "errorReason": f"Authorization: Bearer {CANARY}",
            }])
            return
        if self.path == f"/api/companies/{COMPANY}/routines":
            self._send(200, [{
                "id": ROUTINE_ALLOWED,
                "companyId": COMPANY,
                "title": "Task Watchdog",
                "status": state_flags["status"],
                "concurrencyPolicy": {"nested": CANARY},
                "assigneeAgentId": AGENT_VERIFIER,
                "updatedAt": "2026-12-17T21:00:00Z",
                "env": {"SECRET_ENV": CANARY},
                "triggers": [
                    {"id": TRIGGER_ENABLED, "kind": "schedule", "enabled": state_flags["trig_enabled"],
                     "cronExpression": "15,45 * * * *", "timezone": "America/New_York",
                     "nextRunAt": "2026-12-17T21:15:00Z", "lastFiredAt": "2026-12-17T20:00:00Z"},
                    {"id": TRIGGER_PRE_DISABLED, "kind": "schedule", "enabled": state_flags["trig_pre_disabled"],
                     "cronExpression": "0 3 * * *", "timezone": "UTC"},
                ],
            }])
            return
        if self.path == f"/api/routines/{ROUTINE_ALLOWED}":
            self._send(200, {
                "id": ROUTINE_ALLOWED,
                "companyId": COMPANY,
                "title": "Task Watchdog",
                "status": state_flags["status"],
                "concurrencyPolicy": "skip_if_active",
                "assigneeAgentId": AGENT_VERIFIER,
                "triggers": [
                    {"id": TRIGGER_ENABLED, "kind": "schedule", "enabled": state_flags["trig_enabled"]},
                    {"id": TRIGGER_PRE_DISABLED, "kind": "schedule", "enabled": state_flags["trig_pre_disabled"]},
                ],
            })
            return
        if self.path == f"/api/issues/{ISSUE_A}":
            self._send(200, {"id": ISSUE_A, "companyId": COMPANY, "identifier": "HIL-130", "status": "done", "title": "Check"})
            return
        if self.path.startswith(f"/api/companies/{COMPANY}/issues?"):
            items = [
                {"id": ISSUE_A, "identifier": "HIL-16", "status": "in_progress", "title": {"nested": CANARY},
                 "assigneeAgentId": AGENT_VERIFIER, "updatedAt": "2026-12-17T10:00:00Z", "parentId": None},
                {"id": ISSUE_OTHER, "identifier": "HIL-33", "status": "blocked", "title": "Waiting",
                 "assigneeAgentId": AGENT_VERIFIER, "updatedAt": "2026-12-17T10:00:00Z", "parentId": None},
            ]
            for i in range(state_flags["issue_count"] - 2):
                items.append({
                    "id": f"00000000-0000-4000-8000-{i+100:012d}",
                    "identifier": f"HIL-{200+i}",
                    "status": "todo",
                    "title": f"Todo {i}",
                    "assigneeAgentId": AGENT_VERIFIER,
                    "updatedAt": "2026-12-17T10:00:00Z",
                    "parentId": None,
                })
            self._send(200, items)
            return
        if self.path.startswith(f"/api/companies/{COMPANY}/heartbeat-runs"):
            self._send(200, [
                {"id": "run-match", "status": "succeeded", "agentId": AGENT_VERIFIER, "invocationSource": "assignment",
                 "errorCode": "ok_code", "error": f"Bearer {CANARY}", "exitCode": 0,
                 "startedAt": "2026-12-17T21:02:00Z", "finishedAt": "2026-12-17T21:03:00Z",
                 "createdAt": "2026-12-17T21:02:00Z", "inputTokens": 100, "outputTokens": 50, "costUsd": 0.0,
                 "contextSnapshot": {"issueId": ISSUE_A, "prompt": CANARY}},
                {"id": "run-other", "status": "failed", "agentId": AGENT_VERIFIER, "invocationSource": "assignment",
                 "errorCode": "boom", "error": CANARY, "exitCode": 1,
                 "contextSnapshot": {"issueId": ISSUE_OTHER}},
            ])
            return
        self._send(404, {"error": "not_found"})

    def do_PATCH(self):
        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {VERIFIER_TOK}":
            self._send(403, {"error": "must use assignee verifier token"})
            return
        if state_flags["patch_delay_s"] > 0:
            time.sleep(state_flags["patch_delay_s"])
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))).decode("utf-8"))
        patches.append((self.path, body))
        if self.path == f"/api/routines/{ROUTINE_ALLOWED}":
            state_flags["status"] = body["status"]
            self._send(200, {"id": ROUTINE_ALLOWED, "status": body["status"], "concurrencyPolicy": "skip_if_active"})
            return
        if self.path == f"/api/routine-triggers/{TRIGGER_ENABLED}":
            if state_flags["fail_trigger_patch"]:
                self._send(500, {"error": "simulated_trigger_failure"})
                return
            state_flags["trig_enabled"] = body["enabled"]
            self._send(200, {"id": TRIGGER_ENABLED, "enabled": body["enabled"]})
            return
        if self.path == f"/api/routine-triggers/{TRIGGER_PRE_DISABLED}":
            state_flags["trig_pre_disabled"] = body["enabled"]
            self._send(200, {"id": TRIGGER_PRE_DISABLED, "enabled": body["enabled"]})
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

def start_bridge(**overrides):
    kw = dict(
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
    kw.update(overrides)
    s = bridge.create_server(bridge.BridgeConfig(**kw))
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s, f"http://127.0.0.1:{s.server_address[1]}"

def call(base, method, path, payload=None):
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(base + path, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8"))

srv, base = start_bridge()

# 1. Scalar-only sanitization and canary stripping on all 4 GET endpoints
for ep in ("/agents", "/routines", f"/issues/{ISSUE_A}/runs", "/visibility"):
    code, body = call(base, "GET", ep)
    raw = json.dumps(body)
    check(code == 200 and CANARY not in raw and "adapterConfig" not in raw and "apiKey" not in raw,
          f"GET {ep} strips secret canaries, nested objects, and raw diagnostics", body if CANARY in raw else "")

code, body = call(base, "GET", "/agents")
check(body["agents"][0]["profile"] == "verifier" and body["agents"][0]["hasErrorReason"] is True and body["agents"][0]["role"] is None,
      "GET /agents reports hasErrorReason boolean and rejects nested non-scalar fields", body)

code, body = call(base, "GET", f"/issues/{ISSUE_A}/runs")
check(body["count"] == 1 and body["runs"][0]["id"] == "run-match" and body["runs"][0]["hasError"] is True and "error" not in body["runs"][0],
      "GET /issues/<uuid>/runs filters by issueId and strips raw error text", body)

code, body = call(base, "GET", "/visibility")
returned_total = len(body["in_progress_issues"]) + len(body["blocked_issues"]) + len(body["todo_issues"])
check(body["issues_total"] == 105 and body["issues_returned"] == 100 and returned_total == 100
      and body["issues_truncated"] is True
      and body["open_issues_by_status"] == {"in_progress": 1, "blocked": 1, "todo": 103}
      and body["covered_statuses"] == ["in_progress", "blocked", "todo"],
      "GET /visibility computes full open_issues_by_status counts, returns todo_issues, and matches issues_returned", body)

# 2. Redirect and oversized response refusal
state_flags["redirect_next"] = True
code, body = call(base, "GET", "/agents")
check(code == 502 and body.get("error") == "upstream_redirect_rejected", "upstream 302 redirect is refused (502)", body)

state_flags["oversize_next"] = True
code, body = call(base, "GET", "/agents")
check(code == 502 and body.get("error") == "upstream_unreachable", "oversized upstream response (>8 MiB) is refused", body)

# 3. Fail-closed on unlisted routine & missing reason
code, body = call(base, "POST", f"/routines/{ROUTINE_DENIED}/pause", {"callerProfile": "architect", "reason": "test"})
check(code == 403 and body.get("error") == "routine_control_not_allowed", "unlisted routine fails closed (403)", body)
code, body = call(base, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "   "})
check(code == 400 and body.get("error") == "reason_required", "empty reason fails closed (400)", body)

# 4. Pause & resume preserve previously disabled trigger state and write intent+outcome audit lines
code, body = call(base, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "Incident containment"})
check(code == 200 and body["status"] == "paused" and body["triggersUpdated"] == 1 and body["audited"] is True,
      "pause disables only currently enabled schedule trigger and audits", body)
check(state_flags["trig_enabled"] is False and state_flags["trig_pre_disabled"] is False,
      "pre-disabled trigger remains untouched on pause", state_flags)
check(audit_f.is_file() and stat.S_IMODE(audit_f.stat().st_mode) == 0o600, "audit log mode is 0600")
lines = [json.loads(x) for x in audit_f.read_text().strip().splitlines()]
check(len(lines) == 2 and lines[0]["phase"] == "intent" and lines[1]["phase"] == "outcome" and lines[1]["outcome"] == "ok",
      "intent is logged before mutation and outcome after mutation", lines)

code, body = call(base, "POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "Verified recovery"})
check(code == 200 and body["status"] == "active" and body["triggersUpdated"] == 1
      and state_flags["trig_enabled"] is True and state_flags["trig_pre_disabled"] is False,
      "resume restores bridge-paused trigger without enabling pre-disabled trigger", (body, state_flags))

# 5. Partial trigger PATCH failure writes BOTH intent and partial_failure outcome & returns 502 partial_mutation_failed
state_flags["fail_trigger_patch"] = True
before_lines = len(audit_f.read_text().strip().splitlines())
code, body = call(base, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "partial failure test"})
state_flags["fail_trigger_patch"] = False
after_lines = [json.loads(x) for x in audit_f.read_text().strip().splitlines()]
check(code == 502 and body.get("error") == "partial_mutation_failed" and body.get("routinePatched") is True
      and body.get("triggersFailed") == 1 and len(after_lines) == before_lines + 2
      and after_lines[-2]["phase"] == "intent" and after_lines[-1]["outcome"] == "partial_failure",
      "partial trigger failure returns 502 partial_mutation_failed and records intent + partial_failure outcome", (code, body, after_lines[-2:]))

# 6. Concurrent pause/resume serialization on the same routine
state_flags["status"] = "active"
state_flags["trig_enabled"] = True
state_flags["patch_delay_s"] = 0.05
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
    f1 = pool.submit(call, base, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "concurrent 1"})
    f2 = pool.submit(call, base, "POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "concurrent 2"})
    r1, r2 = f1.result(), f2.result()
state_flags["patch_delay_s"] = 0.0
c_lines = [json.loads(x) for x in audit_f.read_text().strip().splitlines()[-4:]]
check(r1[0] == 200 and r2[0] == 200 and [x["phase"] for x in c_lines] == ["intent", "outcome", "intent", "outcome"],
      "concurrent routine controls serialize cleanly without interleaving intent/outcome", [x["phase"] for x in c_lines])
srv.shutdown()

# 6b. Restart recovery + full streaming beyond 8 MiB + post-restart pause does not mask prior paused triggers
state_flags["status"] = "active"
state_flags["trig_enabled"] = True
state_flags["trig_pre_disabled"] = False
restart_audit = t / "restart-audit.jsonl"
# Seed >8 MiB of valid padding lines so any 8 MiB read cap would truncate the later pause/resume outcomes.
with open(restart_audit, "wb") as fh:
    pad_line = b'{"phase":"note","pad":"' + (b"x" * 1000) + b'"}\n'
    fh.write(pad_line * 8500)
os.chmod(restart_audit, 0o600)
srvA, baseA = start_bridge(audit_log_path=restart_audit)
codeA, bodyA = call(baseA, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "pause before restart"})
srvA.shutdown()
# Restart fresh srvB, trigger another pause (no enabled triggers left) then resume: prior trigger MUST still recover!
srvB, baseB = start_bridge(audit_log_path=restart_audit)
codeB0, _ = call(baseB, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "second pause after restart"})
codeB, bodyB = call(baseB, "POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "resume after restart"})
srvB.shutdown()
check(codeA == 200 and codeB0 == 200 and codeB == 200 and bodyB["triggersUpdated"] == 1
      and state_flags["trig_enabled"] is True and state_flags["trig_pre_disabled"] is False,
      "resume after restart streams past 8 MiB and recovers bridge-paused trigger without masking or enabling pre-disabled trigger", (bodyA, bodyB, state_flags))

# 6c. Outcome audit write failure returns HTTP 500 with audited=False (never false-positive 200 audited=True)
orig_write = bridge._write_all_jsonl
def fail_on_outcome(fd, rec):
    if rec.get("phase") == "outcome":
        raise OSError("simulated_disk_full")
    return orig_write(fd, rec)
bridge._write_all_jsonl = fail_on_outcome
srvC, baseC = start_bridge(audit_log_path=restart_audit)
codeC, bodyC = call(baseC, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "outcome disk full"})
srvC.shutdown()
bridge._write_all_jsonl = orig_write
check(codeC == 500 and bodyC.get("error") == "audit_outcome_write_failed" and bodyC.get("audited") is False and bodyC.get("routinePatched") is True,
      "outcome write failure returns HTTP 500 audit_outcome_write_failed with audited=False", (codeC, bodyC))

# 6d. Oversized MATCHING outcome line (>64 KiB) is bounded/discarded (never enables TRIGGER_PRE_DISABLED)
# while valid later outcomes still replay; OSError on replay fails closed (500) before mutation.
big_audit = t / "big-line-audit.jsonl"
oversized_matching = json.dumps({
    "phase": "outcome",
    "action": "pause",
    "routine_id": ROUTINE_ALLOWED,
    "triggers_updated": [TRIGGER_PRE_DISABLED],
    "pad": "z" * 70000,
}).encode("utf-8") + b"\n"
with open(big_audit, "wb") as fh:
    fh.write(oversized_matching)
os.chmod(big_audit, 0o600)
state_flags["status"] = "active"
state_flags["trig_enabled"] = True
state_flags["trig_pre_disabled"] = False
srvD, baseD = start_bridge(audit_log_path=big_audit)
cD1, _ = call(baseD, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "after oversized line"})
cD2, bD2 = call(baseD, "POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "resume after oversized line"})
check(cD1 == 200 and cD2 == 200 and bD2["triggersUpdated"] == 1
      and state_flags["trig_enabled"] is True and state_flags["trig_pre_disabled"] is False,
      "oversized matching outcome (>64 KiB) is discarded (pre-disabled trigger stays off) while valid later outcomes replay", (cD1, cD2, bD2, state_flags))

orig_pread = os.pread
def fail_pread(fd, n, off):
    raise OSError("simulated_read_error")
os.pread = fail_pread
before_p = len(patches)
cD3, bD3 = call(baseD, "POST", f"/routines/{ROUTINE_ALLOWED}/resume", {"callerProfile": "ops", "reason": "replay io error"})
os.pread = orig_pread
srvD.shutdown()
check(cD3 == 500 and bD3.get("error") == "audit_log_read_failed" and len(patches) == before_p,
      "OSError during audit replay fails closed (500 audit_log_read_failed) before mutation", (cD3, bD3))

# 7. Empty agent_token_files fails closed (403) — never falls back to default orchestrator credential
s_notok, b_notok = start_bridge(agent_token_files=())
before_p = len(patches)
code, body = call(b_notok, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "no map"})
check(code == 403 and body.get("error") == "assignee_token_required" and len(patches) == before_p,
      "empty agent_token_files fails closed (403) without calling upstream PATCH", (code, body))
s_notok.shutdown()

# 8. Missing audit_log_path fails closed (500)
s_noaud, b_noaud = start_bridge(audit_log_path=None)
before_p = len(patches)
code, body = call(b_noaud, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": "no audit"})
check(code == 500 and body.get("error") == "audit_log_required" and len(patches) == before_p,
      "unset audit_log_path fails closed (500) before calling upstream PATCH", (code, body))
s_noaud.shutdown()

# 9. Audit path safety: symlink, ancestor symlink, FIFO, and hardlink all fail closed BEFORE mutation
evil_target = t / "keep.txt"
evil_target.write_text("untouched")
# 9a. leaf symlink
leaf_sym = t / "leaf-sym.jsonl"
leaf_sym.symlink_to(evil_target)
# 9b. ancestor symlink
real_sub = t / "real_sub"
real_sub.mkdir()
anc_sym = t / "anc_sym"
anc_sym.symlink_to(real_sub)
# 9c. FIFO
fifo_p = t / "audit.fifo"
os.mkfifo(fifo_p)
# 9d. hardlink (nlink == 2)
hl_a = t / "hl_a.jsonl"
hl_a.write_text("")
os.chmod(hl_a, 0o600)
hl_b = t / "hl_b.jsonl"
os.link(hl_a, hl_b)

for label, bad_path in [("leaf symlink", leaf_sym), ("ancestor symlink", anc_sym / "a.jsonl"), ("FIFO", fifo_p), ("hardlink", hl_b)]:
    s_bad, b_bad = start_bridge(audit_log_path=bad_path)
    before_p = len(patches)
    code, body = call(b_bad, "POST", f"/routines/{ROUTINE_ALLOWED}/pause", {"callerProfile": "architect", "reason": label})
    check(code == 500 and body.get("error") == "audit_log_unavailable" and len(patches) == before_p and evil_target.read_text() == "untouched",
          f"{label} audit_log_path fails closed (500) before mutation", (code, body))
    s_bad.shutdown()

mock_srv.shutdown()

# 10. Role defaults, argument_specs, ops_bridges validation, and Jinja2 rendering of host & container unit modes
defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
specs = yaml.safe_load((role / "meta/argument_specs.yml").read_text())["argument_specs"]["main"]["options"]
check(defaults["vps_app_host_paperclip_bridge_allowed_routine_controls"] == []
      and defaults["vps_app_host_paperclip_bridge_container"] == "",
      "routine controls and container-exec default empty/off")
check(all(k in specs for k in defaults if k.startswith("vps_app_host_paperclip_bridge_")),
      "every paperclip_bridge variable has an argument_spec")
tasks = yaml.safe_load((role / "tasks/ops_bridges.yml").read_text())
by = {x["name"]: x for x in tasks}
svc_state = str(by["Paperclip delegation bridge service enabled and running"]["ansible.builtin.systemd_service"]["state"])
check("vps_app_host_paperclip_bridge_unit is changed" in svc_state,
      "unit-only change triggers service restart in ops_bridges.yml", svc_state)
asserts = str(by["Check Paperclip delegation bridge settings when enabled"]["ansible.builtin.assert"]["that"])
check("vps_app_host_paperclip_bridge_container is match" in asserts
      and "/home/hermes/data/" in asserts
      and "vps_app_host_paperclip_bridge_config_path is not search" in asserts,
      "ops_bridges.yml validates container name, container paths, mounted config path, and blocks config traversal", asserts)
cfg_dir_when = [str(x).strip() for x in by["Paperclip delegation bridge config folder"].get("when", [])]
check(cfg_dir_when == [
          "vps_app_host_paperclip_bridge_enabled | bool",
          "vps_app_host_paperclip_bridge_container | default('') | length == 0",
      ],
      "config folder root:root chown when-clause matches exact two-element list", cfg_dir_when)

tmpl_src = (role / "templates/paperclip-delegation-bridge.service.j2").read_text()
if jinja2 is not None:
    tmpl = jinja2.Template(tmpl_src)
    host_unit = tmpl.render(
        vps_app_host_paperclip_bridge_container="",
        vps_app_host_paperclip_bridge_path="/home/hermes/data/scripts/paperclip-delegation-bridge.py",
        vps_app_host_paperclip_bridge_config_path="/etc/vps-apps/paperclip-delegation-bridge.json",
    )
    cont_unit = tmpl.render(
        vps_app_host_paperclip_bridge_container="hermes",
        vps_app_host_paperclip_bridge_container_script_path="/opt/data/scripts/paperclip-delegation-bridge.py",
        vps_app_host_paperclip_bridge_container_config_path="/opt/data/paperclip-delegation-bridge.json",
    )
    check("User=hermes" in host_unit and "docker exec" not in host_unit, "host-mode unit renders direct python3 service")
    check("docker exec -u hermes hermes /opt/hermes/.venv/bin/python3 -I /opt/data/scripts/paperclip-delegation-bridge.py --config /opt/data/paperclip-delegation-bridge.json" in cont_unit
          and "Restart=always" in cont_unit and "User=hermes" not in cont_unit,
          "container-mode unit renders docker exec with Restart=always")
else:
    check("docker exec -u hermes" in tmpl_src and "Restart=always" in tmpl_src, "systemd template includes container-exec branch")

print("PASS" if not fail else "FAILED")
sys.exit(fail)
P
