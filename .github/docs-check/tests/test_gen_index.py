#!/usr/bin/env python3
"""Unit tests for .github/docs-check/gen_index.py (decisions, standards, specs)."""
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
GEN_INDEX = HERE.parent / "gen_index.py"


class GenIndexTests(unittest.TestCase):
    def _make_repo(self) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        for sub, header in (
            ("docs/decisions", "| ID | Title | Status | Waits on | Date |\n|---|---|---|---|---|\n"),
            ("docs/standards", "| ID | Title | Status | Scope | Owner system |\n|---|---|---|---|---|\n"),
            ("docs/specs", "# Specs\n\n## Index\n\n| ID | Title | Status | Updated |\n|---|---|---|---|\n"),
        ):
            d = root / sub
            d.mkdir(parents=True, exist_ok=True)
            (d / "README.md").write_text(header)
        return root

    def _run(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, "-I", str(GEN_INDEX), *args],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_generates_and_checks_specs_index(self) -> None:
        root = self._make_repo()
        (root / "docs/specs/0026-sample-change.md").write_text(
            "---\n"
            "id: SPEC-0026\n"
            "kind: spec\n"
            "title: Sample change\n"
            "status: proposed\n"
            "created: 2026-12-20\n"
            "updated: 2026-12-23\n"
            "supersedes: []\n"
            "superseded-by:\n"
            "---\n\n# Spec 0026: Sample change\n"
        )
        # Stale before generation.
        stale = self._run("--check", str(root))
        self.assertEqual(stale.returncode, 1)
        self.assertIn("docs/specs/README.md differs from the front matter", stale.stdout)

        # Generate, then --check passes and prose above the table stays intact.
        write = self._run(str(root))
        self.assertEqual(write.returncode, 0, write.stdout + write.stderr)
        readme = (root / "docs/specs/README.md").read_text()
        self.assertIn("# Specs\n\n## Index\n\n", readme)
        self.assertIn("| SPEC-0026 | [Sample change](0026-sample-change.md) | proposed | 2026-12-23 |", readme)

        ok = self._run("--check", str(root))
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)

    def test_missing_updated_fails_cleanly(self) -> None:
        root = self._make_repo()
        (root / "docs/specs/0026-no-updated.md").write_text(
            "---\n"
            "id: SPEC-0026\n"
            "kind: spec\n"
            "title: Missing updated\n"
            "status: proposed\n"
            "created: 2026-12-23\n"
            "---\n"
        )
        res = self._run("--check", str(root))
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("missing updated", res.stderr)


if __name__ == "__main__":
    unittest.main()
