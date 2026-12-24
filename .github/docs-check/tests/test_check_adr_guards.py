#!/usr/bin/env python3
"""Test cases for check_adr_guards.py (spec 0017). Each case builds a small repo in a temporary folder,
breaks it one way, and expects the guard to pass or to fail with a given message.

Usage: python3 -I .github/docs-check/tests/test_check_adr_guards.py   (standard library only)
"""
import contextlib
import importlib.util
import io
import json
import os
import subprocess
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

    def run(self, json_report=None):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = guards.main(self.root, self.allow, json_report=json_report)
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

    # raw-ip-urls
    def test_loopback_http_urls_in_hosts_pass(self):
        self.repo.write("hosts/vps-apps/compose.yaml", "url: http://127.0.0.1:8082\nv6: http://[::1]:8080\n")
        self.assertPass()

    def test_native_tcp_dsns_with_private_dns_pass(self):
        self.repo.write(
            "hosts/vps-apps/db.env",
            "DATABASE_URL=postgresql://db.example.test:5432/app\n"
            "AUTH_DB_URL=postgresql://user:pass@db.example.test:5432/db\n"
            "LOCAL_DB=postgresql://127.0.0.1:5432/app\n"
            "REDIS_URL=rediss://cache.example.test:6379/0\n"
            "SSH_TARGET=ssh://node.example.test:22\n",
        )
        self.assertPass()

    def test_raw_ip_native_tcp_dsn_in_hosts_fails(self):
        self.repo.write("hosts/vps-apps/db.env", "DATABASE_URL=postgresql://user:pass@198.51.100.10:5432/db\n")
        self.assertFail("raw non-loopback endpoint postgresql://user:pass@198.51.100.10:5432")
        self.repo.write("hosts/vps-apps/db.env", "DATABASE_URL=postgres://198.51.100.10/db\n")
        self.assertFail("raw non-loopback endpoint postgres://198.51.100.10")

    def test_non_loopback_http_ip_url_in_hosts_fails(self):
        self.repo.write("hosts/vps-apps/compose.yaml", "url: http://198.51.100.10:8080/api\n")
        self.assertFail("raw non-loopback endpoint http://198.51.100.10:8080")

    def test_uppercase_scheme_and_ipv4_mapped_ipv6_in_hosts_fail(self):
        self.repo.write("hosts/vps-apps/upper.yaml", "url: HTTP://198.51.100.10:8080/api\n")
        self.assertFail("raw non-loopback endpoint HTTP://198.51.100.10:8080")
        self.repo.write("hosts/vps-apps/upper.yaml", "url: http://[::ffff:198.51.100.10]:8080/api\n")
        self.assertFail("raw non-loopback endpoint http://[::ffff:198.51.100.10]:8080")
        self.repo.write("hosts/vps-apps/upper.yaml", "url: http://[::ffff:127.0.0.1]:8080/api\n")
        self.assertPass()

    def test_traversal_ref_outside_hosts_ignored_by_staleness(self):
        self.repo.write("README.md", "# Root readme\n")
        self.repo.write("hosts/vps-apps/keep.yaml", "ok: true\n")
        self.repo.add(*record(
            "0051", "ignore-traversal", "Ignore traversal", status="accepted",
            body="Mentions `hosts/../README.md` which leaves hosts/.\n",
        ))
        os.utime(self.repo.root / "docs/decisions/0051-ignore-traversal.md", (1700000000, 1700000000))
        os.utime(self.repo.root / "README.md", (1700500000, 1700500000))
        rc, out = self.repo.run(json_report="-")
        self.assertEqual(rc, 0, out)
        self.assertEqual(json.loads(out)["summary"]["stale_docs_total"], 0)

    def test_wildcard_ipv4_and_ipv6_http_url_in_hosts_fails(self):
        self.repo.write("hosts/vps-apps/a.yml", "bind: http://0.0.0.0:3000\n")
        self.assertFail("raw non-loopback endpoint http://0.0.0.0:3000")
        self.repo.write("hosts/vps-apps/a.yml", "bind: http://[::]:3000\n")
        self.assertFail("raw non-loopback endpoint http://[::]:3000")

    def test_non_loopback_http_ip_in_host_tests_passes(self):
        self.repo.write("hosts/tests/test_probe.py", 'URL = "http://198.51.100.10:8080"\n')
        self.repo.write("hosts/ansible/roles/demo/tests/demo_test.sh", "curl http://203.0.113.5:9000\n")
        self.assertPass()

    def test_allowlisted_healthcheck_warns_and_passes(self):
        self.repo.write("hosts/vps-apps/healthcheck.sh", "curl -fsS http://198.51.100.20:8080/health\n")
        self.repo.allowlist({"raw-ip-urls": {"hosts/vps-apps/healthcheck.sh": "healthcheck probe"}})
        out = self.assertPass()
        self.assertIn("warning: hosts/vps-apps/healthcheck.sh:1:", out)

    def test_stale_raw_ip_allowlist_entry_fails(self):
        self.repo.allowlist({"raw-ip-urls": {"hosts/vps-apps/clean.sh": "no longer needed"}})
        self.assertFail("raw-ip-urls lists hosts/vps-apps/clean.sh, which has no finding now")

    def test_vendored_dirs_under_hosts_skipped(self):
        self.repo.write("hosts/ansible/collections/vendor.py", "url = 'http://198.51.100.10:8080' # D-0042\n")
        self.repo.write("hosts/ansible/.venv/lib/demo.py", "url = 'http://198.51.100.11:8080' # D-0058\n")
        # Non-git fallback path
        rc, out = self.repo.run(json_report="-")
        self.assertEqual(rc, 0, out)
        summary = json.loads(out)["summary"]
        self.assertEqual(summary["errors"], 0)
        self.assertEqual(summary["retired_id_citations_in_code"], 0)
        # Git-backed path (even without .gitignore entries)
        subprocess.run(["git", "-C", str(self.repo.root), "init", "-q"], check=True)
        rc2, out2 = self.repo.run(json_report="-")
        self.assertEqual(rc2, 0, out2)
        summary2 = json.loads(out2)["summary"]
        self.assertEqual(summary2["errors"], 0)
        self.assertEqual(summary2["retired_id_citations_in_code"], 0)

    # --json-report & staleness
    def test_json_report_detects_stale_accepted_adr_and_active_standard_via_git(self):
        self.repo.write("hosts/vps-apps/compose.yaml", "services: {}\n")
        self.repo.write("hosts/vps-apps/fresh.yaml", "services: {}\n")
        self.repo.add(*record(
            "0046", "run-apps-in-compose", "Run apps in Compose", status="accepted",
            body="See `hosts/vps-apps/compose.yaml` for the service stack.\n",
        ))
        self.repo.add(*record(
            "0047", "keep-fresh-file", "Keep fresh file", status="accepted",
            body="See `hosts/vps-apps/fresh.yaml`.\n",
        ))
        self.repo.add(*record(
            "0048", "proposed-draft", "Proposed draft", status="proposed",
            body="Draft mentions `hosts/vps-apps/compose.yaml`.\n",
        ))
        self.repo.write("docs/standards/0004-hosts-code.md", """---
id: STD-0004
title: Hosts code
status: active
date: 2026-12-01
---

# Hosts code

Applies to `hosts/vps-apps/compose.yaml`.
""")
        env1 = {
            **os.environ,
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.com",
            "GIT_AUTHOR_DATE": "2026-12-01T00:00:00Z", "GIT_COMMITTER_DATE": "2026-12-01T00:00:00Z",
        }
        subprocess.run(["git", "-C", str(self.repo.root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(self.repo.root), "add", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo.root), "commit", "-q", "-m", "initial"], env=env1, check=True)

        # Modify hosts/vps-apps/compose.yaml 5 days later while docs stay at Dec 01; also update D-0047 so it is fresher
        self.repo.write("hosts/vps-apps/compose.yaml", "services:\n  app: {}\n")
        self.repo.add(*record(
            "0047", "keep-fresh-file", "Keep fresh file", status="accepted",
            body="See `hosts/vps-apps/fresh.yaml` (updated).\n",
        ))
        env2 = {**env1, "GIT_AUTHOR_DATE": "2026-12-06T00:00:00Z", "GIT_COMMITTER_DATE": "2026-12-06T00:00:00Z"}
        subprocess.run(["git", "-C", str(self.repo.root), "add", "."], check=True)
        subprocess.run(["git", "-C", str(self.repo.root), "commit", "-q", "-m", "update compose"], env=env2, check=True)

        rc1, out1 = self.repo.run(json_report="-")
        rc2, out2 = self.repo.run(json_report="-")
        self.assertEqual(rc1, 0, out1)
        self.assertEqual(rc2, 0, out2)
        self.assertEqual(out1, out2)  # deterministic byte-identical output

        report = json.loads(out1)
        self.assertEqual(report["schema_version"], 1)
        self.assertEqual(report["summary"]["errors"], 0)
        self.assertEqual(report["summary"]["stale_docs_total"], 2)
        self.assertEqual(report["summary"]["stale_docs_with_file_refs"], 2)
        stale_by_path = {d["path"]: d for d in report["stale_docs"]}
        self.assertIn("docs/decisions/0046-run-apps-in-compose.md", stale_by_path)
        self.assertIn("docs/standards/0004-hosts-code.md", stale_by_path)
        self.assertNotIn("docs/decisions/0047-keep-fresh-file.md", stale_by_path)
        self.assertNotIn("docs/decisions/0048-proposed-draft.md", stale_by_path)
        d46 = stale_by_path["docs/decisions/0046-run-apps-in-compose.md"]
        self.assertEqual(d46["kind"], "decision")
        self.assertTrue(d46["has_file_ref_drift"])
        self.assertEqual(d46["newer_refs"][0]["path"], "hosts/vps-apps/compose.yaml")
        self.assertEqual(d46["newer_refs"][0]["lag_days"], 5)

    def test_json_report_writes_file_with_mtime_fallback(self):
        self.repo.write("hosts/vps-apps/app.yaml", "name: app\n")
        self.repo.add(*record(
            "0050", "use-app-yaml", "Use app yaml", status="accepted",
            body="Configured in `hosts/vps-apps/app.yaml`.\n",
        ))
        doc_path = self.repo.root / "docs/decisions/0050-use-app-yaml.md"
        host_path = self.repo.root / "hosts/vps-apps/app.yaml"
        os.utime(doc_path, (1700000000, 1700000000))
        os.utime(host_path, (1700259200, 1700259200))  # +3 days

        report_file = self.repo.root / "out/report.json"
        rc, out = self.repo.run(json_report=report_file)
        self.assertEqual(rc, 0, out)
        self.assertIn("adr guards:", out)
        data = json.loads(report_file.read_text())
        self.assertEqual(data["summary"]["stale_docs_total"], 1)
        self.assertEqual(data["stale_docs"][0]["timestamp_source"], "mtime")
        self.assertEqual(data["stale_docs"][0]["newer_refs"][0]["lag_days"], 3)


if __name__ == "__main__":
    unittest.main(verbosity=1)
