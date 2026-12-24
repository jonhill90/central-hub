#!/usr/bin/env python3
"""Deterministic compliance checker for STD-0008 and STD-0009.

Checks mechanical repository-organization, progressive-disclosure, and
standards-authoring rules using the Python standard library only so the
single file can run in central-hub CI and be vendored or invoked against any
repository across the portfolio.

Usage:
  python3 -I check_repo_standard.py [root] [--archetype auto|platform|app|knowledge-store|dotfiles|skills|library]
                                           [--max-agents-lines 250] [--json] [--strict]

Exit codes:
  0  no errors (warnings allowed unless --strict)
  1  errors found (or warnings found with --strict)
  2  usage error (root is not a directory)
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from urllib.parse import unquote

SKIP_DIRS = {
    ".git",
    "node_modules",
    ".venv",
    "venv",
    "env",
    "__pycache__",
    ".tox",
    ".nox",
    ".mypy_cache",
    ".pytest_cache",
    ".ruff_cache",
    "dist",
    "build",
    "site-packages",
    ".terraform",
    ".terragrunt-cache",
    ".obsidian",
}

PLACEHOLDER_FILES = {".gitkeep", ".keep"}
PYTEST_CONFIG_FILES = ("pyproject.toml", "pytest.ini", "setup.cfg", "tox.ini")
IMPORTLIB_MODE_RE = re.compile(r"import-mode[\s=]+importlib")

BANNED_DOCS_DIRS = {
    "adr",
    "adrs",
    "plans",
    "playbooks",
    "how-to",
    "howto",
    "tutorials",
    "knowledge",
    "explanations",
    "evidence",
}

KIND_PATTERNS: dict[str, re.Pattern[str]] = {
    "decisions": re.compile(r"^\d{4}-[a-z0-9-]+\.md$"),
    "standards": re.compile(r"^\d{4}-[a-z0-9-]+\.md$"),
    "specs": re.compile(r"^\d{4}-[a-z][a-z0-9-]*\.md$"),
    "postmortems": re.compile(r"^\d{4}-\d{2}-\d{2}-[a-z0-9-]+\.md$"),
    "runbooks": re.compile(r"^[a-z0-9][a-z0-9-]*\.md$"),
    "reference": re.compile(r"^[a-z0-9][a-z0-9-]*\.md$"),
}

# Known non-document support files/dirs allowed alongside kind documents.
ALLOWED_KIND_EXTRAS: dict[str, set[str]] = {
    "decisions": {"README.md", "CORRECTIONS.md", "OWNER-REVIEW-DRAFTS.md"},
    "standards": {"README.md", "components.yaml", "foss-exceptions.yaml"},
    "specs": {"README.md"},
    "runbooks": {"README.md"},
    "reference": {"README.md"},
    "postmortems": {"README.md"},
}

ALLOWED_KIND_SUBDIRS: dict[str, set[str]] = {
    "reference": {"images", "img"},
    "runbooks": {"images", "img"},
}

PRIVATE_NOTEBOOK_LINK_RE = re.compile(
    r"\]\(\s*<?[^)]*(?:agent-notebook/[^\s)>]+|/Users/[^/]+/source/repos/Personal/agent-notebook)[^>)]*>?\s*\)",
    re.IGNORECASE,
)

STALE_VERSION_PIN_RE = re.compile(r"\bORGANIZE\s+1\.\d+\b", re.IGNORECASE)
TITLE_VERSION_RE = re.compile(r"(?:\bv\d+(?:\.\d+)*\b|\b1\.\d{2}\b)", re.IGNORECASE)

FENCE_RE = re.compile(r"^\s*(```|~~~)")
INLINE_LINK_RE = re.compile(r"\]\(\s*<?([^)\s>]+)>?(?:\s+[\"'][^)]*)?\)")
REF_LINK_RE = re.compile(r"^\s*\[[^\]]+\]:\s*<?(\S+?)>?(?:\s|$)")
CODE_SPAN_RE = re.compile(r"`[^`]*`")
SCHEME_RE = re.compile(r"^[A-Za-z][A-Za-z0-9+.-]*:")
FRONT_MATTER_RE = re.compile(r"\A---\n(.*?)\n---\n", re.S)

# STD-0008 structural checks apply to STD-0008 and newer so historical standards remain intact.
STD_0008_MIN_NUMBER = 8
STD_0008_REQUIRED_SECTIONS = (
    "rule",
    "example that passes",
    "exit and revisit criteria",
    "not covered here",
)
BCP14_RE = re.compile(r"\bRFC\s*2119\b.*\bRFC\s*8174\b|\bBCP\s*14\b")


@dataclass(frozen=True)
class Finding:
    severity: str  # "error" or "warning"
    rule: str
    path: str
    message: str


def walk(root: Path):
    """Yield (directory, subdirs, files) while skipping build/VCS artifacts."""
    for current, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        yield Path(current), dirs, sorted(files)


def detect_archetype(root: Path) -> str:
    """Heuristically classify a repository when --archetype=auto."""
    if (root / "00-inbox").is_dir() and (root / "01-notes").is_dir() and (root / "99-meta").is_dir():
        return "knowledge-store"
    if (root / "hosts").is_dir() and (root / "docs" / "standards").is_dir():
        return "platform"
    if (root / "skills").is_dir() and any((root / "skills").glob("*/SKILL.md")):
        return "skills"
    if (root / "Brewfile").is_file() or ((root / "hooks").is_dir() and (root / "settings").is_dir()):
        return "dotfiles"
    if (root / "modules").is_dir() or (root / "Functions").is_dir():
        return "library"
    return "app"


def rel_posix(root: Path, path: Path) -> str:
    try:
        rel = path.relative_to(root).as_posix()
        return rel or "."
    except ValueError:
        return path.as_posix()


def check_entrypoints(root: Path, max_agents_lines: int) -> list[Finding]:
    findings: list[Finding] = []
    readme = root / "README.md"
    agents = root / "AGENTS.md"
    claude = root / "CLAUDE.md"
    copilot = root / ".github" / "copilot-instructions.md"

    if not readme.is_file():
        findings.append(Finding("error", "entrypoint-readme", ".", "missing root README.md"))

    if not agents.exists():
        findings.append(Finding("error", "entrypoint-agents", ".", "missing root AGENTS.md"))
    else:
        if agents.is_symlink() and not claude.is_symlink():
            findings.append(
                Finding(
                    "error",
                    "instruction-symlink",
                    "AGENTS.md",
                    "AGENTS.md must be the canonical file; make CLAUDE.md the symlink to AGENTS.md",
                )
            )
        if agents.is_file():
            line_count = len(agents.read_text(encoding="utf-8", errors="replace").splitlines())
            if line_count > max_agents_lines:
                findings.append(
                    Finding(
                        "warning",
                        "agents-bloat",
                        "AGENTS.md",
                        f"AGENTS.md has {line_count} lines (target <= {max_agents_lines}); move deep detail into docs/ and link it",
                    )
                )

    if claude.exists() or claude.is_symlink():
        if claude.is_symlink():
            target = os.readlink(claude)
            if Path(target).name != "AGENTS.md" or not claude.resolve().exists():
                findings.append(
                    Finding(
                        "error",
                        "instruction-symlink",
                        "CLAUDE.md",
                        f"CLAUDE.md symlink target {target!r} does not resolve to AGENTS.md",
                    )
                )
        elif agents.exists():
            first_lines = claude.read_text(encoding="utf-8", errors="replace").splitlines()[:5]
            if not any("@AGENTS.md" in ln for ln in first_lines):
                findings.append(
                    Finding(
                        "error",
                        "instruction-drift",
                        "CLAUDE.md",
                        "CLAUDE.md is an independent file beside AGENTS.md; symlink CLAUDE.md -> AGENTS.md or import @AGENTS.md",
                    )
                )

    if copilot.is_symlink() and not copilot.resolve().exists():
        findings.append(
            Finding(
                "error",
                "instruction-symlink",
                ".github/copilot-instructions.md",
                "broken symlink in .github/copilot-instructions.md",
            )
        )
    return findings


def check_placeholders(root: Path) -> list[Finding]:
    findings: list[Finding] = []
    for current, dirs, files in walk(root):
        if current != root and not dirs and files and set(files) <= PLACEHOLDER_FILES:
            findings.append(
                Finding(
                    "error",
                    "placeholder-dir",
                    rel_posix(root, current),
                    "placeholder-only directory (.gitkeep/.keep); create directories only when real content arrives",
                )
            )
    return findings


def _unfenced_lines(text: str):
    fenced = False
    for idx, line in enumerate(text.splitlines(), 1):
        if FENCE_RE.match(line):
            fenced = not fenced
            continue
        if not fenced:
            yield idx, line


def check_links_in_file(root: Path, path: Path) -> list[Finding]:
    findings: list[Finding] = []
    text = path.read_text(encoding="utf-8", errors="replace")
    shown = rel_posix(root, path)
    for line_no, line in _unfenced_lines(text):
        cleaned = CODE_SPAN_RE.sub("", line)
        targets = INLINE_LINK_RE.findall(cleaned) + REF_LINK_RE.findall(cleaned)
        for raw in targets:
            if raw.startswith("#") or SCHEME_RE.match(raw):
                continue
            target = unquote(raw.split("#", 1)[0].split("?", 1)[0])
            if not target:
                continue
            resolved = root / target.lstrip("/") if target.startswith("/") else path.parent / target
            if not resolved.exists():
                findings.append(
                    Finding(
                        "error",
                        "broken-link",
                        f"{shown}:{line_no}",
                        f"relative link does not resolve: {raw}",
                    )
                )
    return findings


def check_docs_layout(root: Path, archetype: str) -> list[Finding]:
    findings: list[Finding] = []
    docs_dir = root / "docs"

    # Always check links in root entrypoints.
    for name in ("README.md", "AGENTS.md"):
        p = root / name
        if p.is_file():
            findings.extend(check_links_in_file(root, p))

    if archetype == "knowledge-store" or not docs_dir.is_dir():
        return findings

    # Check immediate subdirectories under docs/ for banned drift folders.
    for entry in sorted(docs_dir.iterdir()):
        if entry.is_dir() and entry.name.lower() in BANNED_DOCS_DIRS:
            findings.append(
                Finding(
                    "error",
                    "banned-docs-dir",
                    rel_posix(root, entry),
                    f"docs/{entry.name}/ is disallowed by STD-0009; use specs/, runbooks/, reference/, decisions/, standards/, or postmortems/",
                )
            )

    # Check kind folders for flatness and naming.
    for folder, pattern in KIND_PATTERNS.items():
        kdir = docs_dir / folder
        if not kdir.is_dir():
            continue
        allowed_extras = ALLOWED_KIND_EXTRAS.get(folder, set())
        allowed_subdirs = ALLOWED_KIND_SUBDIRS.get(folder, set())
        for child in sorted(kdir.iterdir()):
            if child.name.startswith("."):
                continue
            if child.is_dir():
                if child.name not in allowed_subdirs:
                    findings.append(
                        Finding(
                            "error",
                            "nested-kind-dir",
                            rel_posix(root, child),
                            f"docs/{folder}/ must remain flat (unexpected subdirectory {child.name}/)",
                        )
                    )
                continue
            if child.name in allowed_extras:
                continue
            if child.suffix == ".md" and not pattern.match(child.name):
                findings.append(
                    Finding(
                        "error",
                        "bad-doc-name",
                        rel_posix(root, child),
                        f"file in docs/{folder}/ does not match naming pattern {pattern.pattern}",
                    )
                )

    # Walk all docs/**/*.md for broken links, private-notebook links, and STD-0008 rules.
    for md in sorted(docs_dir.rglob("*.md")):
        if any(part in SKIP_DIRS for part in md.relative_to(root).parts):
            continue
        findings.extend(check_links_in_file(root, md))
        text = md.read_text(encoding="utf-8", errors="replace")
        shown = rel_posix(root, md)
        for line_no, line in _unfenced_lines(text):
            cleaned = CODE_SPAN_RE.sub("", line)
            if PRIVATE_NOTEBOOK_LINK_RE.search(cleaned):
                findings.append(
                    Finding(
                        "error",
                        "private-notebook-link",
                        f"{shown}:{line_no}",
                        "code repository docs must stand alone and never link into private agent-notebook (D-0026 rule 4)",
                    )
                )

        # Check STD-0008 structural requirements on STD-0008+ standards.
        rel_docs = md.relative_to(docs_dir).as_posix()
        std_match = re.fullmatch(r"standards/(\d{4})-[a-z0-9-]+\.md", rel_docs)
        if std_match:
            findings.extend(check_standard_doc(shown, int(std_match.group(1)), text))

        # Flag stale version-pinned adoption language in standards or decisions titles.
        if rel_docs.startswith(("standards/", "decisions/")) and md.name != "README.md":
            fm_m = FRONT_MATTER_RE.match(text)
            if fm_m:
                title_m = re.search(r"^title:\s*(.+)$", fm_m.group(1), re.M)
                if title_m and STALE_VERSION_PIN_RE.search(title_m.group(1)):
                    findings.append(
                        Finding(
                            "warning",
                            "stale-version-pin",
                            shown,
                            "title pins to a legacy ORGANIZE 1.xx version; reference version-agnostic STD-0009 instead",
                        )
                    )

    return findings


def check_standard_doc(shown: str, std_num: int, text: str) -> list[Finding]:
    """Enforce STD-0008 structural rules on STD-0008 and newer."""
    if std_num < STD_0008_MIN_NUMBER:
        return []
    findings: list[Finding] = []
    fm_m = FRONT_MATTER_RE.match(text)
    if not fm_m:
        findings.append(Finding("error", "std-front-matter", shown, "standard missing YAML front matter"))
        return findings

    fm_text = fm_m.group(1)
    title_m = re.search(r"^title:\s*(.+)$", fm_text, re.M)
    if title_m and TITLE_VERSION_RE.search(title_m.group(1)):
        findings.append(
            Finding(
                "error",
                "std-version-in-title",
                shown,
                "STD-0008 rule 2 forbids version numbers in standard titles",
            )
        )
    check_m = re.search(r"^check:\s*(.+)$", fm_text, re.M)
    if not check_m or not check_m.group(1).strip().strip("\"'"):
        findings.append(
            Finding(
                "error",
                "std-missing-check",
                shown,
                "STD-0008 rule 6 requires a non-empty `check:` declaration in front matter",
            )
        )

    body = text[fm_m.end() :]
    if not BCP14_RE.search(body):
        findings.append(
            Finding(
                "error",
                "std-missing-bcp14",
                shown,
                "STD-0008 rule 5 requires the BCP 14 (RFC 2119, RFC 8174) key-word clause",
            )
        )

    present_headings = {
        line[3:].strip().rstrip("#").strip().lower()
        for _, line in _unfenced_lines(body)
        if line.startswith("## ")
    }
    for req in STD_0008_REQUIRED_SECTIONS:
        if req not in present_headings:
            findings.append(
                Finding(
                    "error",
                    "std-missing-section",
                    shown,
                    f"STD-0008 rule 5 requires a `## {req.title() if req == 'rule' else req.capitalize()}` section",
                )
            )
    return findings


def check_pytest_basenames(root: Path) -> list[Finding]:
    """Flag duplicate bare pytest test basenames when importlib mode is not configured."""
    for name in PYTEST_CONFIG_FILES:
        cfg = root / name
        if cfg.is_file() and IMPORTLIB_MODE_RE.search(cfg.read_text(encoding="utf-8", errors="replace")):
            return []

    by_name: dict[str, list[Path]] = {}
    for current, _, files in walk(root):
        if "__init__.py" in files:
            continue
        for name in files:
            if name.endswith(".py") and (name.startswith("test_") or name.endswith("_test.py")):
                by_name.setdefault(name, []).append(current / name)

    findings: list[Finding] = []
    for name, paths in sorted(by_name.items()):
        if len(paths) > 1:
            others = ", ".join(rel_posix(root, p) for p in paths[1:])
            findings.append(
                Finding(
                    "error",
                    "pytest-basename",
                    rel_posix(root, paths[0]),
                    f"duplicate test file {name} also exists at {others}; configure --import-mode=importlib or add __init__.py",
                )
            )
    return findings


def check_repo(root: Path, archetype: str = "auto", max_agents_lines: int = 250) -> tuple[str, list[Finding]]:
    resolved_archetype = detect_archetype(root) if archetype == "auto" else archetype
    findings: list[Finding] = []
    findings.extend(check_entrypoints(root, max_agents_lines))
    findings.extend(check_placeholders(root))
    findings.extend(check_docs_layout(root, resolved_archetype))
    findings.extend(check_pytest_basenames(root))
    return resolved_archetype, findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check a repository against STD-0008 and STD-0009.")
    parser.add_argument("root", nargs="?", default=".", help="repository root (default: .)")
    parser.add_argument(
        "--archetype",
        default="auto",
        choices=("auto", "platform", "app", "knowledge-store", "dotfiles", "skills", "library"),
        help="repository archetype (default: auto)",
    )
    parser.add_argument(
        "--max-agents-lines",
        type=int,
        default=250,
        help="warning threshold for AGENTS.md line count (default: 250)",
    )
    parser.add_argument("--json", action="store_true", help="emit JSON report")
    parser.add_argument("--strict", action="store_true", help="fail on warnings as well as errors")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if not root.is_dir():
        print(f"error: {root} is not a directory", file=sys.stderr)
        return 2

    archetype, findings = check_repo(root, archetype=args.archetype, max_agents_lines=args.max_agents_lines)
    errors = [f for f in findings if f.severity == "error"]
    warnings = [f for f in findings if f.severity != "error"]

    if args.json:
        print(
            json.dumps(
                {
                    "root": root.as_posix(),
                    "archetype": archetype,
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
        print(
            f"Checked {root.name} (archetype={archetype}): {len(errors)} error(s), {len(warnings)} warning(s)"
        )

    if errors or (args.strict and warnings):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
