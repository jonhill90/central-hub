#!/usr/bin/env python3
"""Unified Budget & Quota Kill-Switch Watcher (OPS-02).

Strict FOSS (Python 3 standard library only). Monitors monthly spend and quota usage
across:
  1. OpenRouter scoped keys (GET https://openrouter.ai/api/v1/key or offline receipt)
  2. GCP Ultra monthly allowance ($40/mo) and credit-pool guard ($340) JSON receipt
  3. Google Colab monthly GPU/TPU minutes (1,000 min/mo) JSON/JSONL usage log

Threshold actions (deterministic):
  - < 50%  : OK
  - >= 50% : WARN (#alerts notification)
  - >= 80% : HIGH (#alerts notification)
  - >= 90% : KILL_SWITCH (writes auto-pause sentinel file, alerts #alerts, exits 2)
  - error  : FAIL_CLOSED_ERROR (writes auto-pause sentinel file, alerts #alerts, exits 3)

Security & CodeQL hygiene:
  - Raw API credentials and webhook URLs are strictly isolated inside transport helpers
    and are never stored in report objects, exception strings, or stdout/stderr output.
"""

from __future__ import annotations

import argparse
import dataclasses
import datetime as dt
import json
import math
import os
import re
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_OPENROUTER_API_BASE = "https://openrouter.ai/api/v1"
DEFAULT_OPENROUTER_LIMIT_USD = 5.0
DEFAULT_GCP_ULTRA_LIMIT_USD = 40.0
DEFAULT_GCP_CREDIT_LIMIT_USD = 340.0
DEFAULT_COLAB_LIMIT_MINUTES = 1000.0
DEFAULT_WARN_PCT = 50.0
DEFAULT_HIGH_PCT = 80.0
DEFAULT_KILL_PCT = 90.0
DEFAULT_ALERT_CHANNEL = "#alerts"
DEFAULT_HTTP_TIMEOUT_S = 10.0

EXIT_OK = 0
EXIT_KILL_SWITCH = 2
EXIT_FAIL_CLOSED = 3

STATUS_RANK = {
    "OK": 0,
    "WARN": 1,
    "HIGH": 2,
    "KILL_SWITCH": 3,
    "FAIL_CLOSED_ERROR": 4,
}

STATUS_ACTION = {
    "OK": "none",
    "WARN": "notify_alerts",
    "HIGH": "notify_alerts_high",
    "KILL_SWITCH": "auto_pause_and_alert",
    "FAIL_CLOSED_ERROR": "auto_pause_and_alert",
}

MASKED_LABEL_RE = re.compile(r"^[A-Za-z0-9_-]{3,16}\.\.\.[A-Za-z0-9_-]{2,8}$")
MONTH_RE = re.compile(r"^\d{4}-(0[1-9]|1[0-2])$")
ALERT_CHANNEL_RE = re.compile(r"^#?[A-Za-z0-9._-]{1,64}$")
ALLOWED_LIMIT_RESETS = frozenset({"daily", "weekly", "monthly", "none", "unknown"})


class WatcherProbeError(RuntimeError):
    """Non-sensitive error code raised when a meter probe or receipt fails closed."""

    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


@dataclasses.dataclass(frozen=True)
class ThresholdPolicy:
    warn_pct: float = DEFAULT_WARN_PCT
    high_pct: float = DEFAULT_HIGH_PCT
    kill_pct: float = DEFAULT_KILL_PCT

    def validate(self) -> None:
        values = (self.warn_pct, self.high_pct, self.kill_pct)
        if not all(math.isfinite(v) for v in values):
            raise WatcherProbeError("invalid_threshold_non_finite")
        if not (0.0 < self.warn_pct < self.high_pct < self.kill_pct <= 100.0):
            raise WatcherProbeError("invalid_threshold_order")


@dataclasses.dataclass(frozen=True)
class MeterReading:
    source_id: str
    unit: str
    used: float | None
    limit: float | None
    percent: float | None
    status: str
    action: str
    metadata: dict[str, Any] = dataclasses.field(default_factory=dict)
    error_code: str | None = None

    def to_public_dict(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "source_id": self.source_id,
            "unit": self.unit,
            "used": round(self.used, 6) if self.used is not None else None,
            "limit": round(self.limit, 6) if self.limit is not None else None,
            "percent": round(self.percent, 4) if self.percent is not None else None,
            "status": self.status,
            "action": self.action,
        }
        if self.metadata:
            payload["metadata"] = dict(self.metadata)
        if self.error_code:
            payload["error_code"] = self.error_code
        return payload


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def current_utc_month() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m")


def sanitize_masked_label(raw: Any) -> str:
    """Keep only already-masked OpenRouter labels (e.g. sk-or-v1-741...439)."""
    if isinstance(raw, str):
        candidate = raw.strip()
        if MASKED_LABEL_RE.fullmatch(candidate):
            return candidate
    return "masked"


def sanitize_limit_reset(raw: Any) -> str:
    """Allowlist upstream OpenRouter limit_reset values so untrusted strings never reach logs."""
    if raw is None:
        return "none"
    if isinstance(raw, str):
        norm = raw.strip().lower()
        if norm in ALLOWED_LIMIT_RESETS:
            return norm
    return "unknown"


def validate_alert_channel(raw: str) -> str:
    candidate = raw.strip()
    if not ALERT_CHANNEL_RE.fullmatch(candidate):
        raise WatcherProbeError("invalid_alert_channel")
    return candidate


def classify_usage(
    source_id: str,
    unit: str,
    used: float,
    limit: float,
    policy: ThresholdPolicy,
    metadata: dict[str, Any] | None = None,
) -> MeterReading:
    if not (math.isfinite(used) and math.isfinite(limit)):
        return MeterReading(
            source_id=source_id,
            unit=unit,
            used=None,
            limit=None,
            percent=None,
            status="FAIL_CLOSED_ERROR",
            action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
            error_code="non_finite_usage_values",
        )
    if used < 0.0 or limit <= 0.0:
        return MeterReading(
            source_id=source_id,
            unit=unit,
            used=None,
            limit=None,
            percent=None,
            status="FAIL_CLOSED_ERROR",
            action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
            error_code="invalid_usage_bounds",
        )

    pct = (used / limit) * 100.0
    if pct >= policy.kill_pct:
        status = "KILL_SWITCH"
    elif pct >= policy.high_pct:
        status = "HIGH"
    elif pct >= policy.warn_pct:
        status = "WARN"
    else:
        status = "OK"

    return MeterReading(
        source_id=source_id,
        unit=unit,
        used=used,
        limit=limit,
        percent=pct,
        status=status,
        action=STATUS_ACTION[status],
        metadata=dict(metadata or {}),
    )


def _validate_http_url(url: str, *, allow_loopback_http: bool) -> str:
    parsed = urllib.parse.urlparse(url.strip())
    scheme = parsed.scheme.lower()
    host = (parsed.hostname or "").lower()
    if not host:
        raise WatcherProbeError("invalid_url_host")
    if parsed.username or parsed.password:
        raise WatcherProbeError("url_embedded_credentials_disallowed")
    if scheme == "https":
        return url.strip().rstrip("/")
    if scheme == "http" and allow_loopback_http and host in ("127.0.0.1", "localhost", "::1"):
        return url.strip().rstrip("/")
    raise WatcherProbeError("insecure_url_scheme")


def _parse_openrouter_payload(
    raw_doc: Any,
    configured_limit_usd: float,
    policy: ThresholdPolicy,
) -> MeterReading:
    if not isinstance(raw_doc, dict):
        raise WatcherProbeError("openrouter_invalid_json_root")
    data = raw_doc.get("data", raw_doc)
    if not isinstance(data, dict):
        raise WatcherProbeError("openrouter_invalid_data_object")

    usage_raw = data.get("usage_monthly")
    if usage_raw is None:
        usage_raw = data.get("usage")
    if not isinstance(usage_raw, (int, float)) or isinstance(usage_raw, bool):
        raise WatcherProbeError("openrouter_missing_usage")
    used_usd = float(usage_raw)

    api_limit_raw = data.get("limit")
    api_limit_usd: float | None = None
    if api_limit_raw is not None:
        if not isinstance(api_limit_raw, (int, float)) or isinstance(api_limit_raw, bool):
            raise WatcherProbeError("openrouter_invalid_limit")
        api_limit_usd = float(api_limit_raw)
        if not math.isfinite(api_limit_usd) or api_limit_usd <= 0.0:
            raise WatcherProbeError("openrouter_invalid_limit_bounds")

    limit_remaining_raw = data.get("limit_remaining")
    limit_remaining_usd: float | None = None
    if limit_remaining_raw is not None:
        if not isinstance(limit_remaining_raw, (int, float)) or isinstance(limit_remaining_raw, bool):
            raise WatcherProbeError("openrouter_invalid_limit_remaining")
        limit_remaining_usd = float(limit_remaining_raw)
        if not math.isfinite(limit_remaining_usd):
            raise WatcherProbeError("openrouter_invalid_limit_remaining")

    # Cross-check usage against (limit - limit_remaining) fail-closed.
    if api_limit_usd is not None and limit_remaining_usd is not None:
        derived_used = max(0.0, api_limit_usd - limit_remaining_usd)
        if derived_used > used_usd:
            used_usd = derived_used

    if not math.isfinite(configured_limit_usd) or configured_limit_usd <= 0.0:
        raise WatcherProbeError("openrouter_invalid_configured_limit")

    effective_limit = (
        min(api_limit_usd, configured_limit_usd)
        if api_limit_usd is not None
        else configured_limit_usd
    )

    limit_reset_str = sanitize_limit_reset(data.get("limit_reset"))
    is_free_tier = bool(data.get("is_free_tier", False))

    metadata: dict[str, Any] = {
        "label_masked": sanitize_masked_label(data.get("label")),
        "limit_reset": limit_reset_str,
        "is_free_tier": is_free_tier,
        "api_limit_usd": round(api_limit_usd, 6) if api_limit_usd is not None else None,
        "limit_remaining_usd": (
            round(limit_remaining_usd, 6) if limit_remaining_usd is not None else None
        ),
    }
    return classify_usage(
        source_id="openrouter_monthly",
        unit="usd",
        used=used_usd,
        limit=effective_limit,
        policy=policy,
        metadata=metadata,
    )


def _read_single_line_from_file(path: Path) -> str:
    try:
        content = path.read_text(encoding="utf-8").strip()
    except OSError as exc:
        raise WatcherProbeError("credential_file_unreadable") from exc
    if not content:
        raise WatcherProbeError("credential_empty")
    return content.splitlines()[0].strip()


def probe_openrouter_live(
    *,
    api_base: str,
    credential_file: Path | None,
    credential_stdin: bool,
    credential_env_name: str | None,
    configured_limit_usd: float,
    policy: ThresholdPolicy,
    timeout_s: float,
    allow_loopback_http: bool,
) -> MeterReading:
    """Query GET <api_base>/key using strictly isolated auth material."""
    base_url = _validate_http_url(api_base, allow_loopback_http=allow_loopback_http)
    endpoint = base_url if base_url.endswith("/key") else f"{base_url}/key"

    auth_material = ""
    if credential_file is not None:
        auth_material = _read_single_line_from_file(credential_file)
    elif credential_stdin:
        auth_material = sys.stdin.read().strip()
        if auth_material:
            auth_material = auth_material.splitlines()[0].strip()
    elif credential_env_name:
        auth_material = os.environ.get(credential_env_name, "").strip()

    if not auth_material:
        raise WatcherProbeError("openrouter_credential_missing")

    req = urllib.request.Request(
        endpoint,
        method="GET",
        headers={
            "Authorization": f"Bearer {auth_material}",
            "Accept": "application/json",
            "User-Agent": "central-hub-budget-quota-watcher/1.0",
        },
    )
    # Drop local reference immediately after building request.
    auth_material = ""

    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:  # noqa: S310
            http_status = getattr(resp, "status", 200)
            if http_status != 200:
                raise WatcherProbeError(f"openrouter_http_{http_status}")
            body_bytes = resp.read(65536)
    except urllib.error.HTTPError as exc:
        raise WatcherProbeError(f"openrouter_http_{exc.code}") from None
    except urllib.error.URLError:
        raise WatcherProbeError("openrouter_network_error") from None
    except OSError:
        raise WatcherProbeError("openrouter_io_error") from None

    try:
        parsed = json.loads(body_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise WatcherProbeError("openrouter_invalid_json") from None

    return _parse_openrouter_payload(parsed, configured_limit_usd, policy)


def probe_openrouter_receipt(
    receipt_path: Path,
    configured_limit_usd: float,
    policy: ThresholdPolicy,
) -> MeterReading:
    try:
        parsed = json.loads(receipt_path.read_text(encoding="utf-8"))
    except OSError:
        raise WatcherProbeError("openrouter_receipt_unreadable") from None
    except json.JSONDecodeError:
        raise WatcherProbeError("openrouter_receipt_invalid_json") from None
    return _parse_openrouter_payload(parsed, configured_limit_usd, policy)


def _extract_numeric(mapping: dict[str, Any], keys: tuple[str, ...], *, required: bool) -> float | None:
    for key in keys:
        if key in mapping and mapping[key] is not None:
            val = mapping[key]
            if not isinstance(val, (int, float)) or isinstance(val, bool):
                raise WatcherProbeError(f"invalid_numeric_field_{key}")
            num = float(val)
            if not math.isfinite(num):
                raise WatcherProbeError(f"non_finite_field_{key}")
            return num
    if required:
        raise WatcherProbeError(f"missing_required_field_{keys[0]}")
    return None


def probe_gcp_receipt(
    receipt_path: Path,
    *,
    default_ultra_limit_usd: float,
    default_credit_limit_usd: float,
    policy: ThresholdPolicy,
) -> list[MeterReading]:
    """Evaluate GCP Ultra monthly budget ($40/mo) and credit-pool guard ($340)."""
    try:
        raw = json.loads(receipt_path.read_text(encoding="utf-8"))
    except OSError:
        raise WatcherProbeError("gcp_receipt_unreadable") from None
    except json.JSONDecodeError:
        raise WatcherProbeError("gcp_receipt_invalid_json") from None

    if not isinstance(raw, dict):
        raise WatcherProbeError("gcp_receipt_invalid_root")

    source_obj: dict[str, Any] = raw
    if isinstance(raw.get("gcp_budget"), dict):
        source_obj = raw["gcp_budget"]
    elif isinstance(raw.get("portfolio_budget_model"), dict):
        source_obj = raw["portfolio_budget_model"]

    ultra_used = _extract_numeric(
        source_obj,
        ("ultra_monthly_spend_usd", "monthly_spend_usd", "modeled_portfolio_monthly_usd"),
        required=True,
    )
    ultra_limit = _extract_numeric(
        source_obj,
        ("ultra_monthly_limit_usd", "ultra_monthly_allowance_usd"),
        required=False,
    )
    if ultra_limit is None:
        ultra_limit = default_ultra_limit_usd

    credit_used = _extract_numeric(
        source_obj,
        ("credit_pool_spend_usd", "annual_spend_usd", "modeled_portfolio_annual_usd"),
        required=True,
    )
    credit_limit = _extract_numeric(
        source_obj,
        ("credit_pool_limit_usd", "credit_pool_usd", "credit_pool_guard_usd"),
        required=False,
    )
    if credit_limit is None:
        credit_limit = default_credit_limit_usd

    assert ultra_used is not None and credit_used is not None
    readings = [
        classify_usage(
            source_id="gcp_ultra_monthly",
            unit="usd",
            used=ultra_used,
            limit=ultra_limit,
            policy=policy,
            metadata={"budget_kind": "gcp_ultra_monthly_allowance"},
        ),
        classify_usage(
            source_id="gcp_credit_pool",
            unit="usd",
            used=credit_used,
            limit=credit_limit,
            policy=policy,
            metadata={"budget_kind": "gcp_credit_pool_guard"},
        ),
    ]
    return readings


def _entry_matches_month(entry: dict[str, Any], target_month: str) -> bool:
    month_val = entry.get("month")
    if isinstance(month_val, str) and MONTH_RE.fullmatch(month_val.strip()):
        return month_val.strip() == target_month
    ts_val = entry.get("timestamp") or entry.get("timestamp_utc") or entry.get("started_at_utc")
    if isinstance(ts_val, str) and len(ts_val.strip()) >= 7:
        prefix = ts_val.strip()[:7]
        if MONTH_RE.fullmatch(prefix):
            return prefix == target_month
        raise WatcherProbeError("colab_invalid_entry_timestamp")
    # If an entry carries no month/timestamp, count it in the target month fail-closed.
    return True


def probe_colab_usage_log(
    log_path: Path,
    *,
    target_month: str,
    default_limit_minutes: float,
    policy: ThresholdPolicy,
) -> MeterReading:
    """Evaluate Google Colab monthly GPU/TPU usage minutes (default 1,000 min/mo)."""
    if not MONTH_RE.fullmatch(target_month):
        raise WatcherProbeError("colab_invalid_target_month")

    try:
        text = log_path.read_text(encoding="utf-8")
    except OSError:
        raise WatcherProbeError("colab_log_unreadable") from None

    stripped = text.strip()
    if not stripped:
        return classify_usage(
            source_id="colab_monthly_minutes",
            unit="minutes",
            used=0.0,
            limit=default_limit_minutes,
            policy=policy,
            metadata={"month": target_month, "records_counted": 0},
        )

    # Try full JSON object or array first; otherwise parse line-delimited JSONL.
    used_minutes = 0.0
    effective_limit = default_limit_minutes
    records_counted = 0

    parsed_whole: Any = None
    whole_ok = False
    try:
        parsed_whole = json.loads(stripped)
        whole_ok = True
    except json.JSONDecodeError:
        whole_ok = False

    if whole_ok and isinstance(parsed_whole, dict):
        if "used_minutes" in parsed_whole or "modeled_colab_minutes_per_month" in parsed_whole:
            used_val = _extract_numeric(
                parsed_whole,
                ("used_minutes", "modeled_colab_minutes_per_month"),
                required=True,
            )
            limit_val = _extract_numeric(
                parsed_whole,
                ("limit_minutes", "colab_monthly_gpu_minutes"),
                required=False,
            )
            assert used_val is not None
            used_minutes = used_val
            if limit_val is not None:
                effective_limit = limit_val
            records_counted = 1
        elif isinstance(parsed_whole.get("sessions"), list):
            for entry in parsed_whole["sessions"]:
                if not isinstance(entry, dict):
                    raise WatcherProbeError("colab_invalid_session_entry")
                if _entry_matches_month(entry, target_month):
                    mins = _extract_numeric(entry, ("minutes", "duration_minutes"), required=True)
                    assert mins is not None
                    if mins < 0.0:
                        raise WatcherProbeError("colab_negative_minutes")
                    used_minutes += mins
                    records_counted += 1
            limit_val = _extract_numeric(
                parsed_whole,
                ("limit_minutes", "colab_monthly_gpu_minutes"),
                required=False,
            )
            if limit_val is not None:
                effective_limit = limit_val
        elif _entry_matches_month(parsed_whole, target_month):
            mins = _extract_numeric(parsed_whole, ("minutes", "duration_minutes"), required=True)
            assert mins is not None
            if mins < 0.0:
                raise WatcherProbeError("colab_negative_minutes")
            used_minutes += mins
            records_counted = 1
    elif whole_ok and isinstance(parsed_whole, list):
        for entry in parsed_whole:
            if not isinstance(entry, dict):
                raise WatcherProbeError("colab_invalid_list_entry")
            if _entry_matches_month(entry, target_month):
                mins = _extract_numeric(entry, ("minutes", "duration_minutes"), required=True)
                assert mins is not None
                if mins < 0.0:
                    raise WatcherProbeError("colab_negative_minutes")
                used_minutes += mins
                records_counted += 1
    else:
        for line in text.splitlines():
            item = line.strip()
            if not item:
                continue
            try:
                entry = json.loads(item)
            except json.JSONDecodeError:
                raise WatcherProbeError("colab_invalid_jsonl_line") from None
            if not isinstance(entry, dict):
                raise WatcherProbeError("colab_invalid_jsonl_entry")
            if _entry_matches_month(entry, target_month):
                mins = _extract_numeric(entry, ("minutes", "duration_minutes"), required=True)
                assert mins is not None
                if mins < 0.0:
                    raise WatcherProbeError("colab_negative_minutes")
                used_minutes += mins
                records_counted += 1

    return classify_usage(
        source_id="colab_monthly_minutes",
        unit="minutes",
        used=used_minutes,
        limit=effective_limit,
        policy=policy,
        metadata={"month": target_month, "records_counted": records_counted},
    )


def write_auto_pause_sentinel(
    sentinel_path: Path,
    *,
    overall_status: str,
    alert_channel: str,
    triggered_sources: list[str],
    evaluated_at_utc: str,
) -> None:
    """Atomically write the non-sensitive auto-pause sentinel JSON file."""
    sentinel_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema_version": 1,
        "paused": True,
        "status": overall_status,
        "alert_channel": alert_channel,
        "triggered_sources": sorted(triggered_sources),
        "evaluated_at_utc": evaluated_at_utc,
    }
    encoded = json.dumps(payload, indent=2, sort_keys=True) + "\n"
    fd, tmp_name = tempfile.mkstemp(
        prefix=".budget-sentinel-",
        suffix=".tmp",
        dir=str(sentinel_path.parent),
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(encoded)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, sentinel_path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _resolve_webhook_destination(
    *,
    webhook_url_arg: str | None,
    webhook_url_file: Path | None,
    webhook_url_env: str | None,
) -> str | None:
    if webhook_url_file is not None:
        return _read_single_line_from_file(webhook_url_file)
    if webhook_url_arg:
        return webhook_url_arg.strip()
    if webhook_url_env:
        val = os.environ.get(webhook_url_env, "").strip()
        return val or None
    return None


def dispatch_alert_webhook(
    *,
    webhook_url_arg: str | None,
    webhook_url_file: Path | None,
    webhook_url_env: str | None,
    alert_channel: str,
    overall_status: str,
    public_summary: dict[str, Any],
    timeout_s: float,
    allow_loopback_http: bool,
) -> tuple[bool, int | None, str | None]:
    """Send a strictly non-sensitive alert payload to a configured webhook."""
    try:
        destination = _resolve_webhook_destination(
            webhook_url_arg=webhook_url_arg,
            webhook_url_file=webhook_url_file,
            webhook_url_env=webhook_url_env,
        )
    except WatcherProbeError as exc:
        return (False, None, exc.code)

    if not destination:
        return (False, None, None)

    try:
        validated_url = _validate_http_url(destination, allow_loopback_http=allow_loopback_http)
    except WatcherProbeError as exc:
        return (False, None, exc.code)
    finally:
        destination = ""

    triggered = ", ".join(public_summary.get("triggered_sources", [])) or "none"
    content_line = (
        f"[{overall_status}] Central Hub Budget Watcher ({alert_channel}): "
        f"triggered={triggered} paused={public_summary.get('kill_switch_active', False)}"
    )
    body = json.dumps(
        {
            "channel": alert_channel,
            "severity": overall_status,
            "content": content_line,
            "summary": public_summary,
        },
        sort_keys=True,
    ).encode("utf-8")

    req = urllib.request.Request(
        validated_url,
        data=body,
        method="POST",
        headers={
            "Content-Type": "application/json",
            "User-Agent": "central-hub-budget-quota-watcher/1.0",
        },
    )
    validated_url = ""

    try:
        with urllib.request.urlopen(req, timeout=timeout_s) as resp:  # noqa: S310
            code = getattr(resp, "status", 200)
            return (200 <= code < 300, code, None if 200 <= code < 300 else f"webhook_http_{code}")
    except urllib.error.HTTPError as exc:
        return (False, exc.code, f"webhook_http_{exc.code}")
    except urllib.error.URLError:
        return (False, None, "webhook_network_error")
    except OSError:
        return (False, None, "webhook_io_error")


def evaluate_all(args: argparse.Namespace) -> tuple[dict[str, Any], int]:
    evaluated_at = utc_now_iso()
    alert_channel = validate_alert_channel(args.alert_channel)
    policy = ThresholdPolicy(
        warn_pct=args.warn_pct,
        high_pct=args.high_pct,
        kill_pct=args.kill_pct,
    )
    policy.validate()

    readings: list[MeterReading] = []

    # 1. OpenRouter meter
    use_openrouter_live = bool(
        args.openrouter_live
        or args.openrouter_key_file is not None
        or args.openrouter_key_stdin
    )
    if args.openrouter_receipt is not None and use_openrouter_live:
        raise WatcherProbeError("openrouter_conflicting_sources")

    if args.openrouter_receipt is not None:
        try:
            readings.append(
                probe_openrouter_receipt(
                    Path(args.openrouter_receipt),
                    args.openrouter_limit_usd,
                    policy,
                )
            )
        except WatcherProbeError as exc:
            readings.append(
                MeterReading(
                    source_id="openrouter_monthly",
                    unit="usd",
                    used=None,
                    limit=args.openrouter_limit_usd,
                    percent=None,
                    status="FAIL_CLOSED_ERROR",
                    action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
                    error_code=exc.code,
                )
            )
    elif use_openrouter_live:
        try:
            readings.append(
                probe_openrouter_live(
                    api_base=args.openrouter_api_base,
                    credential_file=Path(args.openrouter_key_file) if args.openrouter_key_file else None,
                    credential_stdin=bool(args.openrouter_key_stdin),
                    credential_env_name=args.openrouter_key_env if args.openrouter_live else None,
                    configured_limit_usd=args.openrouter_limit_usd,
                    policy=policy,
                    timeout_s=args.timeout_seconds,
                    allow_loopback_http=bool(args.allow_loopback_http),
                )
            )
        except WatcherProbeError as exc:
            readings.append(
                MeterReading(
                    source_id="openrouter_monthly",
                    unit="usd",
                    used=None,
                    limit=args.openrouter_limit_usd,
                    percent=None,
                    status="FAIL_CLOSED_ERROR",
                    action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
                    error_code=exc.code,
                )
            )

    # 2. GCP receipt meter ($40/mo Ultra + $340 credit pool)
    if args.gcp_receipt is not None:
        try:
            readings.extend(
                probe_gcp_receipt(
                    Path(args.gcp_receipt),
                    default_ultra_limit_usd=args.gcp_ultra_limit_usd,
                    default_credit_limit_usd=args.gcp_credit_limit_usd,
                    policy=policy,
                )
            )
        except WatcherProbeError as exc:
            readings.append(
                MeterReading(
                    source_id="gcp_budget_receipt",
                    unit="usd",
                    used=None,
                    limit=None,
                    percent=None,
                    status="FAIL_CLOSED_ERROR",
                    action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
                    error_code=exc.code,
                )
            )

    # 3. Google Colab monthly usage log (1,000 min/mo)
    if args.colab_log is not None:
        try:
            readings.append(
                probe_colab_usage_log(
                    Path(args.colab_log),
                    target_month=args.month or current_utc_month(),
                    default_limit_minutes=args.colab_limit_minutes,
                    policy=policy,
                )
            )
        except WatcherProbeError as exc:
            readings.append(
                MeterReading(
                    source_id="colab_monthly_minutes",
                    unit="minutes",
                    used=None,
                    limit=args.colab_limit_minutes,
                    percent=None,
                    status="FAIL_CLOSED_ERROR",
                    action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
                    error_code=exc.code,
                )
            )

    if not readings:
        readings.append(
            MeterReading(
                source_id="watcher_configuration",
                unit="count",
                used=0.0,
                limit=1.0,
                percent=None,
                status="FAIL_CLOSED_ERROR",
                action=STATUS_ACTION["FAIL_CLOSED_ERROR"],
                error_code="no_budget_sources_configured",
            )
        )

    overall_status = max(readings, key=lambda r: STATUS_RANK[r.status]).status
    overall_action = STATUS_ACTION[overall_status]
    triggered_sources = [r.source_id for r in readings if r.status != "OK"]
    kill_switch_triggered = overall_status in ("KILL_SWITCH", "FAIL_CLOSED_ERROR")

    sentinel_written = False
    sentinel_cleared = False
    sentinel_active = False
    sentinel_error: str | None = None
    sentinel_path = Path(args.sentinel_file) if args.sentinel_file else None

    if sentinel_path is not None:
        if kill_switch_triggered:
            if not args.dry_run:
                try:
                    write_auto_pause_sentinel(
                        sentinel_path,
                        overall_status=overall_status,
                        alert_channel=alert_channel,
                        triggered_sources=triggered_sources,
                        evaluated_at_utc=evaluated_at,
                    )
                    sentinel_written = True
                except OSError:
                    sentinel_error = "sentinel_write_failed"
            sentinel_active = sentinel_path.exists() or sentinel_written
        else:
            if overall_status == "OK" and args.clear_sentinel_on_ok and not args.dry_run:
                try:
                    if sentinel_path.exists():
                        sentinel_path.unlink()
                        sentinel_cleared = True
                except OSError:
                    sentinel_error = "sentinel_clear_failed"
            sentinel_active = sentinel_path.exists()

    # Build strictly non-sensitive public summary before webhook dispatch.
    public_report: dict[str, Any] = {
        "schema_version": 1,
        "watcher": "OPS-02-budget-quota-watcher",
        "evaluated_at_utc": evaluated_at,
        "dry_run": bool(args.dry_run),
        "alert_channel": alert_channel,
        "thresholds_pct": {
            "warn": policy.warn_pct,
            "high": policy.high_pct,
            "kill_switch": policy.kill_pct,
        },
        "overall_status": overall_status,
        "overall_action": overall_action,
        "kill_switch_active": bool(kill_switch_triggered or sentinel_active),
        "sentinel_written": sentinel_written,
        "sentinel_cleared": sentinel_cleared,
        "sentinel_active": sentinel_active,
        "triggered_sources": triggered_sources,
        "meters": [r.to_public_dict() for r in readings],
    }
    if sentinel_error:
        public_report["sentinel_error"] = sentinel_error

    alert_required = overall_status in ("WARN", "HIGH", "KILL_SWITCH", "FAIL_CLOSED_ERROR")
    webhook_dispatched = False
    webhook_status_code: int | None = None
    webhook_error: str | None = None
    if alert_required and not args.dry_run:
        webhook_dispatched, webhook_status_code, webhook_error = dispatch_alert_webhook(
            webhook_url_arg=args.alert_webhook_url,
            webhook_url_file=Path(args.alert_webhook_url_file) if args.alert_webhook_url_file else None,
            webhook_url_env=args.alert_webhook_url_env,
            alert_channel=alert_channel,
            overall_status=overall_status,
            public_summary=public_report,
            timeout_s=args.timeout_seconds,
            allow_loopback_http=bool(args.allow_loopback_http),
        )

    public_report["alert_required"] = alert_required
    public_report["webhook_dispatched"] = webhook_dispatched
    if webhook_status_code is not None:
        public_report["webhook_http_status"] = webhook_status_code
    if webhook_error is not None:
        public_report["webhook_error"] = webhook_error

    if overall_status == "FAIL_CLOSED_ERROR" or sentinel_error is not None:
        exit_code = EXIT_FAIL_CLOSED
    elif overall_status == "KILL_SWITCH":
        exit_code = EXIT_KILL_SWITCH
    else:
        exit_code = EXIT_OK

    return public_report, exit_code


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Unified Budget & Quota Kill-Switch Watcher (OPS-02).",
    )
    parser.add_argument(
        "--openrouter-api-base",
        default=DEFAULT_OPENROUTER_API_BASE,
        help="OpenRouter API base URL (default: %(default)s)",
    )
    parser.add_argument(
        "--openrouter-live",
        action="store_true",
        help="Enable live OpenRouter /key probe using --openrouter-key-env (default OPENROUTER_API_KEY).",
    )
    parser.add_argument(
        "--openrouter-key-file",
        default=None,
        help="Path to a 0600 file containing the OpenRouter scoped key.",
    )
    parser.add_argument(
        "--openrouter-key-stdin",
        action="store_true",
        help="Read the OpenRouter scoped key from stdin (never logged).",
    )
    parser.add_argument(
        "--openrouter-key-env",
        default="OPENROUTER_API_KEY",
        help="Env var name holding OpenRouter key when --openrouter-live is set (default: %(default)s).",
    )
    parser.add_argument(
        "--openrouter-receipt",
        default=None,
        help="Path to a cached OpenRouter /key JSON response for offline evaluation.",
    )
    parser.add_argument(
        "--openrouter-limit-usd",
        type=float,
        default=DEFAULT_OPENROUTER_LIMIT_USD,
        help="Monthly OpenRouter USD cap (default: %(default)s).",
    )
    parser.add_argument(
        "--gcp-receipt",
        default=None,
        help="Path to a GCP budget receipt JSON file ($40/mo Ultra + $340 credit guard).",
    )
    parser.add_argument(
        "--gcp-ultra-limit-usd",
        type=float,
        default=DEFAULT_GCP_ULTRA_LIMIT_USD,
        help="Default GCP Ultra monthly USD allowance (default: %(default)s).",
    )
    parser.add_argument(
        "--gcp-credit-limit-usd",
        type=float,
        default=DEFAULT_GCP_CREDIT_LIMIT_USD,
        help="Default GCP credit-pool USD guard cap (default: %(default)s).",
    )
    parser.add_argument(
        "--colab-log",
        default=None,
        help="Path to Google Colab usage log (.jsonl or .json).",
    )
    parser.add_argument(
        "--colab-limit-minutes",
        type=float,
        default=DEFAULT_COLAB_LIMIT_MINUTES,
        help="Monthly Google Colab GPU/TPU minute cap (default: %(default)s).",
    )
    parser.add_argument(
        "--month",
        default=None,
        help="Target UTC month YYYY-MM for Colab JSONL filtering (default: current UTC month).",
    )
    parser.add_argument(
        "--warn-pct",
        type=float,
        default=DEFAULT_WARN_PCT,
        help="WARN threshold percentage (default: %(default)s).",
    )
    parser.add_argument(
        "--high-pct",
        type=float,
        default=DEFAULT_HIGH_PCT,
        help="HIGH threshold percentage (default: %(default)s).",
    )
    parser.add_argument(
        "--kill-pct",
        type=float,
        default=DEFAULT_KILL_PCT,
        help="KILL_SWITCH threshold percentage (default: %(default)s).",
    )
    parser.add_argument(
        "--sentinel-file",
        default=None,
        help="Path to write the auto-pause JSON sentinel on KILL_SWITCH or FAIL_CLOSED_ERROR.",
    )
    parser.add_argument(
        "--clear-sentinel-on-ok",
        action="store_true",
        help="Remove an existing sentinel file when overall_status is OK.",
    )
    parser.add_argument(
        "--alert-channel",
        default=DEFAULT_ALERT_CHANNEL,
        help="Logical alert channel label included in webhook payloads (default: %(default)s).",
    )
    parser.add_argument(
        "--alert-webhook-url",
        default=None,
        help="HTTPS webhook URL for #alerts notifications (never printed).",
    )
    parser.add_argument(
        "--alert-webhook-url-file",
        default=None,
        help="Path to a 0600 file containing the #alerts webhook URL (never printed).",
    )
    parser.add_argument(
        "--alert-webhook-url-env",
        default=None,
        help="Optional env var name holding the #alerts webhook URL (never printed).",
    )
    parser.add_argument(
        "--timeout-seconds",
        type=float,
        default=DEFAULT_HTTP_TIMEOUT_S,
        help="HTTP request timeout in seconds (default: %(default)s).",
    )
    parser.add_argument(
        "--allow-loopback-http",
        action="store_true",
        help="Allow plain HTTP only against 127.0.0.1/localhost (for local test harnesses).",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Evaluate meters without writing sentinel files or dispatching webhooks.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        report, exit_code = evaluate_all(args)
    except WatcherProbeError as exc:
        evaluated_at = utc_now_iso()
        sentinel_written = False
        sentinel_active = False
        sentinel_error: str | None = None
        if args.sentinel_file:
            sentinel_path = Path(args.sentinel_file)
            if not args.dry_run:
                try:
                    safe_channel = (
                        args.alert_channel.strip()
                        if isinstance(args.alert_channel, str)
                        and ALERT_CHANNEL_RE.fullmatch(args.alert_channel.strip())
                        else DEFAULT_ALERT_CHANNEL
                    )
                    write_auto_pause_sentinel(
                        sentinel_path,
                        overall_status="FAIL_CLOSED_ERROR",
                        alert_channel=safe_channel,
                        triggered_sources=["watcher_configuration"],
                        evaluated_at_utc=evaluated_at,
                    )
                    sentinel_written = True
                except OSError:
                    sentinel_error = "sentinel_write_failed"
            sentinel_active = sentinel_path.exists() or sentinel_written
        report = {
            "schema_version": 1,
            "watcher": "OPS-02-budget-quota-watcher",
            "evaluated_at_utc": evaluated_at,
            "dry_run": bool(args.dry_run),
            "overall_status": "FAIL_CLOSED_ERROR",
            "overall_action": STATUS_ACTION["FAIL_CLOSED_ERROR"],
            "kill_switch_active": True,
            "sentinel_written": sentinel_written,
            "sentinel_active": sentinel_active,
            "error_code": exc.code,
        }
        if sentinel_error:
            report["sentinel_error"] = sentinel_error
        exit_code = EXIT_FAIL_CLOSED
    sys.stdout.write(json.dumps(report, indent=2, sort_keys=True) + "\n")
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
