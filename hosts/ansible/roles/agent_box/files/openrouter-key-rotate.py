#!/usr/bin/env python3
"""Automated OpenRouter scoped-key rotation CLI for the agent box.

Adopts the agent box's `/usr/local/bin/secrets-store-prod` wrapper so every
rotated OpenRouter key is written atomically via stdin to SOPS and OpenBao,
and optionally pushed outbound to an inference gateway (preserving a lab-blind
VPS boundary: key sync flows strictly outbound, never inbound into c1).

Design invariants:
- Strict OpenRouter scope: open-weight, System-1, and embedding models only.
  Frontier vendors (anthropic/*, openai/*, google/*, x-ai/*) and auto-routing
  (auto, openrouter/*) are unconditionally rejected before any API call.
- Zero secret exposure: management keys, prior keys, and newly minted keys are
  read via stdin or 0600 files, passed to child processes exclusively via
  stdin, never passed in argv, and scrubbed with `redact_secrets()` from every
  subprocess error, HTTP error, and raised exception.
- Safe rollback: before mutating the secrets store, attempts to read the prior
  key in memory. If failure occurs before store mutation, revokes the newly
  minted key. If failure occurs after store mutation (e.g., compare or outbound
  sync fails), restores the prior key first and only revokes the new key when
  restore succeeds; otherwise keeps the new key active so the secrets store
  never holds a revoked key.
- Strict FOSS / stdlib-only: uses only Python 3 standard library modules.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Iterable

DEFAULT_API_BASE = "https://openrouter.ai/api/v1"
DEFAULT_SECRETS_STORE_CMD = "/usr/local/bin/secrets-store-prod"
DEFAULT_STORE_PATH = "c1/openrouter"
DEFAULT_STORE_KEY = "omniroute-openweight"
DEFAULT_LIMIT_USD = 5.0
DEFAULT_MAX_LIMIT_USD = 20.0
DEFAULT_LIMIT_RESET = "monthly"

VALID_LIMIT_RESETS = ("daily", "weekly", "monthly")
STORE_PATH_RE = re.compile(r"^c1(/[a-z0-9][a-z0-9_-]*)+$")
STORE_KEY_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*$")
KEY_HASH_RE = re.compile(r"^[A-Za-z0-9_-]{8,128}$")

REDACTED_MARKER = "[REDACTED]"
SECRET_TOKEN_RE = re.compile(r"sk-or-v1-[A-Za-z0-9_-]+")
BEARER_RE = re.compile(r"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+")
AUTH_HEADER_RE = re.compile(r"(?i)\b(Authorization|X-Vault-Token)\s*:\s*[^\r\n]+")

DEFAULT_ALLOWED_MODEL_PREFIXES: tuple[str, ...] = (
    "deepseek/",
    "qwen/",
    "meta-llama/",
    "mistralai/",
    "moonshotai/",
    "typesafe/",
)

FORBIDDEN_VENDOR_PREFIXES: tuple[str, ...] = (
    "anthropic/",
    "openai/",
    "google/",
    "x-ai/",
    "openrouter/",
)

FORBIDDEN_EXACT_MODELS: frozenset[str] = frozenset(
    {
        "auto",
        "openrouter/auto",
    }
)

FORBIDDEN_SUBSTRINGS: tuple[str, ...] = (
    "claude",
    "haiku",
    "sonnet",
    "opus",
    "gpt-",
    "gemini",
    "grok",
)


class RotationError(RuntimeError):
    """Raised when policy validation, API calls, or secret persistence fail."""


@dataclass(frozen=True)
class RotationPolicy:
    """Validated rotation target and guardrail configuration."""

    key_name: str
    store_path: str
    store_key: str
    limit_usd: float
    max_limit_usd: float
    limit_reset: str
    allowed_models: tuple[str, ...] = field(default_factory=tuple)
    api_base: str = DEFAULT_API_BASE
    secrets_store_cmd: str = DEFAULT_SECRETS_STORE_CMD
    verify_compare: bool = True
    revoke_old_hash: str | None = None
    dry_run: bool = False


def redact_secrets(text: str, secrets: Iterable[str | None] = ()) -> str:
    """Scrub exact secret values and credential patterns from error text."""
    if not text:
        return ""
    scrubbed = str(text)
    exact_values = sorted(
        {s.strip() for s in secrets if isinstance(s, str) and s.strip()},
        key=len,
        reverse=True,
    )
    for secret in exact_values:
        scrubbed = scrubbed.replace(secret, REDACTED_MARKER)
    scrubbed = SECRET_TOKEN_RE.sub(REDACTED_MARKER, scrubbed)
    scrubbed = BEARER_RE.sub(f"Bearer {REDACTED_MARKER}", scrubbed)
    scrubbed = AUTH_HEADER_RE.sub(rf"\1: {REDACTED_MARKER}", scrubbed)
    return scrubbed


def normalize_model_id(raw: str) -> str:
    """Strip optional leading 'openrouter/' routing prefix for vendor checks."""
    value = raw.strip().lower()
    if value.startswith("openrouter/"):
        return value[len("openrouter/") :]
    return value


def validate_model_scope(models: list[str] | tuple[str, ...]) -> tuple[str, ...]:
    """Validate that requested models stay strictly within open-weight/System-1 scope."""
    cleaned: list[str] = []
    for raw in models:
        item = raw.strip()
        if not item:
            continue
        low = item.lower()
        norm = normalize_model_id(low)
        if low in FORBIDDEN_EXACT_MODELS or norm in FORBIDDEN_EXACT_MODELS:
            raise RotationError(f"forbidden model route rejected by policy: {item}")
        if any(norm.startswith(p) for p in FORBIDDEN_VENDOR_PREFIXES):
            raise RotationError(f"forbidden frontier vendor rejected by policy: {item}")
        if any(tok in norm for tok in FORBIDDEN_SUBSTRINGS):
            raise RotationError(f"forbidden frontier model family rejected by policy: {item}")
        if not any(norm.startswith(p) for p in DEFAULT_ALLOWED_MODEL_PREFIXES):
            raise RotationError(
                f"model '{item}' is outside the allowlisted open-weight/System-1 prefixes "
                f"({', '.join(DEFAULT_ALLOWED_MODEL_PREFIXES)})"
            )
        cleaned.append(item)
    return tuple(cleaned)


def validate_policy(policy: RotationPolicy) -> RotationPolicy:
    """Enforce all naming, path, budget, and scope invariants before I/O."""
    if not policy.key_name or len(policy.key_name) > 80:
        raise RotationError("key_name must be 1..80 characters")
    if not STORE_PATH_RE.match(policy.store_path):
        raise RotationError(
            "store_path must match c1/<name>[/<name>...] with lowercase letters, digits, - and _"
        )
    if not STORE_KEY_RE.match(policy.store_key):
        raise RotationError("store_key must contain only letters, digits, _, . and -")
    if policy.max_limit_usd <= 0:
        raise RotationError("max_limit_usd must be positive")
    if policy.limit_usd <= 0 or policy.limit_usd > policy.max_limit_usd:
        raise RotationError(
            f"limit_usd ({policy.limit_usd}) must be > 0 and <= max_limit_usd ({policy.max_limit_usd})"
        )
    if policy.limit_reset not in VALID_LIMIT_RESETS:
        raise RotationError(f"limit_reset must be one of {', '.join(VALID_LIMIT_RESETS)}")
    if not policy.api_base.startswith("https://"):
        raise RotationError("api_base must use https://")
    if policy.revoke_old_hash is not None and not KEY_HASH_RE.match(policy.revoke_old_hash):
        raise RotationError("revoke_old_hash has invalid format")
    validated_models = validate_model_scope(policy.allowed_models)
    return RotationPolicy(
        key_name=policy.key_name,
        store_path=policy.store_path,
        store_key=policy.store_key,
        limit_usd=policy.limit_usd,
        max_limit_usd=policy.max_limit_usd,
        limit_reset=policy.limit_reset,
        allowed_models=validated_models,
        api_base=policy.api_base.rstrip("/"),
        secrets_store_cmd=policy.secrets_store_cmd,
        verify_compare=policy.verify_compare,
        revoke_old_hash=policy.revoke_old_hash,
        dry_run=policy.dry_run,
    )


def read_secret_input(
    *,
    key_file: str | None,
    use_stdin: bool,
    stdin_stream: Any = None,
) -> str:
    """Read a management key from stdin or a private file without printing it."""
    if bool(key_file) == bool(use_stdin):
        raise RotationError("specify exactly one of --management-key-file or --management-key-stdin")
    if key_file:
        path = Path(key_file)
        if not path.is_file():
            raise RotationError(f"management key file not found: {key_file}")
        mode = stat.S_IMODE(path.stat().st_mode)
        if mode & 0o077:
            raise RotationError(f"management key file must not be group/world accessible (mode {oct(mode)})")
        secret = path.read_text(encoding="utf-8").strip()
    else:
        stream = stdin_stream if stdin_stream is not None else sys.stdin
        secret = stream.read().strip()
    if not secret or any(ch.isspace() for ch in secret):
        raise RotationError("management key is empty or contains whitespace")
    return secret


def mask_label(raw_key: str) -> str:
    """Return a non-secret display label like OpenRouter's own masked prefix/suffix."""
    if len(raw_key) < 16:
        return REDACTED_MARKER
    return f"{raw_key[:10]}...{raw_key[-3:]}"


class OpenRouterClient:
    """Minimal stdlib HTTP client for OpenRouter Provisioning/Key endpoints."""

    def __init__(
        self,
        api_base: str,
        timeout_sec: int = 20,
        opener: Callable[..., Any] | None = None,
    ) -> None:
        self.api_base = api_base.rstrip("/")
        self.timeout_sec = timeout_sec
        self._opener = opener or urllib.request.urlopen

    def _request_json(
        self,
        method: str,
        path: str,
        bearer_token: str,
        payload: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        data = json.dumps(payload).encode("utf-8") if payload is not None else None
        headers = {
            "Authorization": f"Bearer {bearer_token}",
            "Accept": "application/json",
        }
        if data is not None:
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(
            f"{self.api_base}{path}",
            data=data,
            headers=headers,
            method=method,
        )
        try:
            with self._opener(req, timeout=self.timeout_sec) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw.strip() else {}
        except urllib.error.HTTPError as exc:
            detail = ""
            try:
                body = exc.read().decode("utf-8", errors="replace").strip()
                if body:
                    detail = f": {redact_secrets(body, (bearer_token,))[:200]}"
            except Exception:
                detail = ""
            raise RotationError(f"OpenRouter {method} {path} returned HTTP {exc.code}{detail}") from None
        except urllib.error.URLError as exc:
            reason = redact_secrets(str(exc.reason), (bearer_token,))[:200]
            raise RotationError(f"OpenRouter {method} {path} network error: {reason}") from None
        except json.JSONDecodeError:
            raise RotationError(f"OpenRouter {method} {path} returned non-JSON response") from None

    def create_key(
        self,
        management_key: str,
        *,
        name: str,
        limit_usd: float,
        limit_reset: str,
        include_byok_in_limit: bool = True,
    ) -> tuple[str, dict[str, Any]]:
        body: dict[str, Any] = {
            "name": name,
            "limit": limit_usd,
            "limit_reset": limit_reset,
            "include_byok_in_limit": include_byok_in_limit,
        }
        resp = self._request_json("POST", "/keys", management_key, body)
        new_key = str(resp.get("key") or "").strip()
        meta = resp.get("data") if isinstance(resp.get("data"), dict) else {}
        if not new_key.startswith("sk-or-v1-"):
            raise RotationError("OpenRouter create_key response missing valid sk-or-v1- key")
        if not meta.get("hash"):
            raise RotationError("OpenRouter create_key response missing key hash")
        return new_key, meta

    def verify_key(self, api_key: str) -> dict[str, Any]:
        resp = self._request_json("GET", "/key", api_key)
        data = resp.get("data") if isinstance(resp.get("data"), dict) else resp
        if not isinstance(data, dict) or data.get("is_provisioning_key") is True:
            raise RotationError("verified key must not be a provisioning key")
        return {
            "label": data.get("label") or mask_label(api_key),
            "limit": data.get("limit"),
            "limit_remaining": data.get("limit_remaining"),
            "limit_reset": data.get("limit_reset"),
            "usage": data.get("usage"),
            "is_provisioning_key": bool(data.get("is_provisioning_key", False)),
        }

    def revoke_key(self, management_key: str, key_hash: str) -> None:
        if not KEY_HASH_RE.match(key_hash):
            raise RotationError("invalid key_hash for revocation")
        self._request_json("DELETE", f"/keys/{key_hash}", management_key)


def _format_subprocess_error(
    proc: subprocess.CompletedProcess[str],
    secrets: Iterable[str | None],
) -> str:
    raw = (proc.stderr or proc.stdout or "").strip()
    return redact_secrets(raw, secrets)[:240]


def read_prior_secret(
    *,
    secrets_store_cmd: str,
    store_path: str,
    store_key: str,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> str | None:
    """Best-effort read of the existing stored secret before mutating the store.

    Returns None cleanly on first-time keys or when the store wrapper does not
    expose a `get` subcommand. Never prints or logs the returned value.
    """
    proc = runner(
        [secrets_store_cmd, "get", store_path, store_key],
        input="",
        text=True,
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        return None
    val = (proc.stdout or "").strip()
    if not val or any(ch.isspace() for ch in val):
        return None
    return val


def put_secret_in_store(
    *,
    secrets_store_cmd: str,
    store_path: str,
    store_key: str,
    secret_value: str,
    secrets_to_redact: Iterable[str | None] = (),
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> int:
    """Pipe a secret into secrets-store-prod put <path> <key> via stdin."""
    put_proc = runner(
        [secrets_store_cmd, "put", store_path, store_key],
        input=secret_value,
        text=True,
        capture_output=True,
        check=False,
    )
    if put_proc.returncode != 0:
        err = _format_subprocess_error(put_proc, (*secrets_to_redact, secret_value))
        raise RotationError(f"secrets-store put failed (rc={put_proc.returncode}): {err}")
    return put_proc.returncode


def compare_secrets_store(
    *,
    secrets_store_cmd: str,
    secrets_to_redact: Iterable[str | None] = (),
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> str:
    """Run secrets-store-prod compare and verify SOPS/OpenBao parity."""
    cmp_proc = runner(
        [secrets_store_cmd, "compare"],
        input="",
        text=True,
        capture_output=True,
        check=False,
    )
    if cmp_proc.returncode != 0:
        err = _format_subprocess_error(cmp_proc, secrets_to_redact)
        raise RotationError(f"secrets-store compare failed (rc={cmp_proc.returncode}): {err}")
    return "pass"


def push_outbound_sync(
    *,
    sync_argv: list[str],
    secret_value: str,
    secrets_to_redact: Iterable[str | None] = (),
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> dict[str, Any]:
    """Push the rotated key outbound to a gateway sync hook exclusively over stdin."""
    proc = runner(
        sync_argv,
        input=secret_value,
        text=True,
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        err = _format_subprocess_error(proc, (*secrets_to_redact, secret_value))
        raise RotationError(f"outbound sync command failed (rc={proc.returncode}): {err}")
    return {"sync_rc": proc.returncode, "sync_invoked": True}


def rotate_key(
    policy: RotationPolicy,
    *,
    management_key: str | None = None,
    client: OpenRouterClient | None = None,
    sync_argv: list[str] | None = None,
    runner: Callable[..., subprocess.CompletedProcess[str]] = subprocess.run,
) -> dict[str, Any]:
    """Execute dry-run planning or full create -> verify -> persist -> sync -> revoke rotation."""
    checked = validate_policy(policy)
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if checked.dry_run:
        store_bin_present = bool(shutil.which(checked.secrets_store_cmd) or Path(checked.secrets_store_cmd).is_file())
        return {
            "mode": "dry_run",
            "timestamp_utc": timestamp,
            "policy_valid": True,
            "key_name": checked.key_name,
            "store_path": checked.store_path,
            "store_key": checked.store_key,
            "limit_usd": checked.limit_usd,
            "max_limit_usd": checked.max_limit_usd,
            "limit_reset": checked.limit_reset,
            "allowed_models": list(checked.allowed_models),
            "secrets_store_cmd": checked.secrets_store_cmd,
            "secrets_store_cmd_found": store_bin_present,
            "verify_compare": checked.verify_compare,
            "outbound_sync_configured": bool(sync_argv),
            "revoke_old_hash": checked.revoke_old_hash,
            "actions_planned": [
                f"{checked.secrets_store_cmd} get {checked.store_path} {checked.store_key} (best-effort prior backup in memory)",
                "POST /api/v1/keys (mint scoped open-weight key)",
                "GET /api/v1/key (verify limit, limit_reset, non-provisioning)",
                f"{checked.secrets_store_cmd} put {checked.store_path} {checked.store_key} <stdin>",
                *(["secrets-store compare"] if checked.verify_compare else []),
                *(["outbound gateway sync <stdin>"] if sync_argv else []),
                *(["DELETE /api/v1/keys/<old_hash>"] if checked.revoke_old_hash else []),
            ],
        }

    if not management_key:
        raise RotationError("management_key is required when not running in --dry-run mode")

    prior_secret = read_prior_secret(
        secrets_store_cmd=checked.secrets_store_cmd,
        store_path=checked.store_path,
        store_key=checked.store_key,
        runner=runner,
    )

    api = client or OpenRouterClient(checked.api_base)
    new_key, created_meta = api.create_key(
        management_key,
        name=checked.key_name,
        limit_usd=checked.limit_usd,
        limit_reset=checked.limit_reset,
    )
    new_hash = str(created_meta["hash"])
    known_secrets = (management_key, new_key, prior_secret)
    store_mutated = False

    try:
        verified_meta = api.verify_key(new_key)
        if verified_meta.get("limit") is not None and float(verified_meta["limit"]) > checked.max_limit_usd:
            raise RotationError("verified key limit exceeds max_limit_usd guardrail")
        if verified_meta.get("limit_reset") not in (None, checked.limit_reset):
            raise RotationError(
                f"verified key limit_reset ({verified_meta.get('limit_reset')}) != {checked.limit_reset}"
            )

        # Mark store_mutated BEFORE invoking put: a non-zero put exit can still have
        # partially written SOPS or OpenBao, so rollback must restore prior_secret first
        # (or leave new_hash active if no prior secret can be restored).
        store_mutated = True
        put_rc = put_secret_in_store(
            secrets_store_cmd=checked.secrets_store_cmd,
            store_path=checked.store_path,
            store_key=checked.store_key,
            secret_value=new_key,
            secrets_to_redact=known_secrets,
            runner=runner,
        )

        compare_status = "skipped"
        if checked.verify_compare:
            compare_status = compare_secrets_store(
                secrets_store_cmd=checked.secrets_store_cmd,
                secrets_to_redact=known_secrets,
                runner=runner,
            )

        store_receipt = {
            "store_path": checked.store_path,
            "store_key": checked.store_key,
            "put_rc": put_rc,
            "compare": compare_status,
        }

        sync_receipt: dict[str, Any] = {"sync_invoked": False}
        if sync_argv:
            sync_receipt = push_outbound_sync(
                sync_argv=sync_argv,
                secret_value=new_key,
                secrets_to_redact=known_secrets,
                runner=runner,
            )
    except Exception as exc:
        base_msg = redact_secrets(str(exc), known_secrets)
        if not store_mutated:
            try:
                api.revoke_key(management_key, new_hash)
            except Exception:
                pass
            raise RotationError(base_msg) from None

        # Store was mutated: never revoke new_hash unless prior_secret is restored first.
        if prior_secret is not None:
            restore_proc = runner(
                [checked.secrets_store_cmd, "put", checked.store_path, checked.store_key],
                input=prior_secret,
                text=True,
                capture_output=True,
                check=False,
            )
            if restore_proc.returncode == 0:
                try:
                    api.revoke_key(management_key, new_hash)
                    rollback_note = f"prior secret restored to {checked.store_path}/{checked.store_key}; new key {new_hash} revoked"
                except Exception as revoke_exc:
                    r_err = redact_secrets(str(revoke_exc), known_secrets)
                    rollback_note = (
                        f"prior secret restored to {checked.store_path}/{checked.store_key}; "
                        f"failed to revoke new key {new_hash} ({r_err})"
                    )
                raise RotationError(f"{base_msg} [rollback: {rollback_note}]") from None

            restore_err = _format_subprocess_error(restore_proc, known_secrets)
            raise RotationError(
                f"{base_msg} [rollback failed: could not restore prior secret "
                f"(rc={restore_proc.returncode}: {restore_err}); kept new key {new_hash} active "
                f"so {checked.store_path}/{checked.store_key} does not hold a revoked key]"
            ) from None

        raise RotationError(
            f"{base_msg} [rollback skipped: no prior secret available to restore; "
            f"kept new key {new_hash} active in {checked.store_path}/{checked.store_key} "
            f"to avoid leaving a revoked key in the store]"
        ) from None

    revoked_old = False
    if checked.revoke_old_hash:
        api.revoke_key(management_key, checked.revoke_old_hash)
        revoked_old = True

    return {
        "mode": "apply",
        "timestamp_utc": timestamp,
        "status": "rotated",
        "key_name": checked.key_name,
        "new_key_hash": new_hash,
        "new_key_label": verified_meta["label"],
        "limit_usd": verified_meta.get("limit", checked.limit_usd),
        "limit_reset": verified_meta.get("limit_reset", checked.limit_reset),
        "store": store_receipt,
        "outbound_sync": sync_receipt,
        "revoked_old_hash": checked.revoke_old_hash if revoked_old else None,
    }


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="openrouter-key-rotate",
        description=(
            "Mint and rotate a monthly-capped OpenRouter open-weight key via OpenRouter's "
            "Provisioning API and persist it into OpenBao + SOPS via secrets-store-prod."
        ),
    )
    parser.add_argument(
        "--key-name",
        default="omniroute-openweight",
        help="Human-readable label for the OpenRouter key (default: omniroute-openweight)",
    )
    parser.add_argument(
        "--store-path",
        default=DEFAULT_STORE_PATH,
        help=f"OpenBao/SOPS KV path under c1/ (default: {DEFAULT_STORE_PATH})",
    )
    parser.add_argument(
        "--store-key",
        default=DEFAULT_STORE_KEY,
        help=f"Key name inside store-path (default: {DEFAULT_STORE_KEY})",
    )
    parser.add_argument(
        "--limit-usd",
        type=float,
        default=DEFAULT_LIMIT_USD,
        help=f"Spending cap in USD (default: {DEFAULT_LIMIT_USD})",
    )
    parser.add_argument(
        "--max-limit-usd",
        type=float,
        default=DEFAULT_MAX_LIMIT_USD,
        help=f"Hard guardrail ceiling in USD (default: {DEFAULT_MAX_LIMIT_USD})",
    )
    parser.add_argument(
        "--limit-reset",
        choices=VALID_LIMIT_RESETS,
        default=DEFAULT_LIMIT_RESET,
        help=f"Budget reset cadence (default: {DEFAULT_LIMIT_RESET})",
    )
    parser.add_argument(
        "--allow-model",
        action="append",
        default=[],
        help="Validate an open-weight/System-1 model against the policy allowlist (repeatable)",
    )
    parser.add_argument(
        "--api-base",
        default=DEFAULT_API_BASE,
        help=f"OpenRouter API base URL (default: {DEFAULT_API_BASE})",
    )
    parser.add_argument(
        "--secrets-store-cmd",
        default=DEFAULT_SECRETS_STORE_CMD,
        help=f"Path to secrets-store-prod wrapper (default: {DEFAULT_SECRETS_STORE_CMD})",
    )
    parser.add_argument(
        "--skip-compare",
        action="store_true",
        help="Skip running 'secrets-store-prod compare' after put",
    )
    parser.add_argument(
        "--revoke-old-hash",
        default=None,
        help="Revoke this superseded OpenRouter key hash only after persistence and sync succeed",
    )
    parser.add_argument(
        "--management-key-file",
        default=None,
        help="Path to 0600 file containing OpenRouter management/provisioning key",
    )
    parser.add_argument(
        "--management-key-stdin",
        action="store_true",
        help="Read OpenRouter management/provisioning key from stdin",
    )
    parser.add_argument(
        "--outbound-sync-cmd",
        nargs="+",
        default=None,
        help="Optional outbound gateway sync command argv; receives the new key on stdin only",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Validate policy and emit JSON plan without calling APIs or writing secrets",
    )
    return parser


def build_cli_summary(receipt: dict[str, Any]) -> dict[str, Any]:
    """Build a strictly non-sensitive CLI summary safe for stdout output."""
    if receipt.get("mode") == "dry_run":
        return {
            "mode": "dry_run",
            "timestamp_utc": str(receipt.get("timestamp_utc", "")),
            "policy_valid": bool(receipt.get("policy_valid", False)),
            "limit_usd": float(receipt.get("limit_usd", 0.0)),
            "max_limit_usd": float(receipt.get("max_limit_usd", 0.0)),
            "limit_reset": str(receipt.get("limit_reset", "")),
            "allowed_models_count": len(receipt.get("allowed_models", [])),
            "secrets_store_cmd_found": bool(receipt.get("secrets_store_cmd_found", False)),
            "verify_compare": bool(receipt.get("verify_compare", False)),
            "outbound_sync_configured": bool(receipt.get("outbound_sync_configured", False)),
            "will_revoke_old": bool(receipt.get("revoke_old_hash")),
        }
    store = receipt.get("store") or {}
    outbound = receipt.get("outbound_sync") or {}
    raw_hash = str(receipt.get("new_key_hash", ""))
    id_digest = hashlib.sha256(raw_hash.encode("utf-8")).hexdigest()[:12] if raw_hash else ""
    return {
        "mode": "apply",
        "timestamp_utc": str(receipt.get("timestamp_utc", "")),
        "status": str(receipt.get("status", "")),
        "limit_usd": float(receipt.get("limit_usd", 0.0)),
        "limit_reset": str(receipt.get("limit_reset", "")),
        "compare": str(store.get("compare", "")),
        "sync_invoked": bool(outbound.get("sync_invoked", False)),
        "revoked_old": bool(receipt.get("revoked_old_hash")),
        "rotated_id_sha256_prefix": id_digest,
    }


def main(argv: list[str] | None = None) -> int:
    os.umask(0o077)
    parser = build_parser()
    args = parser.parse_args(argv)

    policy = RotationPolicy(
        key_name=args.key_name,
        store_path=args.store_path,
        store_key=args.store_key,
        limit_usd=args.limit_usd,
        max_limit_usd=args.max_limit_usd,
        limit_reset=args.limit_reset,
        allowed_models=tuple(args.allow_model),
        api_base=args.api_base,
        secrets_store_cmd=args.secrets_store_cmd,
        verify_compare=not args.skip_compare,
        revoke_old_hash=args.revoke_old_hash,
        dry_run=args.dry_run,
    )

    mgmt_key = None
    try:
        if not args.dry_run:
            mgmt_key = read_secret_input(
                key_file=args.management_key_file,
                use_stdin=args.management_key_stdin,
            )
        receipt = rotate_key(
            policy,
            management_key=mgmt_key,
            sync_argv=args.outbound_sync_cmd,
        )
    except RotationError as exc:
        safe_err = redact_secrets(str(exc), (mgmt_key,))
        print(json.dumps({"status": "error", "error": safe_err}), file=sys.stderr)
        return 1

    print(json.dumps(build_cli_summary(receipt), indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
