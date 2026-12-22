#!/usr/bin/env python3
"""Export and restore Hermes Qdrant collection snapshots over HTTP (stdlib only).

Reads QDRANT__SERVICE__API_KEY from a symlink-free, regular mode-0600 env file
(default /home/hermes/.config/vps-apps/qdrant.env). Never prints or logs the
API key or request headers, never follows HTTP redirects, and fails closed on
symlinks, path traversal, duplicate JSON keys, missing checksums, or digest
mismatches.

Usage:
  hermes-qdrant-snapshot export --out-dir <dir> [--collections c1 ...]
                                [--env-file <path>] [--base-url <url>]
                                [--container hermes-qdrant] [--timeout 120]
  hermes-qdrant-snapshot import --in-dir <dir> [--collections c1 ...]
                                [--env-file <path>] [--base-url <url>]
                                [--container hermes-qdrant]
                                [--priority snapshot|replica|no_sync]
                                [--timeout 120] [--confirm]
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import hmac
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
from typing import Any
from urllib.parse import urlsplit

DEFAULT_ENV_FILE = "/home/hermes/.config/vps-apps/qdrant.env"
DEFAULT_CONTAINER = "hermes-qdrant"
DEFAULT_PORT = 6333
DEFAULT_TIMEOUT = 120
MANIFEST_NAME = "manifest.json"
SUMS_NAME = "SHA256SUMS"
SCHEMA_VERSION = 1
MAX_ENV_BYTES = 65536
MAX_MANIFEST_BYTES = 8 * 1024 * 1024
MAX_SUMS_BYTES = 8 * 1024 * 1024
MAX_SNAPSHOT_BYTES = 16 * 1024 * 1024 * 1024
CHUNK_SIZE = 1024 * 1024

QDRANT_KEY_RE = re.compile(r"^[0-9a-f]{64}$")
COLLECTION_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
SNAPSHOT_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,254}\.snapshot$")
FILENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,254}\.snapshot$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
CONTAINER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
ALLOWED_PRIORITIES = ("snapshot", "replica", "no_sync")
ALLOWED_MANIFEST_KEYS = frozenset({"schema_version", "created_at", "collections"})
ALLOWED_ENTRY_KEYS = frozenset({"collection", "filename", "snapshot_name", "size", "sha256"})


class SnapshotError(RuntimeError):
    """Fail-closed operational error whose message contains no secrets."""


def _scrub(text: str, api_key: str | None) -> str:
    if api_key:
        lower_key = api_key.lower()
        if api_key in text:
            text = text.replace(api_key, "[redacted]")
        if lower_key in text.lower():
            text = re.sub(re.escape(api_key), "[redacted]", text, flags=re.IGNORECASE)
    return text


def _validate_abs_parts(raw: str, label: str) -> list[str]:
    if not isinstance(raw, str) or not raw or "\x00" in raw or "\n" in raw or "\r" in raw:
        raise SnapshotError(f"{label} must be a non-empty absolute path")
    if not raw.startswith("/"):
        raise SnapshotError(f"{label} must be an absolute path")
    parts = [p for p in raw.split("/") if p]
    if not parts:
        raise SnapshotError(f"{label} must not be /")
    if any(p in (".", "..") for p in parts):
        raise SnapshotError(f"{label} must not contain traversal segments")
    return parts


def _open_dir_nofollow(raw: str, label: str, *, create: bool = False, mode: int = 0o700) -> int:
    parts = _validate_abs_parts(raw, label)
    dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd: int | None = None
    try:
        fd = os.open("/", dir_flags)
        for idx, part in enumerate(parts):
            try:
                nfd = os.open(part, dir_flags, dir_fd=fd)
            except FileNotFoundError:
                if not create or idx < len(parts) - 1:
                    raise SnapshotError(f"{label} is missing") from None
                os.mkdir(part, mode, dir_fd=fd)
                nfd = os.open(part, dir_flags, dir_fd=fd)
                os.fchmod(nfd, mode)
            except OSError:
                raise SnapshotError(f"{label} is symlinked or not a directory") from None
            os.close(fd)
            fd = nfd
        return fd
    except Exception:
        if fd is not None:
            os.close(fd)
        raise


def _read_regular_nofollow(dir_fd: int, name: str, label: str, max_bytes: int, *, exact_mode: int | None = None) -> bytes:
    if "/" in name or name in ("", ".", "..") or "\x00" in name:
        raise SnapshotError(f"{label} has an invalid filename")
    flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(name, flags, dir_fd=dir_fd)
    except OSError:
        raise SnapshotError(f"{label} is missing, symlinked, or unreadable") from None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise SnapshotError(f"{label} is not a regular file")
        if exact_mode is not None and (st.st_mode & 0o777) != exact_mode:
            raise SnapshotError(f"{label} must have mode {exact_mode:04o}")
        if st.st_size > max_bytes:
            raise SnapshotError(f"{label} exceeds maximum size")
        chunks: list[bytes] = []
        total = 0
        while True:
            chunk = os.read(fd, min(CHUNK_SIZE, max_bytes - total + 1))
            if not chunk:
                break
            total += len(chunk)
            if total > max_bytes:
                raise SnapshotError(f"{label} exceeds maximum size")
            chunks.append(chunk)
        return b"".join(chunks)
    finally:
        os.close(fd)


def _atomic_write_nofollow(dir_fd: int, name: str, data: bytes, mode: int = 0o600) -> None:
    if "/" in name or name in ("", ".", "..") or "\x00" in name:
        raise SnapshotError(f"invalid output filename: {name}")
    try:
        st = os.lstat(name, dir_fd=dir_fd)
        if not stat.S_ISREG(st.st_mode):
            raise SnapshotError(f"refusing to replace non-regular file: {name}")
    except FileNotFoundError:
        pass
    tmp = f".{name}.tmp-{secrets.token_hex(8)}"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    fd = os.open(tmp, flags, mode, dir_fd=dir_fd)
    try:
        view = memoryview(data)
        written = 0
        while written < len(view):
            n = os.write(fd, view[written:])
            if n <= 0:
                raise SnapshotError(f"short write while writing {name}")
            written += n
        os.fchmod(fd, mode)
        os.fsync(fd)
    except Exception:
        os.close(fd)
        try:
            os.unlink(tmp, dir_fd=dir_fd)
        except OSError:
            pass
        raise
    os.close(fd)
    try:
        os.replace(tmp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
    except Exception:
        try:
            os.unlink(tmp, dir_fd=dir_fd)
        except OSError:
            pass
        raise


def read_qdrant_api_key(env_file: str) -> str:
    """Read a 64-hex QDRANT__SERVICE__API_KEY from a regular, symlink-free 0600 file."""
    parts = _validate_abs_parts(env_file, "env file")
    parent = "/" + "/".join(parts[:-1]) if len(parts) > 1 else None
    if parent is None:
        dir_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    else:
        dir_fd = _open_dir_nofollow(parent, "env file directory")
    try:
        raw = _read_regular_nofollow(dir_fd, parts[-1], "Qdrant env file", MAX_ENV_BYTES, exact_mode=0o600)
    finally:
        os.close(dir_fd)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise SnapshotError("Qdrant env file is not valid UTF-8") from None
    key: str | None = None
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k.strip() == "QDRANT__SERVICE__API_KEY":
            key = v.strip()
    if not key or not QDRANT_KEY_RE.fullmatch(key):
        raise SnapshotError("Qdrant env file is missing a valid 64-hex QDRANT__SERVICE__API_KEY")
    return key


def _parse_unique_json(raw: bytes, label: str) -> Any:
    def _unique(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        obj: dict[str, Any] = {}
        for k, v in pairs:
            if k in obj:
                raise SnapshotError(f"{label} contains duplicate JSON key")
            obj[k] = v
        return obj

    try:
        text = raw.decode("utf-8")
        return json.loads(text, object_pairs_hook=_unique)
    except SnapshotError:
        raise
    except (UnicodeDecodeError, ValueError, TypeError):
        raise SnapshotError(f"{label} is not valid JSON") from None


def _reject_key_reflection(value: str, label: str, api_key: str | None) -> None:
    if re.search(r"[0-9a-fA-F]{64}", value):
        raise SnapshotError(f"invalid {label}")
    if api_key and api_key.lower() in value.lower():
        raise SnapshotError(f"invalid {label}")


def _validate_collection_name(name: Any, api_key: str | None = None) -> str:
    if not isinstance(name, str) or not COLLECTION_RE.fullmatch(name) or ".." in name:
        raise SnapshotError("invalid collection name")
    _reject_key_reflection(name, "collection name", api_key)
    return name


def _validate_snapshot_name(name: Any, api_key: str | None = None) -> str:
    if not isinstance(name, str) or not SNAPSHOT_NAME_RE.fullmatch(name) or ".." in name:
        raise SnapshotError("invalid snapshot name")
    _reject_key_reflection(name, "snapshot name", api_key)
    return name


def _validate_filename(name: Any, api_key: str | None = None) -> str:
    if not isinstance(name, str) or not FILENAME_RE.fullmatch(name) or ".." in name:
        raise SnapshotError("invalid snapshot filename")
    _reject_key_reflection(name, "snapshot filename", api_key)
    return name


def _parse_collections_arg(values: list[str] | None, api_key: str | None = None) -> list[str] | None:
    if not values:
        return None
    out: list[str] = []
    seen: set[str] = set()
    for raw in values:
        for item in raw.split(","):
            name = item.strip()
            if not name:
                raise SnapshotError("empty collection name in --collections")
            _validate_collection_name(name, api_key=api_key)
            if name not in seen:
                seen.add(name)
                out.append(name)
    return out


def _resolve_endpoint(base_url: str | None, container: str) -> tuple[str, str, int]:
    """Return (scheme, host, port) without following redirects or embedding credentials."""
    if base_url is not None:
        parts = urlsplit(base_url)
        if parts.scheme not in ("http", "https"):
            raise SnapshotError("--base-url scheme must be http or https")
        if parts.username is not None or parts.password is not None:
            raise SnapshotError("--base-url must not contain embedded credentials")
        if parts.query or parts.fragment:
            raise SnapshotError("--base-url must not contain query or fragment")
        if parts.path not in ("", "/"):
            raise SnapshotError("--base-url must not include a path")
        if not parts.hostname:
            raise SnapshotError("--base-url must include a hostname")
        try:
            port = parts.port or (443 if parts.scheme == "https" else 80)
        except ValueError:
            raise SnapshotError("--base-url has an invalid port") from None
        return parts.scheme, parts.hostname, port

    if not CONTAINER_RE.fullmatch(container) or ".." in container:
        raise SnapshotError("invalid --container name")
    try:
        proc = subprocess.run(
            ["docker", "inspect", container],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        raise SnapshotError("failed to inspect Qdrant container") from None
    if proc.returncode != 0:
        raise SnapshotError("Qdrant container inspect failed")
    try:
        data = json.loads(proc.stdout)
        nets = data[0]["NetworkSettings"]["Networks"]
    except (ValueError, KeyError, IndexError, TypeError):
        raise SnapshotError("unexpected docker inspect output for Qdrant container") from None
    ips = []
    if isinstance(nets, dict):
        for cfg in nets.values():
            if isinstance(cfg, dict):
                ip_val = (cfg.get("IPAddress") or "").strip()
                if ip_val:
                    ips.append(ip_val)
    if not ips:
        raise SnapshotError("Qdrant container has no internal IP address")
    if len(set(ips)) > 1:
        raise SnapshotError("Qdrant container has multiple network IPs; pass --base-url explicitly")
    try:
        addr = ipaddress.ip_address(ips[0])
    except ValueError:
        raise SnapshotError("Qdrant container IP address is invalid") from None
    return "http", str(addr), DEFAULT_PORT


def _connect(scheme: str, host: str, port: int, timeout: int) -> http.client.HTTPConnection:
    if scheme == "https":
        return http.client.HTTPSConnection(host, port, timeout=timeout)
    return http.client.HTTPConnection(host, port, timeout=timeout)


def _request_json(
    endpoint: tuple[str, str, int],
    method: str,
    path: str,
    api_key: str,
    timeout: int,
) -> dict[str, Any]:
    scheme, host, port = endpoint
    conn = _connect(scheme, host, port, timeout)
    try:
        conn.request(method, path, headers={"api-key": api_key, "Accept": "application/json"})
        resp = conn.getresponse()
        status = resp.status
        body = resp.read(MAX_MANIFEST_BYTES + 1)
    except (OSError, http.client.HTTPException):
        raise SnapshotError(f"Qdrant HTTP request failed ({method} {path.split('?')[0]})") from None
    finally:
        conn.close()
    if 300 <= status < 400:
        raise SnapshotError(f"Qdrant returned unexpected redirect HTTP {status}")
    if status != 200:
        raise SnapshotError(f"Qdrant returned HTTP {status} for {method} {path.split('?')[0]}")
    if len(body) > MAX_MANIFEST_BYTES:
        raise SnapshotError("Qdrant JSON response exceeded maximum size")
    data = _parse_unique_json(body, "Qdrant response")
    if not isinstance(data, dict) or data.get("status") != "ok":
        raise SnapshotError("Qdrant response did not report status ok")
    return data


def _download_snapshot(
    endpoint: tuple[str, str, int],
    collection: str,
    snapshot_name: str,
    out_fd: int,
    dest_name: str,
    api_key: str,
    timeout: int,
) -> tuple[int, str]:
    scheme, host, port = endpoint
    path = f"/collections/{collection}/snapshots/{snapshot_name}"
    conn = _connect(scheme, host, port, timeout)
    tmp = f".{dest_name}.tmp-{secrets.token_hex(8)}"
    file_fd: int | None = None
    try:
        conn.request("GET", path, headers={"api-key": api_key})
        resp = conn.getresponse()
        status = resp.status
        if 300 <= status < 400:
            raise SnapshotError(f"Qdrant returned unexpected redirect HTTP {status}")
        if status != 200:
            raise SnapshotError(f"Qdrant returned HTTP {status} while downloading snapshot for {collection}")
        file_fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=out_fd)
        hasher = hashlib.sha256()
        total = 0
        while True:
            chunk = resp.read(CHUNK_SIZE)
            if not chunk:
                break
            total += len(chunk)
            if total > MAX_SNAPSHOT_BYTES:
                raise SnapshotError(f"snapshot for {collection} exceeds maximum allowed size")
            hasher.update(chunk)
            view = memoryview(chunk)
            written = 0
            while written < len(view):
                n = os.write(file_fd, view[written:])
                if n <= 0:
                    raise SnapshotError(f"short write downloading snapshot for {collection}")
                written += n
        os.fchmod(file_fd, 0o600)
        os.fsync(file_fd)
        os.close(file_fd)
        file_fd = None
        try:
            st = os.lstat(dest_name, dir_fd=out_fd)
            if not stat.S_ISREG(st.st_mode):
                raise SnapshotError(f"refusing to replace non-regular file: {dest_name}")
        except FileNotFoundError:
            pass
        os.replace(tmp, dest_name, src_dir_fd=out_fd, dst_dir_fd=out_fd)
        return total, hasher.hexdigest()
    except SnapshotError:
        if file_fd is not None:
            os.close(file_fd)
        try:
            os.unlink(tmp, dir_fd=out_fd)
        except OSError:
            pass
        raise
    except (OSError, http.client.HTTPException):
        if file_fd is not None:
            os.close(file_fd)
        try:
            os.unlink(tmp, dir_fd=out_fd)
        except OSError:
            pass
        raise SnapshotError(f"failed downloading snapshot for {collection}") from None
    finally:
        conn.close()


def _verify_snapshot_file(in_fd: int, filename: str, expected_size: int, expected_sha: str) -> None:
    flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0)
    try:
        fd = os.open(filename, flags, dir_fd=in_fd)
    except OSError:
        raise SnapshotError(f"snapshot file {filename} is missing, symlinked, or unreadable") from None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise SnapshotError(f"snapshot file {filename} is not a regular file")
        if st.st_size != expected_size:
            raise SnapshotError(f"snapshot file {filename} size mismatch")
        if st.st_size > MAX_SNAPSHOT_BYTES:
            raise SnapshotError(f"snapshot file {filename} exceeds maximum allowed size")
        hasher = hashlib.sha256()
        total = 0
        while True:
            chunk = os.read(fd, CHUNK_SIZE)
            if not chunk:
                break
            total += len(chunk)
            hasher.update(chunk)
        if total != expected_size:
            raise SnapshotError(f"snapshot file {filename} size mismatch during read")
        if not hmac.compare_digest(hasher.hexdigest(), expected_sha):
            raise SnapshotError(f"snapshot file {filename} SHA-256 checksum mismatch")
    finally:
        os.close(fd)


def _upload_snapshot(
    endpoint: tuple[str, str, int],
    collection: str,
    in_fd: int,
    filename: str,
    size: int,
    sha256_hex: str,
    priority: str,
    api_key: str,
    timeout: int,
) -> None:
    scheme, host, port = endpoint
    boundary = f"qdrant-snap-{secrets.token_hex(16)}"
    preamble = (
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="snapshot"; filename="{filename}"\r\n'
        "Content-Type: application/octet-stream\r\n\r\n"
    ).encode("ascii")
    epilogue = f"\r\n--{boundary}--\r\n".encode("ascii")
    content_length = len(preamble) + size + len(epilogue)
    path = f"/collections/{collection}/snapshots/upload?wait=true&priority={priority}&checksum={sha256_hex}"

    flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0)
    try:
        file_fd = os.open(filename, flags, dir_fd=in_fd)
    except OSError:
        raise SnapshotError(f"snapshot file {filename} is missing, symlinked, or unreadable") from None

    conn = _connect(scheme, host, port, timeout)
    try:
        st = os.fstat(file_fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size != size:
            raise SnapshotError(f"snapshot file {filename} changed before upload")
        conn.putrequest("POST", path)
        conn.putheader("api-key", api_key)
        conn.putheader("Accept", "application/json")
        conn.putheader("Content-Type", f"multipart/form-data; boundary={boundary}")
        conn.putheader("Content-Length", str(content_length))
        conn.endheaders()
        conn.send(preamble)
        sent = 0
        while True:
            chunk = os.read(file_fd, CHUNK_SIZE)
            if not chunk:
                break
            sent += len(chunk)
            if sent > size:
                raise SnapshotError(f"snapshot file {filename} grew during upload")
            conn.send(chunk)
        if sent != size:
            raise SnapshotError(f"snapshot file {filename} shrank during upload")
        conn.send(epilogue)
        resp = conn.getresponse()
        status = resp.status
        body = resp.read(MAX_MANIFEST_BYTES + 1)
    except SnapshotError:
        raise
    except (OSError, http.client.HTTPException):
        raise SnapshotError(f"Qdrant upload request failed for {collection}") from None
    finally:
        conn.close()
        os.close(file_fd)
    if 300 <= status < 400:
        raise SnapshotError(f"Qdrant returned unexpected redirect HTTP {status}")
    if status != 200:
        raise SnapshotError(f"Qdrant returned HTTP {status} uploading snapshot for {collection}")
    if len(body) > MAX_MANIFEST_BYTES:
        raise SnapshotError(f"Qdrant upload response exceeded maximum size for {collection}")
    data = _parse_unique_json(body, "Qdrant upload response")
    if not isinstance(data, dict) or data.get("status") != "ok":
        raise SnapshotError(f"Qdrant upload did not report status ok for {collection}")


def _parse_checksums(raw: bytes) -> dict[str, str]:
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise SnapshotError(f"{SUMS_NAME} is not valid UTF-8") from None
    sums: dict[str, str] = {}
    for line in text.splitlines():
        if not line:
            continue
        if "  " not in line:
            raise SnapshotError(f"{SUMS_NAME} contains malformed entry")
        digest, filename = line.split("  ", 1)
        if not HEX64_RE.fullmatch(digest):
            raise SnapshotError(f"{SUMS_NAME} contains invalid SHA-256 digest")
        _validate_filename(filename)
        if filename in sums:
            raise SnapshotError(f"{SUMS_NAME} contains duplicate filename")
        sums[filename] = digest
    return sums


def _load_and_validate_bundle(
    in_fd: int,
    selected: list[str] | None,
    api_key: str | None = None,
) -> list[dict[str, Any]]:
    manifest_raw = _read_regular_nofollow(in_fd, MANIFEST_NAME, MANIFEST_NAME, MAX_MANIFEST_BYTES)
    sums_raw = _read_regular_nofollow(in_fd, SUMS_NAME, SUMS_NAME, MAX_SUMS_BYTES)
    manifest = _parse_unique_json(manifest_raw, MANIFEST_NAME)
    sums = _parse_checksums(sums_raw)

    if not isinstance(manifest, dict):
        raise SnapshotError(f"{MANIFEST_NAME} must be a JSON object")
    extra_top = set(manifest) - ALLOWED_MANIFEST_KEYS
    if extra_top:
        raise SnapshotError(f"{MANIFEST_NAME} has unsupported top-level key(s)")
    if manifest.get("schema_version") != SCHEMA_VERSION:
        raise SnapshotError(f"{MANIFEST_NAME} schema_version must be {SCHEMA_VERSION}")
    raw_entries = manifest.get("collections")
    if not isinstance(raw_entries, list):
        raise SnapshotError(f"{MANIFEST_NAME} collections must be a list")

    by_collection: dict[str, dict[str, Any]] = {}
    seen_files: set[str] = set()
    for entry in raw_entries:
        if not isinstance(entry, dict):
            raise SnapshotError(f"{MANIFEST_NAME} entry must be an object")
        if set(entry) != ALLOWED_ENTRY_KEYS:
            raise SnapshotError(f"{MANIFEST_NAME} entry has missing or unsupported key(s)")
        col = _validate_collection_name(entry["collection"], api_key=api_key)
        fname = _validate_filename(entry["filename"], api_key=api_key)
        _validate_snapshot_name(entry["snapshot_name"], api_key=api_key)
        size = entry["size"]
        sha = entry["sha256"]
        if type(size) is not int or size < 0 or size > MAX_SNAPSHOT_BYTES:
            raise SnapshotError(f"{MANIFEST_NAME} entry has invalid size")
        if not isinstance(sha, str) or not HEX64_RE.fullmatch(sha):
            raise SnapshotError(f"{MANIFEST_NAME} entry has invalid sha256")
        if col in by_collection:
            raise SnapshotError(f"{MANIFEST_NAME} contains duplicate collection")
        if fname in seen_files:
            raise SnapshotError(f"{MANIFEST_NAME} contains duplicate filename")
        if fname not in sums:
            raise SnapshotError(f"{SUMS_NAME} is missing checksum for {fname}")
        if not hmac.compare_digest(sums[fname], sha):
            raise SnapshotError(f"{SUMS_NAME} disagrees with {MANIFEST_NAME} for {fname}")
        seen_files.add(fname)
        by_collection[col] = entry

    if selected is None:
        chosen = [by_collection[k] for k in sorted(by_collection)]
    else:
        chosen = []
        for col in selected:
            if col not in by_collection:
                raise SnapshotError(f"collection {col} not found in {MANIFEST_NAME}")
            chosen.append(by_collection[col])

    for entry in chosen:
        _verify_snapshot_file(in_fd, entry["filename"], entry["size"], entry["sha256"])
    return chosen


def cmd_export(args: argparse.Namespace) -> tuple[dict[str, Any], str]:
    api_key = read_qdrant_api_key(args.env_file)
    try:
        endpoint = _resolve_endpoint(args.base_url, args.container)
        selected = _parse_collections_arg(args.collections, api_key=api_key)
        out_dir = os.path.abspath(args.out_dir) if not os.path.isabs(args.out_dir) else args.out_dir
        if ".." in args.out_dir.split("/"):
            raise SnapshotError("--out-dir must not contain traversal segments")
        out_fd = _open_dir_nofollow(out_dir, "--out-dir", create=True, mode=0o700)
        try:
            if selected is None:
                listing = _request_json(endpoint, "GET", "/collections", api_key, args.timeout)
                result = listing.get("result")
                raw_cols = result.get("collections") if isinstance(result, dict) else None
                if not isinstance(raw_cols, list):
                    raise SnapshotError("Qdrant /collections returned unexpected payload")
                names = sorted(
                    _validate_collection_name(item.get("name"), api_key=api_key)
                    for item in raw_cols
                    if isinstance(item, dict)
                )
                if len(names) != len(raw_cols):
                    raise SnapshotError("Qdrant /collections returned malformed collection entry")
                selected = names

            entries: list[dict[str, Any]] = []
            sum_lines: list[str] = []
            for col in sorted(selected):
                created = _request_json(endpoint, "POST", f"/collections/{col}/snapshots", api_key, args.timeout)
                result = created.get("result")
                snap_name = _validate_snapshot_name(
                    result.get("name") if isinstance(result, dict) else None, api_key=api_key
                )
                filename = _validate_filename(f"{col}.snapshot", api_key=api_key)
                size, sha = _download_snapshot(endpoint, col, snap_name, out_fd, filename, api_key, args.timeout)
                entries.append(
                    {
                        "collection": col,
                        "filename": filename,
                        "snapshot_name": snap_name,
                        "size": size,
                        "sha256": sha,
                    }
                )
                sum_lines.append(f"{sha}  {filename}\n")

            manifest = {
                "schema_version": SCHEMA_VERSION,
                "created_at": datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
                "collections": entries,
            }
            sums_text = _scrub("".join(sum_lines), api_key)
            manifest_text = _scrub(json.dumps(manifest, indent=2) + "\n", api_key)
            _atomic_write_nofollow(out_fd, SUMS_NAME, sums_text.encode("utf-8"), 0o600)
            _atomic_write_nofollow(out_fd, MANIFEST_NAME, manifest_text.encode("utf-8"), 0o600)
            return (
                {
                    "ok": True,
                    "action": "export",
                    "count": len(entries),
                    "collections": [
                        {"collection": e["collection"], "filename": e["filename"], "size": e["size"], "sha256": e["sha256"]}
                        for e in entries
                    ],
                },
                api_key,
            )
        finally:
            os.close(out_fd)
    except SnapshotError as exc:
        raise SnapshotError(_scrub(str(exc), api_key)) from None


def cmd_import(args: argparse.Namespace) -> tuple[dict[str, Any], str | None]:
    if args.priority not in ALLOWED_PRIORITIES:
        raise SnapshotError(f"--priority must be one of {', '.join(ALLOWED_PRIORITIES)}")
    if ".." in args.in_dir.split("/"):
        raise SnapshotError("--in-dir must not contain traversal segments")
    in_dir = os.path.abspath(args.in_dir) if not os.path.isabs(args.in_dir) else args.in_dir
    api_key = read_qdrant_api_key(args.env_file) if args.confirm else None
    try:
        selected = _parse_collections_arg(args.collections, api_key=api_key)
        in_fd = _open_dir_nofollow(in_dir, "--in-dir", create=False)
        try:
            entries = _load_and_validate_bundle(in_fd, selected, api_key=api_key)
            if not args.confirm:
                return (
                    {
                        "ok": True,
                        "action": "import",
                        "dry_run": True,
                        "count": len(entries),
                        "collections": [
                            {"collection": e["collection"], "filename": e["filename"], "size": e["size"], "sha256": e["sha256"]}
                            for e in entries
                        ],
                    },
                    api_key,
                )
            assert api_key is not None
            endpoint = _resolve_endpoint(args.base_url, args.container)
            for entry in entries:
                _upload_snapshot(
                    endpoint,
                    entry["collection"],
                    in_fd,
                    entry["filename"],
                    entry["size"],
                    entry["sha256"],
                    args.priority,
                    api_key,
                    args.timeout,
                )
            return (
                {
                    "ok": True,
                    "action": "import",
                    "dry_run": False,
                    "count": len(entries),
                    "collections": [
                        {"collection": e["collection"], "filename": e["filename"], "size": e["size"], "sha256": e["sha256"]}
                        for e in entries
                    ],
                },
                api_key,
            )
        finally:
            os.close(in_fd)
    except SnapshotError as exc:
        raise SnapshotError(_scrub(str(exc), api_key)) from None


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Export and restore Hermes Qdrant collection snapshots.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_exp = sub.add_parser("export", help="Create and download verified Qdrant collection snapshots.")
    p_exp.add_argument("--out-dir", required=True, help="Destination directory for snapshots, manifest.json, and SHA256SUMS.")
    p_exp.add_argument("--collections", nargs="+", help="Collection names (space or comma separated). Default: all.")
    p_exp.add_argument("--env-file", default=DEFAULT_ENV_FILE, help="Mode-0600 env file containing QDRANT__SERVICE__API_KEY.")
    p_exp.add_argument("--base-url", default=None, help="Explicit Qdrant HTTP/HTTPS base URL (no credentials/path).")
    p_exp.add_argument("--container", default=DEFAULT_CONTAINER, help="Docker container name used to resolve Qdrant IP.")
    p_exp.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT, help="HTTP timeout in seconds.")

    p_imp = sub.add_parser("import", help="Verify and optionally restore Qdrant collection snapshots.")
    p_imp.add_argument("--in-dir", required=True, help="Directory holding snapshots, manifest.json, and SHA256SUMS.")
    p_imp.add_argument("--collections", nargs="+", help="Collection names (space or comma separated). Default: all in manifest.")
    p_imp.add_argument("--env-file", default=DEFAULT_ENV_FILE, help="Mode-0600 env file containing QDRANT__SERVICE__API_KEY.")
    p_imp.add_argument("--base-url", default=None, help="Explicit Qdrant HTTP/HTTPS base URL (no credentials/path).")
    p_imp.add_argument("--container", default=DEFAULT_CONTAINER, help="Docker container name used to resolve Qdrant IP.")
    p_imp.add_argument("--priority", default="snapshot", choices=ALLOWED_PRIORITIES, help="Qdrant recovery priority.")
    p_imp.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT, help="HTTP timeout in seconds.")
    p_imp.add_argument("--confirm", action="store_true", help="Upload snapshots to Qdrant (without this flag, dry-run verify only).")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    api_key: str | None = None
    try:
        args = parser.parse_args(argv)
        if args.timeout <= 0 or args.timeout > 3600:
            raise SnapshotError("--timeout must be between 1 and 3600 seconds")
        if args.command == "export":
            result, api_key = cmd_export(args)
        else:
            result, api_key = cmd_import(args)
        sys.stdout.write(_scrub(json.dumps(result, indent=2) + "\n", api_key))
        return 0
    except SnapshotError as exc:
        sys.stderr.write(_scrub(f"hermes-qdrant-snapshot: {exc}\n", api_key))
        return 1
    except SystemExit as exc:
        return int(exc.code) if isinstance(exc.code, int) else 1


if __name__ == "__main__":
    raise SystemExit(main())
