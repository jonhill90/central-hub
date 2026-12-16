#!/usr/bin/env python3
"""Strict-FOSS Rex <-> Matrix unified thread bridge for VPS app hosts.

Bridges remote Rex terminal panes with Matrix rooms via the OpenClaw CLI.
Reads no secret files and logs no credentials. All hostnames, container names,
and binary paths are parameterized via CLI flags or environment variables.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import socket
import subprocess
import sys
import time
from typing import Any

SAFE_TOKEN_RE = re.compile(r"^[^\r\n\x00]{1,256}$")
SAFE_CONTAINER_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$")


def _validate_arg(value: str, field_name: str) -> str:
    val = str(value).strip()
    if not val or not SAFE_TOKEN_RE.fullmatch(val):
        raise ValueError(f"{field_name} must be a non-empty single-line string")
    return val


def _validate_container(name: str) -> str:
    val = str(name).strip()
    if not SAFE_CONTAINER_RE.fullmatch(val):
        raise ValueError("container name contains invalid characters")
    return val


def _run_json(cmd: list[str], timeout: int = 45) -> tuple[dict[str, Any], float]:
    t0 = time.monotonic()
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)
    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    raw = (proc.stdout or "").strip()
    if proc.returncode != 0:
        raise RuntimeError(f"Command failed (rc={proc.returncode}): {cmd[0]}")
    start = raw.find("{")
    if start < 0:
        raise RuntimeError(f"Expected JSON output from {cmd[0]}")
    return json.loads(raw[start:]), elapsed_ms


def send_matrix_from_rex(
    room_id: str,
    nonce: str,
    rex_session: str,
    rex_block: str,
    *,
    host_label: str,
    container: str = "openclaw",
    docker_bin: str = "docker",
    tag: str = "REX-CHAT-BRIDGE",
) -> dict[str, Any]:
    room = _validate_arg(room_id, "room_id")
    nonce_v = _validate_arg(nonce, "nonce")
    session_v = _validate_arg(rex_session, "rex_session")
    block_v = _validate_arg(rex_block, "rex_block")
    host_v = _validate_arg(host_label, "host_label")
    tag_v = _validate_arg(tag, "tag")
    container_v = _validate_container(container)

    body = (
        f"[{tag_v}] nonce={nonce_v} host={host_v} "
        f"rex_session={session_v} rex_block={block_v} status=OUTBOUND_FROM_REX"
    )
    data, latency_ms = _run_json(
        [
            docker_bin,
            "exec",
            container_v,
            "openclaw",
            "message",
            "send",
            "--channel",
            "matrix",
            "--target",
            room,
            "--message",
            body,
            "--json",
        ]
    )
    payload = data.get("payload", data)
    result = payload.get("result", payload) if isinstance(payload, dict) else {}
    event_id = (
        result.get("messageId")
        or result.get("eventId")
        or (payload.get("messageId") if isinstance(payload, dict) else None)
        or (payload.get("eventId") if isinstance(payload, dict) else None)
        or ""
    )
    return {
        "ok": True,
        "room_id": room,
        "nonce": nonce_v,
        "body": body,
        "event_id": event_id,
        "send_latency_ms": latency_ms,
        "raw_keys": sorted(result.keys()) if isinstance(result, dict) else [],
    }


def read_and_reflect_to_rex(
    room_id: str,
    nonce: str,
    rex_session: str,
    watcher_block: str,
    *,
    limit: int = 6,
    container: str = "openclaw",
    docker_bin: str = "docker",
    rex_bin: str = "/usr/bin/rex",
) -> dict[str, Any]:
    room = _validate_arg(room_id, "room_id")
    nonce_v = _validate_arg(nonce, "nonce")
    session_v = _validate_arg(rex_session, "rex_session")
    block_v = _validate_arg(watcher_block, "watcher_block")
    container_v = _validate_container(container)
    if not (1 <= limit <= 50):
        raise ValueError("limit must be between 1 and 50")

    data, latency_ms = _run_json(
        [
            docker_bin,
            "exec",
            container_v,
            "openclaw",
            "message",
            "read",
            "--channel",
            "matrix",
            "--target",
            room,
            "--limit",
            str(limit),
            "--json",
        ]
    )
    messages = data.get("payload", {}).get("messages", [])
    matched = None
    for msg in messages:
        if not isinstance(msg, dict):
            continue
        text = str(msg.get("body") or msg.get("content") or "")
        if nonce_v in text:
            matched = {
                "event_id": msg.get("eventId") or msg.get("id"),
                "sender": msg.get("sender") or msg.get("authorTag"),
                "ts": msg.get("ts"),
                "timestamp": msg.get("timestamp"),
                "body": text,
                "room_id": data.get("payload", {}).get("roomId") or room,
            }
            break
    if not matched:
        raise RuntimeError(f"Nonce not found in latest {limit} messages of target room")

    ev_id = matched["event_id"]
    rm_id = matched["room_id"]
    sender = matched["sender"]
    reflect_line = (
        f"[MATRIX->REX REFLECT] nonce={nonce_v} event_id={ev_id} "
        f"room={rm_id} sender={sender} verified=true"
    )
    send_cmd = [rex_bin, "send", "-s", session_v, "-b", block_v, reflect_line]
    key_cmd = [rex_bin, "send-key", "-s", session_v, "-b", block_v, "enter"]
    p1 = subprocess.run(send_cmd, capture_output=True, text=True, timeout=15, check=False)
    if p1.returncode != 0:
        raise RuntimeError(f"rex send failed (rc={p1.returncode})")
    p2 = subprocess.run(key_cmd, capture_output=True, text=True, timeout=15, check=False)
    if p2.returncode != 0:
        raise RuntimeError(f"rex send-key failed (rc={p2.returncode})")

    return {
        "ok": True,
        "nonce_matched": True,
        "read_latency_ms": latency_ms,
        "matrix_event": matched,
        "reflected_line": reflect_line,
        "reflected_to_rex_session": session_v,
        "reflected_to_rex_block": block_v,
    }


def main(argv: list[str] | None = None) -> int:
    default_host = os.environ.get("REX_BRIDGE_HOST") or socket.gethostname() or "vps-app-host"
    default_container = os.environ.get("REX_BRIDGE_CONTAINER", "openclaw")
    default_docker = os.environ.get("REX_BRIDGE_DOCKER_BIN", "docker")
    default_rex = os.environ.get("REX_BRIDGE_REX_BIN", "/usr/bin/rex")
    default_tag = os.environ.get("REX_BRIDGE_TAG", "REX-CHAT-BRIDGE")

    parser = argparse.ArgumentParser(description="Rex <-> Matrix unified thread bridge")
    parser.add_argument("--host", default=default_host, help="Host label embedded in bridge telemetry")
    parser.add_argument("--container", default=default_container, help="OpenClaw container name")
    parser.add_argument("--docker-bin", default=default_docker, help="Path to docker executable")
    parser.add_argument("--rex-bin", default=default_rex, help="Path to rex executable")
    parser.add_argument("--tag", default=default_tag, help="Outbound bridge tag")

    sub = parser.add_subparsers(dest="cmd", required=True)
    rt = sub.add_parser("roundtrip", help="Send nonce from Rex to Matrix, read back, reflect to Rex watcher pane")
    rt.add_argument("--room", required=True, help="Matrix room ID")
    rt.add_argument("--nonce", required=True, help="Unique verification nonce")
    rt.add_argument("--session", required=True, help="Rex session ID")
    rt.add_argument("--watcher-block", required=True, help="Target Rex watcher block ID")
    rt.add_argument("--source-block", default=os.environ.get("REX_BLOCK", "unknown"), help="Originating Rex block ID")
    rt.add_argument("--limit", type=int, default=6, help="Recent Matrix messages to inspect (1..50)")

    args = parser.parse_args(argv)
    if args.cmd == "roundtrip":
        sent = send_matrix_from_rex(
            args.room,
            args.nonce,
            args.session,
            args.source_block,
            host_label=args.host,
            container=args.container,
            docker_bin=args.docker_bin,
            tag=args.tag,
        )
        reflected = read_and_reflect_to_rex(
            args.room,
            args.nonce,
            args.session,
            args.watcher_block,
            limit=args.limit,
            container=args.container,
            docker_bin=args.docker_bin,
            rex_bin=args.rex_bin,
        )
        out = {
            "bridge": "rex-matrix-unified-thread-v1",
            "host": args.host,
            "nonce": args.nonce,
            "outbound_rex_to_matrix": sent,
            "inbound_matrix_to_rex": reflected,
            "nonce_verified_both_surfaces": bool(sent["ok"] and reflected["nonce_matched"]),
        }
        sys.stdout.write(json.dumps(out, indent=2, sort_keys=True) + "\n")
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
