#!/usr/bin/env python3
"""Least-privilege localhost delegation bridge for the Paperclip orchestrator.

Reads its API token outside agent sandboxes from a 0600 file and only permits
delegating child issues to explicitly allowlisted specialist agents and projects.
All identifiers, paths, and endpoints are supplied via JSON config or environment
variables (no hardcoded private IDs, hostnames, or secrets).
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import re
import stat
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

MAX_BODY_BYTES = 65536
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
DEFAULT_API_URL = "http://paperclip-api:3100"
DEFAULT_ALLOWED_API_HOSTS = frozenset({"127.0.0.1", "localhost", "::1", "paperclip-api"})
DEFAULT_BIND_HOST = "127.0.0.1"
DEFAULT_BIND_PORT = 8649
DEFAULT_TOKEN_FILE = "/opt/data/paperclip-orchestrator-token"


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> None:
        raise urllib.error.HTTPError(req.full_url, code, "redirects_disabled", headers, fp)


@dataclass(frozen=True)
class BridgeConfig:
    api_url: str
    company_id: str
    token_file: Path
    allowed_projects: frozenset[str]
    allowed_agents: frozenset[str]
    bind_host: str = DEFAULT_BIND_HOST
    bind_port: int = DEFAULT_BIND_PORT
    timeout_s: int = 20
    allow_non_loopback: bool = False
    enforce_token_mode: bool = True
    budget_sentinel_path: Path | None = None


def _validate_api_url(url: str, allowed_hosts: frozenset[str] = DEFAULT_ALLOWED_API_HOSTS) -> str:
    parsed = urllib.parse.urlparse(url.strip())
    host = (parsed.hostname or "").lower()
    if parsed.scheme not in ("http", "https") or not parsed.netloc or not host:
        raise ValueError("api_url must be a valid http:// or https:// URL")
    if parsed.username or parsed.password:
        raise ValueError("api_url must not contain embedded credentials")
    if parsed.path not in ("", "/") or parsed.params or parsed.query or parsed.fragment:
        raise ValueError("api_url must not include a path, query, or fragment")
    if host not in allowed_hosts:
        raise ValueError("api_url host is not in allowed_api_hosts")
    if parsed.scheme == "http" and host not in DEFAULT_ALLOWED_API_HOSTS:
        raise ValueError("plain http:// api_url is only permitted for loopback or internal paperclip-api")
    return url.strip().rstrip("/")


def _validate_bind_host(host: str, allow_non_loopback: bool) -> str:
    host_clean = host.strip()
    if not host_clean:
        raise ValueError("bind_host must not be empty")
    if allow_non_loopback:
        return host_clean
    if host_clean == "localhost":
        return host_clean
    try:
        addr = ipaddress.ip_address(host_clean)
    except ValueError as exc:
        raise ValueError("bind_host must be a loopback address") from exc
    if not addr.is_loopback:
        raise ValueError("bind_host must be a loopback address")
    return host_clean


def _validate_safe_id(value: str, field_name: str) -> str:
    val = str(value).strip()
    if not SAFE_ID_RE.fullmatch(val):
        raise ValueError(f"{field_name} must match {SAFE_ID_RE.pattern}")
    return val


def _parse_id_list(raw: Any) -> frozenset[str]:
    if raw is None:
        return frozenset()
    if isinstance(raw, str):
        items = [part.strip() for part in raw.split(",") if part.strip()]
    elif isinstance(raw, (list, tuple, set, frozenset)):
        items = [str(part).strip() for part in raw if str(part).strip()]
    else:
        raise ValueError("allowlist must be a list or comma-separated string")
    return frozenset(_validate_safe_id(item, "allowlist entry") for item in items)


def load_config(config_path: str | None = None, env: dict[str, str] | None = None) -> BridgeConfig:
    env_map = env if env is not None else os.environ
    file_data: dict[str, Any] = {}
    effective_path = config_path or env_map.get("PAPERCLIP_BRIDGE_CONFIG", "").strip()
    if effective_path:
        with open(effective_path, "r", encoding="utf-8") as fh:
            loaded = json.load(fh)
        if not isinstance(loaded, dict):
            raise ValueError("config file must contain a JSON object")
        file_data = loaded

    extra_hosts_raw = file_data.get("allowed_api_hosts", [])
    extra_hosts = frozenset(str(h).strip().lower() for h in extra_hosts_raw if str(h).strip())
    api_url = _validate_api_url(
        env_map.get("PAPERCLIP_API_URL") or str(file_data.get("api_url") or DEFAULT_API_URL),
        allowed_hosts=DEFAULT_ALLOWED_API_HOSTS | extra_hosts,
    )
    company_id_raw = env_map.get("PAPERCLIP_COMPANY_ID") or str(file_data.get("company_id") or "")
    company_id = _validate_safe_id(company_id_raw, "company_id")

    token_file_str = env_map.get("PAPERCLIP_TOKEN_FILE") or str(
        file_data.get("token_file") or DEFAULT_TOKEN_FILE
    )
    allowed_projects = _parse_id_list(
        env_map.get("PAPERCLIP_ALLOWED_PROJECTS")
        if "PAPERCLIP_ALLOWED_PROJECTS" in env_map
        else file_data.get("allowed_projects", [])
    )
    allowed_agents = _parse_id_list(
        env_map.get("PAPERCLIP_ALLOWED_AGENTS")
        if "PAPERCLIP_ALLOWED_AGENTS" in env_map
        else file_data.get("allowed_agents", [])
    )
    allow_non_loopback = bool(file_data.get("allow_non_loopback", False))
    bind_host = _validate_bind_host(
        env_map.get("PAPERCLIP_BRIDGE_HOST") or str(file_data.get("bind_host") or DEFAULT_BIND_HOST),
        allow_non_loopback=allow_non_loopback,
    )
    bind_port_raw = env_map.get("PAPERCLIP_BRIDGE_PORT") or file_data.get("bind_port", DEFAULT_BIND_PORT)
    bind_port = int(bind_port_raw)
    if not (0 <= bind_port <= 65535):
        raise ValueError("bind_port must be between 0 and 65535")

    timeout_s = int(file_data.get("timeout_s", 20))
    if not (1 <= timeout_s <= 120):
        raise ValueError("timeout_s must be between 1 and 120")

    enforce_token_mode = bool(file_data.get("enforce_token_mode", True))
    sentinel_raw = (
        env_map.get("PAPERCLIP_BUDGET_SENTINEL_FILE")
        or str(file_data.get("budget_sentinel_path") or "")
    ).strip()
    budget_sentinel_path = Path(sentinel_raw) if sentinel_raw else None
    return BridgeConfig(
        api_url=api_url,
        company_id=company_id,
        token_file=Path(token_file_str),
        allowed_projects=allowed_projects,
        allowed_agents=allowed_agents,
        bind_host=bind_host,
        bind_port=bind_port,
        timeout_s=timeout_s,
        allow_non_loopback=allow_non_loopback,
        enforce_token_mode=enforce_token_mode,
        budget_sentinel_path=budget_sentinel_path,
    )


def _is_budget_paused(sentinel_path: Path | None) -> tuple[bool, str | None]:
    """Fail-closed OPS-02 auto-pause sentinel check."""
    if sentinel_path is None:
        return False, None
    try:
        if not sentinel_path.exists():
            return False, None
        doc = json.loads(sentinel_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return True, "sentinel_unreadable_fail_closed"
    if not isinstance(doc, dict):
        return True, "sentinel_invalid_fail_closed"
    schema_version = doc.get("schema_version")
    if isinstance(schema_version, bool) or schema_version != 1 or not isinstance(doc.get("paused"), bool):
        return True, "sentinel_invalid_fail_closed"
    raw_status = doc.get("status")
    if not isinstance(raw_status, str) or not SAFE_ID_RE.fullmatch(raw_status.strip()):
        return True, "sentinel_invalid_fail_closed"
    status = raw_status.strip()
    if doc["paused"] is False and status == "OK":
        return False, None
    return True, status if doc["paused"] is True else "sentinel_invalid_fail_closed"


def _read_bearer_credential(token_path: Path, enforce_mode: bool) -> str:
    st = os.stat(token_path)
    if not stat.S_ISREG(st.st_mode):
        raise PermissionError("token_file must be a regular file")
    if enforce_mode and (st.st_mode & 0o077) != 0:
        raise PermissionError("token_file permissions must not grant group or other access")
    with open(token_path, "r", encoding="utf-8") as fh:
        value = fh.read().strip()
    if not value:
        raise ValueError("token_file is empty")
    return value


def build_handler(config: BridgeConfig) -> type[BaseHTTPRequestHandler]:
    class DelegationHandler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def _send(self, code: int, obj: dict[str, Any]) -> None:
            body = json.dumps(obj, sort_keys=True).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            if self.path == "/health":
                paused, sentinel_status = _is_budget_paused(config.budget_sentinel_path)
                payload: dict[str, Any] = {
                    "status": "paused" if paused else "ok",
                    "allowed_agents": len(config.allowed_agents),
                    "allowed_projects": len(config.allowed_projects),
                }
                if config.budget_sentinel_path is not None:
                    payload["budget_paused"] = paused
                if sentinel_status:
                    payload["sentinel_status"] = sentinel_status
                self._send(200, payload)
                return
            self._send(404, {"error": "not_found"})

        def do_POST(self) -> None:
            if self.path != "/delegate":
                self._send(404, {"error": "not_found"})
                return
            paused, sentinel_status = _is_budget_paused(config.budget_sentinel_path)
            if paused:
                self._send(
                    503,
                    {
                        "error": "budget_kill_switch_active",
                        "sentinel_status": sentinel_status or "KILL_SWITCH",
                    },
                )
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send(400, {"error": "invalid_content_length"})
                return
            if length <= 0 or length > MAX_BODY_BYTES:
                self._send(413 if length > MAX_BODY_BYTES else 400, {"error": "invalid_body_length"})
                return
            try:
                req_data = json.loads(self.rfile.read(length).decode("utf-8"))
                if not isinstance(req_data, dict):
                    raise ValueError("body must be a JSON object")
            except Exception:
                self._send(400, {"error": "invalid_json"})
                return

            parent_id = str(req_data.get("parentId", "")).strip()
            project_id = str(req_data.get("projectId", "")).strip()
            assignee_id = str(req_data.get("assigneeAgentId", "")).strip()
            title = str(req_data.get("title", "")).strip()[:200]
            desc = str(req_data.get("description", "")).strip()[:4000]
            priority = str(req_data.get("priority", "medium")).strip().lower()
            if priority not in ("low", "medium", "high", "urgent"):
                priority = "medium"

            if (
                not SAFE_ID_RE.fullmatch(parent_id)
                or not config.allowed_projects
                or not config.allowed_agents
                or project_id not in config.allowed_projects
                or assignee_id not in config.allowed_agents
                or not title
            ):
                self._send(400, {"error": "allowlist_or_field_validation_failed"})
                return

            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            payload = json.dumps(
                {
                    "parentId": parent_id,
                    "projectId": project_id,
                    "assigneeAgentId": assignee_id,
                    "status": "todo",
                    "priority": priority,
                    "title": title,
                    "description": desc,
                }
            ).encode("utf-8")

            req = urllib.request.Request(
                f"{config.api_url}/api/companies/{config.company_id}/issues",
                data=payload,
                headers={
                    "Content-Type": "application/json",
                    "Authorization": f"Bearer {credential}",
                },
                method="POST",
            )
            opener = urllib.request.build_opener(_NoRedirectHandler())
            try:
                with opener.open(req, timeout=config.timeout_s) as resp:
                    body = json.loads(resp.read().decode("utf-8"))
                    self._send(
                        resp.status,
                        {
                            "id": body.get("id"),
                            "identifier": body.get("identifier"),
                            "parentId": body.get("parentId"),
                            "projectId": body.get("projectId"),
                            "assigneeAgentId": body.get("assigneeAgentId"),
                            "status": body.get("status"),
                        },
                    )
            except urllib.error.HTTPError as err:
                code = err.code
                err.close()
                if 300 <= code < 400:
                    self._send(502, {"error": "upstream_redirect_rejected", "status": code})
                else:
                    self._send(code, {"error": "upstream_http_error", "status": code})
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})

    return DelegationHandler


def create_server(config: BridgeConfig) -> ThreadingHTTPServer:
    return ThreadingHTTPServer((config.bind_host, config.bind_port), build_handler(config))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Least-privilege Paperclip localhost delegation bridge")
    parser.add_argument("--config", default=None, help="Path to JSON configuration file")
    parser.add_argument("--check-config", action="store_true", help="Validate configuration and exit")
    args = parser.parse_args(argv)

    try:
        cfg = load_config(args.config)
    except Exception as exc:
        sys.stderr.write(f"paperclip-delegation-bridge: configuration error: {exc}\n")
        return 2

    if args.check_config:
        summary = {
            "ok": True,
            "api_url": cfg.api_url,
            "bind_host": cfg.bind_host,
            "bind_port": cfg.bind_port,
            "allowed_projects": len(cfg.allowed_projects),
            "allowed_agents": len(cfg.allowed_agents),
        }
        sys.stdout.write(json.dumps(summary, sort_keys=True) + "\n")
        return 0

    server = create_server(cfg)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
