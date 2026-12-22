"""Keyless Cloud Functions v2 Pub/Sub subscriber that detaches Cloud Billing on >= 100% spend."""

import base64
import binascii
import json
import math
import os
import re
import sys
import urllib.error
import urllib.request

METADATA_TOKEN_URL = (
    "http://metadata.google.internal/computeMetadata/v1/"
    "instance/service-accounts/default/token"
)
CLOUDBILLING_URL_TEMPLATE = (
    "https://cloudbilling.googleapis.com/v1/projects/{project_id}/billingInfo"
)
PROJECT_ID_RE = re.compile(r"^[a-z][a-z0-9-]{4,28}[a-z0-9]$")


def _log(severity: str, event: str, **fields: object) -> None:
    """Emit a single-line structured JSON log record without credentials."""
    record = {"severity": severity, "event": event, **fields}
    print(json.dumps(record, sort_keys=True), file=sys.stdout, flush=True)


def _parse_string_list(raw: str) -> list[str]:
    """Parse a JSON array or comma-separated list of non-empty strings."""
    stripped = raw.strip()
    if not stripped:
        return []
    if stripped.startswith("["):
        try:
            parsed = json.loads(stripped)
        except json.JSONDecodeError:
            return []
        if not isinstance(parsed, list):
            return []
        return [item.strip() for item in parsed if isinstance(item, str) and item.strip()]
    return [part.strip() for part in stripped.split(",") if part.strip()]


def _is_dry_run(raw: str | None) -> bool:
    """Fail-safe dry-run parser: only explicit 'false' enables live billing detach."""
    if raw is None:
        return True
    return raw.strip().lower() != "false"


def _is_finite_number(value: object) -> bool:
    """Return True only for finite int/float values (rejects bool, NaN, Inf, strings)."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    return math.isfinite(float(value))


def _extract_budget_payload(cloud_event: object) -> dict | None:
    """Decode and validate a Pub/Sub CloudEvent envelope into a JSON object."""
    data = getattr(cloud_event, "data", None)
    if data is None and isinstance(cloud_event, dict):
        data = cloud_event.get("data", cloud_event)
    if not isinstance(data, dict):
        return None

    message = data.get("message")
    if not isinstance(message, dict):
        return None

    encoded = message.get("data")
    if not isinstance(encoded, str) or not encoded:
        return None

    try:
        raw_bytes = base64.b64decode(encoded, validate=True)
        payload = json.loads(raw_bytes.decode("utf-8"))
    except (binascii.Error, UnicodeDecodeError, json.JSONDecodeError, ValueError):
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


def handle_budget_alert(cloud_event: object) -> dict[str, object]:
    """Handle a Cloud Billing Pub/Sub budget notification CloudEvent."""
    payload = _extract_budget_payload(cloud_event)
    if payload is None:
        _log("WARNING", "ignored_malformed_payload")
        return {"action": "ignored", "reason": "malformed_payload"}

    allowed_budgets = set(_parse_string_list(os.environ.get("ALLOWED_BUDGET_NAMES", "")))
    budget_name = payload.get("budgetDisplayName")
    if allowed_budgets and (not isinstance(budget_name, str) or budget_name not in allowed_budgets):
        _log("INFO", "ignored_budget_not_allowlisted", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "budget_not_allowlisted"}

    cost_raw = payload.get("costAmount")
    budget_raw = payload.get("budgetAmount")
    if not _is_finite_number(cost_raw) or not _is_finite_number(budget_raw):
        _log("WARNING", "ignored_invalid_amounts", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "invalid_amounts"}

    cost_amount = float(cost_raw)
    budget_amount = float(budget_raw)
    if cost_amount < 0 or budget_amount <= 0:
        _log(
            "WARNING",
            "ignored_nonpositive_budget_or_negative_cost",
            budget_display_name=budget_name,
            cost_amount=cost_amount,
            budget_amount=budget_amount,
        )
        return {"action": "ignored", "reason": "out_of_range_amounts"}

    if cost_amount < budget_amount:
        _log(
            "INFO",
            "ignored_below_budget",
            budget_display_name=budget_name,
            cost_amount=cost_amount,
            budget_amount=budget_amount,
        )
        return {"action": "ignored", "reason": "below_budget"}

    targets = [
        p for p in _parse_string_list(os.environ.get("TARGET_PROJECT_IDS", ""))
        if PROJECT_ID_RE.match(p)
    ]
    if not targets:
        _log("WARNING", "no_valid_target_projects", budget_display_name=budget_name)
        return {"action": "ignored", "reason": "no_target_projects"}

    dry_run = _is_dry_run(os.environ.get("DRY_RUN"))
    if dry_run:
        _log(
            "WARNING",
            "dry_run_would_detach_billing",
            budget_display_name=budget_name,
            cost_amount=cost_amount,
            budget_amount=budget_amount,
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
                cost_amount=cost_amount,
                budget_amount=budget_amount,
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
