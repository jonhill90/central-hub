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
        self.assertEqual(freshness.main([str(self.root / "missing-dir")]), 2)

    def test_impossible_calendar_date_errors(self):
        self.write("docs/runbooks/badcal.md", "---\ntitle: Bad\nupdated: 2026-02-30\n---\n# B\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(len(findings), 1)
        self.assertEqual(findings[0].severity, "error")
        self.assertEqual(findings[0].rule, "invalid-freshness-date")

    def test_iso_datetime_parsed_cleanly(self):
        self.write("docs/runbooks/dt.md", "---\ntitle: DT\nupdated: 2026-12-01T10:00Z\n---\n# DT\n")
        _, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(findings, [])

    def test_exact_boundary_empty_field_and_unclosed_front_matter(self):
        self.write("docs/runbooks/exact.md", "---\ntitle: Exact\nupdated: 2026-10-25\n---\n# E\n")
        self.write("docs/runbooks/empty.md", "---\ntitle: Empty\nupdated:\n---\n# E\n")
        self.write("docs/runbooks/unclosed.md", "---\ntitle: Unclosed\nupdated: 2026-09-01\n# U\n")
        self.write("README.md", "--- \ntitle: Root\nupdated: 2026-09-01\n--- \n# Root\n")
        self.write("AGENTS.md", "---\ntitle: Agents\nupdated: 2026-12-20\n---\n# Agents\n")
        scanned, findings = freshness.check_freshness(self.root, max_age_days=60, today=date(2026, 12, 24))
        self.assertEqual(scanned, 5)
        rules = {(f.path, f.rule) for f in findings}
        self.assertEqual(rules, {
            ("docs/runbooks/unclosed.md", "unclosed-front-matter"),
            ("README.md", "stale-doc-date"),
        })

    def test_json_output_mode(self):
        import contextlib, io, json
        self.write("docs/runbooks/fresh.md", "---\ntitle: F\nupdated: 2026-12-20\n---\n# F\n")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = freshness.main([str(self.root), "--today", "2026-12-24", "--json"])
        self.assertEqual(rc, 0)
        data = json.loads(buf.getvalue())
        self.assertTrue(data["ok"])
        self.assertEqual(data["docs_scanned"], 1)

    def test_empty_field_followed_by_valid_field_and_file_root_and_lone_cr(self):
        # Empty updated: followed by valid reviewed: must NOT bleed across newline
        self.write(
            "docs/runbooks/empty-then-valid.md",
            "---\ntitle: E\nupdated:\nreviewed: 2026-12-20\n---\n# E\n",
        )
        # Lone CR line endings
        self.write(
            "docs/runbooks/lone-cr.md",
            "---\rtitle: CR\rreviewed: 2026-12-20\r---\r# CR\r",
        )
        scanned, findings = freshness.check_freshness(
            self.root, max_age_days=60, today=date(2026, 12, 24)
        )
        self.assertEqual(scanned, 2)
        self.assertEqual(findings, [])
        # Regular file passed as --root -> exit 2
        f = self.root / "docs/runbooks/empty-then-valid.md"
        self.assertEqual(freshness.main([str(f), "--today", "2026-12-24"]), 2)

    def test_front_matter_schemas_allow_freshness_fields(self):
        import json
        schemas_dir = Path(__file__).resolve().parent.parent / "schemas"
        for name in ("runbook.schema.json", "standard.schema.json", "decision.schema.json", "spec.schema.json"):
            schema = json.loads((schemas_dir / name).read_text(encoding="utf-8"))
            props = schema.get("properties", {})
            for field in ("last-verified", "reviewed", "stale"):
                self.assertIn(field, props, f"{name} missing optional freshness field {field}")


if __name__ == "__main__":
    unittest.main(verbosity=1)
