"""Unit tests for OPS-04 VPS operational bridges and context graph sync."""

from __future__ import annotations

import importlib.util
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
VPS_ROLE = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


paperclip_bridge = _load_module(
    "paperclip_delegation_bridge", VPS_ROLE / "files" / "paperclip-delegation-bridge.py"
)
rex_bridge = _load_module("rex_chat_bridge", VPS_ROLE / "files" / "rex-chat-bridge.py")
context_sync = _load_module(
    "sync_interoperable_context", VPS_ROLE / "files" / "sync-interoperable-context.py"
)


class PaperclipDelegationBridgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-paperclip-bridge-"))
        self.token_file = self.tmp / "orchestrator-token"
        self.token_file.write_text("ephemeral-test-bearer-value\n", encoding="utf-8")
        os.chmod(self.token_file, 0o600)

        self.received: list[dict[str, Any]] = []
        self.upstream_status = 201
        self.issue_company_id = "company-example-1"
        self.issue_assignee_id = "agent-1"
        self.issue_checkout_run_id: str | None = "22222222-2222-4222-8222-222222222222"
        received_ref = self.received
        test_case = self

        class MockPaperclip(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def _send_json(self, code: int, payload: Any) -> None:
                raw = json.dumps(payload).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def do_GET(self) -> None:
                received_ref.append(
                    {
                        "method": "GET",
                        "path": self.path,
                        "auth": self.headers.get("Authorization"),
                    }
                )
                if test_case.upstream_status == 302:
                    self.send_response(302)
                    self.send_header("Location", "http://127.0.0.1:9/exfiltrate")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if self.path.startswith("/api/companies/company-example-1/issues"):
                    self._send_json(
                        200,
                        [
                            {
                                "id": "11111111-1111-4111-8111-111111111111",
                                "identifier": "HUB-10",
                                "status": "blocked",
                                "title": "Watchdog blocked issue",
                                "assigneeAgentId": test_case.issue_assignee_id,
                                "updatedAt": "2026-12-16T12:00:00Z",
                                "parentId": None,
                                "internalSecret": "must-not-leak",
                            },
                            {
                                "id": "11111111-1111-4111-8111-111111111112",
                                "identifier": "HUB-11",
                                "status": "todo",
                                "title": "Second issue",
                                "assigneeAgentId": "agent-2",
                                "updatedAt": "2026-12-16T12:05:00Z",
                                "parentId": "11111111-1111-4111-8111-111111111111",
                                "internalSecret": "must-not-leak-2",
                            },
                        ],
                    )
                    return
                if self.path.endswith("/comments"):
                    self._send_json(
                        200,
                        [
                            {
                                "id": "comment-1",
                                "authorAgentId": test_case.issue_assignee_id,
                                "authorUserId": None,
                                "createdAt": "2026-12-16T12:01:00Z",
                                "body": "Initial sweep note",
                                "secretField": "never-expose",
                            }
                        ],
                    )
                    return
                if self.path.startswith("/api/issues/"):
                    issue_id = self.path.split("/api/issues/", 1)[1]
                    self._send_json(
                        200,
                        {
                            "id": issue_id,
                            "companyId": test_case.issue_company_id,
                            "identifier": "HUB-10",
                            "status": "in_progress",
                            "title": "Watchdog sweep",
                            "description": "Audit stalled subtrees",
                            "assigneeAgentId": test_case.issue_assignee_id,
                            "updatedAt": "2026-12-16T12:00:00Z",
                            "parentId": None,
                            "checkoutRunId": test_case.issue_checkout_run_id,
                            "internalSecret": "must-not-leak",
                        },
                    )
                    return
                self._send_json(404, {"error": "not_found"})

            def do_PATCH(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                received_ref.append(
                    {
                        "method": "PATCH",
                        "path": self.path,
                        "auth": self.headers.get("Authorization"),
                        "run_id": self.headers.get("X-Paperclip-Run-Id"),
                        "body": body,
                    }
                )
                if test_case.upstream_status == 302:
                    self.send_response(302)
                    self.send_header("Location", "http://127.0.0.1:9/exfiltrate")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if test_case.upstream_status >= 400:
                    self._send_json(test_case.upstream_status, {"detail": "secret-upstream-trace"})
                    return
                issue_id = self.path.split("/api/issues/", 1)[1]
                self._send_json(
                    200,
                    {
                        "id": issue_id,
                        "identifier": "HUB-10",
                        "status": body["status"],
                        "assigneeAgentId": test_case.issue_assignee_id,
                        "updatedAt": "2026-12-16T12:10:00Z",
                        "internalSecret": "must-not-leak",
                    },
                )

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                received_ref.append(
                    {
                        "method": "POST",
                        "path": self.path,
                        "auth": self.headers.get("Authorization"),
                        "body": body,
                    }
                )
                if test_case.upstream_status == 302:
                    self.send_response(302)
                    self.send_header("Location", "http://127.0.0.1:9/exfiltrate")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if test_case.upstream_status != 201:
                    raw = json.dumps({"detail": "secret-upstream-trace"}).encode("utf-8")
                    self.send_response(test_case.upstream_status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
                    return
                resp = json.dumps(
                    {
                        "id": "issue-001",
                        "identifier": "HUB-42",
                        "parentId": body["parentId"],
                        "projectId": body["projectId"],
                        "assigneeAgentId": body["assigneeAgentId"],
                        "status": "todo",
                        "internalSecret": "must-not-be-forwarded",
                    }
                ).encode("utf-8")
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(resp)))
                self.end_headers()
                self.wfile.write(resp)

        self.mock_api = ThreadingHTTPServer(("127.0.0.1", 0), MockPaperclip)
        self.mock_api_thread = threading.Thread(target=self.mock_api.serve_forever, daemon=True)
        self.mock_api_thread.start()
        self.api_url = f"http://127.0.0.1:{self.mock_api.server_address[1]}"

    def tearDown(self) -> None:
        self.mock_api.shutdown()
        self.mock_api.server_close()
        for child in sorted(self.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        self.tmp.rmdir()

    def _start_bridge(self, cfg: Any) -> tuple[ThreadingHTTPServer, str]:
        srv = paperclip_bridge.create_server(cfg)
        t = threading.Thread(target=srv.serve_forever, daemon=True)
        t.start()
        return srv, f"http://127.0.0.1:{srv.server_address[1]}"

    def test_refuses_non_loopback_bind_by_default(self) -> None:
        cfg_file = self.tmp / "bad.json"
        cfg_file.write_text(
            json.dumps(
                {
                    "api_url": self.api_url,
                    "company_id": "company-example-1",
                    "token_file": str(self.token_file),
                    "allowed_projects": ["proj-1"],
                    "allowed_agents": ["agent-1"],
                    "bind_host": "0.0.0.0",
                }
            ),
            encoding="utf-8",
        )
        with self.assertRaises(ValueError):
            paperclip_bridge.load_config(str(cfg_file), env={})

    def test_refuses_untrusted_upstream_api_host_and_redirects(self) -> None:
        cfg_file = self.tmp / "untrusted-upstream.json"
        cfg_file.write_text(
            json.dumps(
                {
                    "api_url": "http://untrusted.example.test:3100",
                    "company_id": "company-example-1",
                    "token_file": str(self.token_file),
                    "allowed_projects": ["proj-1"],
                    "allowed_agents": ["agent-1"],
                }
            ),
            encoding="utf-8",
        )
        with self.assertRaises(ValueError):
            paperclip_bridge.load_config(str(cfg_file), env={})

        self.upstream_status = 302
        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
        )
        srv, base = self._start_bridge(cfg)
        try:
            req = urllib.request.Request(
                f"{base}/delegate",
                data=json.dumps(
                    {
                        "parentId": "parent-99",
                        "projectId": "proj-1",
                        "assigneeAgentId": "agent-1",
                        "title": "Trigger redirect rejection",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(ctx.exception.code, 502)
            self.assertEqual(
                json.loads(ctx.exception.read().decode("utf-8")),
                {"error": "upstream_redirect_rejected", "status": 302},
            )
        finally:
            srv.shutdown()
            srv.server_close()

    def test_health_and_allowlisted_delegation_roundtrip(self) -> None:
        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
        )
        srv, base = self._start_bridge(cfg)
        try:
            with urllib.request.urlopen(f"{base}/health", timeout=5) as resp:
                health = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(health, {"allowed_agents": 1, "allowed_projects": 1, "status": "ok"})

            req = urllib.request.Request(
                f"{base}/delegate",
                data=json.dumps(
                    {
                        "parentId": "parent-99",
                        "projectId": "proj-1",
                        "assigneeAgentId": "agent-1",
                        "title": "Run verification slice",
                        "description": "Scoped test task",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=5) as resp:
                self.assertEqual(resp.status, 201)
                data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(data["identifier"], "HUB-42")
            self.assertNotIn("internalSecret", data)
            self.assertEqual(len(self.received), 1)
            self.assertEqual(self.received[0]["path"], "/api/companies/company-example-1/issues")
            self.assertEqual(self.received[0]["auth"], "Bearer ephemeral-test-bearer-value")
        finally:
            srv.shutdown()
            srv.server_close()

    def test_rejects_disallowed_agent_and_world_readable_token(self) -> None:
        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
        )
        srv, base = self._start_bridge(cfg)
        try:
            req = urllib.request.Request(
                f"{base}/delegate",
                data=json.dumps(
                    {
                        "parentId": "parent-99",
                        "projectId": "proj-1",
                        "assigneeAgentId": "agent-rogue",
                        "title": "Unauthorized",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(ctx.exception.code, 400)
            self.assertEqual(len(self.received), 0)

            os.chmod(self.token_file, 0o644)
            req_ok = urllib.request.Request(
                f"{base}/delegate",
                data=json.dumps(
                    {
                        "parentId": "parent-99",
                        "projectId": "proj-1",
                        "assigneeAgentId": "agent-1",
                        "title": "Should fail due to 0644 token file",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx2:
                urllib.request.urlopen(req_ok, timeout=5)
            self.assertEqual(ctx2.exception.code, 500)
            body = json.loads(ctx2.exception.read().decode("utf-8"))
            self.assertEqual(body, {"error": "credential_unavailable"})
        finally:
            srv.shutdown()
            srv.server_close()

    def test_upstream_error_does_not_leak_body(self) -> None:
        self.upstream_status = 500
        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
        )
        srv, base = self._start_bridge(cfg)
        try:
            req = urllib.request.Request(
                f"{base}/delegate",
                data=json.dumps(
                    {
                        "parentId": "parent-99",
                        "projectId": "proj-1",
                        "assigneeAgentId": "agent-1",
                        "title": "Trigger upstream error",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx:
                urllib.request.urlopen(req, timeout=5)
            self.assertEqual(ctx.exception.code, 500)
            raw = ctx.exception.read().decode("utf-8")
            self.assertNotIn("secret-upstream-trace", raw)
            self.assertEqual(json.loads(raw), {"error": "upstream_http_error", "status": 500})
        finally:
            srv.shutdown()
            srv.server_close()

    def test_list_and_get_issue_sanitize_fields_and_validate_inputs(self) -> None:
        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
        )
        srv, base = self._start_bridge(cfg)
        try:
            with urllib.request.urlopen(
                f"{base}/issues?status=blocked,in_progress,todo&limit=1", timeout=5
            ) as resp:
                self.assertEqual(resp.status, 200)
                listed = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(listed["count"], 1)
            self.assertEqual(
                set(listed["issues"][0].keys()),
                {"id", "identifier", "status", "title", "assigneeAgentId", "updatedAt", "parentId"},
            )
            self.assertNotIn("internalSecret", listed["issues"][0])

            # Invalid status filter and out-of-range limit must be rejected cleanly.
            for bad_url in (
                f"{base}/issues?status=bogus",
                f"{base}/issues?limit=0",
                f"{base}/issues?limit=500",
                f"{base}/issues?unknown=1",
                f"{base}/issues/not-a-uuid",
            ):
                with self.assertRaises(urllib.error.HTTPError) as ctx:
                    urllib.request.urlopen(bad_url, timeout=5)
                self.assertEqual(ctx.exception.code, 400)

            issue_uuid = "11111111-1111-4111-8111-111111111111"
            with urllib.request.urlopen(f"{base}/issues/{issue_uuid}", timeout=5) as resp:
                detail = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(detail["identifier"], "HUB-10")
            self.assertNotIn("internalSecret", detail)
            self.assertNotIn("checkoutRunId", detail)
            self.assertEqual(len(detail["comments"]), 1)
            self.assertNotIn("secretField", detail["comments"][0])

            # Cross-company issue must not be disclosed.
            self.issue_company_id = "other-company"
            with self.assertRaises(urllib.error.HTTPError) as ctx2:
                urllib.request.urlopen(f"{base}/issues/{issue_uuid}", timeout=5)
            self.assertEqual(ctx2.exception.code, 404)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_disposition_enforces_allowlist_per_agent_token_and_run_id(self) -> None:
        verifier_token = self.tmp / "verifier-token"
        verifier_token.write_text("ephemeral-verifier-bearer\n", encoding="utf-8")
        os.chmod(verifier_token, 0o600)

        cfg = paperclip_bridge.BridgeConfig(
            api_url=self.api_url,
            company_id="company-example-1",
            token_file=self.token_file,
            allowed_projects=frozenset({"proj-1"}),
            allowed_agents=frozenset({"agent-1"}),
            bind_host="127.0.0.1",
            bind_port=0,
            agent_token_files=(("agent-1", verifier_token),),
        )
        srv, base = self._start_bridge(cfg)
        issue_uuid = "11111111-1111-4111-8111-111111111111"
        active_run_id = "22222222-2222-4222-8222-222222222222"
        try:
            # Disallowed status, missing/invalid runId, and non-UUID IDs rejected before calling upstream.
            for url, body in (
                (f"{base}/issues/{issue_uuid}/disposition", {"status": "done"}),
                (f"{base}/issues/{issue_uuid}/disposition", {"status": "cancelled", "runId": active_run_id}),
                (f"{base}/issues/{issue_uuid}/disposition", {"status": "todo", "runId": active_run_id}),
                (f"{base}/issues/not-a-uuid/disposition", {"status": "done", "runId": active_run_id}),
                (f"{base}/issues/{issue_uuid}/disposition", {"status": "done", "comment": 123, "runId": active_run_id}),
                (f"{base}/issues/{issue_uuid}/disposition", {"status": "done", "runId": "bad-run"}),
            ):
                req = urllib.request.Request(
                    url,
                    data=json.dumps(body).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with self.assertRaises(urllib.error.HTTPError) as ctx:
                    urllib.request.urlopen(req, timeout=5)
                self.assertEqual(ctx.exception.code, 400)
            self.assertEqual(len(self.received), 0)

            # Explicit matching runId succeeds; mismatched valid UUID runId is rejected with 409.
            mismatch_req = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps(
                    {
                        "status": "done",
                        "runId": "33333333-3333-4333-8333-333333333333",
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx_mismatch:
                urllib.request.urlopen(mismatch_req, timeout=5)
            self.assertEqual(ctx_mismatch.exception.code, 409)
            self.assertEqual(
                json.loads(ctx_mismatch.exception.read().decode("utf-8")),
                {"error": "run_id_mismatch"},
            )
            self.assertEqual([r for r in self.received if r.get("method") == "PATCH"], [])

            # Unmapped assignee is rejected with 403 and zero upstream PATCH calls.
            self.issue_assignee_id = "agent-unmapped"
            unmapped_req = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps({"status": "done", "runId": active_run_id}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx_unmapped:
                urllib.request.urlopen(unmapped_req, timeout=5)
            self.assertEqual(ctx_unmapped.exception.code, 403)
            self.assertEqual(
                json.loads(ctx_unmapped.exception.read().decode("utf-8")),
                {"error": "assignee_not_allowed"},
            )
            self.assertEqual([r for r in self.received if r.get("method") == "PATCH"], [])
            self.issue_assignee_id = "agent-1"

            # Cross-company issue is rejected with 404 and zero upstream PATCH calls.
            self.issue_company_id = "other-company"
            cross_req = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps({"status": "done", "runId": active_run_id}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx_cross:
                urllib.request.urlopen(cross_req, timeout=5)
            self.assertEqual(ctx_cross.exception.code, 404)
            self.assertEqual([r for r in self.received if r.get("method") == "PATCH"], [])
            self.issue_company_id = "company-example-1"

            # Issue without active checkoutRunId fails closed with 409.
            self.issue_checkout_run_id = None
            no_checkout_req = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps({"status": "done", "runId": active_run_id}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx_no_checkout:
                urllib.request.urlopen(no_checkout_req, timeout=5)
            self.assertEqual(ctx_no_checkout.exception.code, 409)
            self.assertEqual(
                json.loads(ctx_no_checkout.exception.read().decode("utf-8")),
                {"error": "issue_not_checked_out"},
            )
            self.assertEqual([r for r in self.received if r.get("method") == "PATCH"], [])
            self.issue_checkout_run_id = active_run_id

            # Valid disposition with matching runId selects agent_token_files[agent-1] and bounds comment.
            long_comment = "A" * 9000
            req = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps(
                    {
                        "status": "done",
                        "comment": long_comment,
                        "runId": active_run_id,
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=5) as resp:
                self.assertEqual(resp.status, 200)
                data = json.loads(resp.read().decode("utf-8"))
            self.assertEqual(data["status"], "done")
            self.assertTrue(data["commentPosted"])
            self.assertNotIn("internalSecret", data)
            patch_calls = [r for r in self.received if r.get("method") == "PATCH"]
            self.assertEqual(len(patch_calls), 1)
            self.assertEqual(patch_calls[0]["auth"], "Bearer ephemeral-verifier-bearer")
            self.assertEqual(patch_calls[0]["run_id"], active_run_id)
            self.assertEqual(len(patch_calls[0]["body"]["comment"]), paperclip_bridge.MAX_COMMENT_CHARS)

            # Group-readable per-agent token file fails closed with 500 credential_unavailable.
            os.chmod(verifier_token, 0o640)
            req2 = urllib.request.Request(
                f"{base}/issues/{issue_uuid}/disposition",
                data=json.dumps({"status": "in_review", "runId": active_run_id}).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(urllib.error.HTTPError) as ctx2:
                urllib.request.urlopen(req2, timeout=5)
            self.assertEqual(ctx2.exception.code, 500)
            self.assertEqual(json.loads(ctx2.exception.read().decode("utf-8")), {"error": "credential_unavailable"})
        finally:
            srv.shutdown()
            srv.server_close()


class RexChatBridgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-rex-bridge-"))
        self.log_file = self.tmp / "rex.log"
        self.docker_shim = self.tmp / "docker-shim.py"
        self.rex_shim = self.tmp / "rex-shim.py"

        self.docker_shim.write_text(
            "#!/usr/bin/env python3\n"
            "import json, sys\n"
            "args = sys.argv[1:]\n"
            "if 'send' in args:\n"
            "    msg = args[args.index('--message') + 1]\n"
            "    print(json.dumps({'payload': {'result': {'eventId': '$evt-123', 'body': msg}}}))\n"
            "elif 'read' in args:\n"
            "    room = args[args.index('--target') + 1]\n"
            "    print(json.dumps({'payload': {'roomId': room, 'messages': [\n"
            "        {'eventId': '$evt-123', 'sender': '@bot:example.test', 'body': 'nonce=abc12345 host=vps-test'}\n"
            "    ]}}))\n"
            "else:\n"
            "    sys.exit(2)\n",
            encoding="utf-8",
        )
        self.rex_shim.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            f"with open({str(self.log_file)!r}, 'a', encoding='utf-8') as fh:\n"
            "    fh.write(json.dumps(sys.argv[1:]) + '\\n')\n",
            encoding="utf-8",
        )
        os.chmod(self.docker_shim, 0o755)
        os.chmod(self.rex_shim, 0o755)

    def tearDown(self) -> None:
        for child in sorted(self.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        self.tmp.rmdir()

    def test_roundtrip_cli_uses_parameterized_host(self) -> None:
        proc = subprocess.run(
            [
                sys.executable,
                "-I",
                str(VPS_ROLE / "files" / "rex-chat-bridge.py"),
                "--host",
                "vps-test",
                "--container",
                "openclaw",
                "--docker-bin",
                str(self.docker_shim),
                "--rex-bin",
                str(self.rex_shim),
                "roundtrip",
                "--room",
                "!room:example.test",
                "--nonce",
                "abc12345",
                "--session",
                "sess-1",
                "--watcher-block",
                "blk-2",
                "--source-block",
                "blk-1",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        out = json.loads(proc.stdout)
        self.assertTrue(out["nonce_verified_both_surfaces"])
        self.assertEqual(out["host"], "vps-test")
        self.assertIn("host=vps-test", out["outbound_rex_to_matrix"]["body"])
        rex_calls = [json.loads(ln) for ln in self.log_file.read_text(encoding="utf-8").splitlines()]
        self.assertEqual(len(rex_calls), 2)
        self.assertEqual(rex_calls[0][:5], ["send", "-s", "sess-1", "-b", "blk-2"])
        self.assertEqual(rex_calls[1], ["send-key", "-s", "sess-1", "-b", "blk-2", "enter"])

    def test_rejects_invalid_container_name(self) -> None:
        with self.assertRaises(ValueError):
            rex_bridge.send_matrix_from_rex(
                "!room:example.test",
                "nonce-1",
                "s1",
                "b1",
                host_label="vps-test",
                container="openclaw; rm -rf /",
            )


class InteroperableContextSyncTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-context-sync-"))

    def tearDown(self) -> None:
        for child in sorted(self.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        self.tmp.rmdir()

    def test_unifies_all_four_stores_and_redacts_credentials(self) -> None:
        out_dir = self.tmp / "out"
        nb_root = self.tmp / "notebook"
        hermes_dir = self.tmp / "hermes"
        openclaw_dir = self.tmp / "openclaw"
        sync_copy = self.tmp / "sync-copy"

        # 1. agent-notebook (allowed + forbidden)
        atomic_dir = nb_root / "01-notes" / "01a-atomic"
        atomic_dir.mkdir(parents=True)
        (atomic_dir / "note-1.md").write_text(
            "---\nid: 202612160001\ntitle: Zero Snowflake Architecture\nstatus: active\nsupersedes: 202612010001\n---\n"
            "# Zero Snowflake Architecture\n*Decision state:* **accepted**\nLinks [[202612010001]]\n",
            encoding="utf-8",
        )
        forbidden_dir = nb_root / "01-notes" / "01t-tasks"
        forbidden_dir.mkdir(parents=True)
        (forbidden_dir / "secret-task.md").write_text("# Frozen runtime task should be skipped\n", encoding="utf-8")

        # 2. hermes (profile + holographic + grounded recall + sqlite)
        holo_dir = hermes_dir / "profiles" / "ops" / "plugins" / "holographic"
        holo_dir.mkdir(parents=True)
        (holo_dir / "plugin.yaml").write_text("name: holographic\n", encoding="utf-8")
        recall_dir = hermes_dir / "state" / "grounded-recall"
        recall_dir.mkdir(parents=True)
        (recall_dir / "default.jsonl").write_text(
            json.dumps({"sha": "abc123", "notes": ["01-notes/01a-atomic/note-1.md"], "ms": 12}) + "\n",
            encoding="utf-8",
        )
        with sqlite3.connect(hermes_dir / "kanban.db") as conn:
            conn.execute("CREATE TABLE tasks (id TEXT, title TEXT, status TEXT, priority TEXT)")
            conn.execute("INSERT INTO tasks VALUES ('t1', 'Check DR drill', 'open', 'high')")

        # 3. openclaw (knowledge store rev 2 + wiki)
        oc_store = openclaw_dir / "knowledge" / "stores" / "store-1"
        oc_store.mkdir(parents=True)
        (oc_store / "rec.md").write_text(
            "---\nid: rec-1\nkind: claim\ntitle: Verified backup policy\nrevision: 2\n---\nBody\n",
            encoding="utf-8",
        )
        oc_wiki = openclaw_dir / "wiki"
        oc_wiki.mkdir(parents=True)
        (oc_wiki / "overview.md").write_text("# Platform Overview\n", encoding="utf-8")

        # 4. c1-facts-db outbound snapshot (including credential that must be redacted)
        c1_snap = out_dir / "sources" / "c1-facts-db-snapshot.json"
        c1_snap.parent.mkdir(parents=True)
        c1_snap.write_text(
            json.dumps(
                {
                    "schema": "c1-facts-db/v1",
                    "boundary": "D-0046-rule-3-lab-blind-outbound-snapshot",
                    "entities": [{"id": "svc:hub-mcp", "kind": "svc", "label": "hub-mcp"}],
                    "facts": [
                        {
                            "id": "f1",
                            "subject": "svc:hub-mcp",
                            "predicate": "runs_on",
                            "object": "cluster:c1",
                        },
                        {
                            "id": "f2",
                            "subject": "svc:hub-mcp",
                            "predicate": "leaked",
                            "object": "ghp_1234567890abcdef1234567890abcdef",
                        },
                    ],
                }
            ),
            encoding="utf-8",
        )

        cfg = context_sync.SyncConfig(
            host_label="vps-example-01",
            out_dir=out_dir,
            notebook_root=nb_root,
            c1_snapshot_path=c1_snap,
            hermes_data_dir=hermes_dir,
            openclaw_data_dir=openclaw_dir,
            skip_paperclip_db=True,
            sync_targets=(context_sync.SyncTarget(path=sync_copy),),
        )
        bundle = context_sync.sync_context(cfg)

        self.assertEqual(
            bundle["stores_connected"],
            ["agent-notebook", "c1-facts-db", "hermes", "openclaw"],
        )
        self.assertEqual(bundle["agent_notebook_files_scanned"], 1)
        self.assertTrue(any(e["id"] == "host:vps-example-01" for e in bundle["entities"]))
        self.assertFalse(any("ghp_" in json.dumps(c) for c in bundle["claims"]))
        self.assertGreaterEqual(bundle["counts"]["supersessions"], 2)
        self.assertTrue((sync_copy / "interoperable-context.json").is_file())
        self.assertTrue((sync_copy / "summary.json").is_file())
        self.assertTrue((sync_copy / "INTEROPERABLE_CONTEXT.md").is_file())


class VpsRoleHygieneTests(unittest.TestCase):
    def test_new_bridge_scripts_contain_no_private_hostnames_or_ips(self) -> None:
        private_ip_re = re.compile(r"\b(?:10\.\d+\.\d+\.\d+|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+|192\.168\.\d+\.\d+)\b")
        uuid_re = re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", re.I)
        files = [
            VPS_ROLE / "files" / "paperclip-delegation-bridge.py",
            VPS_ROLE / "files" / "paperclip-bridge-SKILL.md",
            VPS_ROLE / "files" / "rex-chat-bridge.py",
            VPS_ROLE / "files" / "sync-interoperable-context.py",
            VPS_ROLE / "tasks" / "ops_bridges.yml",
            VPS_ROLE / "templates" / "interoperable-context-sync.service.j2",
            VPS_ROLE / "templates" / "interoperable-context-sync.timer.j2",
            VPS_ROLE / "templates" / "paperclip-delegation-bridge.service.j2",
            VPS_ROLE / "templates" / "paperclip-delegation-bridge.json.j2",
        ]
        for path in files:
            text = path.read_text(encoding="utf-8")
            self.assertIsNone(private_ip_re.search(text), f"hardcoded private IP in {path}")
            self.assertIsNone(uuid_re.search(text), f"hardcoded UUID in {path}")
            self.assertNotIn(".ts.net", text, f"hardcoded tailnet FQDN in {path}")

        compose_text = (REPO_ROOT / "hosts" / "vps-apps" / "compose.yaml").read_text(encoding="utf-8")
        self.assertIn('OMNIROUTE_DISABLE_LOCAL_HEALTHCHECK: "true"', compose_text)


if __name__ == "__main__":
    unittest.main()
