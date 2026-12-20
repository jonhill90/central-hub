"""On-wire regression test for the shipped hermes-qdrant Bash HTTP probe.

Runs the real HERMES_QDRANT_PROBE_SCRIPT from vps-apply.py against a bounded,
disposable loopback HTTP fixture with a fixed synthetic key. Only the loopback
port in the script is substituted for the fixture's ephemeral port; the request
generator itself is shipped code. The fixture accepts only a complete HTTP/1.0
request header block and answers 200 only when the api-key header equals the
synthetic key read from stdin, so removing authentication fails this test even
if the header delimiter stays correct.
"""

from __future__ import annotations

import importlib.util
import socket
import socketserver
import subprocess
import sys
import threading
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
VPS_APPLY = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "vps-apply.py"
SYNTHETIC_KEY = "0123456789abcdef" * 4
WRONG_KEY = "0" * 64


def _load_probe_script() -> str:
    spec = importlib.util.spec_from_file_location("vps_apply_qdrant_probe_test", VPS_APPLY)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module.HERMES_QDRANT_PROBE_SCRIPT


class _FixtureHandler(socketserver.BaseRequestHandler):
    def handle(self) -> None:
        self.request.settimeout(0.5)
        raw = b""
        complete = False
        try:
            while b"\r\n\r\n" not in raw and len(raw) < 8192:
                chunk = self.request.recv(4096)
                if not chunk:
                    break
                raw += chunk
            complete = b"\r\n\r\n" in raw
        except (socket.timeout, OSError):
            pass

        headers: dict[str, str] = {}
        if complete:
            head = raw.split(b"\r\n\r\n", 1)[0].decode("latin-1")
            lines = head.split("\r\n")
            for line in lines[1:]:
                if ":" in line:
                    name, value = line.split(":", 1)
                    headers[name.strip().lower()] = value.strip()

        server = self.server
        server.requests.append({  # type: ignore[attr-defined]
            "raw": raw,
            "complete": complete,
            "header_names": sorted(headers),
            "api_key": headers.get("api-key"),
        })
        if not complete:
            status = "408 Request Timeout"
        elif headers.get("api-key") == server.expected_key:  # type: ignore[attr-defined]
            status = "200 OK"
        else:
            status = "401 Unauthorized"
        self.request.sendall(
            f"HTTP/1.0 {status}\r\nContent-Type: application/json\r\n"
            f"Content-Length: 2\r\n\r\n{{}}".encode("ascii")
        )


class _ThreadingServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


class QdrantProbeHttpTests(unittest.TestCase):
    def _run_probe(self, key: str):
        server = _ThreadingServer(("127.0.0.1", 0), _FixtureHandler)
        server.requests = []  # type: ignore[attr-defined]
        server.expected_key = SYNTHETIC_KEY  # type: ignore[attr-defined]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            script = _load_probe_script()
            self.assertEqual(script.count("/dev/tcp/127.0.0.1/6333"), 1)
            script = script.replace(
                "/dev/tcp/127.0.0.1/6333",
                f"/dev/tcp/127.0.0.1/{server.server_address[1]}",
            )
            result = subprocess.run(
                ["bash", "-c", script],
                input=f"{key}\n",
                capture_output=True,
                text=True,
                timeout=10,
            )
            return result, list(server.requests)
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)

    def test_real_key_gets_complete_headers_401_then_200(self) -> None:
        result, requests = self._run_probe(SYNTHETIC_KEY)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "401 200")
        self.assertNotIn(SYNTHETIC_KEY, result.stdout)
        self.assertNotIn(SYNTHETIC_KEY, result.stderr)
        self.assertEqual(len(requests), 2)
        for request in requests:
            self.assertTrue(request["complete"], request)
            self.assertIn(b"GET /collections HTTP/1.0\r\n", request["raw"])
            self.assertIn(b"Host: localhost\r\n", request["raw"])
            self.assertTrue(request["raw"].endswith(b"\r\n\r\n"), request)
        self.assertIsNone(requests[0]["api_key"])
        self.assertNotIn(SYNTHETIC_KEY.encode(), requests[0]["raw"])
        self.assertEqual(requests[1]["api_key"], SYNTHETIC_KEY)

    def test_wrong_key_is_refused_on_wire(self) -> None:
        result, requests = self._run_probe(WRONG_KEY)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "401 401")
        self.assertEqual(len(requests), 2)
        self.assertTrue(all(r["complete"] for r in requests), requests)
        self.assertIsNone(requests[0]["api_key"])
        self.assertEqual(requests[1]["api_key"], WRONG_KEY)
        self.assertNotEqual(requests[1]["api_key"], SYNTHETIC_KEY)
        self.assertNotIn(WRONG_KEY, result.stdout)

    def test_missing_key_is_refused_on_wire(self) -> None:
        result, requests = self._run_probe("")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "401 401")
        self.assertEqual(len(requests), 2)
        self.assertTrue(all(r["complete"] for r in requests), requests)
        self.assertIsNone(requests[0]["api_key"])
        self.assertNotIn(SYNTHETIC_KEY.encode(), requests[1]["raw"])


if __name__ == "__main__":
    unittest.main()
