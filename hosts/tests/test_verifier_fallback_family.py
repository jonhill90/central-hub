"""Verifier fallbacks must not share the builder's model family.

The credential-health check fails a verifier fallback whose model family is
the family a builder profile runs as its primary. This test applies that same
rule (imported, not reimplemented) to every Git-managed Hermes profile config.
"""

from __future__ import annotations

import copy
import importlib.util
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
PROFILES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes" / "profiles"
HEALTH_PATH = (
    REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "hermes-credential-health.py"
)
BUILDER_FAMILY_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1214"


def _load_health():
    spec = importlib.util.spec_from_file_location("hermes_credential_health", HEALTH_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot import {HEALTH_PATH}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _load_profiles():
    """Every Git-managed profile config under hosts/vps-apps/hermes/profiles."""
    docs = {}
    for path in sorted(PROFILES_DIR.iterdir()):
        config = path / "config.yaml"
        if path.is_dir() and config.is_file():
            docs[path.name] = yaml.safe_load(config.read_text(encoding="utf-8"))
    return docs


class VerifierFallbackFamilyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.health = _load_health()

    def test_parses_every_git_managed_profile(self):
        docs = _load_profiles()
        self.assertEqual(set(docs), set(self.health.DEFAULT_PROFILES))
        for name, doc in docs.items():
            self.assertIsInstance(doc, dict, name)
            chain = self.health._chain(doc)
            self.assertTrue(chain, f"{name}: config declares no model")

    def test_no_verifier_fallback_shares_the_builder_family(self):
        health = self.health
        docs = _load_profiles()
        builder_families = health._builder_families(docs)
        self.assertTrue(builder_families, "builder primary family must be known")
        failures = []
        for profile in health.VERIFIER_PROFILES:
            self.assertIn(profile, docs, profile)
            chain = health._chain(docs[profile])
            # index 0 is the primary; the check only judges fallbacks.
            self.assertGreaterEqual(len(chain), 2, f"{profile}: expected a fallback chain")
            failures.extend(health._family_rows(profile, chain, builder_families))
        self.assertEqual(
            failures,
            [],
            "a verifier fallback uses the builder's model family: " + "; ".join(row["detail"] for row in failures),
        )

    def test_verifier_keeps_codex_then_grok_and_not_the_builder_model(self):
        doc = _load_profiles()["verifier"]
        self.assertEqual(
            doc["model"],
            {"provider": "claude-subscription-directsdk-experimental", "default": "sonnet"},
        )
        self.assertEqual(
            doc["fallback_model"],
            [
                {"provider": "openai-codex", "model": "gpt-6-sol"},
                {"provider": "xai-oauth", "model": "grok-4.7"},
            ],
        )

    def test_readding_the_deepseek_fallback_fails_the_guard(self):
        """Mutation: putting the builder-family model back on the chain is a failure."""
        health = self.health
        docs = _load_profiles()
        builder_families = health._builder_families(docs)
        self.assertIn("deepseek", builder_families)
        mutated = copy.deepcopy(docs["verifier"])
        chain = list(mutated.get("fallback_model") or [])
        entry = {"provider": "omniroute", "model": BUILDER_FAMILY_MODEL}
        if entry not in chain:
            # The removed slot was between Codex and Grok. Re-add it there.
            insert_at = 1 if chain and chain[0].get("provider") == "openai-codex" else len(chain)
            chain.insert(insert_at, entry)
        mutated["fallback_model"] = chain
        rows = health._family_rows("verifier", health._chain(mutated), builder_families)
        self.assertTrue(rows, "re-adding the DeepSeek fallback must fail the family guard")
        self.assertTrue(
            all(row["check"] == "fallback-family" and row["status"] == "fail" for row in rows),
            rows,
        )
        self.assertTrue(any("deepseek" in row["detail"] for row in rows), rows)
        self.assertTrue(any("profiles/verifier/config.yaml" in row["fix"] for row in rows), rows)


if __name__ == "__main__":
    unittest.main()
