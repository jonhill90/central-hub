"""Vision route pin test.

Image reading (``vision_analyze``) follows ``auxiliary.vision``. When it is
left at ``auto`` (or absent) it follows the profile's primary provider, so an
exhausted Google AI Ultra allowance breaks every image read even though the
fallback overlay protects the main chat path. Every profile whose primary
provider is ``google-ai-ultra`` must therefore pin ``auxiliary.vision`` to a
non-Google provider and model.
"""

from __future__ import annotations

import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
PROFILES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes" / "profiles"
PINNED_PROVIDER = "openai-codex"
PINNED_MODEL = "gpt-6-sol"


def _load_profiles():
    return {
        p.name: yaml.safe_load((p / "config.yaml").read_text())
        for p in sorted(PROFILES_DIR.iterdir())
        if p.is_dir() and (p / "config.yaml").is_file()
    }


class VisionRoutePinTests(unittest.TestCase):
    def test_every_google_primary_profile_pins_a_non_google_vision_route(self):
        profiles = _load_profiles()
        google_primary = {
            name
            for name, doc in profiles.items()
            if (doc.get("model") or {}).get("provider") == "google-ai-ultra"
        }
        self.assertTrue(google_primary, "expected at least one google-ai-ultra profile")
        for name in sorted(google_primary):
            aux = profiles[name].get("auxiliary") or {}
            vision = aux.get("vision")
            self.assertIsInstance(
                vision, dict, f"{name}: auxiliary.vision must pin a provider and model"
            )
            provider = str(vision.get("provider") or "").strip()
            model = str(vision.get("model") or "").strip()
            self.assertTrue(
                provider and provider != "auto",
                f"{name}: auxiliary.vision.provider must not be auto or empty, got {provider!r}",
            )
            self.assertFalse(
                provider.lower().startswith("google"),
                f"{name}: auxiliary.vision.provider must not follow the Google route, got {provider!r}",
            )
            self.assertTrue(
                model and model != "auto",
                f"{name}: auxiliary.vision.model must name a concrete model, got {model!r}",
            )

    def test_default_and_architect_pin_the_live_verified_route(self):
        profiles = _load_profiles()
        for name in ("default", "architect"):
            vision = (profiles[name].get("auxiliary") or {}).get("vision")
            self.assertEqual(
                vision,
                {"provider": PINNED_PROVIDER, "model": PINNED_MODEL},
                f"{name}: expected the live-verified openai-codex/gpt-6-sol vision pin",
            )


if __name__ == "__main__":
    unittest.main()
