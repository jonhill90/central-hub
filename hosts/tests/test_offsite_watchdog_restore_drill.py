"""Unit tests for OPS-01 off-site dead-man's-switch watchdog and monthly restic restore drill."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
AGENT_BOX_ROLE = REPO_ROOT / "hosts" / "ansible" / "roles" / "agent_box"
SCRIPT_PATH = AGENT_BOX_ROLE / "files" / "offsite-watchdog-restore-drill.py"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


dr_mod = _load_module("offsite_watchdog_restore_drill", SCRIPT_PATH)


class OffsiteWatchdogTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-offsite-watchdog-"))
        self.health_status = 200
        self.discord_messages: list[dict[str, Any]] = []
        self.matrix_messages: list[dict[str, Any]] = []
        test_case = self

        class MockEndpoints(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_GET(self) -> None:
                if self.path == "/health":
                    body = b'{"status":"ok"}'
                    self.send_response(test_case.health_status)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                self.send_response(404)
                self.end_headers()

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(length).decode("utf-8"))
                test_case.discord_messages.append({"path": self.path, "body": payload})
                self.send_response(204)
                self.end_headers()

            def do_PUT(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                payload = json.loads(self.rfile.read(length).decode("utf-8"))
                test_case.matrix_messages.append(
                    {"path": self.path, "auth": self.headers.get("Authorization"), "body": payload}
                )
                resp = b'{"event_id":"$alert-1"}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(resp)))
                self.end_headers()
                self.wfile.write(resp)

        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), MockEndpoints)
        self.thread = threading.Thread(target=self.srv.serve_forever, daemon=True)
        self.thread.start()
        self.base_url = f"http://127.0.0.1:{self.srv.server_address[1]}"

    def tearDown(self) -> None:
        self.srv.shutdown()
        self.srv.server_close()
        for child in sorted(self.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        self.tmp.rmdir()

    def test_consecutive_misses_trigger_discord_alert_with_cooldown(self) -> None:
        webhook_file = self.tmp / "discord-webhook.txt"
        webhook_file.write_text(f"{self.base_url}/webhooks/test\n", encoding="utf-8")
        os.chmod(webhook_file, 0o600)
        state_path = self.tmp / "state.json"

        cfg = {
            "consecutive_misses_threshold": 2,
            "state_path": str(state_path),
            "endpoints": [{"name": "lab-hub", "url": f"{self.base_url}/health", "expected_status": 200}],
            "alert": {
                "channel": "discord",
                "webhook_url_file": str(webhook_file),
                "cooldown_seconds": 3600,
            },
        }

        # Healthy probe -> 0 misses
        r0 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=1000.0)
        self.assertTrue(r0["overall_ok"])
        self.assertEqual(r0["endpoints"][0]["consecutive_misses"], 0)
        self.assertEqual(len(self.discord_messages), 0)

        # Miss 1 -> below threshold
        self.health_status = 503
        r1 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=1300.0)
        self.assertFalse(r1["overall_ok"])
        self.assertEqual(r1["endpoints"][0]["consecutive_misses"], 1)
        self.assertEqual(len(self.discord_messages), 0)

        # Miss 2 -> hits threshold, sends alert
        r2 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=1600.0)
        self.assertEqual(r2["endpoints"][0]["consecutive_misses"], 2)
        self.assertEqual(len(self.discord_messages), 1)
        self.assertIn("lab-hub", self.discord_messages[0]["body"]["content"])

        # Miss 3 within cooldown -> suppressed
        r3 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=2000.0)
        self.assertEqual(r3["endpoints"][0]["consecutive_misses"], 3)
        self.assertEqual(len(self.discord_messages), 1)

        # Miss 4 after cooldown -> alerts again
        r4 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=5500.0)
        self.assertEqual(r4["endpoints"][0]["consecutive_misses"], 4)
        self.assertEqual(len(self.discord_messages), 2)

        # Recovery resets counter
        self.health_status = 200
        r5 = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=5800.0)
        self.assertTrue(r5["overall_ok"])
        self.assertEqual(r5["endpoints"][0]["consecutive_misses"], 0)

    def test_matrix_alert_delivery_and_secret_mode_check(self) -> None:
        token_file = self.tmp / "matrix-token.txt"
        token_file.write_text("syt_test_matrix_token\n", encoding="utf-8")
        os.chmod(token_file, 0o600)
        self.health_status = 500

        cfg = {
            "consecutive_misses_threshold": 1,
            "state_path": str(self.tmp / "matrix-state.json"),
            "endpoints": [{"name": "vps-edge", "url": f"{self.base_url}/health"}],
            "alert": {
                "channel": "matrix",
                "matrix_homeserver": self.base_url,
                "matrix_room_id": "!ops:example.test",
                "matrix_token_file": str(token_file),
            },
        }
        receipt = dr_mod.run_watchdog(cfg, allow_insecure_local=True, now_epoch=2000.0)
        self.assertFalse(receipt["overall_ok"])
        self.assertEqual(len(self.matrix_messages), 1)
        self.assertEqual(self.matrix_messages[0]["auth"], "Bearer syt_test_matrix_token")
        self.assertIn("/_matrix/client/v3/rooms/%21ops%3Aexample.test/send/m.room.message/", self.matrix_messages[0]["path"])

        # Reject 0644 token file cleanly without leaking secret
        os.chmod(token_file, 0o644)
        with self.assertRaises(PermissionError):
            dr_mod.dispatch_alert(cfg["alert"], "test", allow_insecure_local=True)

    def test_rejects_non_https_url_by_default(self) -> None:
        with self.assertRaises(ValueError):
            dr_mod.probe_endpoint({"name": "bad", "url": "http://hub.example.test/health"})


class MonthlyRestoreDrillTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="test-restore-drill-"))
        self.pw_file = self.tmp / "restic-pass.txt"
        self.pw_file.write_text("test-restic-passphrase\n", encoding="utf-8")
        os.chmod(self.pw_file, 0o600)

        self.fixture_dir = self.tmp / "snapshot-data"
        (self.fixture_dir / "sub").mkdir(parents=True)
        file_a = self.fixture_dir / "config.yaml"
        file_b = self.fixture_dir / "sub" / "state.json"
        file_a.write_text("mode: strict\n", encoding="utf-8")
        file_b.write_text('{"ok": true}\n', encoding="utf-8")

        sha_a = hashlib.sha256(file_a.read_bytes()).hexdigest()
        sha_b = hashlib.sha256(file_b.read_bytes()).hexdigest()
        (self.fixture_dir / "SHA256SUMS").write_text(
            f"{sha_a}  config.yaml\n{sha_b}  sub/state.json\n", encoding="utf-8"
        )

        self.restic_shim = self.tmp / "restic-shim.py"
        self.restic_shim.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, shutil, sys\n"
            f"FIXTURE = {str(self.fixture_dir)!r}\n"
            "args = sys.argv[1:]\n"
            "if not os.environ.get('RESTIC_REPOSITORY') or not os.environ.get('RESTIC_PASSWORD_FILE'):\n"
            "    sys.exit(11)\n"
            "if args and args[0] == 'snapshots':\n"
            "    print(json.dumps([{'id': 'abcdef1234567890', 'short_id': 'abcdef12'}]))\n"
            "elif args and args[0] == 'check':\n"
            "    print('no errors were found')\n"
            "elif args and args[0] == 'restore':\n"
            "    target = args[args.index('--target') + 1]\n"
            "    shutil.copytree(FIXTURE, os.path.join(target, 'backup'), dirs_exist_ok=True)\n"
            "else:\n"
            "    sys.exit(2)\n",
            encoding="utf-8",
        )
        os.chmod(self.restic_shim, 0o755)

    def tearDown(self) -> None:
        for child in sorted(self.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        self.tmp.rmdir()

    def test_restore_drill_verifies_sha256_parity_and_cleans_temp_dir(self) -> None:
        receipt_path = self.tmp / "receipt.json"
        proc = subprocess.run(
            [
                sys.executable,
                "-I",
                str(SCRIPT_PATH),
                "restore-drill",
                "--repository",
                "gs:example-dr-bucket:/central-hub",
                "--password-file",
                str(self.pw_file),
                "--restic-bin",
                str(self.restic_shim),
                "--receipt",
                str(receipt_path),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        receipt = json.loads(proc.stdout)
        self.assertTrue(receipt["ok"])
        self.assertTrue(receipt["manifest_parity_ok"])
        self.assertTrue(receipt["cleanup_verified"])
        self.assertEqual(receipt["snapshot_id"], "abcdef12")
        self.assertEqual(receipt["files_verified"], 2)
        self.assertTrue(receipt_path.is_file())

    def test_restore_drill_detects_tampered_file_and_still_cleans_up(self) -> None:
        (self.fixture_dir / "config.yaml").write_text("mode: tampered\n", encoding="utf-8")
        receipt = dr_mod.run_restore_drill(
            repository="gs:example-dr-bucket:/central-hub",
            password_file=self.pw_file,
            restic_bin=str(self.restic_shim),
        )
        self.assertFalse(receipt["ok"])
        self.assertFalse(receipt["manifest_parity_ok"])
        self.assertTrue(receipt["cleanup_verified"])
        self.assertEqual(len(receipt["mismatches"]), 1)
        self.assertEqual(receipt["mismatches"][0]["path"], "config.yaml")

    def test_manifest_rejects_path_traversal(self) -> None:
        bad_manifest = self.tmp / "bad-sums.txt"
        bad_manifest.write_text("0" * 64 + "  ../etc/passwd\n", encoding="utf-8")
        with self.assertRaises(ValueError):
            dr_mod.parse_sha256_manifest(bad_manifest)

    def test_rejects_world_readable_password_file(self) -> None:
        os.chmod(self.pw_file, 0o644)
        with self.assertRaises(PermissionError):
            dr_mod.run_restore_drill(
                repository="gs:example-dr-bucket:/central-hub",
                password_file=self.pw_file,
                restic_bin=str(self.restic_shim),
            )

    def test_systemd_templates_present_and_hygienic(self) -> None:
        private_ip_re = re.compile(r"\b(?:10\.\d+\.\d+\.\d+|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+|192\.168\.\d+\.\d+)\b")
        for tpl in (
            "offsite-watchdog.service.j2",
            "offsite-watchdog.timer.j2",
            "offsite-restore-drill.service.j2",
            "offsite-restore-drill.timer.j2",
        ):
            text = (AGENT_BOX_ROLE / "templates" / tpl).read_text(encoding="utf-8")
            self.assertIsNone(private_ip_re.search(text))
            self.assertNotIn(".ts.net", text)


if __name__ == "__main__":
    unittest.main()
