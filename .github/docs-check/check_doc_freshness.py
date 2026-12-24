#!/usr/bin/env python3
"""Deterministic living-docs freshness check (standard library only).

Scans living Markdown documentation (docs/**/*.md, README.md, AGENTS.md) for:
  - invalid `last-verified`, `reviewed`, or `updated` ISO date formats (YYYY-MM-DD or ISO-8601 datetime) -> error
  - `last-verified`, `reviewed`, or `updated` dates older than --max-age-days (default: 60) -> warning
  - future `last-verified`, `reviewed`, or `updated` dates -> warning
  - explicit `stale: true` front-matter markers or unclosed front matter -> warning

Usage:
  python3 -I check_doc_freshness.py [root]
      [--max-age-days 60] [--today YYYY-MM-DD] [--json] [--strict]

Exit codes:
  0  no errors (warnings allowed unless --strict)
  1  errors found (or warnings found with --strict)
  2  usage error
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import asdict, dataclass
from datetime import date
from pathlib import Path

FRONT_MATTER_RE = re.compile(r"\A---[ \t]*\n(.*?)\n---[ \t]*(?:\n|\Z)", re.S)
FRONT_MATTER_OPEN_RE = re.compile(r"\A---[ \t]*\n")
ISO_DATE_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$")
DATE_FIELDS = ("last-verified", "reviewed", "updated")
SKIP_DIRS = {".git", "node_modules", ".venv", "__pycache__"}


@dataclass(frozen=True)
class FreshnessFinding:
    severity: str  # "error" or "warning"
    rule: str
    path: str
    message: str


def _front_matter_field(fm_text: str, field: str) -> str | None:
    m = re.search(rf"^{re.escape(field)}:[ \t]*(.*?)[ \t]*$", fm_text, re.M)
    if not m:
        return None
    val = m.group(1).strip().strip("\"'")
    return val if val else ""


def _iter_living_docs(root: Path) -> list[Path]:
    docs: list[Path] = []
    docs_dir = root / "docs"
    if docs_dir.is_dir():
        for p in sorted(docs_dir.rglob("*.md")):
            if not p.is_file() or p.is_symlink():
                continue
            if any(part in SKIP_DIRS for part in p.relative_to(root).parts):
                continue
            docs.append(p)
    for name in ("README.md", "AGENTS.md"):
        p = root / name
        if p.is_file() and not p.is_symlink():
            docs.append(p)
    return docs


def check_freshness(
    root: Path,
    max_age_days: int = 60,
    today: date | None = None,
) -> tuple[int, list[FreshnessFinding]]:
    ref_today = today or date.today()
    findings: list[FreshnessFinding] = []
    scanned = 0

    for path in _iter_living_docs(root):
        scanned += 1
        rel = path.relative_to(root).as_posix()
        text = path.read_text(encoding="utf-8", errors="replace")
        if text.startswith("\ufeff"):
            text = text[1:]
        text = text.replace("\r\n", "\n").replace("\r", "\n")
        fm_m = FRONT_MATTER_RE.match(text)
        if not fm_m:
            if FRONT_MATTER_OPEN_RE.match(text):
                findings.append(
                    FreshnessFinding(
                        severity="warning",
                        rule="unclosed-front-matter",
                        path=rel,
                        message="document begins with '---' front matter but has no closing '---' delimiter",
                    )
                )
            continue
        fm_text = fm_m.group(1)

        stale_val = _front_matter_field(fm_text, "stale")
        if stale_val is not None and stale_val.lower() == "true":
            findings.append(
                FreshnessFinding(
                    severity="warning",
                    rule="explicit-stale-marker",
                    path=rel,
                    message="front matter marks stale: true; update and re-verify this document",
                )
            )

        for field in DATE_FIELDS:
            raw = _front_matter_field(fm_text, field)
            if raw is None or raw == "":
                continue
            m_date = ISO_DATE_RE.match(raw)
            if not m_date:
                findings.append(
                    FreshnessFinding(
                        severity="error",
                        rule="invalid-freshness-date",
                        path=rel,
                        message=f"{field} value {raw!r} is not an ISO date (YYYY-MM-DD)",
                    )
                )
                continue
            try:
                parsed = date.fromisoformat(m_date.group(1))
            except ValueError:
                findings.append(
                    FreshnessFinding(
                        severity="error",
                        rule="invalid-freshness-date",
                        path=rel,
                        message=f"{field} value {raw!r} is not a valid calendar date",
                    )
                )
                continue
            age_days = (ref_today - parsed).days
            if age_days < 0:
                findings.append(
                    FreshnessFinding(
                        severity="warning",
                        rule="future-doc-date",
                        path=rel,
                        message=f"{field} is {raw} ({-age_days}d in the future relative to {ref_today.isoformat()})",
                    )
                )
            elif age_days > max_age_days:
                findings.append(
                    FreshnessFinding(
                        severity="warning",
                        rule="stale-doc-date",
                        path=rel,
                        message=f"{field} is {raw} ({age_days}d old; threshold is {max_age_days}d)",
                    )
                )

    return scanned, findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check living docs for stale verification dates.")
    parser.add_argument("root", nargs="?", default=".", help="repository root (default: .)")
    parser.add_argument(
        "--max-age-days",
        type=int,
        default=60,
        help="warning threshold in days for last-verified/reviewed/updated dates (default: 60)",
    )
    parser.add_argument(
        "--today",
        default=None,
        help="override current date (YYYY-MM-DD) for deterministic runs",
    )
    parser.add_argument("--json", action="store_true", help="emit JSON report")
    parser.add_argument("--strict", action="store_true", help="fail on warnings as well as errors")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if not root.is_dir():
        print(f"error: {root} is not a directory", file=sys.stderr)
        return 2

    if args.max_age_days < 0:
        print(f"error: --max-age-days must be >= 0 (got {args.max_age_days})", file=sys.stderr)
        return 2

    if args.today:
        try:
            today = date.fromisoformat(args.today)
        except ValueError:
            print(f"error: invalid --today date {args.today!r}; expected YYYY-MM-DD", file=sys.stderr)
            return 2
    else:
        today = date.today()
    scanned, findings = check_freshness(root, max_age_days=args.max_age_days, today=today)
    errors = [f for f in findings if f.severity == "error"]
    warnings = [f for f in findings if f.severity != "error"]

    if args.json:
        print(
            json.dumps(
                {
                    "docs_scanned": scanned,
                    "max_age_days": args.max_age_days,
                    "ok": not errors and (not args.strict or not warnings),
                    "errors": [asdict(f) for f in errors],
                    "warnings": [asdict(f) for f in warnings],
                },
                indent=2,
            )
        )
    else:
        for f in findings:
            print(f"{f.severity}: {f.rule}: {f.path}: {f.message}")
        print(f"doc freshness: {scanned} docs scanned, {len(errors)} error(s), {len(warnings)} warning(s)")

    if errors or (args.strict and warnings):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
