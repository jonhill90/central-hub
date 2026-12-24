"""Unit tests for OPS-05 strict-FOSS GitHub App installation token CLI and manifest."""

from __future__ import annotations

import base64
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
AGENT_BOX_FILES = REPO_ROOT / "hosts" / "ansible" / "roles" / "agent_box" / "files"
SCRIPT_PATH = AGENT_BOX_FILES / "github-app-token.py"
MANIFEST_PATH = AGENT_BOX_FILES / "hill90-agent-bot-app-manifest.json"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


gh_mod = _load_module("github_app_token", SCRIPT_PATH)


def _b64url_decode(segment: str) -> bytes:
    padding = "=" * ((4 - len(segment) % 4) % 4)
    return base64.urlsafe_b64decode(segment + padding)


class GitHubAppTokenTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tmp = Path(tempfile.mkdtemp(prefix="test-gh-app-token-"))
        os.chmod(cls.tmp, 0o700)
        cls.priv_key = cls.tmp / "test-app.pem"
        cls.pub_key = cls.tmp / "test-app.pub.pem"
        subprocess.run(
            ["openssl", "genrsa", "-out", str(cls.priv_key), "2048"],
            check=True,
            capture_output=True,
        )
        os.chmod(cls.priv_key, 0o600)
        subprocess.run(
            ["openssl", "rsa", "-in", str(cls.priv_key), "-pubout", "-out", str(cls.pub_key)],
            check=True,
            capture_output=True,
        )

    @classmethod
    def tearDownClass(cls) -> None:
        for child in sorted(cls.tmp.rglob("*"), reverse=True):
            if child.is_file():
                child.unlink()
            else:
                child.rmdir()
        cls.tmp.rmdir()

    def _verify_rs256_jwt(self, jwt_token: str) -> tuple[dict[str, Any], dict[str, Any]]:
        parts = jwt_token.split(".")
        self.assertEqual(len(parts), 3)
        header = json.loads(_b64url_decode(parts[0]).decode("utf-8"))
        payload = json.loads(_b64url_decode(parts[1]).decode("utf-8"))
        sig_bytes = _b64url_decode(parts[2])
        signing_input = f"{parts[0]}.{parts[1]}".encode("ascii")

        sig_file = self.tmp / "jwt.sig"
        sig_file.write_bytes(sig_bytes)
        try:
            verify = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(self.pub_key), "-signature", str(sig_file)],
                input=signing_input,
                capture_output=True,
                check=False,
            )
            self.assertEqual(verify.returncode, 0, verify.stderr.decode("utf-8", errors="ignore"))
        finally:
            sig_file.unlink(missing_ok=True)
        return header, payload

    def test_mints_cryptographically_valid_rs256_jwt_from_file_and_stdin(self) -> None:
        jwt_from_file = gh_mod.mint_app_jwt("123456", key_file=self.priv_key, now_epoch=1700000000)
        header, payload = self._verify_rs256_jwt(jwt_from_file)
        self.assertEqual(header, {"alg": "RS256", "typ": "JWT"})
        self.assertEqual(payload["iss"], "123456")
        self.assertEqual(payload["iat"], 1699999940)
        self.assertEqual(payload["exp"], 1700000540)
        self.assertEqual(payload["exp"] - payload["iat"], 600)

        pem_bytes = self.priv_key.read_bytes()
        jwt_from_stdin = gh_mod.mint_app_jwt("123456", key_pem=pem_bytes, now_epoch=1700000000)
        self.assertEqual(jwt_from_file, jwt_from_stdin)

    def test_refuses_group_or_world_readable_key_file(self) -> None:
        bad_key = self.tmp / "bad-mode.pem"
        bad_key.write_bytes(self.priv_key.read_bytes())
        os.chmod(bad_key, 0o644)
        try:
            with self.assertRaises(PermissionError):
                gh_mod.mint_app_jwt("123456", key_file=bad_key)
        finally:
            bad_key.unlink(missing_ok=True)

    def test_refuses_non_github_api_base(self) -> None:
        for bad_url in (
            "https://evil.example.test",
            "https://user:pass@api.github.com",
            "https://api.github.com:8443",
            "https://api.github.com/other",
            "https://api.github.com?x=1",
            "https://api.github.com#frag",
        ):
            with self.assertRaises(ValueError, msg=f"should reject {bad_url}"):
                gh_mod._validate_api_base(bad_url)
        self.assertEqual(gh_mod._validate_api_base("https://api.github.com/"), "https://api.github.com")

    def test_dry_run_validates_key_without_printing_secret(self) -> None:
        proc = subprocess.run(
            [
                sys.executable,
                "-I",
                str(SCRIPT_PATH),
                "--app-id",
                "123456",
                "--installation-id",
                "987654",
                "--private-key-stdin",
                "--repo",
                "central-hub",
                "--permission",
                "contents:write",
                "--permission",
                "pull_requests:write",
                "--dry-run",
            ],
            input=self.priv_key.read_bytes(),
            capture_output=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr.decode("utf-8", errors="ignore"))
        stdout = proc.stdout.decode("utf-8")
        self.assertNotIn("PRIVATE KEY", stdout)
        data = json.loads(stdout)
        self.assertTrue(data["dry_run"])
        self.assertTrue(data["ok"])
        self.assertTrue(data["token_redacted"])
        self.assertEqual(data["repositories"], ["central-hub"])
        self.assertEqual(data["permissions"], {"contents": "write", "pull_requests": "write"})
        self.assertEqual(data["jwt_valid_window_seconds"], 600)

    def test_installation_token_exchange_raw_and_git_credential_formats(self) -> None:
        captured: list[dict[str, Any]] = []
        status_code = [201]

        class MockGitHub(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args: Any) -> None:
                return

            def do_POST(self) -> None:
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                captured.append(
                    {
                        "path": self.path,
                        "auth": self.headers.get("Authorization"),
                        "body": body,
                    }
                )
                if status_code[0] == 302:
                    self.send_response(302)
                    self.send_header("Location", "http://127.0.0.1:9/exfiltrate")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if status_code[0] != 201:
                    err = b'{"message":"Bad credentials"}'
                    self.send_response(status_code[0])
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(err)))
                    self.end_headers()
                    self.wfile.write(err)
                    return
                resp = json.dumps(
                    {
                        "token": "ghs_ephemeral_test_installation_token_12345",
                        "expires_at": "2026-12-16T08:00:00Z",
                        "repository_selection": "selected",
                    }
                ).encode("utf-8")
                self.send_response(201)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(resp)))
                self.end_headers()
                self.wfile.write(resp)

        srv = ThreadingHTTPServer(("127.0.0.1", 0), MockGitHub)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        api_base = f"http://127.0.0.1:{srv.server_address[1]}"
        try:
            # 1. Raw output
            proc_raw = subprocess.run(
                [
                    sys.executable,
                    "-I",
                    str(SCRIPT_PATH),
                    "--app-id",
                    "123456",
                    "--installation-id",
                    "987654",
                    "--private-key-file",
                    str(self.priv_key),
                    "--repo",
                    "central-hub",
                    "--permission",
                    "contents:write",
                    "--api-base",
                    api_base,
                    "--allow-insecure-local",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_raw.returncode, 0, proc_raw.stderr)
            self.assertEqual(proc_raw.stdout.strip(), "ghs_ephemeral_test_installation_token_12345")
            self.assertEqual(captured[-1]["path"], "/app/installations/987654/access_tokens")
            self.assertEqual(captured[-1]["body"], {"permissions": {"contents": "write"}, "repositories": ["central-hub"]})
            bearer_jwt = captured[-1]["auth"].removeprefix("Bearer ")
            self._verify_rs256_jwt(bearer_jwt)

            # 2. git-credential output
            proc_git = subprocess.run(
                [
                    sys.executable,
                    "-I",
                    str(SCRIPT_PATH),
                    "--app-id",
                    "123456",
                    "--installation-id",
                    "987654",
                    "--private-key-file",
                    str(self.priv_key),
                    "--api-base",
                    api_base,
                    "--allow-insecure-local",
                    "--format",
                    "git-credential",
                    "get",
                ],
                input="protocol=https\nhost=github.com\n\n",
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_git.returncode, 0, proc_git.stderr)
            self.assertIn("username=x-access-token\n", proc_git.stdout)
            self.assertIn("password=ghs_ephemeral_test_installation_token_12345\n", proc_git.stdout)

            # 3. Error path must never leak JWT or key
            status_code[0] = 401
            proc_err = subprocess.run(
                [
                    sys.executable,
                    "-I",
                    str(SCRIPT_PATH),
                    "--app-id",
                    "123456",
                    "--installation-id",
                    "987654",
                    "--private-key-file",
                    str(self.priv_key),
                    "--api-base",
                    api_base,
                    "--allow-insecure-local",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_err.returncode, 1)
            self.assertIn("github_api_http_error_401", proc_err.stderr)
            self.assertNotIn("PRIVATE KEY", proc_err.stderr)
            self.assertNotIn(bearer_jwt, proc_err.stderr)

            # 4. HTTP 302 redirect must be rejected without forwarding JWT
            status_code[0] = 302
            proc_redir = subprocess.run(
                [
                    sys.executable,
                    "-I",
                    str(SCRIPT_PATH),
                    "--app-id",
                    "123456",
                    "--installation-id",
                    "987654",
                    "--private-key-file",
                    str(self.priv_key),
                    "--api-base",
                    api_base,
                    "--allow-insecure-local",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_redir.returncode, 1)
            self.assertIn("github_api_redirect_rejected_302", proc_redir.stderr)
            self.assertNotIn(bearer_jwt, proc_redir.stderr)
        finally:
            srv.shutdown()
            srv.server_close()

    def test_manifest_is_least_privilege_and_public_repo_hygienic(self) -> None:
        private_ip_re = re.compile(r"\b(?:10\.\d+\.\d+\.\d+|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+|192\.168\.\d+\.\d+)\b")
        raw = MANIFEST_PATH.read_text(encoding="utf-8")
        self.assertIsNone(private_ip_re.search(raw))
        self.assertNotIn(".ts.net", raw)
        manifest = json.loads(raw)
        self.assertEqual(manifest["name"], "hill90-agent-bot")
        self.assertFalse(manifest["public"])
        self.assertEqual(manifest["hook_attributes"], {"active": False})
        self.assertEqual(manifest["default_events"], [])
        self.assertEqual(
            manifest["default_permissions"],
            {
                "checks": "read",
                "contents": "write",
                "metadata": "read",
                "pull_requests": "write",
                "statuses": "read",
            },
        )
        self.assertTrue(manifest["url"].startswith("https://example.com/"))
        self.assertTrue(manifest["redirect_url"].startswith("https://example.com/"))

    def test_agent_box_enables_ghapp_cli_and_fixes_unpacked_cli_umask(self) -> None:
        role_dir = REPO_ROOT / "hosts" / "ansible" / "roles" / "agent_box"
        defaults = (role_dir / "defaults" / "main.yml").read_text(encoding="utf-8")
        arg_specs = (role_dir / "meta" / "argument_specs.yml").read_text(encoding="utf-8")
        tasks = (role_dir / "tasks" / "main.yml").read_text(encoding="utf-8")

        self.assertRegex(defaults, r"(?m)^agent_box_github_app_token_cli_enabled:\s+true$")
        self.assertRegex(
            arg_specs,
            r"agent_box_github_app_token_cli_enabled:\s*\n\s*type:\s*bool\s*\n\s*default:\s*true",
        )

        expected_trees = [
            (
                "{{ agent_box_libexec_dir }}/gh-{{ agent_box_gh_version }}/gh_{{ agent_box_gh_version }}_linux_amd64",
                "agent_box_gh_dir",
                "agent_box_gh_tarball",
            ),
            (
                "{{ agent_box_libexec_dir }}/gcloud-{{ agent_box_gcloud_version }}/google-cloud-sdk",
                "agent_box_gcloud_dir",
                "agent_box_gcloud_tarball",
            ),
        ]
        for tree_path, dir_reg, tarball_reg in expected_trees:
            pattern = (
                r"ansible\.builtin\.file:\s*\n"
                r"\s*path:\s*\"" + re.escape(tree_path) + r"\"\s*\n"
                r"\s*state:\s*directory\s*\n"
                r"\s*owner:\s*root\s*\n"
                r"\s*group:\s*root\s*\n"
                r"\s*mode:\s*\"a\+rX\"\s*\n"
                r"\s*recurse:\s*true\s*\n"
                r"\s*when:\s*not \(ansible_check_mode and \(agent_box_downloads_dir is changed or "
                + re.escape(dir_reg)
                + r" is changed or "
                + re.escape(tarball_reg)
                + r" is changed\)\)"
            )
            self.assertRegex(tasks, pattern)


if __name__ == "__main__":
    unittest.main()
