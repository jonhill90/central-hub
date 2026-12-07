#!/usr/bin/env python3
"""Guards on how docs cite decision records and counts (spec 0017).

Four checks, each over the Markdown files under docs/ and the root README.md, AGENTS.md and SECURITY.md:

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

A finding in a file listed for that check in adr_guards_allowlist.json is a warning, not an error. Each
allowlist entry gives its reason; an entry that no longer matches any finding is an error, so the list
only shrinks. A proposed decision record is never allowlisted: agents fix it in place.

Usage: check_adr_guards.py [repo root] [allowlist]   (defaults: current directory, the allowlist beside this file)
Exit 1 when any error is found. Standard library only.
"""
import ast
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ALLOWLIST = HERE / "adr_guards_allowlist.json"
OWN = {HERE / "check_adr_guards.py", ALLOWLIST, HERE / "tests/test_check_adr_guards.py"}  # name retired IDs on purpose
CHECKS = ("retired-ids", "counts", "slug-title", "decision-refs")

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


def main(root, allowlist=ALLOWLIST):
    errors, warnings, findings = [], [], []  # findings: (check, rel, message)
    allow = json.loads(allowlist.read_text()) if allowlist.exists() else {}
    retired = retired_ids(root)
    tools_n, graphs_n, retired_phrases = canon_counts(root)
    records = {f"D-{p.name[:4]}" for p in (root / "docs/decisions").glob("[0-9][0-9][0-9][0-9]-*.md")}

    for path in scanned(root):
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

    used = set()
    for check, rel, message in findings:
        entry = allow.get(check, {}).get(rel)
        status = front_field((root / rel).read_text(), "status") if rel.startswith("docs/decisions/0") else ""
        if entry and status == "proposed":
            errors.append(f"{message} [allowlisted, but a proposed record is fixed in place, never allowlisted]")
        elif entry:
            used.add((check, rel))
            warnings.append(f"{message} [allowlisted: {entry}]")
        else:
            errors.append(message)
    for check in CHECKS:
        for rel in allow.get(check, {}):
            if (check, rel) not in used and not any(e.startswith(rel) for e in errors):
                errors.append(f"{allowlist.name}: {check} lists {rel}, which has no finding now; remove the entry")

    reported = 0
    for path in sorted(list(root.glob("hosts/**/*")) + list(root.glob(".github/**/*"))):
        if path.is_file() and not path.is_symlink() and path.resolve() not in OWN:
            try:
                reported += sum(1 for m in DID.finditer(path.read_text()) if f"D-{m.group(1)}" in retired)
            except (UnicodeDecodeError, OSError):
                continue

    for w in warnings:
        print(f"warning: {w}")
    for e in errors:
        print(f"error: {e}")
    print(f"report: {reported} citations of retired or folded IDs under hosts/ and .github/ (not gated)")
    print(f"adr guards: {len(scanned(root))} files checked, {len(errors)} errors, {len(warnings)} warnings")
    return 1 if errors else 0


if __name__ == "__main__":
    args = sys.argv[1:]
    sys.exit(main(Path(args[0] if args else ".").resolve(), Path(args[1]) if len(args) > 1 else ALLOWLIST))
