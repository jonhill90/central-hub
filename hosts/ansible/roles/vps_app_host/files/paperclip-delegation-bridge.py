#!/usr/bin/env python3
"""Least-privilege localhost delegation, diagnostics, and routine-control bridge for Paperclip.

Reads its API tokens outside agent sandboxes from 0600 files and exposes only
explicitly allowlisted loopback endpoints:
  - GET  /health
  - GET  /agents
  - GET  /routines
  - GET  /visibility
  - GET  /issues?status=blocked,in_progress,todo&limit=25
  - GET  /issues/<uuid>
  - GET  /issues/<uuid>/runs
  - POST /issues/<uuid>/disposition
  - POST /routines/<uuid>/pause   (opt-in allowlist + audited)
  - POST /routines/<uuid>/resume  (opt-in allowlist + audited)
  - POST /delegate

All identifiers, paths, and endpoints are supplied via JSON config or environment
variables (no hardcoded private IDs, hostnames, or secrets).
"""

from __future__ import annotations

import argparse
import datetime as dt
import hmac
import ipaddress
import json
import os
import re
import stat
import sys
import threading
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

MAX_BODY_BYTES = 65536
MAX_AUDIT_LINE_BYTES = 65536
MAX_ROUTINE_TRIGGERS = 100
MAX_UPSTREAM_BYTES = 8 * 1024 * 1024
MAX_COMMENT_CHARS = 8000
MAX_REASON_CHARS = 500
MAX_ERROR_CHARS = 300
MAX_LIST_LIMIT = 100
DEFAULT_LIST_LIMIT = 25
MAX_ISSUE_COMMENTS = 10
MAX_ISSUE_RUNS = 20
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")
UUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
ISSUE_DETAIL_PATH_RE = re.compile(r"^/issues/([^/]+)$")
ISSUE_RUNS_PATH_RE = re.compile(r"^/issues/([^/]+)/runs$")
ISSUE_DISPOSITION_PATH_RE = re.compile(r"^/issues/([^/]+)/disposition$")
ROUTINE_CONTROL_PATH_RE = re.compile(r"^/routines/([^/]+)/(pause|resume)$")
ALLOWED_LIST_STATUSES = frozenset(
    {"backlog", "todo", "in_progress", "in_review", "blocked", "done", "cancelled"}
)
DEFAULT_LIST_STATUSES = ("blocked", "in_progress", "todo")
ALLOWED_DISPOSITION_STATUSES = frozenset({"done", "blocked", "in_review"})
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
    agent_token_files: tuple[tuple[str, Path], ...] = ()
    allowed_routine_controls: frozenset[str] = frozenset()
    audit_log_path: Path | None = None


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


def _parse_agent_token_files(raw: Any) -> tuple[tuple[str, Path], ...]:
    if raw is None or raw == "":
        return ()
    data = raw
    if isinstance(raw, str):
        loaded = json.loads(raw)
        if not isinstance(loaded, dict):
            raise ValueError("agent_token_files must be a JSON object mapping agent IDs to file paths")
        data = loaded
    if not isinstance(data, dict):
        raise ValueError("agent_token_files must be a mapping of agent IDs to file paths")
    pairs: list[tuple[str, Path]] = []
    for key, val in sorted(data.items()):
        agent_id = _validate_safe_id(str(key), "agent_token_files key")
        path_str = str(val).strip()
        if not path_str:
            raise ValueError(f"agent_token_files path for {agent_id} must not be empty")
        pairs.append((agent_id, Path(path_str)))
    return tuple(pairs)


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
    agent_token_files = _parse_agent_token_files(
        env_map.get("PAPERCLIP_AGENT_TOKEN_FILES")
        if "PAPERCLIP_AGENT_TOKEN_FILES" in env_map
        else file_data.get("agent_token_files", {})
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
    allowed_routine_controls = _parse_id_list(
        env_map.get("PAPERCLIP_ALLOWED_ROUTINE_CONTROLS")
        if "PAPERCLIP_ALLOWED_ROUTINE_CONTROLS" in env_map
        else file_data.get("allowed_routine_controls", [])
    )
    audit_raw = (
        env_map.get("PAPERCLIP_BRIDGE_AUDIT_LOG")
        or str(file_data.get("audit_log_path") or "")
    ).strip()
    audit_log_path = Path(audit_raw) if audit_raw else None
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
        agent_token_files=agent_token_files,
        allowed_routine_controls=allowed_routine_controls,
        audit_log_path=audit_log_path,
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


def _str(value: Any, limit: int = 200) -> str | None:
    return value[:limit] if isinstance(value, str) else None


def _safe_code(value: Any) -> str | None:
    if isinstance(value, str):
        stripped = value.strip()
        if SAFE_ID_RE.fullmatch(stripped):
            return stripped
    return None


def _int(value: Any) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None


def _num(value: Any) -> float | None:
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def _sanitize_issue_summary(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": _str(item.get("id"), 128),
        "identifier": _str(item.get("identifier"), 64),
        "status": _str(item.get("status"), 64),
        "title": _str(item.get("title"), 240),
        "assigneeAgentId": _str(item.get("assigneeAgentId"), 128),
        "updatedAt": _str(item.get("updatedAt"), 64),
        "parentId": _str(item.get("parentId"), 128),
    }


def _sanitize_comment(item: dict[str, Any]) -> dict[str, Any]:
    raw_body = item.get("body")
    body_text = raw_body[:1000] if isinstance(raw_body, str) else ""
    return {
        "id": _str(item.get("id"), 128),
        "authorAgentId": _str(item.get("authorAgentId"), 128),
        "authorUserId": _str(item.get("authorUserId"), 128),
        "createdAt": _str(item.get("createdAt"), 64),
        "body": body_text,
    }


def _sanitize_agent(item: dict[str, Any]) -> dict[str, Any]:
    cfg = item.get("adapterConfig")
    profile = _safe_code(cfg.get("profile")) if isinstance(cfg, dict) else None
    return {
        "id": _str(item.get("id"), 128),
        "name": _str(item.get("name"), 128),
        "role": _str(item.get("role"), 64),
        "status": _str(item.get("status"), 64),
        "adapterType": _str(item.get("adapterType"), 64),
        "profile": profile,
        "lastHeartbeatAt": _str(item.get("lastHeartbeatAt"), 64),
        "hasErrorReason": bool(item.get("errorReason")),
    }


def _sanitize_trigger(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": _str(item.get("id"), 128),
        "kind": _str(item.get("kind"), 64),
        "enabled": bool(item.get("enabled")),
        "cronExpression": _str(item.get("cronExpression"), 128),
        "timezone": _str(item.get("timezone"), 64),
        "nextRunAt": _str(item.get("nextRunAt"), 64),
        "lastFiredAt": _str(item.get("lastFiredAt"), 64),
    }


def _sanitize_routine(item: dict[str, Any]) -> dict[str, Any]:
    raw_triggers = item.get("triggers")
    triggers = (
        [_sanitize_trigger(t) for t in raw_triggers if isinstance(t, dict)]
        if isinstance(raw_triggers, list)
        else []
    )
    return {
        "id": _str(item.get("id"), 128),
        "title": _str(item.get("title"), 240),
        "status": _str(item.get("status"), 64),
        "concurrencyPolicy": _str(item.get("concurrencyPolicy"), 64),
        "assigneeAgentId": _str(item.get("assigneeAgentId"), 128),
        "updatedAt": _str(item.get("updatedAt"), 64),
        "triggers": triggers,
    }


def _sanitize_run(item: dict[str, Any]) -> dict[str, Any]:
    return {
        "id": _str(item.get("id"), 128),
        "status": _str(item.get("status"), 64),
        "agentId": _str(item.get("agentId"), 128),
        "invocationSource": _str(item.get("invocationSource"), 64),
        "errorCode": _safe_code(item.get("errorCode")),
        "hasError": bool(item.get("error")),
        "exitCode": _int(item.get("exitCode")),
        "startedAt": _str(item.get("startedAt"), 64),
        "finishedAt": _str(item.get("finishedAt"), 64),
        "createdAt": _str(item.get("createdAt"), 64),
        "inputTokens": _int(item.get("inputTokens")),
        "outputTokens": _int(item.get("outputTokens")),
        "costUsd": _num(item.get("costUsd")),
    }


def _open_audit_fd(audit_path: Path) -> int:
    """Open audit_path with component-by-component O_NOFOLLOW traversal, returning a retained fd.

    Verifies the target is a regular file (S_ISREG), not hard-linked (st_nlink == 1),
    owned by the effective UID, and locked to mode 0600.
    """
    if not audit_path.is_absolute():
        raise PermissionError("audit_log_path must be an absolute path")
    parts = [p for p in audit_path.parts if p != os.sep]
    if not parts or any(p in ("", ".", "..") for p in parts):
        raise PermissionError("audit_log_path contains invalid path segments")
    dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    cur_fd = os.open(os.sep, dir_flags)
    try:
        parents, leaf = parts[:-1], parts[-1]
        for idx, part in enumerate(parents):
            try:
                nxt = os.open(part, dir_flags, dir_fd=cur_fd)
            except FileNotFoundError:
                if idx == len(parents) - 1:
                    os.mkdir(part, 0o700, dir_fd=cur_fd)
                    nxt = os.open(part, dir_flags, dir_fd=cur_fd)
                else:
                    raise
            os.close(cur_fd)
            cur_fd = nxt
        file_flags = (
            os.O_RDWR
            | os.O_CREAT
            | os.O_APPEND
            | os.O_NOFOLLOW
            | os.O_NONBLOCK
            | getattr(os, "O_CLOEXEC", 0)
        )
        fd = os.open(leaf, file_flags, 0o600, dir_fd=cur_fd)
    finally:
        os.close(cur_fd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise PermissionError("audit_log_path must be a regular file")
        if st.st_nlink != 1:
            raise PermissionError("audit_log_path must not be hard-linked")
        if st.st_uid != os.geteuid():
            raise PermissionError("audit_log_path must be owned by bridge user")
        os.fchmod(fd, 0o600)
        return fd
    except Exception:
        os.close(fd)
        raise


def _load_last_paused_triggers_from_fd(
    audit_fd: int, routine_id: str, known_trigger_ids: set[str]
) -> set[str]:
    """Stream durable pause/resume outcomes from audit_fd until EOF with strict <= MAX_AUDIT_LINE_BYTES buffer.

    Raises OSError on read failure (caller fails closed before mutating).
    Any single line exceeding MAX_AUDIT_LINE_BYTES is discarded until the next newline without ever
    growing buf past MAX_AUDIT_LINE_BYTES.
    """
    paused: set[str] = set()
    offset = 0
    buf = b""
    discard_until_nl = False
    while True:
        chunk = os.pread(audit_fd, 32768, offset)
        if not chunk:
            break
        offset += len(chunk)
        pos = 0
        chunk_len = len(chunk)
        while pos < chunk_len:
            if discard_until_nl:
                nl = chunk.find(b"\n", pos)
                if nl < 0:
                    pos = chunk_len
                    break
                pos = nl + 1
                discard_until_nl = False
                continue
            nl = chunk.find(b"\n", pos)
            if nl >= 0:
                seg_len = nl - pos
                if len(buf) + seg_len <= MAX_AUDIT_LINE_BYTES:
                    raw_line = buf + chunk[pos:nl]
                    buf = b""
                    _apply_audit_line(raw_line, routine_id, known_trigger_ids, paused)
                else:
                    buf = b""
                pos = nl + 1
            else:
                rem_len = chunk_len - pos
                if len(buf) + rem_len <= MAX_AUDIT_LINE_BYTES:
                    buf += chunk[pos:]
                else:
                    buf = b""
                    discard_until_nl = True
                pos = chunk_len
    if not discard_until_nl and buf.strip():
        _apply_audit_line(buf, routine_id, known_trigger_ids, paused)
    return paused


def _apply_audit_line(
    raw_line: bytes, routine_id: str, known_trigger_ids: set[str], paused: set[str]
) -> None:
    line = raw_line.decode("utf-8", errors="replace").strip()
    if not line:
        return
    try:
        rec = json.loads(line)
    except json.JSONDecodeError:
        return
    if not isinstance(rec, dict) or rec.get("phase") != "outcome" or rec.get("routine_id") != routine_id:
        return
    tids = rec.get("triggers_updated")
    if not isinstance(tids, list):
        return
    valid_tids = {x for x in tids if isinstance(x, str) and x in known_trigger_ids}
    if rec.get("action") == "pause":
        paused.update(valid_tids)
    elif rec.get("action") == "resume":
        paused.difference_update(valid_tids)


def _write_all_jsonl(fd: int, record: dict[str, Any]) -> None:
    """Write a complete JSONL line (<= MAX_AUDIT_LINE_BYTES) to a retained audit descriptor."""
    payload = (json.dumps(record, sort_keys=True) + "\n").encode("utf-8")
    if len(payload) > MAX_AUDIT_LINE_BYTES:
        raise ValueError("audit_record_exceeds_max_line_bytes")
    view = memoryview(payload)
    while view:
        written = os.write(fd, view)
        if written <= 0:
            raise OSError("short_write_on_audit_log")
        view = view[written:]
    os.fsync(fd)


def _upstream_json_request(
    config: BridgeConfig,
    method: str,
    path: str,
    credential: str,
    payload: dict[str, Any] | None = None,
    extra_headers: dict[str, str] | None = None,
) -> tuple[int, Any]:
    headers = {"Authorization": f"Bearer {credential}"}
    data: bytes | None = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    if extra_headers:
        headers.update(extra_headers)
    req = urllib.request.Request(
        f"{config.api_url}{path}",
        data=data,
        headers=headers,
        method=method,
    )
    opener = urllib.request.build_opener(_NoRedirectHandler())
    with opener.open(req, timeout=config.timeout_s) as resp:
        raw_bytes = resp.read(MAX_UPSTREAM_BYTES + 1)
        if len(raw_bytes) > MAX_UPSTREAM_BYTES:
            raise ValueError("upstream_response_too_large")
        raw = raw_bytes.decode("utf-8")
        return resp.status, json.loads(raw) if raw else {}


def build_handler(config: BridgeConfig) -> type[BaseHTTPRequestHandler]:
    agent_token_map = dict(config.agent_token_files)
    locks_guard = threading.Lock()
    routine_locks: dict[str, threading.Lock] = {}

    def _routine_lock(routine_id: str) -> threading.Lock:
        with locks_guard:
            lock = routine_locks.get(routine_id)
            if lock is None:
                lock = threading.Lock()
                routine_locks[routine_id] = lock
            return lock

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

        def _read_json_body(self) -> dict[str, Any] | None:
            try:
                length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send(400, {"error": "invalid_content_length"})
                return None
            if length <= 0 or length > MAX_BODY_BYTES:
                self._send(413 if length > MAX_BODY_BYTES else 400, {"error": "invalid_body_length"})
                return None
            try:
                req_data = json.loads(self.rfile.read(length).decode("utf-8"))
                if not isinstance(req_data, dict):
                    raise ValueError("body must be a JSON object")
                return req_data
            except Exception:
                self._send(400, {"error": "invalid_json"})
                return None

        def _send_upstream_error(self, err: urllib.error.HTTPError) -> None:
            code = err.code
            err.close()
            if 300 <= code < 400:
                self._send(502, {"error": "upstream_redirect_rejected", "status": code})
            else:
                self._send(code, {"error": "upstream_http_error", "status": code})

        def _handle_list_issues(self, query: str) -> None:
            params = urllib.parse.parse_qs(query, keep_blank_values=True)
            unknown_keys = set(params) - {"status", "limit"}
            if unknown_keys:
                self._send(400, {"error": "invalid_query_parameter"})
                return

            if "status" in params:
                raw_statuses: list[str] = []
                for entry in params["status"]:
                    for part in entry.split(","):
                        token = part.strip().lower()
                        if not token or token not in ALLOWED_LIST_STATUSES:
                            self._send(400, {"error": "invalid_status_filter"})
                            return
                        if token not in raw_statuses:
                            raw_statuses.append(token)
                if not raw_statuses:
                    self._send(400, {"error": "invalid_status_filter"})
                    return
                statuses = tuple(raw_statuses)
            else:
                statuses = DEFAULT_LIST_STATUSES

            limit = DEFAULT_LIST_LIMIT
            if "limit" in params:
                if len(params["limit"]) != 1:
                    self._send(400, {"error": "invalid_limit"})
                    return
                try:
                    limit = int(params["limit"][0].strip())
                except ValueError:
                    self._send(400, {"error": "invalid_limit"})
                    return
                if not (1 <= limit <= MAX_LIST_LIMIT):
                    self._send(400, {"error": "invalid_limit"})
                    return

            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            status_qs = urllib.parse.urlencode({"status": ",".join(statuses)})
            try:
                code, body = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/companies/{config.company_id}/issues?{status_qs}",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return

            if not isinstance(body, list):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            sanitized = [
                _sanitize_issue_summary(item)
                for item in body[:limit]
                if isinstance(item, dict)
            ]
            self._send(code, {"issues": sanitized, "count": len(sanitized)})

        def _handle_get_issue(self, issue_id: str) -> None:
            if not UUID_RE.fullmatch(issue_id):
                self._send(400, {"error": "invalid_issue_id"})
                return
            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            try:
                code, issue = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/issues/{issue_id}",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return

            if not isinstance(issue, dict) or issue.get("companyId") != config.company_id:
                self._send(404, {"error": "issue_not_found"})
                return

            comments: list[dict[str, Any]] = []
            try:
                _, raw_comments = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/issues/{issue_id}/comments",
                    credential,
                )
                if isinstance(raw_comments, list):
                    comments = [
                        _sanitize_comment(c)
                        for c in raw_comments[-MAX_ISSUE_COMMENTS:]
                        if isinstance(c, dict)
                    ]
            except urllib.error.HTTPError as err:
                err.close()
            except Exception:
                pass

            raw_desc = issue.get("description")
            summary = _sanitize_issue_summary(issue)
            summary["description"] = raw_desc[:2000] if isinstance(raw_desc, str) else ""
            summary["comments"] = comments
            self._send(code, summary)

        def _handle_disposition(self, issue_id: str) -> None:
            if not UUID_RE.fullmatch(issue_id):
                self._send(400, {"error": "invalid_issue_id"})
                return

            req_data = self._read_json_body()
            if req_data is None:
                return

            raw_status = req_data.get("status")
            if not isinstance(raw_status, str):
                self._send(400, {"error": "invalid_disposition_status"})
                return
            status = raw_status.strip().lower()
            if status not in ALLOWED_DISPOSITION_STATUSES:
                self._send(400, {"error": "invalid_disposition_status"})
                return

            raw_comment = req_data.get("comment")
            comment_text = ""
            if raw_comment is not None:
                if not isinstance(raw_comment, str):
                    self._send(400, {"error": "invalid_comment"})
                    return
                comment_text = raw_comment.strip()[:MAX_COMMENT_CHARS]

            raw_run_id = req_data.get("runId")
            if raw_run_id is None:
                raw_run_id = self.headers.get("X-Paperclip-Run-Id")
            if raw_run_id is None or (isinstance(raw_run_id, str) and not raw_run_id.strip()):
                self._send(400, {"error": "run_id_required"})
                return
            if not isinstance(raw_run_id, str) or not UUID_RE.fullmatch(raw_run_id.strip()):
                self._send(400, {"error": "invalid_run_id"})
                return
            caller_run_id = raw_run_id.strip()

            try:
                read_credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            try:
                _, issue = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/issues/{issue_id}",
                    read_credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return

            if not isinstance(issue, dict) or issue.get("companyId") != config.company_id:
                self._send(404, {"error": "issue_not_found"})
                return

            assignee_id = issue.get("assigneeAgentId")
            if not isinstance(assignee_id, str) or not assignee_id.strip():
                self._send(403, {"error": "assignee_not_allowed"})
                return
            assignee_id = assignee_id.strip()
            if agent_token_map:
                if assignee_id not in agent_token_map:
                    self._send(403, {"error": "assignee_not_allowed"})
                    return
                write_token_path = agent_token_map[assignee_id]
            else:
                if not config.allowed_agents or assignee_id not in config.allowed_agents:
                    self._send(403, {"error": "assignee_not_allowed"})
                    return
                write_token_path = config.token_file

            raw_checkout_run_id = issue.get("checkoutRunId")
            if raw_checkout_run_id is None or (
                isinstance(raw_checkout_run_id, str) and not raw_checkout_run_id.strip()
            ):
                self._send(409, {"error": "issue_not_checked_out"})
                return
            if not isinstance(raw_checkout_run_id, str) or not UUID_RE.fullmatch(
                raw_checkout_run_id.strip()
            ):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            checkout_run_id = raw_checkout_run_id.strip()
            if not hmac.compare_digest(caller_run_id.lower(), checkout_run_id.lower()):
                self._send(409, {"error": "run_id_mismatch"})
                return
            effective_run_id = checkout_run_id

            try:
                write_credential = _read_bearer_credential(write_token_path, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            patch_payload: dict[str, Any] = {"status": status}
            if comment_text:
                patch_payload["comment"] = comment_text
            extra_headers = {"X-Paperclip-Run-Id": effective_run_id} if effective_run_id else None

            try:
                code, patched = _upstream_json_request(
                    config,
                    "PATCH",
                    f"/api/issues/{issue_id}",
                    write_credential,
                    payload=patch_payload,
                    extra_headers=extra_headers,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return

            if not isinstance(patched, dict):
                self._send(502, {"error": "invalid_upstream_response"})
                return

            self._send(
                code,
                {
                    "id": patched.get("id"),
                    "identifier": patched.get("identifier"),
                    "status": patched.get("status"),
                    "assigneeAgentId": patched.get("assigneeAgentId"),
                    "updatedAt": patched.get("updatedAt"),
                    "commentPosted": bool(comment_text),
                },
            )

        def _handle_delegate(self) -> None:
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

            req_data = self._read_json_body()
            if req_data is None:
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

            try:
                code, body = _upstream_json_request(
                    config,
                    "POST",
                    f"/api/companies/{config.company_id}/issues",
                    credential,
                    payload={
                        "parentId": parent_id,
                        "projectId": project_id,
                        "assigneeAgentId": assignee_id,
                        "status": "todo",
                        "priority": priority,
                        "title": title,
                        "description": desc,
                    },
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return

            if not isinstance(body, dict):
                self._send(502, {"error": "invalid_upstream_response"})
                return

            self._send(
                code,
                {
                    "id": body.get("id"),
                    "identifier": body.get("identifier"),
                    "parentId": body.get("parentId"),
                    "projectId": body.get("projectId"),
                    "assigneeAgentId": body.get("assigneeAgentId"),
                    "status": body.get("status"),
                },
            )

        def _handle_list_agents(self) -> None:
            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return
            try:
                code, body = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/companies/{config.company_id}/agents",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return
            if not isinstance(body, list):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            agents = [_sanitize_agent(a) for a in body if isinstance(a, dict)]
            self._send(code, {"agents": agents, "count": len(agents)})

        def _handle_list_routines(self) -> None:
            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return
            try:
                code, body = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/companies/{config.company_id}/routines",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return
            if not isinstance(body, list):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            routines = [_sanitize_routine(r) for r in body if isinstance(r, dict)]
            self._send(code, {"routines": routines, "count": len(routines)})

        def _handle_get_issue_runs(self, issue_id: str) -> None:
            if not UUID_RE.fullmatch(issue_id):
                self._send(400, {"error": "invalid_issue_id"})
                return
            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return
            try:
                _, issue = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/issues/{issue_id}",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return
            if not isinstance(issue, dict) or issue.get("companyId") != config.company_id:
                self._send(404, {"error": "issue_not_found"})
                return
            try:
                code, raw_runs = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/companies/{config.company_id}/heartbeat-runs?issueId={issue_id}",
                    credential,
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return
            if not isinstance(raw_runs, list):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            matched = []
            for r in raw_runs:
                if not isinstance(r, dict):
                    continue
                snap = r.get("contextSnapshot")
                if isinstance(snap, dict) and snap.get("issueId") == issue_id:
                    matched.append(_sanitize_run(r))
                    if len(matched) >= MAX_ISSUE_RUNS:
                        break
            self._send(code, {"issueId": issue_id, "runs": matched, "count": len(matched)})

        def _handle_visibility(self) -> None:
            try:
                credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return
            try:
                _, raw_agents = _upstream_json_request(
                    config, "GET", f"/api/companies/{config.company_id}/agents", credential
                )
                _, raw_issues = _upstream_json_request(
                    config,
                    "GET",
                    f"/api/companies/{config.company_id}/issues?status=in_progress%2Cblocked%2Ctodo",
                    credential,
                )
                _, raw_routines = _upstream_json_request(
                    config, "GET", f"/api/companies/{config.company_id}/routines", credential
                )
            except urllib.error.HTTPError as err:
                self._send_upstream_error(err)
                return
            except Exception:
                self._send(502, {"error": "upstream_unreachable"})
                return
            if not (isinstance(raw_agents, list) and isinstance(raw_issues, list) and isinstance(raw_routines, list)):
                self._send(502, {"error": "invalid_upstream_response"})
                return
            agents = [_sanitize_agent(a) for a in raw_agents if isinstance(a, dict)]
            all_issues = [_sanitize_issue_summary(i) for i in raw_issues if isinstance(i, dict)]
            issues_total = len(all_issues)
            issues = all_issues[:MAX_LIST_LIMIT]
            routines = [_sanitize_routine(r) for r in raw_routines if isinstance(r, dict)]
            agents_by_status: dict[str, int] = {}
            for a in agents:
                st = str(a.get("status") or "unknown")
                agents_by_status[st] = agents_by_status.get(st, 0) + 1
            issues_by_status: dict[str, int] = {}
            for i in all_issues:
                st = str(i.get("status") or "unknown")
                issues_by_status[st] = issues_by_status.get(st, 0) + 1
            self._send(
                200,
                {
                    "agents_by_status": agents_by_status,
                    "covered_statuses": ["in_progress", "blocked", "todo"],
                    "issues_total": issues_total,
                    "issues_returned": len(issues),
                    "issues_truncated": issues_total > len(issues),
                    "open_issues_by_status": issues_by_status,
                    "in_progress_issues": [i for i in issues if i.get("status") == "in_progress"],
                    "blocked_issues": [i for i in issues if i.get("status") == "blocked"],
                    "todo_issues": [i for i in issues if i.get("status") == "todo"],
                    "routines": routines,
                    "agents": agents,
                },
            )

        def _handle_routine_control(self, routine_id: str, action: str) -> None:
            if not UUID_RE.fullmatch(routine_id):
                self._send(400, {"error": "invalid_routine_id"})
                return
            if routine_id not in config.allowed_routine_controls:
                self._send(403, {"error": "routine_control_not_allowed"})
                return
            if config.audit_log_path is None:
                self._send(500, {"error": "audit_log_required"})
                return
            req_data = self._read_json_body()
            if req_data is None:
                return
            raw_reason = req_data.get("reason")
            if not isinstance(raw_reason, str) or not raw_reason.strip():
                self._send(400, {"error": "reason_required"})
                return
            reason = raw_reason.strip()[:MAX_REASON_CHARS]
            raw_caller = req_data.get("callerProfile")
            if not isinstance(raw_caller, str) or not SAFE_ID_RE.fullmatch(raw_caller.strip()):
                self._send(400, {"error": "caller_profile_required"})
                return
            caller_profile = raw_caller.strip()
            explicit_trigger_ids: set[str] | None = None
            if "triggerIds" in req_data and req_data["triggerIds"] is not None:
                raw_tids = req_data["triggerIds"]
                if not isinstance(raw_tids, list) or not all(
                    isinstance(x, str) and UUID_RE.fullmatch(x.strip()) for x in raw_tids
                ):
                    self._send(400, {"error": "invalid_trigger_ids"})
                    return
                explicit_trigger_ids = {x.strip() for x in raw_tids}

            try:
                read_credential = _read_bearer_credential(config.token_file, config.enforce_token_mode)
            except (OSError, PermissionError, ValueError):
                self._send(500, {"error": "credential_unavailable"})
                return

            with _routine_lock(routine_id):
                try:
                    _, routine = _upstream_json_request(
                        config, "GET", f"/api/routines/{routine_id}", read_credential
                    )
                except urllib.error.HTTPError as err:
                    self._send_upstream_error(err)
                    return
                except Exception:
                    self._send(502, {"error": "upstream_unreachable"})
                    return
                if not isinstance(routine, dict) or routine.get("companyId") != config.company_id:
                    self._send(404, {"error": "routine_not_found"})
                    return

                assignee_id = routine.get("assigneeAgentId")
                if not isinstance(assignee_id, str) or not assignee_id.strip():
                    self._send(403, {"error": "assignee_not_allowed"})
                    return
                assignee_id = assignee_id.strip()
                if not agent_token_map or assignee_id not in agent_token_map:
                    self._send(403, {"error": "assignee_token_required"})
                    return
                write_token_path = agent_token_map[assignee_id]
                try:
                    write_credential = _read_bearer_credential(write_token_path, config.enforce_token_mode)
                except (OSError, PermissionError, ValueError):
                    self._send(500, {"error": "credential_unavailable"})
                    return

                try:
                    audit_fd = _open_audit_fd(config.audit_log_path)
                except (OSError, PermissionError):
                    self._send(500, {"error": "audit_log_unavailable"})
                    return

                target_status = "paused" if action == "pause" else "active"
                target_enabled = action == "resume"
                raw_triggers = routine.get("triggers")
                schedule_triggers = [
                    t for t in (raw_triggers if isinstance(raw_triggers, list) else [])
                    if isinstance(t, dict)
                    and t.get("kind") == "schedule"
                    and isinstance(t.get("id"), str)
                    and UUID_RE.fullmatch(t["id"])
                ]
                if len(schedule_triggers) > MAX_ROUTINE_TRIGGERS:
                    os.close(audit_fd)
                    self._send(422, {"error": "too_many_routine_triggers", "audited": False})
                    return
                if action == "pause":
                    target_trigger_ids = [t["id"] for t in schedule_triggers if bool(t.get("enabled"))]
                else:
                    valid_ids = {t["id"] for t in schedule_triggers}
                    if explicit_trigger_ids is not None:
                        target_trigger_ids = [tid for tid in sorted(explicit_trigger_ids) if tid in valid_ids]
                    else:
                        try:
                            remembered = _load_last_paused_triggers_from_fd(audit_fd, routine_id, valid_ids)
                        except OSError:
                            os.close(audit_fd)
                            self._send(500, {"error": "audit_log_read_failed", "audited": False})
                            return
                        target_trigger_ids = [
                            t["id"] for t in schedule_triggers
                            if t["id"] in remembered and not bool(t.get("enabled"))
                        ]

                routine_patched = False
                triggers_updated: list[str] = []
                triggers_failed: list[str] = []
                outcome = "failed"
                outcome_written = False
                try:
                    # Record durable intent on the retained fd BEFORE mutating upstream.
                    try:
                        _write_all_jsonl(
                            audit_fd,
                            {
                                "phase": "intent",
                                "ts": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                                "action": action,
                                "routine_id": routine_id,
                                "caller_profile": caller_profile,
                                "reason": reason,
                                "target_status": target_status,
                                "planned_trigger_ids": target_trigger_ids,
                            },
                        )
                    except (OSError, ValueError):
                        outcome_written = True
                        self._send(500, {"error": "audit_log_write_failed", "audited": False})
                        return

                    try:
                        code, patched = _upstream_json_request(
                            config,
                            "PATCH",
                            f"/api/routines/{routine_id}",
                            write_credential,
                            payload={"status": target_status},
                        )
                    except urllib.error.HTTPError as err:
                        self._send_upstream_error(err)
                        return
                    except Exception:
                        self._send(502, {"error": "upstream_unreachable"})
                        return
                    if not isinstance(patched, dict):
                        self._send(502, {"error": "invalid_upstream_response"})
                        return
                    routine_patched = True

                    for tid in target_trigger_ids:
                        try:
                            _upstream_json_request(
                                config,
                                "PATCH",
                                f"/api/routine-triggers/{tid}",
                                write_credential,
                                payload={"enabled": target_enabled},
                            )
                            triggers_updated.append(tid)
                        except urllib.error.HTTPError as err:
                            err.close()
                            triggers_failed.append(tid)
                        except Exception:
                            triggers_failed.append(tid)

                    outcome = "partial_failure" if triggers_failed else "ok"
                    try:
                        _write_all_jsonl(
                            audit_fd,
                            {
                                "phase": "outcome",
                                "ts": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                                "action": action,
                                "routine_id": routine_id,
                                "caller_profile": caller_profile,
                                "outcome": outcome,
                                "routine_patched": routine_patched,
                                "triggers_updated": triggers_updated,
                                "triggers_failed": triggers_failed,
                            },
                        )
                        outcome_written = True
                    except (OSError, ValueError):
                        outcome_written = True
                        self._send(
                            500,
                            {
                                "error": "audit_outcome_write_failed",
                                "id": _str(patched.get("id"), 128),
                                "status": _str(patched.get("status"), 64),
                                "routinePatched": True,
                                "triggersUpdated": len(triggers_updated),
                                "triggersFailed": len(triggers_failed),
                                "audited": False,
                            },
                        )
                        return

                    if triggers_failed:
                        self._send(
                            502,
                            {
                                "error": "partial_mutation_failed",
                                "id": _str(patched.get("id"), 128),
                                "status": _str(patched.get("status"), 64),
                                "routinePatched": True,
                                "triggersUpdated": len(triggers_updated),
                                "triggersFailed": len(triggers_failed),
                                "audited": True,
                            },
                        )
                        return

                    self._send(
                        code,
                        {
                            "id": _str(patched.get("id"), 128),
                            "status": _str(patched.get("status"), 64),
                            "concurrencyPolicy": _str(patched.get("concurrencyPolicy"), 64),
                            "triggersUpdated": len(triggers_updated),
                            "audited": True,
                        },
                    )
                finally:
                    try:
                        if not outcome_written:
                            try:
                                _write_all_jsonl(
                                    audit_fd,
                                    {
                                        "phase": "outcome",
                                        "ts": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                                        "action": action,
                                        "routine_id": routine_id,
                                        "caller_profile": caller_profile,
                                        "outcome": outcome,
                                        "routine_patched": routine_patched,
                                        "triggers_updated": triggers_updated,
                                        "triggers_failed": triggers_failed,
                                    },
                                )
                            except (OSError, ValueError):
                                pass
                    finally:
                        os.close(audit_fd)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path == "/health":
                paused, sentinel_status = _is_budget_paused(config.budget_sentinel_path)
                payload: dict[str, Any] = {
                    "status": "paused" if paused else "ok",
                    "allowed_agents": len(config.allowed_agents),
                    "allowed_projects": len(config.allowed_projects),
                }
                if config.allowed_routine_controls:
                    payload["allowed_routine_controls"] = len(config.allowed_routine_controls)
                if config.budget_sentinel_path is not None:
                    payload["budget_paused"] = paused
                if sentinel_status:
                    payload["sentinel_status"] = sentinel_status
                self._send(200, payload)
                return
            if parsed.path == "/agents":
                self._handle_list_agents()
                return
            if parsed.path == "/routines":
                self._handle_list_routines()
                return
            if parsed.path == "/visibility":
                self._handle_visibility()
                return
            if parsed.path == "/issues":
                self._handle_list_issues(parsed.query)
                return
            runs_match = ISSUE_RUNS_PATH_RE.fullmatch(parsed.path)
            if runs_match:
                self._handle_get_issue_runs(runs_match.group(1))
                return
            match = ISSUE_DETAIL_PATH_RE.fullmatch(parsed.path)
            if match:
                self._handle_get_issue(match.group(1))
                return
            self._send(404, {"error": "not_found"})

        def do_POST(self) -> None:
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path == "/delegate":
                self._handle_delegate()
                return
            match = ISSUE_DISPOSITION_PATH_RE.fullmatch(parsed.path)
            if match:
                self._handle_disposition(match.group(1))
                return
            routine_match = ROUTINE_CONTROL_PATH_RE.fullmatch(parsed.path)
            if routine_match:
                self._handle_routine_control(routine_match.group(1), routine_match.group(2))
                return
            self._send(404, {"error": "not_found"})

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
            "agent_token_files": len(cfg.agent_token_files),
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
