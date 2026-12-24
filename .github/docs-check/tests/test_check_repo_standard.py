#!/usr/bin/env python3
"""Unit tests for check_repo_standard.py (STD-0008 and STD-0009)."""
from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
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

    def test_diverging_and_misplaced_claude_md_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "AGENTS.md").write_text("# Agents\n", encoding="utf-8")
            (root / "CLAUDE.md").write_text("Intro\n@AGENTS.md\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "instruction-drift" and f.severity == "error" for f in findings))

    def test_claude_md_import_on_first_non_blank_line_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "AGENTS.md").write_text("# Agents\n", encoding="utf-8")
            (root / "CLAUDE.md").write_text("\n@AGENTS.md\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

    def test_symlink_edge_cases_and_loops_never_crash(self):
        # Inverted AGENTS.md symlink and AGENTS.md-only symlink (missing CLAUDE.md)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "CLAUDE.md").write_text("# Real\n", encoding="utf-8")
            os.symlink("CLAUDE.md", root / "AGENTS.md")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "instruction-symlink" and f.path == "AGENTS.md" for f in findings))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "other.md").write_text("# Real\n", encoding="utf-8")
            os.symlink("other.md", root / "AGENTS.md")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "instruction-symlink" and f.path == "AGENTS.md" for f in findings))

        # CLAUDE.md pointing to wrong sub/AGENTS.md
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            (root / "AGENTS.md").write_text("# Root Agents\n", encoding="utf-8")
            (root / "sub").mkdir()
            (root / "sub" / "AGENTS.md").write_text("# Sub Agents\n", encoding="utf-8")
            os.symlink("sub/AGENTS.md", root / "CLAUDE.md")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "instruction-symlink" and f.path == "CLAUDE.md" for f in findings))

        # Symlink loop CLAUDE.md <-> AGENTS.md and broken Copilot symlink
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "README.md").write_text("# Repo\n", encoding="utf-8")
            os.symlink("CLAUDE.md", root / "AGENTS.md")
            os.symlink("AGENTS.md", root / "CLAUDE.md")
            (root / ".github").mkdir()
            os.symlink("../missing.md", root / ".github" / "copilot-instructions.md")
            _, findings = crs.check_repo(root)
            paths = {f.path for f in findings if f.rule == "instruction-symlink"}
            self.assertIn("AGENTS.md", paths)
            self.assertIn("CLAUDE.md", paths)
            self.assertIn(".github/copilot-instructions.md", paths)

        # Broken markdown symlink and directory named *.md under docs/
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            ref = root / "docs" / "reference"
            ref.mkdir(parents=True)
            os.symlink("missing.md", ref / "broken.md")
            (ref / "images" / "fake.md").mkdir(parents=True)
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "broken-symlink" for f in findings))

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

    def test_docs_kinds_banned_nested_and_naming(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            # Allowed D-0012 folders: diagrams/, architecture/ (rule 3), and runbooks/images/
            (root / "docs" / "diagrams").mkdir(parents=True)
            (root / "docs" / "diagrams" / "arch.svg").write_text("<svg/>", encoding="utf-8")
            (root / "docs" / "architecture").mkdir(parents=True)
            (root / "docs" / "architecture" / "overview.md").write_text("# Overview\n", encoding="utf-8")
            (root / "docs" / "runbooks" / "images").mkdir(parents=True)
            (root / "docs" / "runbooks" / "images" / "step.svg").write_text("<svg/>", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

            # Banned folder, nested kind dir, and bad doc filename
            (root / "docs" / "plans").mkdir(parents=True)
            (root / "docs" / "plans" / "plan.md").write_text("# Plan\n", encoding="utf-8")
            (root / "docs" / "decisions" / "sub").mkdir(parents=True)
            (root / "docs" / "decisions" / "sub" / "0001-x.md").write_text("# X\n", encoding="utf-8")
            (root / "docs" / "decisions" / "BadName.md").write_text("# Bad\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            rules = {f.rule for f in findings if f.severity == "error"}
            self.assertIn("banned-docs-dir", rules)
            self.assertIn("nested-kind-dir", rules)
            self.assertIn("bad-doc-name", rules)

    def test_stray_root_spec_md_rejected_case_insensitive(self):
        for name in ("SPEC.md", "spec.md", "Spec.md"):
            with tempfile.TemporaryDirectory() as tmp:
                root = _make_clean_repo(Path(tmp))
                (root / "docs").mkdir()
                (root / "docs" / name).write_text("# Spec\n", encoding="utf-8")
                _, findings = crs.check_repo(root)
                hits = [f for f in findings if f.rule == "stray-root-spec"]
                self.assertEqual(len(hits), 1, name)
                self.assertIn("STD-0009", hits[0].message)
                self.assertIn("docs/specs/NNNN-slug.md", hits[0].message)

    def test_specs_folder_and_architecture_md_not_flagged_as_stray_spec(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            (root / "docs" / "specs").mkdir(parents=True)
            (root / "docs" / "specs" / "0001-sample.md").write_text("# Sample\n", encoding="utf-8")
            (root / "docs" / "specs" / "spec.md").write_text("# Nested\n", encoding="utf-8")
            (root / "docs" / "architecture.md").write_text("# Architecture\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertNotIn("stray-root-spec", {f.rule for f in findings})

    def test_links_fences_footnotes_parens_escape_and_private_notebook(self):
        with tempfile.TemporaryDirectory() as tmp:
            parent = Path(tmp)
            (parent / "outside.md").write_text("# Outside\n", encoding="utf-8")
            root = parent / "repo"
            root.mkdir()
            _make_clean_repo(root)

            ref = root / "docs" / "reference"
            ref.mkdir(parents=True)
            assets = root / "docs" / "diagrams"
            assets.mkdir(parents=True)
            (assets / "a_(b).svg").write_text("<svg/>", encoding="utf-8")
            (assets / "spaced file.svg").write_text("<svg/>", encoding="utf-8")
            (ref / "ok.md").write_text(
                "# OK\n\n"
                "Valid [parens](../diagrams/a_(b).svg), [angle](<../diagrams/spaced file.svg>), "
                "[root-abs](/README.md), [ref][r1], `broken [x](nope.md)`, and ``[y](nope2.md)``.\n\n"
                "[^1]: Footnote text is not a link.\n\n"
                "[r1]: ../diagrams/a_(b).svg\n\n"
                "````markdown\n"
                "```\n"
                "[ignored-in-nested-fence](missing.md)\n"
                "```\n"
                "````\n",
                encoding="utf-8",
            )
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

            # Broken inline link, escaping ../ link, and private notebook links (inline, ref, autolink, root)
            (ref / "bad.md").write_text(
                "# Bad\n\n"
                "[missing](nope.md)\n"
                "[escape](../../../outside.md)\n"
                "[nb-ref][nb]\n"
                "<https://github.com/jonhill90/agent-notebook/blob/main/README.md>\n\n"
                "[nb]: ../agent-notebook/x/a.md\n",
                encoding="utf-8",
            )
            (root / "README.md").write_text(
                "# Repo\n\nSee [notes](https://github.com/jonhill90/agent-notebook/blob/main/x.md).\n",
                encoding="utf-8",
            )
            _, findings = crs.check_repo(root)
            broken = [f for f in findings if f.rule == "broken-link"]
            nb = [f for f in findings if f.rule == "private-notebook-link"]
            self.assertGreaterEqual(len(broken), 2)
            self.assertEqual(len(nb), 3)

    def test_std_0008_all_structural_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            stds = root / "docs" / "standards"
            stds.mkdir(parents=True)
            (stds / "0008-sample-standard.md").write_text(VALID_STD_0008, encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

            # Missing front matter
            (stds / "0009-no-fm.md").write_text("# No front matter\n", encoding="utf-8")
            # Version number (dotted), blank check, BCP 14 outside preamble, no uppercase keyword in Rule, missing section
            bad = (
                VALID_STD_0008.replace("id: STD-0008", "id: STD-0010")
                .replace("title: Sample standard", "title: Python 3.12 runtime")
                .replace('check: "python3 -I check_repo_standard.py ."', "check: ")
                .replace('The key words "MUST" and "SHOULD" follow BCP 14 (RFC 2119, RFC 8174).', "Intro.")
                .replace("1. Sample rule MUST pass.", "1. Sample rule passes.\n\nMentions BCP 14 too late.")
                .replace("## Exit and revisit criteria", "## Other")
            )
            (stds / "0010-bad-standard.md").write_text(bad, encoding="utf-8")
            _, findings = crs.check_repo(root)
            rules = {f.rule for f in findings if f.severity == "error"}
            self.assertIn("std-front-matter", rules)
            self.assertIn("std-version-in-title", rules)
            self.assertIn("std-missing-check", rules)
            self.assertIn("std-missing-bcp14", rules)
            self.assertIn("std-missing-bcp14-keyword", rules)
            self.assertIn("std-missing-section", rules)

    def test_pytest_basenames_and_importlib_handling(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            for sub in ("tests/a", "tests/b"):
                d = root / sub
                d.mkdir(parents=True)
                (d / "test_common.py").write_text("def test_ok(): pass\n", encoding="utf-8")
            # Commented-out importlib line must NOT silence the error
            (root / "pyproject.toml").write_text("# addopts = '--import-mode=importlib'\n", encoding="utf-8")
            _, findings = crs.check_repo(root)
            self.assertTrue(any(f.rule == "pytest-basename" for f in findings))

            # Active importlib setting silences the error
            (root / "pyproject.toml").write_text(
                '[tool.pytest.ini_options]\naddopts = "--import-mode=importlib"\n', encoding="utf-8"
            )
            _, findings = crs.check_repo(root)
            self.assertEqual(findings, [])

    def test_cli_exit_codes_json_strict_and_skip_docs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = _make_clean_repo(Path(tmp))
            (root / "AGENTS.md").write_text("\n".join(f"line {i}" for i in range(260)), encoding="utf-8")
            (root / "docs" / "plans").mkdir(parents=True)
            (root / "docs" / "plans" / "p.md").write_text("# P\n", encoding="utf-8")

            # Missing path -> exit 2
            err_buf = io.StringIO()
            with redirect_stderr(err_buf):
                self.assertEqual(crs.main([str(root / "does-not-exist")]), 2)

            # Banned docs dir -> exit 1 + valid JSON
            out_buf = io.StringIO()
            with redirect_stdout(out_buf):
                rc = crs.main(["--json", str(root)])
            self.assertEqual(rc, 1)
            payload = json.loads(out_buf.getvalue())
            self.assertFalse(payload["ok"])
            self.assertEqual(len(payload["errors"]), 1)
            self.assertEqual(len(payload["warnings"]), 1)

            # --skip-docs-rules ignores docs/plans (exit 0 without --strict, exit 1 with --strict due to warning)
            with redirect_stdout(io.StringIO()):
                self.assertEqual(crs.main(["--skip-docs-rules", str(root)]), 0)
                self.assertEqual(crs.main(["--skip-docs-rules", "--strict", str(root)]), 1)

    def test_repo_itself_passes(self):
        repo_root = HERE.parent.parent
        archetype, findings = crs.check_repo(repo_root)
        self.assertEqual(archetype, "platform")
        errors = [f for f in findings if f.severity == "error"]
        self.assertEqual(errors, [], f"unexpected errors on repo root: {errors}")


if __name__ == "__main__":
    unittest.main()
