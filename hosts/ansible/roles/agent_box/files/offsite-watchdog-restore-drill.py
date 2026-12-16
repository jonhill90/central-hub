#!/usr/bin/env python3
"""Off-site dead-man's-switch watchdog and monthly restic restore drill.

Pure Python 3 standard library ($0 GCP Always-Free e2-micro + GCS compatible).
Zero hardcoded private hostnames, IP addresses, or credentials.

Subcommands:
  watchdog       Probe configured HTTPS endpoints, track consecutive misses, and
                 dispatch Discord, Matrix, or generic webhook alerts when a
                 threshold is breached.
  restore-drill  Run a non-destructive encrypted restic restore into an ephemeral
                 temp directory, verify SHA-256 manifest parity, remove the temp
                 directory, and emit a JSON receipt.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import ssl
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

SHA256_HEX_RE = re.compile(r"^[0-9a-fA-F]{64}$")
SAFE_SNAPSHOT_RE = re.compile(r"^(latest|[0-9a-fA-F]{6,64})$")
SAFE_SUBSET_RE = re.compile(r"^([1-9][0-9]?%|100%|[0-9]+[KMGTP]?|[1-9][0-9]*/[1-9][0-9]*)$")


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: Any, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> None:
        raise urllib.error.HTTPError(req.full_url, code, "redirects_disabled", headers, fp)


def _open_no_redirect(req: urllib.request.Request, *, timeout: int, context: ssl.SSLContext | None) -> Any:
    handlers: list[Any] = [_NoRedirectHandler()]
    if context is not None:
        handlers.append(urllib.request.HTTPSHandler(context=context))
    return urllib.request.build_opener(*handlers).open(req, timeout=timeout)


def _utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _validate_url(url: str, *, allow_insecure_local: bool = False) -> str:
    cleaned = str(url).strip()
    parsed = urllib.parse.urlparse(cleaned)
    if parsed.scheme == "https" and parsed.netloc:
        return cleaned
    if (
        allow_insecure_local
        and parsed.scheme == "http"
        and parsed.hostname in ("127.0.0.1", "localhost", "::1")
    ):
        return cleaned
    raise ValueError("URL must use https:// (or local loopback http:// with --allow-insecure-local)")


def _read_secret_value(file_path: str | None, env_name: str | None, *, enforce_mode: bool = True) -> str:
    if file_path:
        path = Path(file_path)
        st = os.stat(path)
        if not stat.S_ISREG(st.st_mode):
            raise PermissionError("secret file must be a regular file")
        if enforce_mode and (st.st_mode & 0o077) != 0:
            raise PermissionError("secret file must not be accessible by group or others (use 0600)")
        value = path.read_text(encoding="utf-8").strip()
        if not value:
            raise ValueError("secret file is empty")
        return value
    if env_name:
        value = os.environ.get(env_name, "").strip()
        if not value:
            raise ValueError(f"environment variable {env_name} is unset or empty")
        return value
    raise ValueError("secret source must specify a file path or environment variable")


def _atomic_write_json(path: Path, data: dict[str, Any], mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.tmp.{os.getpid()}")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.write("\n")
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    os.replace(tmp, path)


def _build_ssl_context(ca_bundle: str | None) -> ssl.SSLContext:
    if ca_bundle:
        return ssl.create_default_context(cafile=ca_bundle)
    return ssl.create_default_context()


def probe_endpoint(
    entry: dict[str, Any],
    *,
    allow_insecure_local: bool = False,
    ca_bundle: str | None = None,
) -> dict[str, Any]:
    name = str(entry.get("name", "")).strip() or "unnamed"
    url = _validate_url(str(entry.get("url", "")), allow_insecure_local=allow_insecure_local)
    expected_status = int(entry.get("expected_status", 200))
    timeout_s = max(1, min(60, int(entry.get("timeout_s", 10))))

    req = urllib.request.Request(
        url,
        headers={"User-Agent": "central-hub-offsite-watchdog/1.0"},
        method="GET",
    )
    ctx = _build_ssl_context(ca_bundle) if url.startswith("https://") else None
    t0 = time.monotonic()
    http_status: int | None = None
    error_code: str | None = None
    ok = False
    try:
        with urllib.request.urlopen(req, timeout=timeout_s, context=ctx) as resp:
            http_status = int(resp.status)
            ok = http_status == expected_status
            if not ok:
                error_code = f"unexpected_status_{http_status}"
    except urllib.error.HTTPError as err:
        http_status = int(err.code)
        err.close()
        ok = http_status == expected_status
        if not ok:
            error_code = f"http_error_{http_status}"
    except urllib.error.URLError:
        error_code = "connection_failed"
    except TimeoutError:
        error_code = "timeout"
    except Exception:
        error_code = "probe_exception"

    latency_ms = round((time.monotonic() - t0) * 1000.0, 2)
    return {
        "name": name,
        "ok": ok,
        "http_status": http_status,
        "expected_status": expected_status,
        "latency_ms": latency_ms,
        "error": error_code,
    }


def dispatch_alert(
    alert_cfg: dict[str, Any],
    message: str,
    *,
    dry_run: bool = False,
    allow_insecure_local: bool = False,
    ca_bundle: str | None = None,
) -> dict[str, Any]:
    channel = str(alert_cfg.get("channel", "")).strip().lower()
    if channel not in ("discord", "matrix", "webhook"):
        raise ValueError("alert channel must be discord, matrix, or webhook")
    if dry_run:
        return {"channel": channel, "sent": False, "dry_run": True}

    enforce_mode = bool(alert_cfg.get("enforce_secret_mode", True))
    timeout_s = max(1, min(30, int(alert_cfg.get("timeout_s", 10))))

    if channel in ("discord", "webhook"):
        webhook_url = _validate_url(
            _read_secret_value(
                alert_cfg.get("webhook_url_file"),
                alert_cfg.get("webhook_url_env"),
                enforce_mode=enforce_mode,
            ),
            allow_insecure_local=allow_insecure_local,
        )
        body_obj = {"content": message} if channel == "discord" else {"text": message, "timestamp": _utc_now()}
        payload = json.dumps(body_obj).encode("utf-8")
        req = urllib.request.Request(
            webhook_url,
            data=payload,
            headers={
                "Content-Type": "application/json",
                "User-Agent": "central-hub-offsite-watchdog/1.0",
            },
            method="POST",
        )
        ctx = _build_ssl_context(ca_bundle) if webhook_url.startswith("https://") else None
        with _open_no_redirect(req, timeout=timeout_s, context=ctx) as resp:
            return {"channel": channel, "sent": True, "http_status": int(resp.status)}

    # Matrix Client-Server API: PUT /_matrix/client/v3/rooms/{roomId}/send/m.room.message/{txnId}
    homeserver = _validate_url(
        str(alert_cfg.get("matrix_homeserver", "")),
        allow_insecure_local=allow_insecure_local,
    ).rstrip("/")
    room_id = str(alert_cfg.get("matrix_room_id", "")).strip()
    if not room_id:
        raise ValueError("matrix_room_id is required for matrix alerts")
    credential = _read_secret_value(
        alert_cfg.get("matrix_token_file"),
        alert_cfg.get("matrix_token_env"),
        enforce_mode=enforce_mode,
    )
    txn_id = f"watchdog-{int(time.time() * 1000)}"
    encoded_room = urllib.parse.quote(room_id, safe="")
    url = f"{homeserver}/_matrix/client/v3/rooms/{encoded_room}/send/m.room.message/{txn_id}"
    payload = json.dumps({"msgtype": "m.text", "body": message}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {credential}",
            "User-Agent": "central-hub-offsite-watchdog/1.0",
        },
        method="PUT",
    )
    ctx = _build_ssl_context(ca_bundle) if url.startswith("https://") else None
    with _open_no_redirect(req, timeout=timeout_s, context=ctx) as resp:
        return {"channel": "matrix", "sent": True, "http_status": int(resp.status)}


def run_watchdog(
    config: dict[str, Any],
    *,
    dry_run: bool = False,
    allow_insecure_local: bool = False,
    now_epoch: float | None = None,
) -> dict[str, Any]:
    endpoints = config.get("endpoints")
    if not isinstance(endpoints, list) or not endpoints:
        raise ValueError("watchdog config must define a non-empty endpoints list")

    threshold = max(1, int(config.get("consecutive_misses_threshold", 3)))
    ca_bundle = config.get("ca_bundle_path")
    state_path_raw = str(config.get("state_path", "")).strip()
    state_path = Path(state_path_raw) if state_path_raw else None
    alert_cfg = config.get("alert") if isinstance(config.get("alert"), dict) else None
    cooldown_s = max(0, int((alert_cfg or {}).get("cooldown_seconds", 3600)))

    state: dict[str, Any] = {"endpoints": {}}
    if state_path and state_path.is_file():
        try:
            loaded = json.loads(state_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict) and isinstance(loaded.get("endpoints"), dict):
                state = loaded
        except Exception:
            state = {"endpoints": {}}

    now_ts = time.time() if now_epoch is None else float(now_epoch)
    results: list[dict[str, Any]] = []
    alerts_to_send: list[str] = []

    for entry in endpoints:
        if not isinstance(entry, dict):
            continue
        res = probe_endpoint(entry, allow_insecure_local=allow_insecure_local, ca_bundle=ca_bundle)
        ep_state = state["endpoints"].get(res["name"], {"consecutive_misses": 0, "last_alert_epoch": None})
        if res["ok"]:
            ep_state["consecutive_misses"] = 0
        else:
            ep_state["consecutive_misses"] = int(ep_state.get("consecutive_misses", 0)) + 1
            last_alert_raw = ep_state.get("last_alert_epoch")
            cooldown_elapsed = last_alert_raw is None or (now_ts - float(last_alert_raw)) >= cooldown_s
            if ep_state["consecutive_misses"] >= threshold and cooldown_elapsed:
                alerts_to_send.append(
                    f"{res['name']} failed {ep_state['consecutive_misses']} consecutive checks ({res['error']})"
                )
                ep_state["last_alert_epoch"] = now_ts
        state["endpoints"][res["name"]] = ep_state
        res["consecutive_misses"] = ep_state["consecutive_misses"]
        results.append(res)

    alert_results: list[dict[str, Any]] = []
    if alerts_to_send and alert_cfg:
        msg = f"[DEAD-MAN-SWITCH] {_utc_now()} :: " + "; ".join(alerts_to_send)
        try:
            alert_results.append(
                dispatch_alert(
                    alert_cfg,
                    msg,
                    dry_run=dry_run,
                    allow_insecure_local=allow_insecure_local,
                    ca_bundle=ca_bundle,
                )
            )
        except Exception:
            alert_results.append({"channel": alert_cfg.get("channel", "unknown"), "sent": False, "error": "dispatch_failed"})

    if state_path and not dry_run:
        _atomic_write_json(state_path, state, mode=0o600)

    overall_ok = all(r["ok"] for r in results)
    return {
        "mode": "watchdog",
        "checked_at": _utc_now(),
        "overall_ok": overall_ok,
        "threshold": threshold,
        "endpoints": results,
        "alerts_triggered": alerts_to_send,
        "alert_deliveries": alert_results,
    }


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def _safe_relpath(raw_rel: str) -> Path:
    cleaned = raw_rel.strip().removeprefix("./")
    if not cleaned or cleaned.startswith("/") or "\\" in cleaned:
        raise ValueError(f"unsafe manifest path: {raw_rel!r}")
    rel = Path(cleaned)
    if any(part in ("", ".", "..") for part in rel.parts):
        raise ValueError(f"path traversal in manifest entry: {raw_rel!r}")
    return rel


def parse_sha256_manifest(manifest_path: Path) -> dict[str, str]:
    raw_text = manifest_path.read_text(encoding="utf-8").strip()
    if not raw_text:
        raise ValueError("manifest file is empty")
    entries: dict[str, str] = {}
    if raw_text.startswith("{"):
        parsed = json.loads(raw_text)
        mapping = parsed.get("files") if isinstance(parsed, dict) and isinstance(parsed.get("files"), dict) else parsed
        if not isinstance(mapping, dict) or not mapping:
            raise ValueError("JSON manifest must be a non-empty mapping")
        for rel_raw, expected in mapping.items():
            rel = _safe_relpath(str(rel_raw))
            hex_val = str(expected).strip().lower()
            if not SHA256_HEX_RE.fullmatch(hex_val):
                raise ValueError(f"invalid sha256 digest for {rel.as_posix()}")
            entries[rel.as_posix()] = hex_val
        return entries

    for line in raw_text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        parts = stripped.split(None, 1)
        if len(parts) != 2:
            raise ValueError("malformed sha256sum manifest line")
        hex_val = parts[0].strip().lower()
        rel_str = parts[1].strip().lstrip("*")
        if not SHA256_HEX_RE.fullmatch(hex_val):
            raise ValueError("invalid sha256 digest in manifest")
        rel = _safe_relpath(rel_str)
        entries[rel.as_posix()] = hex_val
    if not entries:
        raise ValueError("manifest contained no entries")
    return entries


def verify_restored_manifest(restore_root: Path, manifest_path: Path) -> dict[str, Any]:
    expected = parse_sha256_manifest(manifest_path)
    base_resolved = restore_root.resolve()
    missing_files: list[str] = []
    mismatches: list[dict[str, str]] = []
    verified_count = 0

    for rel_str, expected_hex in sorted(expected.items()):
        target = (restore_root / rel_str).resolve()
        try:
            target.relative_to(base_resolved)
        except ValueError as exc:
            raise ValueError(f"manifest target escapes restore root: {rel_str}") from exc
        if not target.is_file():
            missing_files.append(rel_str)
            continue
        actual_hex = _sha256_file(target)
        if actual_hex != expected_hex:
            mismatches.append({"path": rel_str, "expected": expected_hex, "actual": actual_hex})
        else:
            verified_count += 1

    parity_ok = not missing_files and not mismatches and verified_count == len(expected)
    return {
        "files_expected": len(expected),
        "files_verified": verified_count,
        "missing_files": missing_files,
        "mismatches": mismatches,
        "manifest_parity_ok": parity_ok,
    }


def _run_restic(
    restic_bin: str,
    args: list[str],
    env: dict[str, str],
    *,
    timeout_s: int = 600,
) -> subprocess.CompletedProcess[str]:
    cmd = [restic_bin, *args]
    return subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=timeout_s, check=False)


def run_restore_drill(
    *,
    repository: str,
    password_file: Path,
    restic_bin: str = "restic",
    snapshot_id: str = "latest",
    read_data_subset: str = "5%",
    includes: list[str] | None = None,
    manifest_relpath: str = "SHA256SUMS",
    expected_manifest: Path | None = None,
    enforce_password_mode: bool = True,
    dry_run: bool = False,
) -> dict[str, Any]:
    if not repository.strip():
        raise ValueError("restic repository must not be empty")
    if not SAFE_SNAPSHOT_RE.fullmatch(snapshot_id):
        raise ValueError("snapshot_id must be 'latest' or a hex snapshot ID")
    if read_data_subset and not SAFE_SUBSET_RE.fullmatch(read_data_subset):
        raise ValueError("read_data_subset must be a valid restic subset specification")

    st = os.stat(password_file)
    if not stat.S_ISREG(st.st_mode):
        raise PermissionError("password_file must be a regular file")
    if enforce_password_mode and (st.st_mode & 0o077) != 0:
        raise PermissionError("password_file permissions must not grant group or other access")

    t0 = time.monotonic()
    env = dict(os.environ)
    env["RESTIC_REPOSITORY"] = repository
    env["RESTIC_PASSWORD_FILE"] = str(password_file)

    if dry_run:
        return {
            "mode": "restore-drill",
            "checked_at": _utc_now(),
            "dry_run": True,
            "ok": True,
            "snapshot_id": snapshot_id,
            "read_data_subset": read_data_subset,
            "cleanup_verified": True,
            "duration_ms": round((time.monotonic() - t0) * 1000.0, 2),
        }

    # 1. Resolve snapshot metadata
    snap_proc = _run_restic(restic_bin, ["snapshots", "--json", "--latest", "1"], env, timeout_s=120)
    if snap_proc.returncode != 0:
        raise RuntimeError(f"restic snapshots failed (rc={snap_proc.returncode})")
    snaps = json.loads(snap_proc.stdout or "[]")
    if not isinstance(snaps, list) or not snaps:
        raise RuntimeError("restic repository contains no snapshots")
    resolved_snapshot = snapshot_id
    if snapshot_id == "latest":
        resolved_snapshot = str(snaps[-1].get("short_id") or snaps[-1].get("id") or "latest")

    # 2. Optional integrity check of data subset
    check_ok = True
    if read_data_subset:
        chk_proc = _run_restic(restic_bin, ["check", f"--read-data-subset={read_data_subset}"], env, timeout_s=600)
        check_ok = chk_proc.returncode == 0
        if not check_ok:
            raise RuntimeError(f"restic check failed (rc={chk_proc.returncode})")

    # 3. Non-destructive restore into ephemeral temp dir with guaranteed cleanup
    tmp_dir = Path(tempfile.mkdtemp(prefix="restic-restore-drill-"))
    os.chmod(tmp_dir, 0o700)
    verify_result: dict[str, Any] = {
        "files_expected": 0,
        "files_verified": 0,
        "missing_files": [],
        "mismatches": [],
        "manifest_parity_ok": False,
    }
    restore_error: str | None = None
    try:
        restore_args = ["restore", resolved_snapshot, "--target", str(tmp_dir)]
        for inc in includes or []:
            restore_args.extend(["--include", inc])
        res_proc = _run_restic(restic_bin, restore_args, env, timeout_s=600)
        if res_proc.returncode != 0:
            restore_error = f"restic_restore_rc_{res_proc.returncode}"
        else:
            if expected_manifest is not None:
                manifest_path = expected_manifest
                verify_root = tmp_dir
            else:
                rel_manifest = _safe_relpath(manifest_relpath)
                direct = tmp_dir / rel_manifest
                if direct.is_file():
                    manifest_path = direct
                    verify_root = direct.parent
                else:
                    matches = sorted(tmp_dir.rglob(rel_manifest.name))
                    if not matches:
                        restore_error = "manifest_not_found_in_restore"
                        manifest_path = direct
                        verify_root = tmp_dir
                    else:
                        manifest_path = matches[0]
                        verify_root = manifest_path.parent
            if restore_error is None:
                verify_result = verify_restored_manifest(verify_root, manifest_path)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)

    cleanup_verified = not tmp_dir.exists()
    overall_ok = (
        restore_error is None
        and check_ok
        and bool(verify_result["manifest_parity_ok"])
        and cleanup_verified
    )
    return {
        "mode": "restore-drill",
        "checked_at": _utc_now(),
        "ok": overall_ok,
        "snapshot_id": resolved_snapshot,
        "read_data_subset": read_data_subset,
        "restic_check_ok": check_ok,
        "restore_error": restore_error,
        "files_expected": verify_result["files_expected"],
        "files_verified": verify_result["files_verified"],
        "missing_files": verify_result["missing_files"],
        "mismatches": verify_result["mismatches"],
        "manifest_parity_ok": verify_result["manifest_parity_ok"],
        "cleanup_verified": cleanup_verified,
        "duration_ms": round((time.monotonic() - t0) * 1000.0, 2),
    }


def _emit_receipt(receipt: dict[str, Any], receipt_path: str | None) -> None:
    if receipt_path:
        _atomic_write_json(Path(receipt_path), receipt, mode=0o640)
    sys.stdout.write(json.dumps(receipt, indent=2, sort_keys=True) + "\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Off-site dead-man's-switch watchdog and monthly restic restore drill")
    sub = parser.add_subparsers(dest="cmd", required=True)

    wd = sub.add_parser("watchdog", help="Check endpoint health and fire dead-man's-switch alerts on consecutive misses")
    wd.add_argument("--config", default=os.environ.get("OFFSITE_WATCHDOG_CONFIG", ""), help="Path to watchdog JSON config")
    wd.add_argument("--receipt", default=None, help="Optional path to write JSON receipt")
    wd.add_argument("--dry-run", action="store_true", help="Probe endpoints without persisting state or sending alerts")
    wd.add_argument("--allow-insecure-local", action="store_true", help="Allow http://127.0.0.1 or localhost for local tests")

    rd = sub.add_parser("restore-drill", help="Run non-destructive encrypted restic restore drill with SHA-256 parity check")
    rd.add_argument("--repository", default=os.environ.get("RESTIC_REPOSITORY", ""), help="Restic repository URI")
    rd.add_argument("--password-file", default=os.environ.get("RESTIC_PASSWORD_FILE", ""), help="Path to 0600 restic password file")
    rd.add_argument("--restic-bin", default=os.environ.get("RESTIC_BIN", "restic"), help="Path to restic binary")
    rd.add_argument("--snapshot-id", default="latest", help="Snapshot ID or 'latest'")
    rd.add_argument("--read-data-subset", default="5%", help="Restic check --read-data-subset value (empty to skip)")
    rd.add_argument("--include", action="append", default=[], help="Optional repeatable restic --include path")
    rd.add_argument("--manifest-relpath", default="SHA256SUMS", help="Relative path of SHA-256 manifest inside restored snapshot")
    rd.add_argument("--expected-manifest", default=None, help="Optional external SHA-256 manifest file to compare against")
    rd.add_argument("--alert-config", default=None, help="Optional watchdog JSON config containing alert settings on failure")
    rd.add_argument("--receipt", default=None, help="Optional path to write JSON receipt")
    rd.add_argument("--dry-run", action="store_true", help="Validate arguments without running restic")
    rd.add_argument("--allow-insecure-local", action="store_true", help="Allow local loopback HTTP alert URLs for tests")

    args = parser.parse_args(argv)

    if args.cmd == "watchdog":
        if not args.config:
            sys.stderr.write("offsite-watchdog-restore-drill: --config is required\n")
            return 2
        with open(args.config, "r", encoding="utf-8") as fh:
            cfg = json.load(fh)
        receipt = run_watchdog(cfg, dry_run=args.dry_run, allow_insecure_local=args.allow_insecure_local)
        _emit_receipt(receipt, args.receipt)
        return 0 if receipt["overall_ok"] else 1

    if args.cmd == "restore-drill":
        if not args.repository or not args.password_file:
            sys.stderr.write("offsite-watchdog-restore-drill: --repository and --password-file are required\n")
            return 2
        receipt = run_restore_drill(
            repository=args.repository,
            password_file=Path(args.password_file),
            restic_bin=args.restic_bin,
            snapshot_id=args.snapshot_id,
            read_data_subset=args.read_data_subset,
            includes=args.include,
            manifest_relpath=args.manifest_relpath,
            expected_manifest=Path(args.expected_manifest) if args.expected_manifest else None,
            dry_run=args.dry_run,
        )
        if not receipt["ok"] and args.alert_config:
            with open(args.alert_config, "r", encoding="utf-8") as fh:
                alert_doc = json.load(fh)
            alert_cfg = alert_doc.get("alert") if isinstance(alert_doc, dict) else None
            if isinstance(alert_cfg, dict):
                try:
                    receipt["alert_delivery"] = dispatch_alert(
                        alert_cfg,
                        f"[RESTORE-DRILL-FAIL] {_utc_now()} snapshot={receipt['snapshot_id']} parity_ok={receipt['manifest_parity_ok']}",
                        dry_run=args.dry_run,
                        allow_insecure_local=args.allow_insecure_local,
                        ca_bundle=alert_doc.get("ca_bundle_path"),
                    )
                except Exception:
                    receipt["alert_delivery"] = {"sent": False, "error": "dispatch_failed"}
        _emit_receipt(receipt, args.receipt)
        return 0 if receipt["ok"] else 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
