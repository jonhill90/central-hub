#!/usr/bin/env python3
"""Opt-in pure-stdlib read-only Mem0/Qdrant memory facade for hub-mcp (D-0077, STD-0006).

Implements the exact read-only HTTP contract consumed by `central-hub-app`'s
`services/mcp/src/hub_mcp/memory_bridge.py`:
  - `GET /healthz` -> unauthenticated liveness check (returns zero memory data).
  - `GET /v1/memory/stats[?collection=<name>]` -> constant-time bearer-authenticated
    collection counts and health from Qdrant, filtered strictly to an allowlist.
  - `POST /v1/memory/search` -> constant-time bearer-authenticated semantic search:
    embeds the query via an OpenAI-compatible embeddings endpoint and calls Qdrant's
    read-only `/collections/<name>/points/search` endpoint (`with_vector: false`).

Security invariants:
- Pure Python 3 standard library only (STD-0006).
- Strictly read-only: never exposes or invokes Qdrant upsert/delete/collection-create APIs.
- Loopback bind by default (`127.0.0.1:8650`, refusing non-loopback without explicit flag);
  fails closed on missing or weak (`< 32` chars) bearer token.
- Strict collection syntax (`^[a-z0-9][a-z0-9_-]{0,63}$`) and explicit allowlist
  (excludes `mem0migrations` and any unlisted collection with HTTP 403).
- Upstream URLs restricted to loopback or single-label internal container hostnames
  (rejecting numeric/octal/hex IPv4 literals via `socket.inet_aton`); no env proxies,
  no HTTP redirects followed (`_NoRedirect`), bounded request/response sizes, socket
  timeouts, bounded concurrency, and total monotonic deadlines.
- Secret files opened with `O_NOFOLLOW` + regular-file + mode `0600` checks; never logs or
  returns bearer tokens, Qdrant API keys, embedding API keys, upstream URLs, or stack traces.
- Recursive credential/path/URL scrubbing across returned snippets and metadata.
"""

from __future__ import annotations

import argparse
import hmac
import http.client
import ipaddress
import json
import math
import os
import re
import socket
import stat
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

DEFAULT_BIND = "127.0.0.1"
DEFAULT_PORT = 8650
DEFAULT_QDRANT_URL = "http://hermes-qdrant:6333"
DEFAULT_EMBED_URL = "http://omniroute-llm:20128/v1"
DEFAULT_EMBED_MODEL = "openrouter/baai/bge-m3"
DEFAULT_EMBED_DIMS = 1024
DEFAULT_TIMEOUT_SECONDS = 8.0
DEFAULT_CLIENT_SOCKET_TIMEOUT = 10.0
DEFAULT_MAX_CONCURRENT = 16
MIN_BEARER_TOKEN_CHARS = 32
DEFAULT_COLLECTIONS: tuple[str, ...] = (
    "shared_cross_harness",
    "hermes_default",
    "hermes_researcher",
    "hermes_curator",
    "hermes_architect",
    "hermes_ops",
)

MAX_REQ_BYTES = 8 * 1024
MAX_UPSTREAM_BYTES = 512 * 1024
MAX_QUERY_CHARS = 500
MAX_LIMIT = 25
DEFAULT_LIMIT = 10
MAX_SNIPPET_CHARS = 1200
MAX_FIELD_CHARS = 256
TOKEN_MAX_BYTES = 4096

COLLECTION_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
_CONTROL_RE = re.compile(r"[\x00-\x1f\x7f-\x9f]")
_INTERNAL_HOST_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
_TOKEN_RE = re.compile(r"^[\x21-\x7e]+$")

_SAFE_META_KEYS = ("agent_id", "attributed_to", "channel", "user_id", "hash")

CREDENTIAL_RE = re.compile(
    r"(?<![A-Za-z0-9_-])(?:"
    r"sk-[A-Za-z0-9_-]{8,}"
    r"|sk_(?:live|test)_[A-Za-z0-9_-]{4,}"
    r"|gh[pousr]_[A-Za-z0-9_]{4,}"
    r"|github_pat_[A-Za-z0-9_]{4,}"
    r"|xox[abprs]-[A-Za-z0-9-]{4,}"
    r"|AKIA[0-9A-Z]{16}"
    r"|AIza[0-9A-Za-z_-]{20,}"
    r"|bearer\s+[A-Za-z0-9._~+/=-]{8,}"
    r"|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"
    r")|-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----|[\s\S]*)",
    re.IGNORECASE,
)
_URL_RE = re.compile(r"\bhttps?://[^\s\"'<>]+", re.IGNORECASE)
_HOST_PATH_RE = re.compile(
    r"(?<![A-Za-z0-9_./:-])(?:"
    r"/(?:[A-Za-z0-9._-]+/)+[A-Za-z0-9._-]+"
    r"|/(?:app|bin|boot|data|dev|etc|home|lib|media|mnt|opt|private|proc|root|run|sbin|srv|sys|tmp|usr|var|workspace|Users|Volumes)\b"
    r")"
)


class FacadeError(Exception):
    """Sanitized error with an HTTP status code and fixed machine reason."""

    def __init__(self, status: int, reason: str) -> None:
        super().__init__(reason)
        self.status = status
        self.reason = reason


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Never follow 3xx redirects so upstream keys cannot be rerouted."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _opener() -> urllib.request.OpenerDirector:
    return urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect())


def _is_inet_aton_literal(host: str) -> bool:
    try:
        socket.inet_aton(host)
        return True
    except OSError:
        return False


def is_loopback_bind(host: str) -> bool:
    h = host.strip().lower()
    if h == "localhost":
        return True
    try:
        return ipaddress.ip_address(h).is_loopback
    except ValueError:
        return False


def validate_internal_url(raw: str, *, allow_https: bool = False) -> str:
    """Validate an upstream Qdrant or embedding URL (loopback or internal single-label host only)."""
    cleaned = raw.strip()
    if not cleaned or _CONTROL_RE.search(cleaned) or any(ch.isspace() for ch in cleaned):
        raise ValueError("invalid upstream URL")
    parsed = urllib.parse.urlsplit(cleaned)
    try:
        _ = parsed.port
    except ValueError:
        raise ValueError("invalid upstream port") from None
    if parsed.port == 0 or parsed.netloc.endswith(":"):
        raise ValueError("invalid upstream port")
    if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
        raise ValueError("upstream URL must not contain userinfo")
    if parsed.query or parsed.fragment:
        raise ValueError("upstream URL must not contain query or fragment")
    if parsed.scheme not in (("http", "https") if allow_https else ("http",)):
        raise ValueError("unsupported upstream URL scheme")

    host = (parsed.hostname or "").lower()
    if not host:
        raise ValueError("missing upstream host")

    if host != "localhost":
        try:
            ip = ipaddress.ip_address(host)
            if not ip.is_loopback:
                raise ValueError("non-loopback IP upstream URL refused")
        except ValueError as exc:
            if "non-loopback IP" in str(exc):
                raise
            # Reject numeric/octal/hex IPv4 shorthands (e.g., 2130706433, 0, 0x7f000001)
            if _is_inet_aton_literal(host) or not any("a" <= ch <= "z" for ch in host):
                raise ValueError("numeric or IPv4-shorthand upstream host refused") from None
            if not _INTERNAL_HOST_RE.fullmatch(host):
                raise ValueError("upstream host must be loopback or single-label internal hostname") from None

    return f"{parsed.scheme}://{parsed.netloc}{parsed.path.rstrip('/')}"


def parse_allowlist(raw: str | None) -> tuple[str, ...]:
    """Parse and validate a comma-separated collection allowlist."""
    if raw is None:
        return DEFAULT_COLLECTIONS
    items: list[str] = []
    seen: set[str] = set()
    for part in raw.split(","):
        name = part.strip()
        if not name:
            continue
        if not COLLECTION_RE.fullmatch(name):
            raise ValueError(f"invalid collection name in allowlist: {name!r}")
        if name not in seen:
            seen.add(name)
            items.append(name)
    if not items:
        raise ValueError("collection allowlist must not be empty")
    return tuple(items)


def read_secret_file(path: str, *, require_0600: bool = True, min_length: int = 1) -> str:
    """Read a secret token from a regular, non-symlink file (0600 by default)."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    fd = os.open(path, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError("secret file must be a regular file")
        if require_0600 and (stat.S_IMODE(st.st_mode) & 0o077) != 0:
            raise ValueError("secret file must not be group- or world-accessible")
        with os.fdopen(fd, "rb") as fh:
            fd = -1
            data = fh.read(TOKEN_MAX_BYTES + 1)
    finally:
        if fd >= 0:
            os.close(fd)
    if len(data) > TOKEN_MAX_BYTES:
        raise ValueError("secret file exceeds max token size")
    try:
        token = data.decode("ascii").strip()
    except UnicodeDecodeError:
        raise ValueError("secret token must be printable ASCII") from None
    if len(token) < min_length or not _TOKEN_RE.fullmatch(token):
        raise ValueError(f"secret token must be printable ASCII of length >= {min_length}")
    return token


def scrub_text(text: str, secrets: tuple[str, ...] = ()) -> str:
    """Scrub credentials, URLs, host paths, and configured literal secrets."""
    out = _URL_RE.sub("[redacted]", text)
    out = CREDENTIAL_RE.sub("[redacted]", out)
    for secret in secrets:
        if secret:
            out = out.replace(secret, "[redacted]")
    out = _HOST_PATH_RE.sub("[redacted]", out)
    out = "".join(c if (c.isprintable() or c in "\n\t") else " " for c in out)
    return out


def _clip_scrub(value: Any, limit: int, secrets: tuple[str, ...]) -> str:
    if not isinstance(value, str):
        return ""
    cleaned = scrub_text(value, secrets).strip()
    if len(cleaned) <= limit:
        return cleaned
    return cleaned[: limit - 3] + "..."


def _http_json(
    method: str,
    url: str,
    *,
    headers: Mapping[str, str],
    body: Mapping[str, Any] | None = None,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    deadline: float | None = None,
    not_found_status: int = 404,
    not_found_reason: str = "collection_not_found",
) -> dict[str, Any]:
    effective_timeout = timeout
    if deadline is not None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise FacadeError(504, "upstream_timeout")
        effective_timeout = min(timeout, remaining)

    raw_body = json.dumps(body).encode("utf-8") if body is not None else None
    req_headers = {"Accept": "application/json", **headers}
    if raw_body is not None:
        req_headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=raw_body, headers=req_headers, method=method)
    try:
        with _opener().open(req, timeout=effective_timeout) as resp:
            status = getattr(resp, "status", 200)
            if 300 <= status < 400:
                raise FacadeError(502, "upstream_redirect_refused")
            data = resp.read(MAX_UPSTREAM_BYTES + 1)
            if len(data) > MAX_UPSTREAM_BYTES:
                raise FacadeError(502, "upstream_response_too_large")
            if deadline is not None and time.monotonic() > deadline:
                raise FacadeError(504, "upstream_timeout")
    except FacadeError:
        raise
    except urllib.error.HTTPError as exc:
        code = exc.code
        exc.close()
        if 300 <= code < 400:
            raise FacadeError(502, "upstream_redirect_refused") from None
        if code == 404:
            raise FacadeError(not_found_status, not_found_reason) from None
        if code in (401, 403):
            raise FacadeError(502, "upstream_auth_failed") from None
        raise FacadeError(502, "upstream_http_error") from None
    except TimeoutError:
        raise FacadeError(504, "upstream_timeout") from None
    except (urllib.error.URLError, http.client.HTTPException, OSError):
        raise FacadeError(502, "upstream_unreachable") from None

    try:
        parsed = json.loads(data.decode("utf-8")) if data else {}
    except (UnicodeDecodeError, ValueError, RecursionError):
        raise FacadeError(502, "upstream_bad_json") from None
    if not isinstance(parsed, dict):
        raise FacadeError(502, "upstream_bad_json")
    return parsed


class MemoryFacadeBackend:
    """Read-only Mem0/Qdrant query backend."""

    def __init__(
        self,
        *,
        qdrant_url: str,
        qdrant_api_key: str | None,
        embed_url: str,
        embed_api_key: str | None,
        embed_model: str,
        embed_dims: int,
        allowed_collections: tuple[str, ...],
        bearer_token: str,
        timeout: float = DEFAULT_TIMEOUT_SECONDS,
    ) -> None:
        if len(bearer_token) < MIN_BEARER_TOKEN_CHARS or not _TOKEN_RE.fullmatch(bearer_token):
            raise ValueError(f"bearer token must be printable ASCII of length >= {MIN_BEARER_TOKEN_CHARS}")
        self.qdrant_url = validate_internal_url(qdrant_url)
        self.qdrant_api_key = qdrant_api_key
        self.embed_url = validate_internal_url(embed_url)
        self.embed_api_key = embed_api_key
        self.embed_model = embed_model
        self.embed_dims = embed_dims
        self.allowed_collections = allowed_collections
        self.allowed_set = frozenset(allowed_collections)
        self.bearer_token = bearer_token
        self.timeout = timeout
        self._secrets = tuple(
            sorted(
                {s for s in (bearer_token, qdrant_api_key, embed_api_key, self.qdrant_url, self.embed_url) if s},
                key=len,
                reverse=True,
            )
        )

    def check_bearer(self, auth_header: str | None) -> bool:
        if not auth_header or not auth_header.startswith("Bearer "):
            return False
        presented = auth_header[7:]
        return hmac.compare_digest(presented.encode("utf-8"), self.bearer_token.encode("utf-8"))

    def _qdrant_headers(self) -> dict[str, str]:
        return {"api-key": self.qdrant_api_key} if self.qdrant_api_key else {}

    def _embed_headers(self) -> dict[str, str]:
        return {"Authorization": f"Bearer {self.embed_api_key}"} if self.embed_api_key else {}

    def _embed_query(self, query: str, *, deadline: float) -> list[float]:
        payload = _http_json(
            "POST",
            f"{self.embed_url}/embeddings",
            headers=self._embed_headers(),
            body={"model": self.embed_model, "input": query},
            timeout=self.timeout,
            deadline=deadline,
            not_found_status=502,
            not_found_reason="embedder_endpoint_not_found",
        )
        data = payload.get("data")
        if not isinstance(data, list) or not data or not isinstance(data[0], dict):
            raise FacadeError(502, "embedder_bad_response")
        vec = data[0].get("embedding")
        if not isinstance(vec, list) or not vec:
            raise FacadeError(502, "embedder_bad_response")
        out: list[float] = []
        for x in vec:
            if not isinstance(x, (int, float)) or isinstance(x, bool) or not math.isfinite(float(x)):
                raise FacadeError(502, "embedder_bad_response")
            out.append(float(x))
        if self.embed_dims > 0 and len(out) != self.embed_dims:
            raise FacadeError(502, "embedder_dim_mismatch")
        return out

    def stats(self, collection: str | None = None) -> dict[str, Any]:
        if collection is not None:
            if not COLLECTION_RE.fullmatch(collection):
                raise FacadeError(400, "invalid_collection")
            if collection not in self.allowed_set:
                raise FacadeError(403, "collection_not_allowed")
            targets = (collection,)
        else:
            targets = self.allowed_collections

        deadline = time.monotonic() + self.timeout
        collections_out: list[dict[str, Any]] = []
        for name in targets:
            try:
                resp = _http_json(
                    "GET",
                    f"{self.qdrant_url}/collections/{name}",
                    headers=self._qdrant_headers(),
                    timeout=self.timeout,
                    deadline=deadline,
                )
            except FacadeError as exc:
                if exc.status == 404:
                    continue
                raise
            res = resp.get("result")
            if not isinstance(res, dict):
                continue
            status_str = str(res.get("status") or "unknown")
            entry: dict[str, Any] = {
                "name": name,
                "status": _clip_scrub(status_str, 64, self._secrets),
                "healthy": status_str.lower() in ("green", "yellow", "ok"),
            }
            for k in ("points_count", "indexed_vectors_count", "segments_count"):
                v = res.get(k)
                if isinstance(v, int) and not isinstance(v, bool) and v >= 0:
                    entry[k] = v
            collections_out.append(entry)

        all_healthy = bool(collections_out) and all(c["healthy"] for c in collections_out)
        return {
            "status": "ok" if all_healthy else ("empty" if not collections_out else "degraded"),
            "healthy": all_healthy,
            "backend": "qdrant-mem0-readonly",
            "embedding_model": self.embed_model,
            "embedding_dims": self.embed_dims,
            "collections": collections_out,
        }

    def search(self, *, query: Any, collection: Any, limit: Any) -> dict[str, Any]:
        if not isinstance(query, str) or _CONTROL_RE.search(query):
            raise FacadeError(400, "invalid_query")
        query_clean = query.strip()
        if not query_clean or len(query_clean) > MAX_QUERY_CHARS:
            raise FacadeError(400, "invalid_query")
        if not isinstance(collection, str) or not COLLECTION_RE.fullmatch(collection):
            raise FacadeError(400, "invalid_collection")
        if collection not in self.allowed_set:
            raise FacadeError(403, "collection_not_allowed")
        if not isinstance(limit, int) or isinstance(limit, bool) or not (1 <= limit <= MAX_LIMIT):
            raise FacadeError(400, "invalid_limit")

        deadline = time.monotonic() + self.timeout
        vector = self._embed_query(query_clean, deadline=deadline)
        resp = _http_json(
            "POST",
            f"{self.qdrant_url}/collections/{collection}/points/search",
            headers=self._qdrant_headers(),
            body={
                "vector": vector,
                "limit": limit,
                "with_payload": True,
                "with_vector": False,
            },
            timeout=self.timeout,
            deadline=deadline,
        )
        raw_hits = resp.get("result")
        if not isinstance(raw_hits, list):
            raise FacadeError(502, "qdrant_bad_response")

        hits: list[dict[str, Any]] = []
        for item in raw_hits[:limit]:
            if not isinstance(item, dict):
                continue
            payload = item.get("payload")
            if not isinstance(payload, dict):
                continue
            raw_text = None
            for key in ("data", "memory", "snippet", "text", "content"):
                if isinstance(payload.get(key), str) and payload[key].strip():
                    raw_text = payload[key]
                    break
            if raw_text is None:
                continue

            hit: dict[str, Any] = {
                "collection": collection,
                "snippet": _clip_scrub(raw_text, MAX_SNIPPET_CHARS, self._secrets),
            }
            if isinstance(item.get("id"), (str, int)) and not isinstance(item.get("id"), bool):
                hit["id"] = _clip_scrub(str(item["id"]), 128, self._secrets)
            score = item.get("score")
            if isinstance(score, (int, float)) and not isinstance(score, bool) and math.isfinite(float(score)):
                hit["score"] = round(float(score), 4)
            for ts_key in ("created_at", "updated_at"):
                ts_val = payload.get(ts_key)
                if isinstance(ts_val, str) and ts_val.strip():
                    hit[ts_key] = _clip_scrub(ts_val, 64, self._secrets)
            meta: dict[str, str] = {}
            for mk in _SAFE_META_KEYS:
                mv = payload.get(mk)
                if isinstance(mv, str) and mv.strip():
                    meta[mk] = _clip_scrub(mv, MAX_FIELD_CHARS, self._secrets)
            if meta:
                hit["metadata"] = meta
            hits.append(hit)

        return {
            "collection": collection,
            "count": len(hits),
            "truncated": len(raw_hits) > limit,
            "hits": hits,
        }


def make_handler(
    backend: MemoryFacadeBackend,
    *,
    socket_timeout: float = DEFAULT_CLIENT_SOCKET_TIMEOUT,
    max_concurrent: int = DEFAULT_MAX_CONCURRENT,
) -> type[BaseHTTPRequestHandler]:
    """Create a read-only HTTP handler bound to `backend` with socket timeout and concurrency cap."""
    sem = threading.BoundedSemaphore(max_concurrent)

    class Handler(BaseHTTPRequestHandler):
        timeout = socket_timeout

        def _send_json(self, status: int, payload: Mapping[str, Any]) -> None:
            raw = json.dumps(payload, separators=(",", ":")).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(raw)

        def _require_auth(self) -> bool:
            if not backend.check_bearer(self.headers.get("Authorization")):
                self._send_json(401, {"error": "unauthorized"})
                return False
            return True

        def _run_bounded(self, fn) -> None:
            if not sem.acquire(blocking=False):
                self._send_json(503, {"error": "server_busy"})
                return
            try:
                fn()
            except Exception:  # noqa: BLE001
                self._send_json(500, {"error": "internal_error"})
            finally:
                sem.release()

        def do_GET(self) -> None:  # noqa: N802
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path == "/healthz":
                self._send_json(200, {"ok": True, "status": "ok"})
                return

            def _handle() -> None:
                if parsed.path == "/v1/memory/stats":
                    if not self._require_auth():
                        return
                    qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
                    col_list = qs.get("collection")
                    if col_list is not None and len(col_list) != 1:
                        self._send_json(400, {"error": "invalid_collection"})
                        return
                    col = col_list[0] if col_list else None
                    try:
                        self._send_json(200, backend.stats(col))
                    except FacadeError as exc:
                        self._send_json(exc.status, {"error": exc.reason})
                    return
                self._send_json(404, {"error": "not_found"})

            self._run_bounded(_handle)

        def do_POST(self) -> None:  # noqa: N802
            def _handle() -> None:
                parsed = urllib.parse.urlsplit(self.path)
                if parsed.path != "/v1/memory/search":
                    self._send_json(404, {"error": "not_found"})
                    return
                if not self._require_auth():
                    return
                raw_len = self.headers.get("Content-Length")
                if raw_len is None or len(raw_len) > 7 or not (raw_len.isascii() and raw_len.isdigit()):
                    self._send_json(400, {"error": "invalid_content_length"})
                    return
                length = int(raw_len)
                if length <= 0 or length > MAX_REQ_BYTES:
                    self._send_json(413 if length > MAX_REQ_BYTES else 400, {"error": "invalid_body_size"})
                    return
                try:
                    raw = self.rfile.read(length)
                except TimeoutError:
                    self._send_json(408, {"error": "request_timeout"})
                    return
                if len(raw) < length:
                    self._send_json(400, {"error": "truncated_body"})
                    return
                try:
                    body = json.loads(raw.decode("utf-8"))
                except (UnicodeDecodeError, ValueError, RecursionError):
                    self._send_json(400, {"error": "invalid_json"})
                    return
                if not isinstance(body, dict):
                    self._send_json(400, {"error": "invalid_json"})
                    return
                col = body.get("collection")
                if col is None:
                    col = "shared_cross_harness"
                limit = body.get("limit")
                if limit is None:
                    limit = DEFAULT_LIMIT
                try:
                    result = backend.search(
                        query=body.get("query"),
                        collection=col,
                        limit=limit,
                    )
                except FacadeError as exc:
                    self._send_json(exc.status, {"error": exc.reason})
                    return
                self._send_json(200, result)

            self._run_bounded(_handle)

        def _method_not_allowed(self) -> None:
            self._send_json(405, {"error": "method_not_allowed"})

        do_PUT = do_DELETE = do_PATCH = do_HEAD = do_OPTIONS = _method_not_allowed  # noqa: N815

        def log_message(self, fmt: str, *args: Any) -> None:
            # Never log headers, query strings, or tokens; safe when request line failed to parse.
            cmd = getattr(self, "command", "-") or "-"
            path = urllib.parse.urlsplit(getattr(self, "path", "") or "").path or "-"
            sys.stderr.write(f"hermes-memory-facade: {cmd} {path}\n")

    return Handler


def build_server(
    *,
    bind: str,
    port: int,
    backend: MemoryFacadeBackend,
    socket_timeout: float = DEFAULT_CLIENT_SOCKET_TIMEOUT,
    max_concurrent: int = DEFAULT_MAX_CONCURRENT,
) -> ThreadingHTTPServer:
    return ThreadingHTTPServer(
        (bind, port),
        make_handler(backend, socket_timeout=socket_timeout, max_concurrent=max_concurrent),
    )


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Pure-stdlib read-only Mem0/Qdrant memory facade for hub-mcp.")
    ap.add_argument("--bind", default=os.environ.get("MEMORY_FACADE_BIND", DEFAULT_BIND))
    ap.add_argument(
        "--allow-non-loopback",
        action="store_true",
        help="Explicitly allow binding to a non-loopback address (refused by default).",
    )
    ap.add_argument("--port", type=int, default=int(os.environ.get("MEMORY_FACADE_PORT", str(DEFAULT_PORT))))
    ap.add_argument("--qdrant-url", default=os.environ.get("MEMORY_FACADE_QDRANT_URL", DEFAULT_QDRANT_URL))
    ap.add_argument("--qdrant-api-key-file", default=os.environ.get("MEMORY_FACADE_QDRANT_API_KEY_FILE", ""))
    ap.add_argument("--embed-url", default=os.environ.get("MEMORY_FACADE_EMBED_URL", DEFAULT_EMBED_URL))
    ap.add_argument("--embed-api-key-file", default=os.environ.get("MEMORY_FACADE_EMBED_API_KEY_FILE", ""))
    ap.add_argument("--embed-model", default=os.environ.get("MEMORY_FACADE_EMBED_MODEL", DEFAULT_EMBED_MODEL))
    ap.add_argument(
        "--embed-dims",
        type=int,
        default=int(os.environ.get("MEMORY_FACADE_EMBED_DIMS", str(DEFAULT_EMBED_DIMS))),
    )
    ap.add_argument("--collections", default=os.environ.get("MEMORY_FACADE_COLLECTIONS"))
    ap.add_argument("--bearer-token-file", default=os.environ.get("MEMORY_FACADE_TOKEN_FILE", ""))
    ap.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT_SECONDS)
    args = ap.parse_args(argv)

    if not args.allow_non_loopback and not is_loopback_bind(args.bind):
        sys.stderr.write("hermes-memory-facade: non-loopback --bind refused without --allow-non-loopback\n")
        return 2
    if not args.bearer_token_file:
        sys.stderr.write("hermes-memory-facade: --bearer-token-file is required (fail-closed)\n")
        return 2

    try:
        bearer_token = read_secret_file(args.bearer_token_file, min_length=MIN_BEARER_TOKEN_CHARS)
        qdrant_key = read_secret_file(args.qdrant_api_key_file) if args.qdrant_api_key_file else None
        embed_key = read_secret_file(args.embed_api_key_file) if args.embed_api_key_file else None
        allowlist = parse_allowlist(args.collections)
        backend = MemoryFacadeBackend(
            qdrant_url=args.qdrant_url,
            qdrant_api_key=qdrant_key,
            embed_url=args.embed_url,
            embed_api_key=embed_key,
            embed_model=args.embed_model,
            embed_dims=args.embed_dims,
            allowed_collections=allowlist,
            bearer_token=bearer_token,
            timeout=args.timeout,
        )
    except (OSError, ValueError):
        # Fixed sanitized message: never leak secret file contents or upstream URLs.
        sys.stderr.write("hermes-memory-facade: invalid configuration or unreadable secret file\n")
        return 2

    httpd = build_server(bind=args.bind, port=args.port, backend=backend)
    sys.stderr.write(
        f"hermes-memory-facade: listening on {args.bind}:{args.port} "
        f"(collections={len(allowlist)}, read-only)\n"
    )
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
