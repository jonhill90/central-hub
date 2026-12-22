"""Keyless Cloud Functions v2 Pub/Sub subscriber that detaches Cloud Billing on >= 100% spend."""

import base64
import binascii
import json
import os
import re
import sys
import urllib.error
import urllib.request
from decimal import Decimal, InvalidOperation

METADATA_TOKEN_URL = (
    "http://metadata.google.internal/computeMetadata/v1/"
    "instance/service-accounts/default/token"
)
CLOUDBILLING_URL_TEMPLATE = (
    "https://cloudbilling.googleapis.com/v1/projects/{project_id}/billingInfo"
)
PROJECT_ID_RE = re.compile(r"^[a-z][a-z0-9-]{4,28}[a-z0-9]$")
MAX_AMOUNT_EXPONENT = 30


def _log(severity: str, event: str, **fields: object) -> None:
    """Emit a single-line structured JSON log record without credentials."""
    record = {"severity": severity, "event": event, **fields}
    print(json.dumps(record, sort_keys=True), file=sys.stdout, flush=True)


def _reject_constant(token: str) -> None:
    """Reject nonstandard JSON constants (NaN, Infinity, -Infinity)."""
    raise ValueError(f"Unsupported JSON constant: {token}")


def _parse_json_string_list(raw: str | None) -> tuple[list[str], bool]:
    """Strictly parse a JSON array of non-empty strings. Returns (values, valid)."""
    if raw is None:
        return [], True
    stripped = raw.strip()
    if not stripped:
        return [], True
    try:
        parsed = json.loads(stripped, parse_constant=_reject_constant)
    except (json.JSONDecodeError, ValueError, TypeError):
        return [], False
    if not isinstance(parsed, list):
        return [], False
    out: list[str] = []
    for item in parsed:
        if not isinstance(item, str) or not item or item != item.strip():
            return [], False
        out.append(item)
    return out, True


def _is_dry_run(raw: str | None) -> bool:
    """Fail-safe dry-run parser: only explicit 'false' enables live billing detach."""
    if raw is None:
        return True
    return raw.strip().lower() != "false"


def _parse_bounded_decimal(value: object) -> Decimal | None:
    """Parse an exact finite Decimal within safe financial bounds (no float/bool/NaN/overflow)."""
    if isinstance(value, bool) or not isinstance(value, (Decimal, int)):
        return None
    try:
        dec = value if isinstance(value, Decimal) else Decimal(value)
        if not dec.is_finite():
            return None
        if abs(dec.adjusted()) > MAX_AMOUNT_EXPONENT:
            return None
    except (InvalidOperation, ValueError, OverflowError):
        return None
    return dec


def _extract_budget_payload(cloud_event: object) -> dict | None:
    """Decode and validate a Pub/Sub CloudEvent or GCF v2 background-event dict into JSON."""
    data = getattr(cloud_event, "data", None)
    if data is None and isinstance(cloud_event, dict):
        if "message" in cloud_event:
            data = cloud_event
        else:
            data = cloud_event.get("data", cloud_event)
            if isinstance(data, str):
                # GCF v2 2-arg background event passes {"data": "<base64>", "attributes": ...}.
                return _decode_budget_base64(data)
    if not isinstance(data, dict):
        return None

    if "message" in data:
        message = data["message"]
        if not isinstance(message, dict):
            return None
        encoded = message.get("data")
    elif isinstance(data.get("data"), str):
        # Nested {"data": {"data": "<base64>"}} shape (CloudEvent wrapper around event dict).
        encoded = data.get("data")
    else:
        return None
    return _decode_budget_base64(encoded)


def _decode_budget_base64(encoded: object) -> dict | None:
    if not isinstance(encoded, str) or not encoded:
        return None

    try:
        raw_bytes = base64.b64decode(encoded, validate=True)
        payload = json.loads(
            raw_bytes.decode("utf-8"),
            parse_float=Decimal,
            parse_int=Decimal,
            parse_constant=_reject_constant,
        )
    except (
        binascii.Error,
        UnicodeDecodeError,
        json.JSONDecodeError,
        InvalidOperation,
        ValueError,
        OverflowError,
    ):
        return None

    return payload if isinstance(payload, dict) else None


def _fetch_access_token(timeout_s: float = 5.0) -> str:
    """Fetch a short-lived OAuth2 access token from the GCE/Cloud Run metadata server."""
    req = urllib.request.Request(
        METADATA_TOKEN_URL,
        headers={"Metadata-Flavor": "Google"},
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=timeout_s) as resp:
        body = json.loads(resp.read().decode("utf-8"))
    token = body.get("access_token") if isinstance(body, dict) else None
    if not isinstance(token, str) or not token:
        raise RuntimeError("Metadata server response did not include an access_token")
    return token


def _detach_project_billing(project_id: str, token: str, timeout_s: float = 10.0) -> None:
    """Call Cloud Billing v1 projects.updateBillingInfo with billingAccountName: ''."""
    if not PROJECT_ID_RE.match(project_id):
        raise ValueError(f"Invalid target project ID: {project_id!r}")
    url = CLOUDBILLING_URL_TEMPLATE.format(project_id=project_id)
    req = urllib.request.Request(
        url,
        data=b'{"billingAccountName": ""}',
        headers={
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
        method="PUT",
    )
    with urllib.request.urlopen(req, timeout=timeout_s) as resp:
        if resp.status < 200 or resp.status >= 300:
            raise RuntimeError(f"Unexpected Cloud Billing status {resp.status} for {project_id}")


def handle_budget_alert(cloud_event: object, context: object = None) -> dict[str, object]:
    """Handle a Cloud Billing Pub/Sub notification (CloudEvent or 2-arg GCF v2 event)."""
    _ = context
    dry_run = _is_dry_run(os.environ.get("DRY_RUN"))

    allowed_list, allowlist_valid = _parse_json_string_list(
        os.environ.get("ALLOWED_BUDGET_DISPLAY_NAMES")
    )
    if not allowlist_valid:
        _log("ERROR", "invalid_allowed_budget_display_names")
        return {"action": "ignored", "reason": "invalid_budget_allowlist"}
    allowed_budgets = set(allowed_list)
    if not allowed_budgets:
        _log("ERROR", "empty_allowed_budget_display_names")
        return {"action": "ignored", "reason": "empty_budget_allowlist"}

    payload = _extract_budget_payload(cloud_event)
    if payload is None:
        _log("WARNING", "ignored_malformed_payload")
        return {"action": "ignored", "reason": "malformed_payload"}

    budget_name = payload.get("budgetDisplayName")
    if not isinstance(budget_name, str) or not budget_name.strip():
        _log("WARNING", "ignored_missing_budget_display_name")
        return {"action": "ignored", "reason": "missing_budget_display_name"}
    if budget_name not in allowed_budgets:
        _log("INFO", "ignored_budget_not_allowlisted", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "budget_not_allowlisted"}

    cost_amount = _parse_bounded_decimal(payload.get("costAmount"))
    budget_amount = _parse_bounded_decimal(payload.get("budgetAmount"))
    if cost_amount is None or budget_amount is None:
        _log("WARNING", "ignored_invalid_amounts", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "invalid_amounts"}

    if cost_amount < 0 or budget_amount <= 0:
        _log(
            "WARNING",
            "ignored_nonpositive_budget_or_negative_cost",
            budget_display_name=budget_name,
            cost_amount=str(cost_amount),
            budget_amount=str(budget_amount),
        )
        return {"action": "ignored", "reason": "out_of_range_amounts"}

    if cost_amount < budget_amount:
        _log(
            "INFO",
            "ignored_below_budget",
            budget_display_name=budget_name,
            cost_amount=str(cost_amount),
            budget_amount=str(budget_amount),
        )
        return {"action": "ignored", "reason": "below_budget"}

    raw_targets, targets_valid = _parse_json_string_list(os.environ.get("TARGET_PROJECT_IDS"))
    targets = [p for p in raw_targets if PROJECT_ID_RE.match(p)]
    if not targets_valid or not targets:
        _log("WARNING", "no_valid_target_projects", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "no_target_projects"}

    if dry_run:
        _log(
            "WARNING",
            "dry_run_would_detach_billing",
            budget_display_name=budget_name,
            cost_amount=str(cost_amount),
            budget_amount=str(budget_amount),
            target_project_ids=targets,
        )
        return {"action": "dry_run", "target_project_ids": targets}

    token = _fetch_access_token()
    detached: list[str] = []
    failed: list[str] = []
    for project_id in targets:
        try:
            _detach_project_billing(project_id, token)
            detached.append(project_id)
            _log(
                "CRITICAL",
                "billing_detached",
                project_id=project_id,
                budget_display_name=budget_name,
                cost_amount=str(cost_amount),
                budget_amount=str(budget_amount),
            )
        except (urllib.error.URLError, RuntimeError, ValueError) as exc:
            failed.append(project_id)
            _log(
                "ERROR",
                "billing_detach_failed",
                project_id=project_id,
                budget_display_name=budget_name,
                error=type(exc).__name__,
            )

    if failed:
        raise RuntimeError(f"Failed to detach billing for projects: {', '.join(failed)}")

    return {"action": "detached", "target_project_ids": detached}
