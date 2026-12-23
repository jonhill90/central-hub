#!/usr/bin/env python3
"""Unit and loopback HTTP tests for hermes-memory-facade.py (read-only Mem0/Qdrant facade)."""

from __future__ import annotations

import http.client
import importlib.util
import json
import os
import pathlib
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
FACADE_PATH = REPO_ROOT / "hosts/ansible/roles/vps_app_host/files/hermes-memory-facade.py"

spec = importlib.util.spec_from_file_location("hermes_memory_facade", FACADE_PATH)
assert spec is not None and spec.loader is not None
facade = importlib.util.module_from_spec(spec)
spec.loader.exec_module(facade)

STRONG_TOKEN = "facade-bearer-token-0123456789abcdef"


class _StubUpstream:
    """Loopback stub emulating Qdrant + OpenAI-compatible embeddings API."""

    def __init__(self) -> None:
        self.seen: list[tuple[str, str, dict[str, str]]] = []
        seen = self.seen

        class Handler(BaseHTTPRequestHandler):
            def _send(self, code: int, body: dict) -> None:
                raw = json.dumps(body).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def do_GET(self) -> None:  # noqa: N802
                hdrs = {k.lower(): v for k, v in self.headers.items()}
                seen.append(("GET", self.path, hdrs))
                if hdrs.get("api-key") != "qdrant-test-key":
                    self._send(401, {"status": "unauthorized"})
                    return
                if self.path == "/collections/hermes_default":
                    self._send(200, {"result": {"status": "green", "points_count": 42, "indexed_vectors_count": 42}})
                elif self.path == "/collections/hermes_ops":
                    self._send(200, {"result": {"status": "green", "points_count": 7, "indexed_vectors_count": 0}})
                elif self.path == "/collections/redirect_col":
                    self.send_response(302)
                    self.send_header("Location", "http://127.0.0.1:1/leak")
                    self.end_headers()
                else:
                    self._send(404, {"status": "not found"})

            def do_POST(self) -> None:  # noqa: N802
                hdrs = {k.lower(): v for k, v in self.headers.items()}
                seen.append(("POST", self.path, hdrs))
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8")) if length else {}
                if self.path == "/v1/embeddings":
                    if hdrs.get("authorization") != "Bearer embed-test-key":
                        self._send(401, {"error": "unauthorized"})
                        return
                    self._send(200, {"data": [{"embedding": [0.1, 0.2, 0.3, 0.4]}]})
                    return
                if self.path == "/collections/hermes_default/points/search":
                    if hdrs.get("api-key") != "qdrant-test-key":
                        self._send(401, {"error": "unauthorized"})
                        return
                    assert body.get("with_vector") is False
                    self._send(
                        200,
                        {
                            "result": [
                                {
                                    "id": "pt-1",
                                    "score": 0.912345,
                                    "payload": {
                                        "data": "Use Caddy on app-node with key sk-secret1234567890 and /etc/shadow",
                                        "created_at": "2026-12-23T01:00:00Z",
                                        "agent_id": "default",
                                        "channel": "matrix",
                                    },
                                }
                            ]
                        },
                    )
                    return
                self._send(404, {"error": "not found"})

            def log_message(self, *args) -> None:
                pass

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.base_url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


class TestHermesMemoryFacade(unittest.TestCase):
    def setUp(self) -> None:
        self.upstream = _StubUpstream()
        self.backend = facade.MemoryFacadeBackend(
            qdrant_url=self.upstream.base_url,
            qdrant_api_key="qdrant-test-key",
            embed_url=f"{self.upstream.base_url}/v1",
            embed_api_key="embed-test-key",
            embed_model="openrouter/baai/bge-m3",
            embed_dims=4,
            allowed_collections=("hermes_default", "hermes_ops", "redirect_col"),
            bearer_token=STRONG_TOKEN,
            timeout=5.0,
        )
        self.server = facade.build_server(bind="127.0.0.1", port=0, backend=self.backend)
        self.port = self.server.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.upstream.close()

    def _req(
        self,
        method: str,
        path: str,
        *,
        token: str | None = STRONG_TOKEN,
        body: dict | None = None,
    ) -> tuple[int, dict]:
        headers: dict[str, str] = {}
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        data = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(f"{self.url}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode("utf-8")
            exc.close()
            return exc.code, json.loads(raw)

    def test_healthz_is_unauthenticated_and_returns_zero_data(self) -> None:
        code, body = self._req("GET", "/healthz", token=None)
        self.assertEqual(code, 200)
        self.assertEqual(body, {"ok": True, "status": "ok"})

    def test_auth_required_on_memory_endpoints(self) -> None:
        for method, path, payload in (
            ("GET", "/v1/memory/stats", None),
            ("POST", "/v1/memory/search", {"query": "caddy", "collection": "hermes_default", "limit": 5}),
        ):
            code, _ = self._req(method, path, token=None, body=payload)
            self.assertEqual(code, 401)
            code2, _ = self._req(method, path, token="wrong-token", body=payload)
            self.assertEqual(code2, 401)

    def test_stats_returns_allowlisted_collections_and_rejects_unlisted(self) -> None:
        code, body = self._req("GET", "/v1/memory/stats?collection=hermes_default")
        self.assertEqual(code, 200)
        self.assertTrue(body["healthy"])
        self.assertEqual(body["embedding_dims"], 4)
        self.assertEqual(len(body["collections"]), 1)
        self.assertEqual(body["collections"][0]["name"], "hermes_default")
        self.assertEqual(body["collections"][0]["points_count"], 42)

        # mem0migrations is not allowlisted -> 403 without touching upstream
        before = len(self.upstream.seen)
        code403, err = self._req("GET", "/v1/memory/stats?collection=mem0migrations")
        self.assertEqual(code403, 403)
        self.assertEqual(err["error"], "collection_not_allowed")
        self.assertEqual(len(self.upstream.seen), before)

    def test_search_embeds_queries_qdrant_and_scrubs_secrets(self) -> None:
        code, body = self._req(
            "POST",
            "/v1/memory/search",
            body={"query": "caddy", "collection": "hermes_default", "limit": 5},
        )
        self.assertEqual(code, 200)
        self.assertEqual(body["collection"], "hermes_default")
        self.assertEqual(body["count"], 1)
        hit = body["hits"][0]
        self.assertEqual(hit["id"], "pt-1")
        self.assertEqual(hit["score"], 0.9123)
        self.assertEqual(hit["created_at"], "2026-12-23T01:00:00Z")
        self.assertEqual(hit["metadata"]["agent_id"], "default")
        self.assertNotIn("sk-secret1234567890", hit["snippet"])
        self.assertNotIn("/etc/shadow", hit["snippet"])
        self.assertNotIn("qdrant-test-key", json.dumps(body))
        self.assertNotIn("embed-test-key", json.dumps(body))

    def test_refuses_redirects_write_methods_oversized_nested_json_and_bad_headers(self) -> None:
        code, err = self._req("GET", "/v1/memory/stats?collection=redirect_col")
        self.assertEqual(code, 502)
        self.assertEqual(err["error"], "upstream_redirect_refused")

        for method in ("PUT", "DELETE", "PATCH"):
            c, _ = self._req(method, "/v1/memory/search")
            self.assertEqual(c, 405)

        c_lim, _ = self._req(
            "POST",
            "/v1/memory/search",
            body={"query": "x", "collection": "hermes_default", "limit": 99},
        )
        self.assertEqual(c_lim, 400)

        # Oversized body (> 8 KiB) -> 413
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.request(
                "POST",
                "/v1/memory/search",
                body=b"a" * (facade.MAX_REQ_BYTES + 10),
                headers={"Authorization": f"Bearer {STRONG_TOKEN}"},
            )
            resp = conn.getresponse()
            self.assertEqual(resp.status, 413)
            resp.read()
        finally:
            conn.close()

        # Deeply nested JSON -> 400 (not unhandled RecursionError)
        deep = b"[" * 2000 + b"]" * 2000
        conn2 = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn2.request(
                "POST",
                "/v1/memory/search",
                body=deep,
                headers={"Authorization": f"Bearer {STRONG_TOKEN}"},
            )
            resp2 = conn2.getresponse()
            self.assertEqual(resp2.status, 400)
            resp2.read()
        finally:
            conn2.close()

        # Unicode Content-Length digit ('²') -> 400
        conn3 = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn3.putrequest("POST", "/v1/memory/search")
            conn3.putheader("Authorization", f"Bearer {STRONG_TOKEN}")
            conn3.putheader("Content-Length", "2\u00b2".encode("latin-1").decode("latin-1"))
            conn3.endheaders()
            resp3 = conn3.getresponse()
            self.assertEqual(resp3.status, 400)
            resp3.read()
        finally:
            conn3.close()

    def test_url_token_allowlist_and_bind_validators_fail_closed(self) -> None:
        self.assertEqual(facade.validate_internal_url("http://hermes-qdrant:6333/"), "http://hermes-qdrant:6333")
        self.assertEqual(facade.validate_internal_url("http://127.0.0.1:6333"), "http://127.0.0.1:6333")
        for bad in (
            "http://example.com:6333",
            "http://192.0.2.10:6333",
            "http://2130706433:6333",
            "http://0:6333",
            "http://017700000001:6333",
            "http://0x7f000001:6333",
            "http://user:pass@127.0.0.1:6333",
            "http://hermes-qdrant:0",
            "https://hermes-qdrant:6333",
        ):
            with self.assertRaises(ValueError, msg=bad):
                facade.validate_internal_url(bad)

        # Weak bearer token (< 32 chars) rejected
        with self.assertRaises(ValueError):
            facade.MemoryFacadeBackend(
                qdrant_url=self.upstream.base_url,
                qdrant_api_key=None,
                embed_url=f"{self.upstream.base_url}/v1",
                embed_api_key=None,
                embed_model="openrouter/baai/bge-m3",
                embed_dims=4,
                allowed_collections=("hermes_default",),
                bearer_token="too-short",
            )

        # Allowlist parser validation
        self.assertEqual(facade.parse_allowlist("hermes_default, hermes_ops"), ("hermes_default", "hermes_ops"))
        with self.assertRaises(ValueError):
            facade.parse_allowlist("bad/name")
        with self.assertRaises(ValueError):
            facade.parse_allowlist(" , ")

        # Non-loopback bind refused by default in main()
        self.assertEqual(facade.main(["--bind", "0.0.0.0", "--bearer-token-file", "/nonexistent"]), 2)

        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td).resolve()
            ok_file = root / "tok"
            ok_file.write_text(STRONG_TOKEN + "\n", encoding="utf-8")
            os.chmod(ok_file, 0o600)
            self.assertEqual(
                facade.read_secret_file(str(ok_file), min_length=facade.MIN_BEARER_TOKEN_CHARS),
                STRONG_TOKEN,
            )

            short_file = root / "short"
            short_file.write_text("short\n", encoding="utf-8")
            os.chmod(short_file, 0o600)
            with self.assertRaises(ValueError):
                facade.read_secret_file(str(short_file), min_length=facade.MIN_BEARER_TOKEN_CHARS)

            os.chmod(ok_file, 0o644)
            with self.assertRaises(ValueError):
                facade.read_secret_file(str(ok_file))

            link = root / "link"
            link.symlink_to(ok_file)
            with self.assertRaises(OSError):
                facade.read_secret_file(str(link))


if __name__ == "__main__":
    unittest.main()
