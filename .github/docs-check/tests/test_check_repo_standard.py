#!/usr/bin/env python3
"""Unit tests for check_repo_standard.py (STD-0008 and STD-0009)."""
from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import check_repo_standard as crs  # noqa: E402


VALID_STD_0008 = """---
id: STD-0008
title: Sample standard
status: proposed
scope: sample scope
owner-system: 8 Platform
why: "sample reason"
follows: ["RFC 2119"]
check: "python3 -I check_repo_standard.py ."
---

# STD-0008: Sample standard

The key words "MUST" and "SHOULD" follow BCP 14 (RFC 2119, RFC 8174).

## Rule

1. Sample rule MUST pass.

## Example that passes

Sample example.

## Exit and revisit criteria

Revisit when needed.

## Not covered here

Out of scope.
"""


def _make_clean_repo(base: Path) -> Path:
    (base / "README.md").write_text("# Sample Repo\n\nSee [AGENTS.md](AGENTS.md).\n", encoding="utf-8")
    (base / "AGENTS.md").write_text("# Agents\n\nSee [README.md](README.md).\n", encoding="utf-8")
    os.symlink("AGENTS.md", base / "CLAUDE.md")
    return base


class TestCheckRepoStandard(unittest.TestCase):
    def test_minimal_app_repo_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            archetype, findings = crs.check_repo(root)
            self.assertEqual(archetype, "app")
            self.assertEqual(findings, [])

    def test_missing_entrypoints_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            _, findings = crs.check_repo(Path(tmp))
            rules = {f.rule for f in findings if f.severity == "error"}
            self.assertIn("entrypoint-readme", rules)
            self.assertIn("entrypoint-agents", rules)

    def test_diverging_claude_md_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "AGENTS.md").write_text("# Agents\n", encoding="utf-8")
            (root / "CLAUDE.md").write_text("# Independent copy\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "instruction-drift" and f.severity == "error" for f in findings))

    def test_claude_md_import_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "AGENTS.md").write_text("# Agents\n", encoding="utf-8")
            (root / "CLAUDE.md").write_text("@AGENTS.md\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

    def test_agents_bloat_warns(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            (root / "AGENTS.md").write_text("\n".join(f"line {i}" for i in range(300)), encoding="utf-8")
            _, findings = crs.check_repo(root, max_agents_lines=250)
            self.assertTrue(any(f.rule == "agents-bloat" and f.severity == "warning" for f in findings))

    def test_placeholder_dir_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            empty = root / "docs" / "specs"
            empty.mkdir(parents=True)
            (empty / ".gitkeep").write_text("", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "placeholder-dir" and f.severity == "error" for f in findings))

    def test_banned_docs_dir_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            plans = root / "docs" / "plans"
            plans.mkdir(parents=True)
            (plans / "plan.md").write_text("# Plan\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "banned-docs-dir" and f.severity == "error" for f in findings))

    def test_private_notebook_link_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            ref = root / "docs" / "reference"
            ref.mkdir(parents=True)
            (ref / "overview.md").write_text(
                "# Overview\n\nSee [notes](https://github.com/jonhill90/agent-notebook/blob/main/README.md).\n",
                encoding="utf-8",
            )
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "private-notebook-link" and f.severity == "error" for f in findings))

    def test_broken_relative_link_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            (root / "README.md").write_text("# Repo\n\nSee [missing](docs/does-not-exist.md).\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "broken-link" and f.severity == "error" for f in findings))

    def test_std_0008_valid_and_invalid_standards(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            stds = root / "docs" / "standards"
            stds.mkdir(parents=True)
            (stds / "0008-sample-standard.md").write_text(VALID_STD_0008, encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

            # Version number in title and missing sections must fail.
            bad = VALID_STD_0008.replace("title: Sample standard", "title: Sample standard v2").replace(
                "## Exit and revisit criteria", "## Other"
            )
            (stds / "0009-bad-standard.md").write_text(bad, encoding="utf-8")
            _, findings = crs.check_repo(root)
            rules = {f.rule for f in findings if f.severity == "error"}
            self.assertIn("std-version-in-title", rules)
            self.assertIn("std-missing-section", rules)

    def test_knowledge_store_skips_code_docs_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            for folder in ("00-inbox", "01-notes", "99-meta"):
                (root / folder).mkdir()
                (root / folder / f"{folder}.md").write_text(f"# {folder}\n", encoding="utf-8")
            archetype, findings = crs.check_repo(root)
            self.assertEqual(archetype, "knowledge-store")
            self.assertEqual(findings, [])

    def test_duplicate_pytest_basename_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            for sub in ("tests/a", "tests/b"):
                d = root / sub
                d.mkdir(parents=True)
                (d / "test_common.py").write_text("def test_ok(): pass\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "pytest-basename" and f.severity == "error" for f in findings))

    def test_repo_itself_passes(self):
        repo_root = HERE.parent.parent
        archetype, findings = crs.check_repo(repo_root)
        self.assertEqual(archetype, "platform")
        errors = [f for f in findings if f.severity == "error"]
        self.assertEqual(errors, [], f"unexpected errors on repo root: {errors}")


if __name__ == "__main__":
    unittest.main()
