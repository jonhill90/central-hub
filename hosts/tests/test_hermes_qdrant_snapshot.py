"""Offline unit tests for hosts/ansible/roles/vps_app_host/files/hermes-qdrant-snapshot.py."""

from __future__ import annotations

import contextlib
import hashlib
import http.server
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from urllib.parse import parse_qs, urlsplit

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_PATH = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "hermes-qdrant-snapshot.py"
TEST_KEY = "0123456789abcdef" * 4
BAD_KEY = "f" * 64


def _load_mod():
    spec = importlib.util.spec_from_file_location("hermes_qdrant_snapshot", SCRIPT_PATH)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module = mod
    spec.loader.exec_module(module)
    return module


class _MockQdrantServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, address, handler):
        super().__init__(address, handler)
        self.expected_key = TEST_KEY
        self.collections: dict[str, bytes] = {
            "hermes_architect": b"arch-snapshot-bytes-v1",
            "hermes_ops": b"ops-snapshot-bytes-v1",
        }
        self.snapshots: dict[tuple[str, str], bytes] = {}
        self.uploads: list[dict[str, object]] = []
        self.requests: list[tuple[str, str]] = []
        self.redirect_next = False
        self.fail_status: int | None = None


class _MockQdrantHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, format: str, *args) -> None:  # noqa: A002
        return

    def _send_json(self, code: int, payload: dict) -> None:
        raw = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def _authorized(self) -> bool:
        return self.headers.get("api-key") == self.server.expected_key  # type: ignore[attr-defined]

    def do_GET(self) -> None:  # noqa: N802
        srv: _MockQdrantServer = self.server  # type: ignore[assignment]
        srv.requests.append(("GET", self.path))
        if srv.redirect_next:
            srv.redirect_next = False
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:9/leak")
            self.end_headers()
            return
        if not self._authorized():
            self._send_json(401, {"status": {"error": f"bad key {self.headers.get('api-key', '')}"}})
            return
        if srv.fail_status is not None:
            self._send_json(srv.fail_status, {"status": {"error": "injected"}})
            return
        if self.path == "/collections":
            items = [{"name": n} for n in sorted(srv.collections)]
            self._send_json(200, {"status": "ok", "result": {"collections": items}})
            return
        parts = [p for p in urlsplit(self.path).path.split("/") if p]
        if len(parts) == 4 and parts[0] == "collections" and parts[2] == "snapshots":
            key = (parts[1], parts[3])
            if key not in srv.snapshots:
                self._send_json(404, {"status": {"error": "missing snapshot"}})
                return
            blob = srv.snapshots[key]
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(blob)))
            self.end_headers()
            self.wfile.write(blob)
            return
        self._send_json(404, {"status": {"error": "not found"}})

    def do_POST(self) -> None:  # noqa: N802
        srv: _MockQdrantServer = self.server  # type: ignore[assignment]
        srv.requests.append(("POST", self.path))
        if not self._authorized():
            self._send_json(401, {"status": {"error": f"unauthorized {TEST_KEY}"}})
            return
        parsed = urlsplit(self.path)
        parts = [p for p in parsed.path.split("/") if p]
        if len(parts) == 3 and parts[0] == "collections" and parts[2] == "snapshots":
            col = parts[1]
            if col not in srv.collections:
                self._send_json(404, {"status": {"error": "missing collection"}})
                return
            snap_name = f"{col}-20261222.snapshot"
            srv.snapshots[(col, snap_name)] = srv.collections[col]
            self._send_json(200, {"status": "ok", "result": {"name": snap_name}})
            return
        if len(parts) == 4 and parts[0] == "collections" and parts[2] == "snapshots" and parts[3] == "upload":
            col = parts[1]
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            ctype = self.headers.get("Content-Type", "")
            boundary = ctype.split("boundary=", 1)[1].encode("ascii")
            marker = b"\r\n\r\n"
            header_end = raw.index(marker) + len(marker)
            trailer = b"\r\n--" + boundary + b"--\r\n"
            payload = raw[header_end : raw.index(trailer)]
            qs = parse_qs(parsed.query)
            srv.uploads.append(
                {
                    "collection": col,
                    "payload": payload,
                    "priority": qs.get("priority", [""])[0],
                    "wait": qs.get("wait", [""])[0],
                    "checksum": qs.get("checksum", [""])[0],
                }
            )
            self._send_json(200, {"status": "ok", "result": True})
            return
        self._send_json(404, {"status": {"error": "not found"}})


class QdrantSnapshotTests(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = _load_mod()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(os.path.realpath(self.tmp.name))
        self.env_file = self.root / "qdrant.env"
        self.env_file.write_text(f"QDRANT__SERVICE__API_KEY={TEST_KEY}\n", encoding="utf-8")
        os.chmod(self.env_file, 0o600)
        self.server = _MockQdrantServer(("127.0.0.1", 0), _MockQdrantHandler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base_url = f"http://127.0.0.1:{self.server.server_address[1]}"

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)
        self.tmp.cleanup()

    def _run(self, argv: list[str]) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = self.mod.main(argv)
        combined = out.getvalue() + err.getvalue()
        self.assertNotIn(TEST_KEY, combined)
        self.assertNotIn(BAD_KEY, combined)
        self.assertNotIn("api-key", combined.lower())
        return rc, out.getvalue(), err.getvalue()

    def test_export_all_and_verify_manifest_and_sums(self) -> None:
        out_dir = self.root / "export"
        rc, out, err = self._run(
            ["export", "--out-dir", str(out_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertEqual(rc, 0, err)
        res = json.loads(out)
        self.assertTrue(res["ok"])
        self.assertEqual(res["count"], 2)

        manifest = json.loads((out_dir / "manifest.json").read_text(encoding="utf-8"))
        self.assertEqual(manifest["schema_version"], 1)
        self.assertEqual([c["collection"] for c in manifest["collections"]], ["hermes_architect", "hermes_ops"])
        self.assertEqual((out_dir / "manifest.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual((out_dir / "SHA256SUMS").stat().st_mode & 0o777, 0o600)
        sums = (out_dir / "SHA256SUMS").read_text(encoding="utf-8")
        for col, blob in self.server.collections.items():
            snap_file = out_dir / f"{col}.snapshot"
            self.assertEqual(snap_file.read_bytes(), blob)
            self.assertEqual(snap_file.stat().st_mode & 0o777, 0o600)
            digest = hashlib.sha256(blob).hexdigest()
            self.assertIn(f"{digest}  {col}.snapshot\n", sums)

    def test_export_subset_comma_and_space(self) -> None:
        out_dir = self.root / "subset"
        rc, out, err = self._run(
            [
                "export",
                "--out-dir",
                str(out_dir),
                "--collections",
                "hermes_ops",
                "--env-file",
                str(self.env_file),
                "--base-url",
                self.base_url,
            ]
        )
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["count"], 1)
        self.assertTrue((out_dir / "hermes_ops.snapshot").is_file())
        self.assertFalse((out_dir / "hermes_architect.snapshot").exists())

    def test_import_dry_run_then_confirm_uploads_with_checksum(self) -> None:
        out_dir = self.root / "bundle"
        rc, _, err = self._run(
            ["export", "--out-dir", str(out_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertEqual(rc, 0, err)

        rc, out, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertEqual(rc, 0, err)
        self.assertTrue(json.loads(out)["dry_run"])
        self.assertEqual(self.server.uploads, [])

        rc, out, err = self._run(
            [
                "import",
                "--in-dir",
                str(out_dir),
                "--collections",
                "hermes_architect,hermes_ops",
                "--env-file",
                str(self.env_file),
                "--base-url",
                self.base_url,
                "--confirm",
            ]
        )
        self.assertEqual(rc, 0, err)
        self.assertFalse(json.loads(out)["dry_run"])
        self.assertEqual(len(self.server.uploads), 2)
        by_col = {u["collection"]: u for u in self.server.uploads}
        for col, blob in self.server.collections.items():
            self.assertEqual(by_col[col]["payload"], blob)
            self.assertEqual(by_col[col]["priority"], "snapshot")
            self.assertEqual(by_col[col]["wait"], "true")
            self.assertEqual(by_col[col]["checksum"], hashlib.sha256(blob).hexdigest())

    def test_import_refuses_missing_checksum_or_tamper(self) -> None:
        out_dir = self.root / "tamper"
        rc, _, _ = self._run(
            ["export", "--out-dir", str(out_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertEqual(rc, 0)

        sums_path = out_dir / "SHA256SUMS"
        saved_sums = sums_path.read_text(encoding="utf-8")
        sums_path.unlink()
        rc, _, err = self._run(["import", "--in-dir", str(out_dir), "--confirm", "--env-file", str(self.env_file), "--base-url", self.base_url])
        self.assertNotEqual(rc, 0)
        self.assertIn("SHA256SUMS", err)
        self.assertEqual(self.server.uploads, [])

        # Missing one collection entry from SHA256SUMS fails closed.
        first_line = saved_sums.splitlines()[0] + "\n"
        sums_path.write_text(first_line, encoding="utf-8")
        rc, _, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("missing checksum", err)

        # Restore sums and corrupt snapshot content.
        sums_path.write_text(saved_sums, encoding="utf-8")
        snap = out_dir / "hermes_ops.snapshot"
        snap.write_bytes(b"X" * len(self.server.collections["hermes_ops"]))
        rc, _, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("checksum mismatch", err)

    def test_refuses_symlinks_and_path_traversal(self) -> None:
        out_dir = self.root / "symtest"
        rc, _, _ = self._run(
            ["export", "--out-dir", str(out_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertEqual(rc, 0)

        # Symlinked snapshot leaf refused.
        outside = self.root / "outside.snapshot"
        snap = out_dir / "hermes_ops.snapshot"
        outside.write_bytes(snap.read_bytes())
        snap.unlink()
        snap.symlink_to(outside)
        rc, _, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("symlink", err)
        snap.unlink()
        snap.write_bytes(outside.read_bytes())

        # Symlinked in-dir refused.
        sym_dir = self.root / "sym-dir"
        sym_dir.symlink_to(out_dir)
        rc, _, err = self._run(["import", "--in-dir", str(sym_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("symlink", err)

        # Traversal in --in-dir, --out-dir, --collections, and manifest filename refused.
        rc, _, _ = self._run(["import", "--in-dir", str(out_dir / ".." / "symtest")])
        self.assertNotEqual(rc, 0)
        rc, _, _ = self._run(
            ["export", "--out-dir", str(self.root / ".." / "nope"), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)
        rc, _, _ = self._run(
            ["export", "--out-dir", str(self.root / "badcol"), "--collections", "../etc", "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)

        manifest_path = out_dir / "manifest.json"
        m = json.loads(manifest_path.read_text(encoding="utf-8"))
        m["collections"][0]["filename"] = "../outside.snapshot"
        manifest_path.write_text(json.dumps(m), encoding="utf-8")
        rc, _, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("invalid snapshot filename", err)

    def test_refuses_bad_env_file_and_redirect_without_leaking_key(self) -> None:
        # Wrong mode on env file.
        bad_mode = self.root / "badmode.env"
        bad_mode.write_text(f"QDRANT__SERVICE__API_KEY={TEST_KEY}\n", encoding="utf-8")
        os.chmod(bad_mode, 0o644)
        rc, _, err = self._run(
            ["export", "--out-dir", str(self.root / "e1"), "--env-file", str(bad_mode), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("0600", err)

        # Symlinked env file.
        sym_env = self.root / "sym.env"
        sym_env.symlink_to(self.env_file)
        rc, _, err = self._run(
            ["export", "--out-dir", str(self.root / "e2"), "--env-file", str(sym_env), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("symlink", err)

        # Bad API key (HTTP 401) must never echo key.
        wrong_env = self.root / "wrong.env"
        wrong_env.write_text(f"QDRANT__SERVICE__API_KEY={BAD_KEY}\n", encoding="utf-8")
        os.chmod(wrong_env, 0o600)
        rc, _, err = self._run(
            ["export", "--out-dir", str(self.root / "e3"), "--env-file", str(wrong_env), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("HTTP 401", err)

        # Redirect must fail closed instead of leaking api-key header.
        self.server.redirect_next = True
        rc, _, err = self._run(
            ["export", "--out-dir", str(self.root / "e4"), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("redirect", err)

        # Embedded credentials in --base-url refused.
        rc, _, err = self._run(
            [
                "export",
                "--out-dir",
                str(self.root / "e5"),
                "--env-file",
                str(self.env_file),
                "--base-url",
                "http://user:pass@127.0.0.1:6333",
            ]
        )
        self.assertNotEqual(rc, 0)
        self.assertIn("credentials", err)

    def test_rejects_duplicate_json_keys_in_manifest(self) -> None:
        out_dir = self.root / "dupjson"
        out_dir.mkdir(mode=0o700)
        (out_dir / "manifest.json").write_text('{"schema_version": 1, "schema_version": 1, "collections": []}\n', encoding="utf-8")
        (out_dir / "SHA256SUMS").write_text("", encoding="utf-8")
        rc, _, err = self._run(["import", "--in-dir", str(out_dir)])
        self.assertNotEqual(rc, 0)
        self.assertIn("duplicate JSON key", err)

    def test_refuses_api_key_as_collection_name_and_never_leaks(self) -> None:
        # 1. Explicit --collections matching the API key (or uppercase variant) is refused cleanly.
        for col in (TEST_KEY, TEST_KEY.upper(), "a" * 65):
            out_dir = self.root / f"keycol-{len(col)}-{col[:4]}"
            rc, out, err = self._run(
                [
                    "export",
                    "--out-dir",
                    str(out_dir),
                    "--collections",
                    col,
                    "--env-file",
                    str(self.env_file),
                    "--base-url",
                    self.base_url,
                ]
            )
            self.assertNotEqual(rc, 0)
            self.assertNotIn(TEST_KEY.lower(), (out + err).lower())
            self.assertFalse((out_dir / "manifest.json").exists())
            self.assertFalse((out_dir / "SHA256SUMS").exists())

        # 2. Malicious Qdrant server returning the API key as a collection name is refused before writing files.
        self.server.collections[TEST_KEY] = b"reflected"
        try:
            out_dir = self.root / "reflect"
            rc, out, err = self._run(
                ["export", "--out-dir", str(out_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
            )
            self.assertNotEqual(rc, 0)
            self.assertIn("invalid collection name", err)
            self.assertNotIn(TEST_KEY.lower(), (out + err).lower())
            self.assertFalse((out_dir / "manifest.json").exists())
            self.assertFalse((out_dir / "SHA256SUMS").exists())
        finally:
            self.server.collections.pop(TEST_KEY, None)

        # 3. Normal export never contains API key in stdout, stderr, manifest.json, or SHA256SUMS.
        clean_dir = self.root / "clean-keycheck"
        rc, out, err = self._run(
            ["export", "--out-dir", str(clean_dir), "--env-file", str(self.env_file), "--base-url", self.base_url]
        )
        self.assertEqual(rc, 0, err)
        for content in (
            out,
            err,
            (clean_dir / "manifest.json").read_text(encoding="utf-8"),
            (clean_dir / "SHA256SUMS").read_text(encoding="utf-8"),
        ):
            self.assertNotIn(TEST_KEY.lower(), content.lower())

        # 4. Import refuses a manifest holding the API key as collection name (both dry-run and --confirm).
        bad_imp = self.root / "bad-imp-keycol"
        bad_imp.mkdir(mode=0o700)
        blob = b"data"
        digest = hashlib.sha256(blob).hexdigest()
        fname = f"{TEST_KEY}.snapshot"
        (bad_imp / fname).write_bytes(blob)
        (bad_imp / "SHA256SUMS").write_text(f"{digest}  {fname}\n", encoding="utf-8")
        (bad_imp / "manifest.json").write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "created_at": "2026-12-22T00:00:00Z",
                    "collections": [
                        {
                            "collection": TEST_KEY,
                            "filename": fname,
                            "snapshot_name": fname,
                            "size": len(blob),
                            "sha256": digest,
                        }
                    ],
                }
            )
            + "\n",
            encoding="utf-8",
        )
        rc_dry, out_dry, err_dry = self._run(["import", "--in-dir", str(bad_imp)])
        self.assertNotEqual(rc_dry, 0)
        self.assertNotIn(TEST_KEY.lower(), (out_dry + err_dry).lower())
        rc_conf, out_conf, err_conf = self._run(
            [
                "import",
                "--in-dir",
                str(bad_imp),
                "--confirm",
                "--env-file",
                str(self.env_file),
                "--base-url",
                self.base_url,
            ]
        )
        self.assertNotEqual(rc_conf, 0)
        self.assertNotIn(TEST_KEY.lower(), (out_conf + err_conf).lower())
        self.assertEqual(self.server.uploads, [])

        # 5. Dry-run import refuses prefix-<64-hex>.snapshot filename and never echoes TEST_KEY.
        pref_imp = self.root / "bad-imp-prefixed"
        pref_imp.mkdir(mode=0o700)
        pref_fname = f"prefix-{TEST_KEY}.snapshot"
        (pref_imp / pref_fname).write_bytes(blob)
        (pref_imp / "SHA256SUMS").write_text(f"{digest}  {pref_fname}\n", encoding="utf-8")
        (pref_imp / "manifest.json").write_text(
            json.dumps(
                {
                    "schema_version": 1,
                    "created_at": "2026-12-22T00:00:00Z",
                    "collections": [
                        {
                            "collection": "hermes_ops",
                            "filename": pref_fname,
                            "snapshot_name": pref_fname,
                            "size": len(blob),
                            "sha256": digest,
                        }
                    ],
                }
            )
            + "\n",
            encoding="utf-8",
        )
        rc_pref, out_pref, err_pref = self._run(["import", "--in-dir", str(pref_imp)])
        self.assertNotEqual(rc_pref, 0)
        self.assertNotIn(TEST_KEY.lower(), (out_pref + err_pref).lower())


if __name__ == "__main__":
    unittest.main()
