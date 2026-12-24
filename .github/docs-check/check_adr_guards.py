#!/usr/bin/env python3
"""Guards on how docs cite decision records, counts, and host network bindings (spec 0017).

Five checks:

  retired-ids   a citation of a retired or folded decision ID. The IDs are read from the "Folded and
                reused numbers" part of docs/decisions/CORRECTIONS.md, so a newly retired number is
                caught with no change here; a number that a record file holds again is live. A line that
                itself says the ID is retired or folded is history, not a citation, and passes, and so
                does a dated log entry ("- YYYY-MM-DD ..."), which was true when it was written, and an
                approval fact in front matter, which never changes (D-0006 step 7).
                CORRECTIONS.md and OWNER-REVIEW-DRAFTS.md, which quote text as it stood, are exempt. Files under hosts/ and .github/ are counted and reported only.
  counts        a stale count: hub-mcp's tools or loop-engine's loop definitions given as anything but the
                numbers in docs/reference/images/build.py, or a phrase in that file's RETIRED list. A dated
                log entry passes.
  slug-title    a decision record whose file name no longer says what its title says: the slug's first
                word is not the title's first word, or fewer than 85% of the slug's words are in the title.
  decision-refs a file that cites an owner "Decision #N" but names no decision record (D-NNNN with a file)
                and has no "No ADR:" line. Decision records themselves pass.
  raw-ip-urls   a raw non-loopback http://<ip>:<port> URL or native TCP DSN (postgresql, postgres, redis,
                rediss, ssh, mysql, mongodb, amqp) with a raw IP under hosts/ outside test files and
                allowlisted healthchecks. Loopback addresses (127.0.0.0/8, [::1]) and DNS hostnames pass.

Optional --json-report PATH (or "-" for stdout) writes a deterministic JSON report of guard findings plus
accepted decision records (docs/decisions/*.md) and active standards (docs/standards/*.md) whose referenced
hosts/ paths changed more recently than the doc (report-only; never fails the exit code on its own).

A finding in a file listed for that check in adr_guards_allowlist.json is a warning, not an error. Each
allowlist entry gives its reason; an entry that no longer matches any finding is an error, so the list
only shrinks. A proposed decision record is never allowlisted: agents fix it in place.

Usage: check_adr_guards.py [repo root] [allowlist] [--json-report PATH]
Exit 1 when any error is found. Standard library only.
"""
import argparse
import ast
import ipaddress
import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
ALLOWLIST = HERE / "adr_guards_allowlist.json"
OWN = {HERE / "check_adr_guards.py", ALLOWLIST, HERE / "tests/test_check_adr_guards.py"}  # name retired IDs on purpose
CHECKS = ("retired-ids", "counts", "slug-title", "decision-refs", "raw-ip-urls")

DID = re.compile(r"(?<![\w-])D-(\d{4})(?!\d)")
FOLDED_LINE = re.compile(r"^- (D-\d{4}) \((retired|folded)\)", re.M)
# The corrections log and the owner-review drafts quote text as it stood before a change, by design.
EXEMPT = {"docs/decisions/CORRECTIONS.md", "docs/decisions/OWNER-REVIEW-DRAFTS.md"}
HISTORY = re.compile(r"\b(retired|folded)\b", re.I)
FACT = re.compile(r"^\s+(?:approved-by|approved-at|approved-commit|approval-ref|approval-names):")  # never change (D-0006 step 7)
DATED = re.compile(r"^\s*[-*]\s+\d{4}-\d{2}-\d{2}\b")  # a dated log entry: true when it was written
STOP = set("a an the and or of to in on for with as by at from its it is be into that this their".split())
WORDS = {"six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
         "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "twenty-nine": 29}
NUM = r"(\d+|" + "|".join(WORDS) + r")"
TOOLS = re.compile(r"(?i)\b(?:hub-mcp|MCP)\b[^.\n]{0,80}?(?<![\w-])" + NUM + r"\s+(?:MCP\s+)?tools\b")
GRAPHS = re.compile(r"(?i)(?<![\w-])" + NUM + r"\s+(?:starter\s+|bundled\s+)?(?:loop\s+(?:graphs|graph\s+files|definitions)|starter\s+graphs)\b")
OWNER_DECISION = re.compile(r"\bDecision #\w+")
RAW_IP_URL = re.compile(
    r"(?i)(?:http://(?:[^/@\s]+@)?(\d{1,3}(?:\.\d{1,3}){3}|\[[0-9a-f:.]+\]):(\d+)"
    r"|(?:postgresql|postgres|redis|rediss|ssh|mysql|mongodb|amqp)://(?:[^/@\s]+@)?(\d{1,3}(?:\.\d{1,3}){3}|\[[0-9a-f:.]+\])(?::(\d+))?)"
)
HOST_REF = re.compile(r"(?<![\w/.-])(hosts/[A-Za-z0-9_./-]+)")


def tokens(text):
    text = text.lower().replace("'", "").replace("’", "")
    return [t for t in re.split(r"[^a-z0-9]+", text) if t]


def stem(word):
    for suffix in ("ing", "ed", "es", "s"):
        if word.endswith(suffix) and len(word) - len(suffix) >= 3:
            return word[: -len(suffix)]
    return word


def front_field(text, field):
    m = re.search(rf"\A---\n.*?^{field}:\s*(.*?)\s*$.*?^---$", text, re.S | re.M)
    return m.group(1).strip().strip("\"'") if m else ""


def slug_mismatch(slug, title):
    """Return why the slug no longer says what the title says, or ''."""
    s, t = tokens(slug), tokens(title)
    if not s or not t:
        return "empty slug or title"
    if s[0] != t[0]:
        return f"the slug starts with {s[0]!r}, the title with {t[0]!r}"
    words = [stem(w) for w in s if w not in STOP]
    have = {stem(w) for w in t}
    missing = [w for w in words if w not in have]
    if words and 1 - len(missing) / len(words) < 0.85:
        return f"slug words missing from the title: {', '.join(missing)}"
    return ""


def retired_ids(root):
    """IDs listed as retired or folded in CORRECTIONS.md that no record file holds again."""
    corrections = root / "docs/decisions/CORRECTIONS.md"
    if not corrections.exists():
        return set()
    text = corrections.read_text()
    part = text.split("## Folded and reused numbers", 1)[-1].split("\n## ", 1)[0]
    held = {f"D-{p.name[:4]}" for p in (root / "docs/decisions").glob("[0-9][0-9][0-9][0-9]-*.md")}
    return {m.group(1) for m in FOLDED_LINE.finditer(part)} - held


def canon_counts(root):
    """hub-mcp's tool count, loop-engine's loop-definition count and the retired phrases, from build.py."""
    build = root / "docs/reference/images/build.py"
    if not build.exists():
        return None, None, ()
    text = build.read_text()
    tools = re.search(r"hub-mcp registers (\d+) tools", text)
    graphs = re.search(r"ships (\d+) loop definitions", text)
    retired = re.search(r"^RETIRED = (\(.*?\))$", text, re.M)
    return (int(tools.group(1)) if tools else None, int(graphs.group(1)) if graphs else None,
            ast.literal_eval(retired.group(1)) if retired else ())


def number(word):
    return int(word) if word.isdigit() else WORDS[word.lower()]


def scanned(root):
    files = sorted(root.glob("docs/**/*.md"))
    files += [root / n for n in ("README.md", "AGENTS.md", "SECURITY.md") if (root / n).is_file()]
    return [p for p in files if p.is_file() and not p.is_symlink()]


def is_host_test_file(rel, path):
    return (
        rel.startswith("hosts/tests/")
        or "/tests/" in rel
        or path.name.startswith("test_")
        or path.name.endswith(("_test.py", "_test.sh", ".tftest.hcl"))
    )


IGNORED_HOST_DIRS = {".venv", ".terraform", "node_modules", "__pycache__", "collections"}


def iter_host_files(root):
    """Yield regular non-symlink files under hosts/, respecting .gitignore when inside a git repo."""
    use_git, _, _ = _git_info(root)
    if use_git:
        try:
            p = subprocess.run(
                ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "hosts"],
                capture_output=True, check=False,
            )
            if p.returncode == 0:
                rels = sorted(r.decode("utf-8", "surrogateescape") for r in p.stdout.split(b"\0") if r)
                for rel in rels:
                    path = root / rel
                    if any(part in IGNORED_HOST_DIRS for part in Path(rel).parts):
                        continue
                    if path.is_file() and not path.is_symlink() and path.resolve() not in OWN:
                        yield rel, path
                return
        except OSError:
            pass
    for path in sorted(root.glob("hosts/**/*")):
        if not path.is_file() or path.is_symlink() or path.resolve() in OWN:
            continue
        rel = path.relative_to(root).as_posix()
        if any(part in IGNORED_HOST_DIRS for part in path.relative_to(root).parts):
            continue
        yield rel, path


def scan_raw_ip_urls(root, findings):
    """Flag non-loopback http://<ip>:<port> URLs under hosts/ outside test files."""
    checked = 0
    for rel, path in iter_host_files(root):
        if is_host_test_file(rel, path):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        checked += 1
        for n, line in enumerate(text.splitlines(), 1):
            for m in RAW_IP_URL.finditer(line):
                host = (m.group(1) or m.group(3)).strip("[]")
                try:
                    ip = ipaddress.ip_address(host)
                except ValueError:
                    continue
                if ip.is_loopback or (isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None and ip.ipv4_mapped.is_loopback):
                    continue
                findings.append((
                    "raw-ip-urls",
                    rel,
                    f"{rel}:{n}: raw non-loopback endpoint {m.group(0)}; "
                    "use private DNS or bind loopback behind TLS proxy, or allowlist a healthcheck",
                ))
    return checked


def _git_info(root):
    """Return (is_git_repo, head_commit, is_shallow)."""
    try:
        p = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--is-inside-work-tree"],
            capture_output=True, text=True, check=False,
        )
        if p.returncode != 0 or p.stdout.strip() != "true":
            return False, None, False
        head = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--short", "HEAD"],
            capture_output=True, text=True, check=False,
        )
        shallow = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--is-shallow-repository"],
            capture_output=True, text=True, check=False,
        )
        return (
            True,
            head.stdout.strip() if head.returncode == 0 and head.stdout.strip() else None,
            shallow.returncode == 0 and shallow.stdout.strip() == "true",
        )
    except OSError:
        return False, None, False


def _path_timestamp(root, rel, use_git, cache):
    """Return (cmp_ts, unix_ts_int, date_iso, short_sha_or_none, source) or None on error."""
    if rel in cache:
        return cache[rel]
    if use_git:
        try:
            p = subprocess.run(
                ["git", "-C", str(root), "log", "-1", "--format=%ct %cs %h", "--", rel],
                capture_output=True, text=True, check=False,
            )
        except OSError:
            p = None
        out = p.stdout.strip() if p is not None else ""
        if p is not None and p.returncode == 0 and out:
            parts = out.split()
            if len(parts) >= 3:
                try:
                    ts_int = int(parts[0])
                except ValueError:
                    ts_int = None
                if ts_int is not None:
                    res = (float(ts_int), ts_int, parts[1], parts[2], "git")
                    cache[rel] = res
                    return res
    target = root / rel
    try:
        if target.is_dir():
            mtimes = []
            for f in target.rglob("*"):
                if f.is_file() and not f.is_symlink():
                    try:
                        mtimes.append(f.stat().st_mtime)
                    except OSError:
                        continue
            cmp_ts = max(mtimes) if mtimes else target.stat().st_mtime
        else:
            cmp_ts = target.stat().st_mtime
    except OSError:
        cache[rel] = None
        return None
    ts_int = int(cmp_ts)
    date_iso = datetime.fromtimestamp(ts_int, tz=timezone.utc).strftime("%Y-%m-%d")
    res = (cmp_ts, ts_int, date_iso, None, "mtime")
    cache[rel] = res
    return res


def stale_docs_report(root):
    """Report accepted decisions and active standards whose referenced hosts/ paths changed more recently."""
    root_resolved = root.resolve()
    hosts_resolved = (root / "hosts").resolve()
    use_git, head_commit, is_shallow = _git_info(root)
    ts_cache = {}
    docs = (
        sorted((root / "docs/decisions").glob("[0-9][0-9][0-9][0-9]-*.md"))
        + sorted((root / "docs/standards").glob("[0-9][0-9][0-9][0-9]-*.md"))
    )
    accepted_scanned = 0
    stale_docs = []

    for path in docs:
        if not path.is_file() or path.is_symlink():
            continue
        rel = path.relative_to(root).as_posix()
        text = path.read_text(encoding="utf-8")
        status = front_field(text, "status")
        is_decision = rel.startswith("docs/decisions/")
        if is_decision and status != "accepted":
            continue
        if not is_decision and status not in ("active", "accepted"):
            continue
        accepted_scanned += 1

        refs = set()
        for m in HOST_REF.finditer(text):
            cand = m.group(1).rstrip(".,:;)`'\"*").rstrip("/")
            if not cand or cand == "hosts":
                continue
            target = root / cand
            try:
                resolved = target.resolve()
                if target.exists() and resolved != hosts_resolved and resolved.is_relative_to(hosts_resolved):
                    refs.add(resolved.relative_to(root_resolved).as_posix())
            except OSError:
                continue
        if not refs:
            continue

        doc_info = _path_timestamp(root, rel, use_git, ts_cache)
        if doc_info is None:
            continue
        doc_cmp_ts, doc_ts, doc_date, doc_sha, doc_src = doc_info
        newer_refs = []
        for ref in sorted(refs):
            ref_info = _path_timestamp(root, ref, use_git, ts_cache)
            if ref_info is None:
                continue
            ref_cmp_ts, ref_ts, ref_date, ref_sha, ref_src = ref_info
            if ref_cmp_ts > doc_cmp_ts:
                newer_refs.append({
                    "commit": ref_sha,
                    "date": ref_date,
                    "lag_days": max(0, (ref_ts - doc_ts) // 86400),
                    "path": ref,
                    "ref_type": "file" if (root / ref).is_file() else "dir",
                    "timestamp": ref_ts,
                    "timestamp_source": ref_src,
                })
        if newer_refs:
            has_file_ref_drift = any(r["ref_type"] == "file" for r in newer_refs)
            max_ref_ts = max(r["timestamp"] for r in newer_refs)
            stale_docs.append({
                "doc_commit": doc_sha,
                "doc_date": doc_date,
                "doc_timestamp": doc_ts,
                "has_file_ref_drift": has_file_ref_drift,
                "id": front_field(text, "id") or path.stem[:4],
                "kind": "decision" if is_decision else "standard",
                "max_ref_timestamp": max_ref_ts,
                "newer_refs": newer_refs,
                "path": rel,
                "status": status,
                "timestamp_source": doc_src,
                "title": front_field(text, "title"),
            })

    stale_docs.sort(key=lambda d: (not d["has_file_ref_drift"], -d["max_ref_timestamp"], d["path"]))
    for entry in stale_docs:
        entry.pop("max_ref_timestamp", None)
    return {
        "accepted_docs_scanned": accepted_scanned,
        "git_shallow": is_shallow,
        "head_commit": head_commit,
        "stale_docs": stale_docs,
    }


def main(root, allowlist=ALLOWLIST, json_report=None):
    errors, warnings, findings = [], [], []  # findings: (check, rel, message)
    error_records, warning_records = [], []
    allow = json.loads(allowlist.read_text()) if allowlist.exists() else {}
    retired = retired_ids(root)
    tools_n, graphs_n, retired_phrases = canon_counts(root)
    records = {f"D-{p.name[:4]}" for p in (root / "docs/decisions").glob("[0-9][0-9][0-9][0-9]-*.md")}

    docs_files = scanned(root)
    for path in docs_files:
        rel = path.relative_to(root).as_posix()
        text = path.read_text()
        is_record = bool(re.match(r"docs/decisions/\d{4}-", rel))

        front = re.match(r"\A---\n.*?\n---\n", text, re.S)
        front_end = front.group(0).count("\n") if front else 0
        if rel not in EXEMPT:
            for n, line in enumerate(text.splitlines(), 1):
                if HISTORY.search(line) or DATED.match(line) or (n <= front_end and FACT.match(line)):
                    continue
                cited = {f"D-{m.group(1)}" for m in DID.finditer(line)}
                for did in sorted(cited & retired):
                    findings.append(("retired-ids", rel, f"{rel}:{n}: cites {did}, which is retired or folded "
                                     "(docs/decisions/CORRECTIONS.md); name the record and rule that hold it now"))

        for n, line in enumerate(text.splitlines(), 1):
            if DATED.match(line):
                continue
            for m in TOOLS.finditer(line):
                if tools_n is not None and number(m.group(1)) != tools_n:
                    findings.append(("counts", rel, f"{rel}:{n}: says {m.group(1)} tools; "
                                     f"hub-mcp has {tools_n} (docs/reference/images/build.py)"))
            for m in GRAPHS.finditer(line):
                if graphs_n is not None and number(m.group(1)) != graphs_n:
                    findings.append(("counts", rel, f"{rel}:{n}: says {m.group(0)!r}; loop-engine ships "
                                     f"{graphs_n} loop definitions (docs/reference/images/build.py)"))
            for phrase in retired_phrases:
                if phrase in line:
                    findings.append(("counts", rel, f"{rel}:{n}: says {phrase!r}, a retired count "
                                     "(docs/reference/images/build.py RETIRED)"))

        if is_record:
            title = front_field(text, "title")
            why = slug_mismatch(path.stem[5:], title)
            if why:
                findings.append(("slug-title", rel, f"{rel}: file name and title disagree: {why}; rename the "
                                 "file or fix the title, and update the links"))

        if not is_record and OWNER_DECISION.search(text):
            named = {f"D-{m.group(1)}" for m in DID.finditer(text)} & records
            if not named and not re.search(r"^No ADR: \S", text, re.M):
                findings.append(("decision-refs", rel, f"{rel}: cites an owner \"Decision #\" but names no "
                                 "decision record; cite the D-NNNN that records it, or add a 'No ADR: <reason>' line"))

    hosts_checked = scan_raw_ip_urls(root, findings)

    used = set()
    for check, rel, message in findings:
        entry = allow.get(check, {}).get(rel)
        status = front_field((root / rel).read_text(), "status") if rel.startswith("docs/decisions/0") else ""
        if entry and status == "proposed":
            msg = f"{message} [allowlisted, but a proposed record is fixed in place, never allowlisted]"
            errors.append(msg)
            error_records.append({"check": check, "message": msg, "path": rel})
        elif entry:
            used.add((check, rel))
            warnings.append(f"{message} [allowlisted: {entry}]")
            warning_records.append({"allowlist_reason": entry, "check": check, "message": message, "path": rel})
        else:
            errors.append(message)
            error_records.append({"check": check, "message": message, "path": rel})
    for check in CHECKS:
        for rel in allow.get(check, {}):
            if (check, rel) not in used and not any(e.startswith(rel) for e in errors):
                msg = f"{allowlist.name}: {check} lists {rel}, which has no finding now; remove the entry"
                errors.append(msg)
                error_records.append({"check": check, "message": msg, "path": rel})

    reported = 0
    code_paths = [p for _, p in iter_host_files(root)] + [
        p for p in sorted(root.glob(".github/**/*"))
        if p.is_file() and not p.is_symlink() and p.resolve() not in OWN
    ]
    for path in code_paths:
        try:
            reported += sum(1 for m in DID.finditer(path.read_text()) if f"D-{m.group(1)}" in retired)
        except (UnicodeDecodeError, OSError):
            continue

    if json_report is not None:
        staleness = stale_docs_report(root)
        stale_list = staleness["stale_docs"]
        file_ref_stale = sum(1 for d in stale_list if d["has_file_ref_drift"])
        payload = {
            "errors": error_records,
            "git_shallow": staleness["git_shallow"],
            "head_commit": staleness["head_commit"],
            "schema_version": 1,
            "stale_docs": stale_list,
            "summary": {
                "accepted_docs_scanned": staleness["accepted_docs_scanned"],
                "docs_checked": len(docs_files),
                "errors": len(errors),
                "hosts_files_checked": hosts_checked,
                "retired_id_citations_in_code": reported,
                "stale_docs_dir_refs_only": len(stale_list) - file_ref_stale,
                "stale_docs_total": len(stale_list),
                "stale_docs_with_file_refs": file_ref_stale,
                "warnings": len(warnings),
            },
            "warnings": warning_records,
        }
        rendered = json.dumps(payload, indent=2, sort_keys=True) + "\n"
        if str(json_report) == "-":
            sys.stdout.write(rendered)
            return 1 if errors else 0
        out_path = Path(json_report)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(rendered, encoding="utf-8")

    for w in warnings:
        print(f"warning: {w}")
    for e in errors:
        print(f"error: {e}")
    print(f"report: {reported} citations of retired or folded IDs under hosts/ and .github/ (not gated)")
    print(f"adr guards: {len(docs_files)} docs checked, {hosts_checked} host files checked, {len(errors)} errors, {len(warnings)} warnings")
    return 1 if errors else 0


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Check ADR guards, raw IP HTTP endpoints, and doc staleness.")
    parser.add_argument("root", nargs="?", default=".", help="Repository root (default: .)")
    parser.add_argument("allowlist", nargs="?", default=None, help="Allowlist JSON path")
    parser.add_argument(
        "--json-report",
        default=None,
        metavar="PATH",
        help="Write deterministic JSON guard + ADR/standard staleness report to PATH (or '-' for stdout)",
    )
    return parser.parse_args(argv)


if __name__ == "__main__":
    ns = parse_args(sys.argv[1:])
    sys.exit(main(Path(ns.root).resolve(), Path(ns.allowlist) if ns.allowlist else ALLOWLIST, json_report=ns.json_report))
