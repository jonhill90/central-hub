#!/usr/bin/env python3
"""Strict-FOSS GitHub App installation token minter for git/gh credential helpers.

Pure Python 3 standard library + `openssl` CLI for RS256 JWT signing (zero extra
Python dependencies). Reads a GitHub App PEM private key from a 0600/0400 file
or stdin, mints a short-lived 10-minute App JWT, and exchanges it for a scoped
1-hour installation access token via GitHub's REST API.

Never logs or prints the private key, App JWT, or installation token in errors.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

DIGITS_RE = re.compile(r"^[0-9]{1,20}$")
REPO_NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,100}$")
PERMISSION_RE = re.compile(r"^([a-z_]{1,40}):(read|write|admin)$")
DEFAULT_API_BASE = "https://api.github.com"
JWT_IAT_SKEW_SECONDS = 60
JWT_EXP_OFFSET_SECONDS = 540  # 10-minute total window (iat = now - 60, exp = now + 540)


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> None:
        raise urllib.error.HTTPError(req.full_url, code, "redirects_disabled", headers, fp)


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _validate_numeric_id(value: str, field_name: str) -> str:
    cleaned = str(value).strip()
    if not DIGITS_RE.fullmatch(cleaned):
        raise ValueError(f"{field_name} must be a positive numeric ID")
    return cleaned


ALLOWED_GITHUB_API_HOSTS = frozenset({"api.github.com"})


def _validate_api_base(api_base: str, *, allow_insecure_local: bool = False) -> str:
    cleaned = str(api_base).strip().rstrip("/")
    parsed = urllib.parse.urlparse(cleaned)
    host = (parsed.hostname or "").lower()
    if parsed.username or parsed.password:
        raise ValueError("api_base must not contain embedded credentials")
    if parsed.path not in ("", "/") or parsed.params or parsed.query or parsed.fragment:
        raise ValueError("api_base must not include a path, query, or fragment")
    if parsed.scheme == "https" and host in ALLOWED_GITHUB_API_HOSTS and parsed.port in (None, 443):
        return f"https://{host}"
    if (
        allow_insecure_local
        and parsed.scheme == "http"
        and host in ("127.0.0.1", "localhost", "::1")
    ):
        port_part = f":{parsed.port}" if parsed.port is not None else ""
        host_part = f"[{host}]" if ":" in host else host
        return f"http://{host_part}{port_part}"
    raise ValueError("api_base must target https://api.github.com (or loopback with --allow-insecure-local)")


def _validate_repos(repos: list[str]) -> list[str]:
    validated: list[str] = []
    for raw in repos:
        name = raw.strip()
        if not REPO_NAME_RE.fullmatch(name):
            raise ValueError("repository name contains invalid characters")
        if name not in validated:
            validated.append(name)
    return validated


def _parse_permissions(perms: list[str]) -> dict[str, str]:
    parsed: dict[str, str] = {}
    for raw in perms:
        match = PERMISSION_RE.fullmatch(raw.strip())
        if not match:
            raise ValueError("permission must be formatted as <scope>:<read|write|admin>")
        parsed[match.group(1)] = match.group(2)
    return parsed


def _validate_pem_bytes(pem_bytes: bytes) -> None:
    if b"-----BEGIN" not in pem_bytes or b"PRIVATE KEY-----" not in pem_bytes:
        raise ValueError("input does not look like a PEM private key")


def _check_key_file(key_path: Path, *, enforce_mode: bool = True) -> None:
    st = os.stat(key_path)
    if not stat.S_ISREG(st.st_mode):
        raise PermissionError("private key path must be a regular file")
    if enforce_mode and (st.st_mode & 0o077) != 0:
        raise PermissionError("private key file must not be accessible by group or others (use 0600 or 0400)")
    pem_bytes = key_path.read_bytes()
    _validate_pem_bytes(pem_bytes)


def _sign_rs256_with_openssl(signing_input: bytes, key_path: Path, *, openssl_bin: str = "openssl") -> bytes:
    proc = subprocess.run(
        [openssl_bin, "dgst", "-sha256", "-sign", str(key_path)],
        input=signing_input,
        capture_output=True,
        timeout=15,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout:
        raise RuntimeError(f"openssl RS256 signing failed (rc={proc.returncode})")
    return proc.stdout


def mint_app_jwt(
    app_id: str,
    *,
    key_file: Path | None = None,
    key_pem: bytes | None = None,
    now_epoch: int | None = None,
    openssl_bin: str = "openssl",
    enforce_mode: bool = True,
) -> str:
    app_id_v = _validate_numeric_id(app_id, "app_id")
    if (key_file is None) == (key_pem is None):
        raise ValueError("specify exactly one of key_file or key_pem")

    now = int(time.time()) if now_epoch is None else int(now_epoch)
    header_b64 = _b64url(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode("utf-8"))
    payload_b64 = _b64url(
        json.dumps(
            {
                "iat": now - JWT_IAT_SKEW_SECONDS,
                "exp": now + JWT_EXP_OFFSET_SECONDS,
                "iss": app_id_v,
            },
            separators=(",", ":"),
        ).encode("utf-8")
    )
    signing_input = f"{header_b64}.{payload_b64}".encode("ascii")

    if key_file is not None:
        _check_key_file(key_file, enforce_mode=enforce_mode)
        signature = _sign_rs256_with_openssl(signing_input, key_file, openssl_bin=openssl_bin)
        return f"{header_b64}.{payload_b64}.{_b64url(signature)}"

    assert key_pem is not None
    _validate_pem_bytes(key_pem)
    tmp_dir = Path(tempfile.mkdtemp(prefix="gh-app-key-"))
    os.chmod(tmp_dir, 0o700)
    tmp_key = tmp_dir / "key.pem"
    try:
        fd = os.open(tmp_key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            os.write(fd, key_pem)
        finally:
            os.close(fd)
        signature = _sign_rs256_with_openssl(signing_input, tmp_key, openssl_bin=openssl_bin)
        return f"{header_b64}.{payload_b64}.{_b64url(signature)}"
    finally:
        if tmp_key.exists():
            try:
                size = tmp_key.stat().st_size
                with open(tmp_key, "r+b") as fh:
                    fh.write(b"\x00" * size)
                    fh.flush()
            except OSError:
                pass
            try:
                tmp_key.unlink()
            except OSError:
                pass
        try:
            tmp_dir.rmdir()
        except OSError:
            pass


def exchange_installation_token(
    app_jwt: str,
    installation_id: str,
    *,
    repositories: list[str] | None = None,
    permissions: dict[str, str] | None = None,
    api_base: str = DEFAULT_API_BASE,
    allow_insecure_local: bool = False,
    timeout_s: int = 20,
) -> dict[str, Any]:
    inst_id = _validate_numeric_id(installation_id, "installation_id")
    base = _validate_api_base(api_base, allow_insecure_local=allow_insecure_local)
    endpoint = f"{base}/app/installations/{inst_id}/access_tokens"

    req_body: dict[str, Any] = {}
    if repositories:
        req_body["repositories"] = _validate_repos(repositories)
    if permissions:
        req_body["permissions"] = permissions

    data = json.dumps(req_body).encode("utf-8")
    req = urllib.request.Request(
        endpoint,
        data=data,
        headers={
            "Authorization": f"Bearer {app_jwt}",
            "Accept": "application/vnd.github+json",
            "Content-Type": "application/json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "central-hub-github-app-token/1.0",
        },
        method="POST",
    )
    opener = urllib.request.build_opener(_NoRedirectHandler())
    try:
        with opener.open(req, timeout=timeout_s) as resp:
            if resp.status not in (200, 201):
                raise RuntimeError(f"github_api_unexpected_status_{resp.status}")
            parsed = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as err:
        code = err.code
        err.close()
        if 300 <= code < 400:
            raise RuntimeError(f"github_api_redirect_rejected_{code}") from None
        raise RuntimeError(f"github_api_http_error_{code}") from None
    except urllib.error.URLError:
        raise RuntimeError("github_api_connection_failed") from None

    if not isinstance(parsed, dict) or not str(parsed.get("token", "")).strip():
        raise RuntimeError("github_api_missing_credential")
    return {
        "credential": str(parsed["token"]).strip(),
        "expires_at": str(parsed.get("expires_at", "")),
        "repository_selection": str(parsed.get("repository_selection", "")),
    }


def _write_credential_output(credential: str, fmt: str, git_host: str = "github.com") -> None:
    if fmt == "raw":
        sys.stdout.write(credential + "\n")
        return
    if fmt == "git-credential":
        lines = [
            "protocol=https",
            f"host={git_host}",
            "username=x-access-token",
            f"password={credential}",
            "",
        ]
        sys.stdout.write("\n".join(lines))
        return
    raise ValueError(f"unsupported output format: {fmt}")


def _parse_git_credential_stdin() -> dict[str, str]:
    fields: dict[str, str] = {}
    if sys.stdin.isatty():
        return fields
    for line in sys.stdin.read().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            fields[k.strip()] = v.strip()
    return fields


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Mint a short-lived scoped GitHub App installation token")
    parser.add_argument("--app-id", default=os.environ.get("GITHUB_APP_ID", ""), help="GitHub App numeric ID")
    parser.add_argument(
        "--installation-id",
        default=os.environ.get("GITHUB_APP_INSTALLATION_ID", ""),
        help="GitHub App installation numeric ID",
    )
    key_group = parser.add_mutually_exclusive_group(required=False)
    key_group.add_argument(
        "--private-key-file",
        default=os.environ.get("GITHUB_APP_PRIVATE_KEY_FILE", ""),
        help="Path to 0600/0400 PEM private key file",
    )
    key_group.add_argument(
        "--private-key-stdin",
        action="store_true",
        help="Read PEM private key from standard input",
    )
    parser.add_argument("--repo", action="append", default=[], help="Repeatable repository name to scope token to")
    parser.add_argument(
        "--permission",
        action="append",
        default=[],
        help="Repeatable permission scope as <name>:<read|write|admin> (e.g. contents:write)",
    )
    parser.add_argument("--api-base", default=DEFAULT_API_BASE, help="GitHub REST API base URL")
    parser.add_argument("--openssl-bin", default="openssl", help="Path to openssl executable")
    parser.add_argument(
        "--format",
        choices=("raw", "git-credential"),
        default="raw",
        help="Output format for gh or git credential helper integration",
    )
    parser.add_argument("--dry-run", action="store_true", help="Validate key and mint JWT locally without calling GitHub")
    parser.add_argument("--allow-insecure-local", action="store_true", help="Allow local loopback HTTP API base for tests")
    parser.add_argument("git_action", nargs="?", default="", help="Optional git credential helper action (get/store/erase)")

    args = parser.parse_args(argv)
    if args.format == "git-credential" and args.git_action in ("store", "erase"):
        return 0
    if args.format == "git-credential" and args.private_key_stdin:
        sys.stderr.write("github-app-token: --private-key-stdin cannot be combined with --format git-credential\n")
        return 2

    git_host = "github.com"
    if args.format == "git-credential":
        req_fields = _parse_git_credential_stdin()
        req_host = req_fields.get("host", "github.com")
        if req_host and req_host != "github.com":
            return 0
        git_host = req_host or "github.com"

    try:
        app_id = _validate_numeric_id(args.app_id, "app_id")
        inst_id = _validate_numeric_id(args.installation_id, "installation_id")
        repos = _validate_repos(args.repo)
        perms = _parse_permissions(args.permission)
        api_base = _validate_api_base(args.api_base, allow_insecure_local=args.allow_insecure_local)

        if args.private_key_stdin:
            pem_bytes = sys.stdin.buffer.read()
            app_jwt = mint_app_jwt(app_id, key_pem=pem_bytes, openssl_bin=args.openssl_bin)
        elif args.private_key_file:
            app_jwt = mint_app_jwt(app_id, key_file=Path(args.private_key_file), openssl_bin=args.openssl_bin)
        else:
            raise ValueError("specify --private-key-file or --private-key-stdin")

        segments = app_jwt.split(".")
        if len(segments) != 3 or not all(segments):
            raise RuntimeError("signed JWT structure invalid")

        if args.dry_run:
            summary = {
                "dry_run": True,
                "ok": True,
                "app_id": app_id,
                "installation_id": inst_id,
                "endpoint": f"{api_base}/app/installations/{inst_id}/access_tokens",
                "repositories": repos,
                "permissions": perms,
                "jwt_valid_window_seconds": JWT_IAT_SKEW_SECONDS + JWT_EXP_OFFSET_SECONDS,
                "token_redacted": True,
            }
            sys.stdout.write(json.dumps(summary, indent=2, sort_keys=True) + "\n")
            return 0

        exchanged = exchange_installation_token(
            app_jwt,
            inst_id,
            repositories=repos or None,
            permissions=perms or None,
            api_base=api_base,
            allow_insecure_local=args.allow_insecure_local,
        )
        _write_credential_output(exchanged["credential"], args.format, git_host=git_host)
        return 0
    except Exception as exc:
        # Never leak key bytes, JWTs, or installation credentials on error paths.
        sys.stderr.write(f"github-app-token: error: {type(exc).__name__}: {exc}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
