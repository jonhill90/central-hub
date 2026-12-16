"""Unit and security tests for openrouter-key-rotate.py."""

from __future__ import annotations

import importlib.util
import io
import json
import os
import subprocess
import sys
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
    calls: list[tuple[list[str], str]] = []

    def fake_runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        assert text is True and capture_output is True and check is False
        # Zero secret exposure in argv
        for arg in argv:
            assert client.minted_key not in arg
        calls.append((list(argv), input))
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
    assert "sk-or-v1-mgmt" not in serialized
    assert receipt["status"] == "rotated"
    assert receipt["new_key_hash"] == client.minted_hash
    assert receipt["revoked_old_hash"] == "hash_old_9876543210"
    assert receipt["store"]["compare"] == "pass"
    assert receipt["outbound_sync"]["sync_invoked"] is True
    assert client.revoked == ["hash_old_9876543210"]

    assert calls == [
        (["/usr/local/bin/secrets-store-prod", "put", "c1/openrouter", "omniroute-openweight"], client.minted_key),
        (["/usr/local/bin/secrets-store-prod", "compare"], ""),
        (["/usr/local/bin/gateway-sync-hook"], client.minted_key),
    ]


def test_rollback_revokes_newly_minted_key_when_store_fails() -> None:
    client = FakeOpenRouterClient()

    def failing_runner(argv: list[str], *, input: str, text: bool, capture_output: bool, check: bool):
        return subprocess.CompletedProcess(argv, 1, stdout="", stderr="simulated SOPS write error")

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
    with pytest.raises(mod.RotationError, match="secrets-store put failed"):
        mod.rotate_key(
            policy,
            management_key="sk-or-v1-mgmt-synthetic-test-key",
            client=client,
            runner=failing_runner,
        )

    # New key rolled back; old key untouched
    assert client.revoked == [client.minted_hash]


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
