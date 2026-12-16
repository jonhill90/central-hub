"""Unit and security tests for openrouter-key-rotate.py."""

from __future__ import annotations

import importlib.util
import io
import json
import os
import subprocess
import sys
import urllib.error
from pathlib import Path
from typing import Any

import pytest

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT_PATH = REPO_ROOT / "hosts/ansible/roles/agent_box/files/openrouter-key-rotate.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("openrouter_key_rotate", SCRIPT_PATH)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


mod = _load_module()


class FakeOpenRouterClient:
    """In-memory stub for OpenRouter Provisioning + Key verification API."""

    def __init__(
        self,
        *,
        minted_key: str = "sk-or-v1-synthetic-new-key-0123456789abcdef0123456789abcdef",
        minted_hash: str = "hash_new_0123456789",
        verify_limit: float = 5.0,
        verify_reset: str = "monthly",
        fail_verify: bool = False,
    ) -> None:
        self.minted_key = minted_key
        self.minted_hash = minted_hash
        self.verify_limit = verify_limit
        self.verify_reset = verify_reset
        self.fail_verify = fail_verify
        self.created: list[dict[str, Any]] = []
        self.revoked: list[str] = []

    def create_key(
        self,
        management_key: str,
        *,
        name: str,
        limit_usd: float,
        limit_reset: str,
        include_byok_in_limit: bool = True,
    ) -> tuple[str, dict[str, Any]]:
        assert management_key.startswith("sk-or-v1-mgmt")
        self.created.append(
            {
                "name": name,
                "limit_usd": limit_usd,
                "limit_reset": limit_reset,
                "include_byok_in_limit": include_byok_in_limit,
            }
        )
        return self.minted_key, {"hash": self.minted_hash, "name": name}

    def verify_key(self, api_key: str) -> dict[str, Any]:
        assert api_key == self.minted_key
        if self.fail_verify:
            raise mod.RotationError("simulated verify failure")
        return {
            "label": mod.mask_label(api_key),
            "limit": self.verify_limit,
            "limit_remaining": self.verify_limit,
            "limit_reset": self.verify_reset,
            "usage": 0.0,
            "is_provisioning_key": False,
        }

    def revoke_key(self, management_key: str, key_hash: str) -> None:
        assert management_key.startswith("sk-or-v1-mgmt")
        self.revoked.append(key_hash)


def test_dry_run_valid_openweight_policy() -> None:
    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        allowed_models=(
            "deepseek/deepseek-v4.1-flash-1214",
            "openrouter/qwen/qwen3-32b",
            "typesafe/jev-1.14",
        ),
        dry_run=True,
    )
    receipt = mod.rotate_key(policy)
    assert receipt["mode"] == "dry_run"
    assert receipt["policy_valid"] is True
    assert receipt["limit_usd"] == 5.0
    assert receipt["limit_reset"] == "monthly"
    assert receipt["store_path"] == "c1/openrouter"


@pytest.mark.parametrize(
    "bad_model",
    [
        "openrouter/anthropic/claude-haiku-4.5",
        "anthropic/claude-sonnet-4",
        "openrouter/openai/gpt-4o-mini",
        "openai/gpt-5",
        "openrouter/google/gemini-2.5-flash",
        "openrouter/x-ai/grok-3-mini",
        "openrouter/auto",
        "auto",
        "unknown-vendor/model-x",
    ],
)
def test_rejects_frontier_and_unallowlisted_models(bad_model: str) -> None:
    with pytest.raises(mod.RotationError):
        mod.validate_model_scope([bad_model])


@pytest.mark.parametrize(
    "bad_kwargs",
    [
        {"store_path": "prod/openrouter"},
        {"store_path": "c1/../escape"},
        {"store_key": "bad key with spaces"},
        {"limit_usd": 0.0},
        {"limit_usd": 25.0, "max_limit_usd": 20.0},
        {"limit_reset": "yearly"},
        {"api_base": "http://openrouter.ai/api/v1"},
        {"revoke_old_hash": "bad/hash"},
    ],
)
def test_policy_guardrails_reject_invalid_inputs(bad_kwargs: dict[str, Any]) -> None:
    defaults: dict[str, Any] = {
        "key_name": "omniroute-openweight",
        "store_path": "c1/openrouter",
        "store_key": "omniroute-openweight",
        "limit_usd": 5.0,
        "max_limit_usd": 20.0,
        "limit_reset": "monthly",
        "dry_run": True,
    }
    defaults.update(bad_kwargs)
    with pytest.raises(mod.RotationError):
        mod.validate_policy(mod.RotationPolicy(**defaults))


def test_full_rotation_pipes_secrets_via_stdin_only_and_revokes_old() -> None:
    client = FakeOpenRouterClient()
    prior_key = "sk-or-v1-synthetic-prior-key-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    calls: list[tuple[list[str], str]] = []

    def fake_runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        assert text is True and capture_output is True and check is False
        for arg in argv:
            assert client.minted_key not in arg
            assert prior_key not in arg
        calls.append((list(argv), input))
        if len(argv) >= 2 and argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=prior_key + "\n", stderr="")
        return subprocess.CompletedProcess(argv, 0, stdout="ok\n", stderr="")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        allowed_models=("deepseek/deepseek-v4.1-flash-1214",),
        revoke_old_hash="hash_old_9876543210",
        dry_run=False,
    )
    receipt = mod.rotate_key(
        policy,
        management_key="sk-or-v1-mgmt-synthetic-test-key",
        client=client,
        sync_argv=["/usr/local/bin/gateway-sync-hook"],
        runner=fake_runner,
    )
    serialized = json.dumps(receipt)
    assert client.minted_key not in serialized
    assert prior_key not in serialized
    assert "sk-or-v1-mgmt" not in serialized
    assert receipt["status"] == "rotated"
    assert receipt["new_key_hash"] == client.minted_hash
    assert receipt["revoked_old_hash"] == "hash_old_9876543210"
    assert receipt["store"]["compare"] == "pass"
    assert receipt["outbound_sync"]["sync_invoked"] is True
    assert client.revoked == ["hash_old_9876543210"]

    assert calls == [
        (["/usr/local/bin/secrets-store-prod", "get", "c1/openrouter", "omniroute-openweight"], ""),
        (["/usr/local/bin/secrets-store-prod", "put", "c1/openrouter", "omniroute-openweight"], client.minted_key),
        (["/usr/local/bin/secrets-store-prod", "compare"], ""),
        (["/usr/local/bin/gateway-sync-hook"], client.minted_key),
    ]


def test_rollback_revokes_newly_minted_key_when_verify_fails_before_put() -> None:
    class BadVerifyClient(FakeOpenRouterClient):
        def verify_key(self, secret_key: str) -> dict[str, object]:
            return {"label": "sk-or-v1-bad...999", "limit": 99.0, "limit_reset": "monthly"}

    client = BadVerifyClient()

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        return subprocess.CompletedProcess(argv, 1, stdout="", stderr="key not found")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_should_stay_alive",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError, match="exceeds max_limit_usd"):
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=runner,
        )

    assert client.revoked == [client.minted_hash]


def test_partial_put_failure_restores_prior_secret_then_revokes_new() -> None:
    client = FakeOpenRouterClient()
    prior_key = "sk-or-v1-synthetic-prior-key-00000000000000000000000000000000"
    store_state = {"value": prior_key}
    put_attempts = {"count": 0}

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=store_state["value"] + "\n", stderr="")
        if argv[1] == "put":
            put_attempts["count"] += 1
            store_state["value"] = input
            if put_attempts["count"] == 1:
                # Simulate partial write (store mutated) followed by non-zero exit
                return subprocess.CompletedProcess(argv, 1, stdout="", stderr="OpenBao sync failed after SOPS write")
            return subprocess.CompletedProcess(argv, 0, stdout="restored\n", stderr="")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_should_stay_alive",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=runner,
        )

    assert "prior secret restored" in str(exc_info.value)
    assert store_state["value"] == prior_key
    assert client.revoked == [client.minted_hash]


def test_partial_put_failure_without_prior_keeps_new_key_active() -> None:
    client = FakeOpenRouterClient()

    def failing_runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        if len(argv) >= 2 and argv[1] == "get":
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="key not found")
        return subprocess.CompletedProcess(argv, 1, stdout="", stderr="simulated partial write error")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_should_stay_alive",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=failing_runner,
        )

    assert "to avoid leaving a revoked key in the store" in str(exc_info.value)
    assert client.revoked == []


def test_compare_failure_after_put_restores_prior_secret_then_revokes_new() -> None:
    client = FakeOpenRouterClient()
    prior_key = "sk-or-v1-synthetic-prior-key-11111111111111111111111111111111"
    store_state = {"value": prior_key}
    calls: list[tuple[list[str], str]] = []

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        calls.append((list(argv), input))
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=store_state["value"] + "\n", stderr="")
        if argv[1] == "put":
            store_state["value"] = input
            return subprocess.CompletedProcess(argv, 0, stdout="written\n", stderr="")
        if argv[1] == "compare":
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="DIFF: c1/openrouter omniroute-openweight differs")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_must_not_revoke",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=runner,
        )

    assert "prior secret restored" in str(exc_info.value)
    assert store_state["value"] == prior_key
    assert client.revoked == [client.minted_hash]
    assert calls[-1] == (
        ["/usr/local/bin/secrets-store-prod", "put", "c1/openrouter", "omniroute-openweight"],
        prior_key,
    )


def test_outbound_sync_failure_after_put_restores_prior_secret_then_revokes_new() -> None:
    client = FakeOpenRouterClient()
    prior_key = "sk-or-v1-synthetic-prior-key-22222222222222222222222222222222"
    store_state = {"value": prior_key}

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        if argv[0] == "/usr/local/bin/gateway-sync-hook":
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="gateway returned HTTP 502")
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=store_state["value"] + "\n", stderr="")
        if argv[1] == "put":
            store_state["value"] = input
            return subprocess.CompletedProcess(argv, 0, stdout="written\n", stderr="")
        if argv[1] == "compare":
            return subprocess.CompletedProcess(argv, 0, stdout="PASS\n", stderr="")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_must_not_revoke",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            sync_argv=["/usr/local/bin/gateway-sync-hook"],
            runner=runner,
        )

    assert "outbound sync command failed" in str(exc_info.value)
    assert "prior secret restored" in str(exc_info.value)
    assert store_state["value"] == prior_key
    assert client.revoked == [client.minted_hash]


def test_failed_store_restore_keeps_new_key_alive() -> None:
    client = FakeOpenRouterClient()
    prior_key = "sk-or-v1-synthetic-prior-key-33333333333333333333333333333333"
    put_count = 0

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        nonlocal put_count
        if argv[0] == "/usr/local/bin/gateway-sync-hook":
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="sync timeout")
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=prior_key + "\n", stderr="")
        if argv[1] == "put":
            put_count += 1
            if put_count == 1:
                return subprocess.CompletedProcess(argv, 0, stdout="written\n", stderr="")
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="OpenBao sealed during restore")
        if argv[1] == "compare":
            return subprocess.CompletedProcess(argv, 0, stdout="PASS\n", stderr="")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        revoke_old_hash="hash_old_must_not_revoke",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            sync_argv=["/usr/local/bin/gateway-sync-hook"],
            runner=runner,
        )

    msg = str(exc_info.value)
    assert "rollback failed" in msg
    assert f"kept new key {client.minted_hash} active" in msg
    assert client.revoked == []


def test_first_time_key_without_prior_keeps_new_key_alive_on_downstream_failure() -> None:
    client = FakeOpenRouterClient()

    def runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 2, stdout="", stderr="usage: get unsupported")
        if argv[1] == "put":
            return subprocess.CompletedProcess(argv, 0, stdout="written\n", stderr="")
        if argv[1] == "compare":
            return subprocess.CompletedProcess(argv, 1, stdout="", stderr="compare mismatch")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=runner,
        )

    msg = str(exc_info.value)
    assert "no prior secret available to restore" in msg
    assert f"kept new key {client.minted_hash} active" in msg
    assert client.revoked == []


def test_subprocess_errors_redact_all_secrets_and_token_patterns() -> None:
    mgmt_key = "sk-or-v1-mgmt-super-secret-value-999999"
    new_key = "sk-or-v1-new-super-secret-value-888888"
    prior_key = "sk-or-v1-prior-super-secret-value-777777"
    extra_token = "sk-or-v1-unexpected-leaked-token-666666"
    client = FakeOpenRouterClient(minted_key=new_key)

    def leaky_runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        if argv[0] == "/usr/local/bin/gateway-sync-hook":
            return subprocess.CompletedProcess(
                argv,
                1,
                stdout="",
                stderr=(
                    f"sync error for key={new_key} mgmt={mgmt_key} prior={prior_key} "
                    f"other={extra_token} Authorization: Bearer tok_abc123XYZ"
                ),
            )
        if argv[1] == "get":
            return subprocess.CompletedProcess(argv, 0, stdout=prior_key + "\n", stderr="")
        if argv[1] == "put":
            return subprocess.CompletedProcess(argv, 0, stdout="ok\n", stderr="")
        if argv[1] == "compare":
            return subprocess.CompletedProcess(argv, 0, stdout="PASS\n", stderr="")
        raise AssertionError(f"unexpected argv: {argv}")

    policy = mod.RotationPolicy(
        key_name="omniroute-openweight",
        store_path="c1/openrouter",
        store_key="omniroute-openweight",
        limit_usd=5.0,
        max_limit_usd=20.0,
        limit_reset="monthly",
        dry_run=False,
    )
    with pytest.raises(mod.RotationError) as exc_info:
        mod.rotate_key(
            policy,
            management_key=mgmt_key,
            client=client,
            sync_argv=["/usr/local/bin/gateway-sync-hook"],
            runner=leaky_runner,
        )

    err_text = str(exc_info.value)
    assert "[REDACTED]" in err_text
    for leaked in (mgmt_key, new_key, prior_key, extra_token, "tok_abc123XYZ"):
        assert leaked not in err_text


def test_http_error_body_redacts_secrets() -> None:
    mgmt_key = "sk-or-v1-mgmt-http-leak-test-123456"

    def fake_opener(req, timeout=20):
        body = io.BytesIO(f"rejected Authorization: Bearer {mgmt_key}".encode("utf-8"))
        raise urllib.error.HTTPError(req.full_url, 401, "Unauthorized", {}, body)

    client = mod.OpenRouterClient("https://openrouter.ai/api/v1", opener=fake_opener)
    with pytest.raises(mod.RotationError) as exc_info:
        client.create_key(mgmt_key, name="test", limit_usd=5.0, limit_reset="monthly")

    err_text = str(exc_info.value)
    assert "HTTP 401" in err_text
    assert "[REDACTED]" in err_text
    assert mgmt_key not in err_text


def test_read_secret_input_checks_file_permissions(tmp_path: Path) -> None:
    loose = tmp_path / "mgmt.key"
    loose.write_text("sk-or-v1-mgmt-test\n", encoding="utf-8")
    os.chmod(loose, 0o644)
    with pytest.raises(mod.RotationError, match="group/world accessible"):
        mod.read_secret_input(key_file=str(loose), use_stdin=False)

    os.chmod(loose, 0o600)
    assert mod.read_secret_input(key_file=str(loose), use_stdin=False) == "sk-or-v1-mgmt-test"

    assert (
        mod.read_secret_input(
            key_file=None,
            use_stdin=True,
            stdin_stream=io.StringIO("sk-or-v1-mgmt-stdin\n"),
        )
        == "sk-or-v1-mgmt-stdin"
    )


def test_cli_dry_run_subprocess() -> None:
    proc = subprocess.run(
        [
            sys.executable,
            str(SCRIPT_PATH),
            "--dry-run",
            "--limit-usd",
            "5",
            "--limit-reset",
            "monthly",
            "--allow-model",
            "deepseek/deepseek-v4.1-flash-1214",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    data = json.loads(proc.stdout)
    assert data["mode"] == "dry_run"
    assert data["policy_valid"] is True
    assert data["limit_usd"] == 5.0
