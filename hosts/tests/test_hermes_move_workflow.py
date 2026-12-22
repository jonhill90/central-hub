"""Offline tests for the Hermes move bundle workflow rules and their install.

The export and ship tools are installed root-only by the vps_app_host role and the
move runbook spells the exact commands and refusals. These tests fail if the role
stops installing either tool or the runbook drops a command or rule.
"""

from __future__ import annotations

import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
ROLE = REPO_ROOT / "hosts/ansible/roles/vps_app_host"
DEFAULTS = ROLE / "defaults/main.yml"
TASKS = ROLE / "tasks/main.yml"
EXPORT = ROLE / "files/hermes-move-export.py"
SHIP = ROLE / "files/hermes-move-ship.py"
RUNBOOK = REPO_ROOT / "docs/runbooks/move-hermes-between-hosts.md"
INSTALL_TASK = "Hermes move export and ship tools, root-only, for the move runbook"


def _step(text: str, start: str, end: str) -> str:
    begin = text.index(start)
    stop = text.index(end, begin)
    return text[begin:stop]


class InstallTests(unittest.TestCase):
    def setUp(self) -> None:
        self.defaults = yaml.safe_load(DEFAULTS.read_text(encoding="utf-8"))
        self.tasks = yaml.safe_load(TASKS.read_text(encoding="utf-8"))

    def test_defaults_name_root_only_sbin_paths(self) -> None:
        self.assertEqual(self.defaults["vps_app_host_move_export_path"], "/usr/local/sbin/hermes-move-export")
        self.assertEqual(self.defaults["vps_app_host_move_ship_path"], "/usr/local/sbin/hermes-move-ship")

    def test_role_copies_both_tools_root_owned(self) -> None:
        task = next(item for item in self.tasks if item.get("name") == INSTALL_TASK)
        copy = task["ansible.builtin.copy"]
        self.assertEqual(copy["owner"], "root")
        self.assertEqual(copy["group"], "root")
        self.assertEqual(copy["mode"], "0700")
        loop = task["loop"]
        sources = {item["src"]: item["dest"] for item in loop}
        self.assertEqual(
            sources,
            {
                "hermes-move-export.py": "{{ vps_app_host_move_export_path }}",
                "hermes-move-ship.py": "{{ vps_app_host_move_ship_path }}",
            },
        )
        for name in ("hermes-move-export.py", "hermes-move-ship.py"):
            self.assertTrue((ROLE / "files" / name).is_file(), name)


class RunbookTests(unittest.TestCase):
    def setUp(self) -> None:
        self.text = RUNBOOK.read_text(encoding="utf-8")
        self.rules = _step(self.text, "## Bundle workflow rules", "## Steps")

    def test_rules_cover_the_workflow_refusals(self) -> None:
        for needle in (
            "result: pass",
            "outside the backup",
            "secrets.tar",
            "hermes-qdrant.tar",
            "mem0.json",
            "same size and",
            "sha256",
            "never prunes",
            "owner-only",
            "Only the age ciphertext leaves the VPS",
        ):
            self.assertIn(needle, self.rules, needle)
        self.assertIn("/usr/local/sbin/hermes-move-export", self.rules)
        self.assertIn("/usr/local/sbin/hermes-move-ship", self.rules)

    def test_both_export_steps_give_the_installed_commands(self) -> None:
        first = _step(self.text, "1. On the VPS", "2. Run the throwaway")
        fifth = _step(self.text, "5. Export and ship", "6. Render and apply")
        for step in (first, fifth):
            for needle in (
                "/usr/local/sbin/hermes-move-export --backup-dir",
                "--dest",
                "/usr/local/sbin/hermes-move-ship --bundle",
                "/hermes-move.tar --recipient-file",
                "--backup-dir",
            ):
                self.assertIn(needle, step, needle)
        self.assertIn("hermes-move-export: pass", first)
        self.assertIn("hermes-move-ship: pass", first)
        self.assertIn("hermes-move-export: pass", fifth)
        self.assertIn("hermes-move-ship: pass", fifth)

    def test_frontmatter_lists_every_changed_move_path(self) -> None:
        front = self.text.split("---", 2)[1]
        files_line = next(line for line in front.splitlines() if line.startswith("files:"))
        listed = [item.strip() for item in files_line[len("files:"):].strip().strip("[]").split(",")]
        for path in (
            "hosts/ansible/roles/vps_app_host/files/hermes-move-export.py",
            "hosts/ansible/roles/vps_app_host/files/hermes-move-ship.py",
            "hosts/ansible/roles/vps_app_host/tasks/main.yml",
            "hosts/ansible/roles/vps_app_host/defaults/main.yml",
            "hosts/kubernetes/home/c1/apps/hermes-agent/move/import_main.py",
            "hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml",
            "hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-gke-drill.yaml",
        ):
            self.assertIn(path, listed, path)
            self.assertTrue((REPO_ROOT / path).is_file(), path)


if __name__ == "__main__":
    unittest.main()
