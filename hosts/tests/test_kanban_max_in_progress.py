"""The default profile's Kanban dispatcher stays inside the 4 GiB container.

hosts/vps-apps/compose.yaml caps the hermes container at 4 GiB (mem_limit
and memswap_limit). On 2026-12-21 05:36 UTC three parallel workers
(kanban.max_in_progress: 3) OOM-killed that container: "Memory cgroup out
of memory: Killed process ... (hermes) anon-rss" about 1.5 GB. The kill
took the gateway and all three workers down together. Right after the
restart the container was already at 2.5 GiB of 4 GiB with three workers
again (gateway about 0.9 to 1.5 GB, each worker about 330 to 380 MB plus
tool and test subprocesses). D-0046 rule 17 fixes the host cap total
(13,312 MiB, 2 GiB OS floor), so the container cannot grow to fit a third
worker. The dispatcher cap therefore stays at most 2.
"""

from __future__ import annotations

import copy
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
PROFILES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes" / "profiles"
DEFAULT_CONFIG = PROFILES_DIR / "default" / "config.yaml"
# Three workers OOM-killed the 4 GiB hermes container; two is the cap that fits.
MAX_IN_PROGRESS = 2


def _load_profiles():
    docs = {}
    for path in sorted(PROFILES_DIR.iterdir()):
        config = path / "config.yaml"
        if path.is_dir() and config.is_file():
            docs[path.name] = yaml.safe_load(config.read_text(encoding="utf-8"))
    return docs


def dispatcher_cap_violation(doc):
    """Return an error when kanban.max_in_progress is above the 4 GiB cap.

    None means the value is an int of at most MAX_IN_PROGRESS. A bool is
    refused: YAML 1.1 can load it, and bool is a subclass of int.
    """
    kanban = doc.get("kanban") if isinstance(doc, dict) else None
    if not isinstance(kanban, dict) or "max_in_progress" not in kanban:
        return "kanban.max_in_progress is missing"
    value = kanban["max_in_progress"]
    if isinstance(value, bool) or not isinstance(value, int):
        return f"kanban.max_in_progress must be an int, got {value!r}"
    if value > MAX_IN_PROGRESS:
        return (
            f"kanban.max_in_progress {value} exceeds {MAX_IN_PROGRESS}; "
            "three workers OOM-killed the 4 GiB hermes container on 2026-12-21"
        )
    return None


class KanbanMaxInProgressTests(unittest.TestCase):
    def test_default_profile_keeps_max_in_progress_at_most_two(self):
        doc = yaml.safe_load(DEFAULT_CONFIG.read_text(encoding="utf-8"))
        self.assertIsNone(dispatcher_cap_violation(doc), dispatcher_cap_violation(doc))
        self.assertLessEqual(doc["kanban"]["max_in_progress"], MAX_IN_PROGRESS)
        self.assertEqual(
            doc["kanban"]["max_in_progress_per_profile"],
            2,
            "per-profile cap stays 2; only the fleet dispatcher cap changes",
        )

    def test_other_git_profiles_do_not_set_max_in_progress(self):
        """The dispatcher setting lives on default. Other Git profiles omit it."""
        found = {}
        for name, doc in _load_profiles().items():
            if name == "default":
                continue
            kanban = doc.get("kanban") if isinstance(doc, dict) else None
            if isinstance(kanban, dict) and "max_in_progress" in kanban:
                found[name] = kanban["max_in_progress"]
        self.assertEqual(found, {})

    def test_setting_max_in_progress_to_3_fails_the_guard(self):
        """Mutation: the value that OOM-killed the container must not pass."""
        doc = copy.deepcopy(yaml.safe_load(DEFAULT_CONFIG.read_text(encoding="utf-8")))
        doc["kanban"]["max_in_progress"] = 2
        self.assertIsNone(dispatcher_cap_violation(doc))
        doc["kanban"]["max_in_progress"] = 3
        violation = dispatcher_cap_violation(doc)
        self.assertIsNotNone(violation)
        self.assertIn("3", violation)
        self.assertIn("4 GiB", violation)


if __name__ == "__main__":
    unittest.main()
