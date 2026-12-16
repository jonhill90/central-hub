#!/usr/bin/env python3
"""Unit tests for OPS-02 Unified Budget & Quota Kill-Switch Watcher.

Compatible with both pytest and python3 -m unittest (strict Python 3 stdlib).
"""

from __future__ import annotations

import http.server
import importlib.util
import json
import os
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
WATCHER_PATH = REPO_ROOT / "hosts/ansible/roles/agent_box/files/budget-quota-watcher.py"
SERVICE_TPL = REPO_ROOT / "hosts/ansible/roles/agent_box/templates/budget-quota-watcher.service.j2"
TIMER_TPL = REPO_ROOT / "hosts/ansible/roles/agent_box/templates/budget-quota-watcher.timer.j2"


def load_watcher_module():
    spec = importlib.util.spec_from_file_location("budget_quota_watcher", WATCHER_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["budget_quota_watcher"] = mod
    spec.loader.exec_module(mod)
    return mod


watcher = load_watcher_module()


class _MockServerState:
    def __init__(self) -> None:
        self.key_status = 200
        self.key_payload: dict = {
            "data": {
                "label": "sk-or-v1-741...439",
                "usage": 0.0,
                "usage_monthly": 0.0,
                "limit": 5.0,
                "limit_remaining": 5.0,
                "limit_reset": "monthly",
                "is_free_tier": False,
            }
        }
        self.webhook_status = 200
        self.seen_auth_headers: list[str] = []
        self.webhook_posts: list[dict] = []


def start_mock_http_server(state: _MockServerState):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/api/v1/key":
                state.seen_auth_headers.append(self.headers.get("Authorization", ""))
                body = json.dumps(state.key_payload).encode("utf-8")
                self.send_response(state.key_status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            self.send_response(404)
            self.end_headers()

        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            try:
                parsed = json.loads(raw.decode("utf-8"))
            except json.JSONDecodeError:
                parsed = {"raw": raw.decode("utf-8", errors="replace")}
            state.webhook_posts.append(parsed)
            self.send_response(state.webhook_status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"ok":true}')

    class ReusableTCPServer(socketserver.TCPServer):
        allow_reuse_address = True

    server = ReusableTCPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, port


def run_cli(args: list[str], *, stdin_text: str | None = None, env_extra: dict[str, str] | None = None):
    env = os.environ.copy()
    env.pop("OPENROUTER_API_KEY", None)
    env.pop("BUDGET_ALERT_WEBHOOK_URL", None)
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        [sys.executable, str(WATCHER_PATH), *args],
        input=stdin_text,
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


class TestBudgetQuotaWatcher(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _write_json(self, name: str, obj: object) -> Path:
        path = self.tmp_path / name
        path.write_text(json.dumps(obj), encoding="utf-8")
        return path

    def test_thresholds_0_50_80_90_percent(self) -> None:
        cases = [
            (0.0, "OK", "none", 0, False),
            (2.49, "OK", "none", 0, False),
            (2.50, "WARN", "notify_alerts", 0, False),
            (4.00, "HIGH", "notify_alerts_high", 0, False),
            (4.50, "KILL_SWITCH", "auto_pause_and_alert", 2, True),
            (5.25, "KILL_SWITCH", "auto_pause_and_alert", 2, True),
        ]
        for idx, (used, expected_status, expected_action, expected_rc, expect_sentinel) in enumerate(cases):
            with self.subTest(used=used, expected_status=expected_status):
                or_receipt = self._write_json(
                    f"or_{idx}.json",
                    {
                        "data": {
                            "label": "sk-or-v1-741...439",
                            "usage_monthly": used,
                            "limit": 5.0,
                            "limit_remaining": max(0.0, 5.0 - used),
                            "limit_reset": "monthly",
                        }
                    },
                )
                sentinel = self.tmp_path / f"sentinel_{idx}.json"
                proc = run_cli(
                    [
                        "--openrouter-receipt",
                        str(or_receipt),
                        "--sentinel-file",
                        str(sentinel),
                    ]
                )
                self.assertEqual(proc.returncode, expected_rc, proc.stderr)
                report = json.loads(proc.stdout)
                self.assertEqual(report["overall_status"], expected_status)
                self.assertEqual(report["overall_action"], expected_action)
                self.assertEqual(report["sentinel_written"], expect_sentinel)
                self.assertEqual(sentinel.exists(), expect_sentinel)
                if expect_sentinel:
                    sdoc = json.loads(sentinel.read_text(encoding="utf-8"))
                    self.assertTrue(sdoc["paused"])
                    self.assertEqual(sdoc["status"], "KILL_SWITCH")
                    self.assertEqual(sdoc["alert_channel"], "#alerts")
                    self.assertIn("openrouter_monthly", sdoc["triggered_sources"])

    def test_live_http_probe_webhook_and_zero_secret_leak(self) -> None:
        state = _MockServerState()
        state.key_payload["data"]["usage_monthly"] = 4.6
        state.key_payload["data"]["limit_remaining"] = 0.4
        # Unmasked label should be scrubbed to "masked"
        state.key_payload["data"]["label"] = "raw-unmasked-secret-label-value"
        server, port = start_mock_http_server(state)
        try:
            sentinel = self.tmp_path / "pause.json"
            fake_key = "sk-or-v1-syntheticsecretkey99887766554433221100"
            webhook_url = f"http://127.0.0.1:{port}/hooks/secret-webhook-token-xyz"
            proc = run_cli(
                [
                    "--openrouter-api-base",
                    f"http://127.0.0.1:{port}/api/v1",
                    "--openrouter-key-stdin",
                    "--sentinel-file",
                    str(sentinel),
                    "--alert-webhook-url",
                    webhook_url,
                    "--allow-loopback-http",
                ],
                stdin_text=fake_key + "\n",
            )
            self.assertEqual(proc.returncode, 2)
            self.assertEqual(state.seen_auth_headers, [f"Bearer {fake_key}"])
            self.assertEqual(len(state.webhook_posts), 1)
            self.assertEqual(state.webhook_posts[0]["channel"], "#alerts")
            self.assertEqual(state.webhook_posts[0]["severity"], "KILL_SWITCH")

            # Verify zero secret/key/webhook-URL leakage anywhere in stdout, stderr, sentinel, or webhook payload
            sentinel_text = sentinel.read_text(encoding="utf-8")
            webhook_text = json.dumps(state.webhook_posts[0])
            for blob in (proc.stdout, proc.stderr, sentinel_text, webhook_text):
                self.assertNotIn(fake_key, blob)
                self.assertNotIn("syntheticsecretkey", blob)
                self.assertNotIn("secret-webhook-token-xyz", blob)
                self.assertNotIn("raw-unmasked-secret-label-value", blob)

            report = json.loads(proc.stdout)
            self.assertEqual(report["overall_status"], "KILL_SWITCH")
            self.assertTrue(report["webhook_dispatched"])
            self.assertEqual(report["webhook_http_status"], 200)
            self.assertEqual(report["meters"][0]["metadata"]["label_masked"], "masked")
        finally:
            server.shutdown()
            server.server_close()

    def test_gcp_and_colab_meters_combined(self) -> None:
        gcp = self._write_json(
            "gcp.json",
            {
                "portfolio_budget_model": {
                    "ultra_monthly_allowance_usd": 40.0,
                    "modeled_portfolio_monthly_usd": 20.0,  # 50% -> WARN
                    "credit_pool_usd": 340.0,
                    "modeled_portfolio_annual_usd": 80.4,  # 23.6% -> OK
                }
            },
        )
        colab_log = self.tmp_path / "colab.jsonl"
        colab_log.write_text(
            "\n".join(
                [
                    json.dumps({"timestamp": "2026-11-28T12:00:00Z", "minutes": 500}),
                    json.dumps({"timestamp": "2026-12-01T12:00:00Z", "minutes": 420}),
                    json.dumps({"timestamp": "2026-12-15T12:00:00Z", "duration_minutes": 400}),
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        proc = run_cli(
            [
                "--gcp-receipt",
                str(gcp),
                "--colab-log",
                str(colab_log),
                "--month",
                "2026-12",
            ]
        )
        self.assertEqual(proc.returncode, 0)
        report = json.loads(proc.stdout)
        # Colab is 820 / 1000 = 82% -> HIGH; GCP Ultra = 50% -> WARN; GCP Credit = 23.65% -> OK
        self.assertEqual(report["overall_status"], "HIGH")
        by_id = {m["source_id"]: m for m in report["meters"]}
        self.assertEqual(by_id["gcp_ultra_monthly"]["status"], "WARN")
        self.assertEqual(by_id["gcp_credit_pool"]["status"], "OK")
        self.assertEqual(by_id["colab_monthly_minutes"]["status"], "HIGH")
        self.assertAlmostEqual(by_id["colab_monthly_minutes"]["used"], 820.0)
        self.assertEqual(by_id["colab_monthly_minutes"]["metadata"]["records_counted"], 2)

    def test_gcp_credit_pool_kill_switch_at_90_pct(self) -> None:
        gcp = self._write_json(
            "gcp_kill.json",
            {
                "ultra_monthly_spend_usd": 5.0,
                "ultra_monthly_limit_usd": 40.0,
                "credit_pool_spend_usd": 306.0,  # 306 / 340 = 90.0%
                "credit_pool_limit_usd": 340.0,
            },
        )
        sentinel = self.tmp_path / "gcp_sentinel.json"
        proc = run_cli(["--gcp-receipt", str(gcp), "--sentinel-file", str(sentinel)])
        self.assertEqual(proc.returncode, 2)
        report = json.loads(proc.stdout)
        self.assertEqual(report["overall_status"], "KILL_SWITCH")
        self.assertIn("gcp_credit_pool", report["triggered_sources"])
        self.assertTrue(sentinel.exists())

    def test_fail_closed_on_openrouter_http_500_and_missing_files(self) -> None:
        state = _MockServerState()
        state.key_status = 500
        server, port = start_mock_http_server(state)
        try:
            key_file = self.tmp_path / "or.key"
            key_file.write_text("sk-or-v1-failclosedtestkey1122334455667788\n", encoding="utf-8")
            sentinel = self.tmp_path / "fail_closed_sentinel.json"
            proc = run_cli(
                [
                    "--openrouter-api-base",
                    f"http://127.0.0.1:{port}/api/v1",
                    "--openrouter-key-file",
                    str(key_file),
                    "--sentinel-file",
                    str(sentinel),
                    "--allow-loopback-http",
                ]
            )
            self.assertEqual(proc.returncode, 3)
            self.assertNotIn("failclosedtestkey", proc.stdout)
            self.assertNotIn("failclosedtestkey", proc.stderr)
            report = json.loads(proc.stdout)
            self.assertEqual(report["overall_status"], "FAIL_CLOSED_ERROR")
            self.assertEqual(report["meters"][0]["error_code"], "openrouter_http_500")
            self.assertTrue(sentinel.exists())
        finally:
            server.shutdown()
            server.server_close()

    def test_fail_closed_on_corrupt_colab_jsonl_and_no_sources(self) -> None:
        bad_colab = self.tmp_path / "bad_colab.jsonl"
        bad_colab.write_text('{"minutes": 10}\nnot-json\n', encoding="utf-8")
        proc = run_cli(["--colab-log", str(bad_colab)])
        self.assertEqual(proc.returncode, 3)
        report = json.loads(proc.stdout)
        self.assertEqual(report["overall_status"], "FAIL_CLOSED_ERROR")
        self.assertEqual(report["meters"][0]["error_code"], "colab_invalid_jsonl_line")

        # Zero sources configured also fails closed
        proc_empty = run_cli([])
        self.assertEqual(proc_empty.returncode, 3)
        rep_empty = json.loads(proc_empty.stdout)
        self.assertEqual(rep_empty["overall_status"], "FAIL_CLOSED_ERROR")
        self.assertEqual(rep_empty["meters"][0]["error_code"], "no_budget_sources_configured")

    def test_rejects_insecure_non_loopback_http_api_base(self) -> None:
        key_file = self.tmp_path / "k.txt"
        key_file.write_text("sk-or-v1-testkey00112233445566778899\n", encoding="utf-8")
        proc = run_cli(
            [
                "--openrouter-api-base",
                "http://api.example.test/api/v1",
                "--openrouter-key-file",
                str(key_file),
            ]
        )
        self.assertEqual(proc.returncode, 3)
        report = json.loads(proc.stdout)
        self.assertEqual(report["overall_status"], "FAIL_CLOSED_ERROR")
        self.assertEqual(report["meters"][0]["error_code"], "insecure_url_scheme")
        self.assertNotIn("testkey00112233", proc.stdout)

    def test_dry_run_and_sentinel_clear_on_ok(self) -> None:
        kill_receipt = self._write_json(
            "or_kill.json",
            {"data": {"label": "sk-or-v1-741...439", "usage_monthly": 4.9, "limit": 5.0}},
        )
        sentinel = self.tmp_path / "dry_sentinel.json"
        proc_dry = run_cli(
            ["--openrouter-receipt", str(kill_receipt), "--sentinel-file", str(sentinel), "--dry-run"]
        )
        self.assertEqual(proc_dry.returncode, 2)
        self.assertFalse(sentinel.exists())

        # Write real sentinel, then verify OK without --clear-sentinel-on-ok keeps it active
        proc_real = run_cli(["--openrouter-receipt", str(kill_receipt), "--sentinel-file", str(sentinel)])
        self.assertEqual(proc_real.returncode, 2)
        self.assertTrue(sentinel.exists())

        ok_receipt = self._write_json(
            "or_ok.json",
            {"data": {"label": "sk-or-v1-741...439", "usage_monthly": 0.1, "limit": 5.0}},
        )
        proc_keep = run_cli(["--openrouter-receipt", str(ok_receipt), "--sentinel-file", str(sentinel)])
        self.assertEqual(proc_keep.returncode, 0)
        self.assertTrue(sentinel.exists())
        self.assertTrue(json.loads(proc_keep.stdout)["sentinel_active"])

        proc_clear = run_cli(
            [
                "--openrouter-receipt",
                str(ok_receipt),
                "--sentinel-file",
                str(sentinel),
                "--clear-sentinel-on-ok",
            ]
        )
        self.assertEqual(proc_clear.returncode, 0)
        self.assertFalse(sentinel.exists())
        self.assertTrue(json.loads(proc_clear.stdout)["sentinel_cleared"])

    def test_openrouter_limit_remaining_crosscheck_and_stricter_cap(self) -> None:
        # API reports usage=0.5 but limit=5.0 and limit_remaining=0.25 -> derived_used=4.75 (95% KILL_SWITCH)
        receipt = self._write_json(
            "or_skew.json",
            {
                "data": {
                    "label": "sk-or-v1-741...439",
                    "usage": 0.5,
                    "limit": 5.0,
                    "limit_remaining": 0.25,
                    "limit_reset": "monthly",
                }
            },
        )
        proc = run_cli(["--openrouter-receipt", str(receipt), "--dry-run"])
        self.assertEqual(proc.returncode, 2)
        rep = json.loads(proc.stdout)
        self.assertEqual(rep["overall_status"], "KILL_SWITCH")
        self.assertAlmostEqual(rep["meters"][0]["used"], 4.75)

    def test_systemd_templates_valid_and_public_repo_clean(self) -> None:
        svc = SERVICE_TPL.read_text(encoding="utf-8")
        tmr = TIMER_TPL.read_text(encoding="utf-8")
        self.assertIn("[Service]", svc)
        self.assertIn("budget-quota-watcher.py", svc)
        self.assertIn("NoNewPrivileges=yes", svc)
        self.assertIn("[Timer]", tmr)
        self.assertIn("Persistent=true", tmr)
        for text in (svc, tmr):
            self.assertNotIn(".ts.net", text)
            self.assertNotIn("100.101.", text)
            self.assertNotIn("10.1.", text)

    def test_sanitizes_untrusted_limit_reset_and_writes_sentinel_on_top_level_error(self) -> None:
        receipt = self._write_json(
            "or_weird_reset.json",
            {
                "data": {
                    "label": "sk-or-v1-741...439",
                    "usage_monthly": 0.1,
                    "limit": 5.0,
                    "limit_reset": "secret-leak-injected-string",
                }
            },
        )
        proc = run_cli(["--openrouter-receipt", str(receipt)])
        self.assertEqual(proc.returncode, 0)
        self.assertNotIn("secret-leak-injected-string", proc.stdout)
        rep = json.loads(proc.stdout)
        self.assertEqual(rep["meters"][0]["metadata"]["limit_reset"], "unknown")

        # Invalid alert channel fails closed AND writes auto-pause sentinel
        sentinel_bad_ch = self.tmp_path / "bad_channel_sentinel.json"
        proc_bad_ch = run_cli(
            [
                "--openrouter-receipt",
                str(receipt),
                "--alert-channel",
                "bad channel with secret token\nnewline",
                "--sentinel-file",
                str(sentinel_bad_ch),
            ]
        )
        self.assertEqual(proc_bad_ch.returncode, 3)
        self.assertNotIn("bad channel with secret token", proc_bad_ch.stdout)
        self.assertTrue(sentinel_bad_ch.exists())
        rep_bad_ch = json.loads(proc_bad_ch.stdout)
        self.assertEqual(rep_bad_ch["error_code"], "invalid_alert_channel")
        self.assertTrue(rep_bad_ch["sentinel_written"])

        # Top-level threshold validation error also writes sentinel
        sentinel_bad_th = self.tmp_path / "bad_thresh_sentinel.json"
        proc_bad_th = run_cli(
            [
                "--openrouter-receipt",
                str(receipt),
                "--warn-pct",
                "95",
                "--high-pct",
                "80",
                "--kill-pct",
                "90",
                "--sentinel-file",
                str(sentinel_bad_th),
            ]
        )
        self.assertEqual(proc_bad_th.returncode, 3)
        self.assertTrue(sentinel_bad_th.exists())
        self.assertEqual(json.loads(proc_bad_th.stdout)["error_code"], "invalid_threshold_order")


if __name__ == "__main__":
    unittest.main()
