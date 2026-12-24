#!/usr/bin/env python3
"""Unit tests for check_doc_freshness.py (standard library only)."""
import importlib.util
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("check_doc_freshness", HERE / "check_doc_freshness.py")
freshness = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = freshness
spec.loader.exec_module(freshness)


class DocFreshnessTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)

    def write(self, rel: str, text: str) -> None:
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text, encoding="utf-8")

    def test_fresh_doc_passes_with_no_findings(self):
        self.write("docs/runbooks/a.md", "---\ntitle: A\nlast-verified: 2026-12-01\n---\n# A\n")
        scanned, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(scanned, 1)
        self.assertEqual(findings, [])

    def test_stale_last_verified_warns(self):
        self.write("docs/runbooks/old.md", "---\ntitle: Old\nlast-verified: 2026-09-01\n---\n# Old\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].severity, "warning")
        self.assertEqual(findings[0].rule, "stale-doc-date")

    def test_invalid_date_errors(self):
        self.write("docs/runbooks/bad.md", "---\ntitle: Bad\nreviewed: 12/24/2026\n---\n# Bad\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].severity, "error")
        self.assertEqual(findings[0].rule, "invalid-freshness-date")

    def test_explicit_stale_marker_warns(self):
        self.write("docs/reference/x.md", "---\ntitle: X\nstale: true\n---\n# X\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].severity, "warning")
        self.assertEqual(findings[0].rule, "explicit-stale-marker")

    def test_bom_crlf_eof_front_matter_parsed(self):
        self.write("docs/runbooks/crlf.md", "\ufeff---\r\ntitle: CRLF\r\nupdated: 2026-09-01\r\n---")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].rule, "stale-doc-date")

    def test_future_date_warns(self):
        self.write("docs/runbooks/future.md", "---\ntitle: Future\nupdated: 2027-01-10\n---\n# F\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].severity, "warning")
        self.assertEqual(findings[0].rule, "future-doc-date")

    def test_main_exit_codes(self):
        self.write("docs/runbooks/old.md", "---\ntitle: Old\nupdated: 2026-09-01\n---\n# Old\n")
        self.assertEqual(freshness.main([str(self.root), "--today", "2026-12-24"]), 0)
        self.assertEqual(freshness.main([str(self.root), "--today", "2026-12-24", "--strict"]), 1)
        self.assertEqual(freshness.main([str(self.root), "--today", "not-a-date"]), 2)
        self.assertEqual(freshness.main([str(self.root), "--max-age-days", "-1"]), 2)


if __name__ == "__main__":
    unittest.main(verbosity=1)
