#!/usr/bin/env python3
"""Test cases for check_adr_guards.py (spec 0017). Each case builds a small repo in a temporary folder,
breaks it one way, and expects the guard to pass or to fail with a given message.

Usage: python3 -I .github/docs-check/tests/test_check_adr_guards.py   (standard library only)
"""
import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("check_adr_guards", HERE / "check_adr_guards.py")
guards = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guards)

CORRECTIONS = """# Corrections log

## Folded and reused numbers

- D-0008 (reused) · first held another record; now held by a new one
- D-0042 (retired) · held a governance record
- D-0058 (folded) · folded into D-0038
- D-0060 (folded) · kept in another record
"""
BUILD = '''RETIRED = ("14 tools", "6 loop graphs", "dry runs only")
# hub-mcp registers 29 tools (18 read, 11 admin-gated), loop-engine ships 16 loop definitions, the web app has 13 pages.
'''


def record(number, slug, title, status="proposed", body="", extra=""):
    return number, slug, f"""---
id: D-{number}
title: {title}
status: {status}
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
waits-on: []
supersedes: []
superseded-by:
{extra}revisit-when: never
---

# {title}

{body}
"""


class Repo:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.allow = self.root / "allow.json"
        self.write("docs/decisions/CORRECTIONS.md", CORRECTIONS)
        self.write("docs/reference/images/build.py", BUILD)
        self.add(*record("0001", "record-decisions", "Record decisions as files"))
        self.add(*record("0008", "keep-one-register", "Keep one register"))
        self.add(*record("0038", "run-openbao", "Run OpenBao"))
        self.allowlist({})

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def add(self, number, slug, text):
        self.write(f"docs/decisions/{number}-{slug}.md", text)

    def allowlist(self, data):
        self.allow.write_text(json.dumps(data))

    def run(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = guards.main(self.root, self.allow)
        return rc, out.getvalue()


class Guards(unittest.TestCase):
    def setUp(self):
        self.repo = Repo()
        self.addCleanup(self.repo.tmp.cleanup)

    def assertPass(self):
        rc, out = self.repo.run()
        self.assertEqual(rc, 0, out)
        return out

    def assertFail(self, text):
        rc, out = self.repo.run()
        self.assertEqual(rc, 1, out)
        self.assertIn(text, out)
        return out

    # retired-ids
    def test_clean_repo_passes(self):
        self.assertPass()

    def test_retired_id_in_a_runbook_fails(self):
        self.repo.write("docs/runbooks/a.md", "Merge under D-0042 rule 6.\n")
        self.assertFail("docs/runbooks/a.md:1: cites D-0042")

    def test_folded_id_fails(self):
        self.repo.write("docs/reference/a.md", "The store (D-0058).\n")
        self.assertFail("cites D-0058")

    def test_reused_number_is_live(self):
        self.repo.write("docs/runbooks/a.md", "See D-0008 and D-0038.\n")
        self.assertPass()

    def test_folded_number_taken_again_is_live(self):
        self.repo.add(*record("0060", "move-starter-hub", "Move Starter-Hub"))
        self.repo.write("docs/runbooks/a.md", "See D-0060.\n")
        self.assertPass()

    def test_line_that_says_retired_passes(self):
        self.repo.write("docs/specs/0003-a.md", "- D-0042, retired on 2026-11-30: it held the rule.\n")
        self.assertPass()

    def test_dated_log_line_passes(self):
        self.repo.write("docs/specs/0003-a.md", "- 2026-10-28: built under D-0042 rule 6.\n")
        self.assertPass()

    def test_corrections_log_is_exempt(self):
        self.repo.write("docs/decisions/CORRECTIONS.md", CORRECTIONS + "\n- 2026 · D-0042 cited\n D-0042 again\n")
        self.assertPass()

    def test_approval_fact_passes_but_check_field_fails(self):
        evidence = ("accepted-evidence:\n  approved-by: owner\n  approval-names: \"naming D-0042\"\n"
                    "  check: approved under D-0042 rule 3\n")
        self.repo.add(*record("0047", "keep-proxmox", "Keep Proxmox", status="accepted", extra=evidence))
        out = self.assertFail("0047-keep-proxmox.md:")
        self.assertNotIn("0047-keep-proxmox.md:13:", out)  # approval-names, line 13, never changes
        self.assertIn("0047-keep-proxmox.md:14: cites D-0042", out)

    def test_hosts_are_reported_not_gated(self):
        self.repo.write("hosts/a.sh", "# D-0042 rule 6\n")
        out = self.assertPass()
        self.assertIn("report: 1 citations", out)

    def test_allowlisted_accepted_record_warns(self):
        self.repo.add(*record("0002", "use-main", "Use main", status="accepted", body="Merged (D-0042)."))
        self.repo.allowlist({"retired-ids": {"docs/decisions/0002-use-main.md": "pending the owner"}})
        out = self.assertPass()
        self.assertIn("warning: docs/decisions/0002-use-main.md", out)

    def test_allowlisted_proposed_record_fails(self):
        self.repo.add(*record("0002", "use-main", "Use main", body="Merged (D-0042)."))
        self.repo.allowlist({"retired-ids": {"docs/decisions/0002-use-main.md": "pending the owner"}})
        self.assertFail("a proposed record is fixed in place")

    def test_stale_allowlist_entry_fails(self):
        self.repo.allowlist({"retired-ids": {"docs/runbooks/gone.md": "was fixed"}})
        self.assertFail("which has no finding now")

    # counts
    def test_stale_tool_count_fails(self):
        self.repo.write("docs/a.md", "hub-mcp has 14 tools today.\n")
        self.assertFail("says 14 tools")

    def test_tool_count_in_words_fails(self):
        self.repo.write("docs/a.md", "The MCP server offers nine tools.\n")
        self.assertFail("says nine tools")

    def test_right_tool_count_passes(self):
        self.repo.write("docs/a.md", "hub-mcp: 29 MCP tools, 18 that read.\n")
        self.assertPass()

    def test_stale_graph_count_fails(self):
        self.repo.write("docs/a.md", "loop-engine ships nine starter graphs.\n")
        self.assertFail("ships 16 loop definitions")

    def test_retired_phrase_fails(self):
        self.repo.write("docs/a.md", "POST /runs takes dry runs only.\n")
        self.assertFail("a retired count")

    def test_right_graph_count_passes(self):
        self.repo.write("docs/a.md", "16 loop definitions, and three new loop graphs.\n")
        self.assertPass()

    def test_count_in_dated_log_line_passes(self):
        self.repo.write("docs/specs/0013-a.md", "- 2026-12-03: hub-mcp adds loop tools (13 tools).\n")
        self.assertPass()

    # slug-title
    def test_slug_with_other_first_word_fails(self):
        self.repo.add(*record("0032", "move-the-vps", "Record that the VPS runs Podman, then move the VPS"))
        self.assertFail("the slug starts with 'move', the title with 'record'")

    def test_slug_words_missing_fails(self):
        self.repo.add(*record("0046", "run-apps-in-rootless-podman", "Run apps in Docker Compose"))
        self.assertFail("slug words missing from the title: rootles, podman")

    def test_short_slug_of_title_passes(self):
        self.repo.add(*record("0046", "run-apps-in-compose", "Run the apps on the VPS in Docker Compose behind Caddy"))
        self.assertPass()

    def test_accepted_slug_mismatch_allowlisted_warns(self):
        self.repo.add(*record("0006", "allow-corrections", "Edit accepted records in place", status="accepted",
                              extra="accepted-evidence:\n  approved-by: owner\n"))
        self.repo.allowlist({"slug-title": {"docs/decisions/0006-allow-corrections.md": "pending the owner"}})
        self.assertPass()

    # decision-refs
    def test_owner_decision_without_record_fails(self):
        self.repo.write("docs/specs/0018-a.md", "The owner's Decision #3A chose the vault.\n")
        self.assertFail("names no decision record")

    def test_owner_decision_with_record_passes(self):
        self.repo.write("docs/specs/0018-a.md", "The owner's Decision #3A chose the vault (D-0038).\n")
        self.assertPass()

    def test_owner_decision_citing_retired_record_fails(self):
        self.repo.write("docs/specs/0018-a.md", "Decision #2 is retired, see D-0042.\n")
        self.assertFail("names no decision record")

    def test_owner_decision_with_no_adr_line_passes(self):
        self.repo.write("docs/specs/0018-a.md", "Decision #8C.\n\nNo ADR: a page layout, not architecture.\n")
        self.assertPass()

    def test_decision_record_itself_passes(self):
        self.repo.add(*record("0010", "keep-keys", "Keep keys", body="The owner approved Decision #3A."))
        self.assertPass()


if __name__ == "__main__":
    unittest.main(verbosity=1)
