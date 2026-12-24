#!/usr/bin/env python3
"""Deterministic compliance checker for STD-0008 and STD-0009.

Checks mechanical repository-organization, progressive-disclosure, and
standards-authoring rules using the Python standard library only so the
single file can run in central-hub CI and be vendored or invoked against any
adopting repository.

Usage:
  python3 -I check_repo_standard.py [root]
      [--archetype auto|platform|app|dotfiles|skills|library]
      [--skip-docs-rules] [--max-agents-lines 250] [--json] [--strict]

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

# Deep links into a private notebook store (repo root citation in PRD Non-goals is allowed).
PRIVATE_NOTEBOOK_TARGET_RE = re.compile(r"(?:^|/|\.\./)agent-notebook/", re.IGNORECASE)

TITLE_VERSION_RE = re.compile(r"(?:\bv\d+(?:\.\d+)*\b|\b\d+\.\d+(?:\.\d+)*\b)", re.IGNORECASE)
FENCE_OPEN_RE = re.compile(r"^[ ]{0,3}(`{3,}|~{3,})(.*)$")
CODE_SPAN_RE = re.compile(r"(`+)(?!`).*?\1")
REF_LINK_RE = re.compile(r"^[ ]{0,3}\[(?!\^)[^\]]+\]:\s*(?:<([^>\n]+)>|(\S+))(?:\s|$)")
AUTOLINK_RE = re.compile(r"<([A-Za-z][A-Za-z0-9+.-]*:[^\s<>]+)>")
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
BCP14_KEYWORD_RE = re.compile(r"\b(?:MUST NOT|MUST|SHOULD NOT|SHOULD|MAY)\b")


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
    """Heuristically classify a code repository when --archetype=auto."""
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


def _safe_resolve(path: Path) -> Path | None:
    """Resolve symlinks safely; return None on symlink loop or OS error."""
    try:
        return path.resolve(strict=True)
    except (OSError, RuntimeError):
        return None


def _iter_unfenced(text: str):
    """Yield (1-based line_no, line) outside CommonMark fenced code blocks."""
    fence_char: str | None = None
    fence_len = 0
    for idx, line in enumerate(text.splitlines(), 1):
        if fence_char is None:
            m = FENCE_OPEN_RE.match(line)
            if m:
                marker, info = m.group(1), m.group(2)
                if marker[0] == "~" or "`" not in info:
                    fence_char, fence_len = marker[0], len(marker)
                    continue
            yield idx, line
        else:
            m = FENCE_OPEN_RE.match(line)
            if (
                m
                and m.group(1)[0] == fence_char
                and len(m.group(1)) >= fence_len
                and not m.group(2).strip(" \t")
            ):
                fence_char, fence_len = None, 0


def _extract_inline_destinations(line: str) -> list[str]:
    """Extract Markdown inline link destinations, supporting <...> and balanced ()."""
    targets: list[str] = []
    i = 0
    n = len(line)
    while i < n:
        pos = line.find("](", i)
        if pos == -1:
            break
        j = pos + 2
        while j < n and line[j] in " \t":
            j += 1
        if j >= n:
            break
        if line[j] == "<":
            end = line.find(">", j + 1)
            if end == -1:
                i = j + 1
                continue
            dest = line[j + 1 : end].strip()
            close = line.find(")", end + 1)
            if close != -1 and dest:
                targets.append(dest)
                i = close + 1
                continue
            i = end + 1
            continue
        depth = 0
        start = j
        end_dest = -1
        while j < n:
            ch = line[j]
            if ch == "\\" and j + 1 < n:
                j += 2
                continue
            if ch == "(":
                depth += 1
            elif ch == ")":
                if depth == 0:
                    end_dest = j
                    break
                depth -= 1
            elif ch in " \t" and depth == 0:
                end_dest = j
                break
            j += 1
        if end_dest != -1:
            dest = line[start:end_dest].strip()
            if dest:
                targets.append(dest)
            i = end_dest + 1
        else:
            i = start + 1
    return targets


def _extract_links(line: str) -> list[str]:
    cleaned = CODE_SPAN_RE.sub("", line)
    targets = _extract_inline_destinations(cleaned)
    ref = REF_LINK_RE.match(cleaned)
    if ref:
        targets.append(ref.group(1) or ref.group(2))
    targets.extend(AUTOLINK_RE.findall(cleaned))
    return targets


def check_entrypoints(root: Path, max_agents_lines: int) -> list[Finding]:
    findings: list[Finding] = []
    readme = root / "README.md"
    agents = root / "AGENTS.md"
    claude = root / "CLAUDE.md"
    copilot = root / ".github" / "copilot-instructions.md"

    if not readme.is_file():
        findings.append(Finding("error", "entrypoint-readme", ".", "missing root README.md"))

    agents_resolved: Path | None = None
    if not agents.exists() and not agents.is_symlink():
        findings.append(Finding("error", "entrypoint-agents", ".", "missing root AGENTS.md"))
    else:
        agents_resolved = _safe_resolve(agents)
        if agents_resolved is None:
            findings.append(
                Finding(
                    "error",
                    "instruction-symlink",
                    "AGENTS.md",
                    "AGENTS.md is a broken symlink or symlink loop",
                )
            )
        elif agents.is_symlink():
            findings.append(
                Finding(
                    "error",
                    "instruction-symlink",
                    "AGENTS.md",
                    "AGENTS.md must be the canonical file (not a symlink); make CLAUDE.md the symlink to AGENTS.md",
                )
            )
        if agents_resolved is not None and agents_resolved.is_file():
            line_count = len(agents_resolved.read_text(encoding="utf-8", errors="replace").splitlines())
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
            claude_resolved = _safe_resolve(claude)
            if claude_resolved is None or agents_resolved is None or claude_resolved != agents_resolved:
                findings.append(
                    Finding(
                        "error",
                        "instruction-symlink",
                        "CLAUDE.md",
                        "CLAUDE.md symlink must resolve to root AGENTS.md",
                    )
                )
        elif agents_resolved is not None:
            non_blank = [
                ln.strip()
                for ln in claude.read_text(encoding="utf-8", errors="replace").splitlines()
                if ln.strip()
            ]
            if not non_blank or not non_blank[0].startswith("@AGENTS.md"):
                findings.append(
                    Finding(
                        "error",
                        "instruction-drift",
                        "CLAUDE.md",
                        "CLAUDE.md is an independent file beside AGENTS.md; symlink CLAUDE.md -> AGENTS.md or start with @AGENTS.md",
                    )
                )

    if copilot.is_symlink() and _safe_resolve(copilot) is None:
        findings.append(
            Finding(
                "error",
                "instruction-symlink",
                ".github/copilot-instructions.md",
                "broken symlink or symlink loop in .github/copilot-instructions.md",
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


def check_links_in_file(root: Path, root_resolved: Path, path: Path) -> list[Finding]:
    findings: list[Finding] = []
    shown = rel_posix(root, path)
    resolved_path = _safe_resolve(path)
    if resolved_path is None:
        return [Finding("error", "broken-symlink", shown, "broken symlink or symlink loop")]
    if not resolved_path.is_file():
        return []

    text = resolved_path.read_text(encoding="utf-8", errors="replace")
    for line_no, line in _iter_unfenced(text):
        for raw in _extract_links(line):
            if PRIVATE_NOTEBOOK_TARGET_RE.search(raw):
                findings.append(
                    Finding(
                        "error",
                        "private-notebook-link",
                        f"{shown}:{line_no}",
                        "code repository docs must stand alone and never link into a private notebook store (D-0026 rule 4)",
                    )
                )
            if raw.startswith("#") or SCHEME_RE.match(raw):
                continue
            target = unquote(raw.split("#", 1)[0].split("?", 1)[0])
            if not target:
                continue
            candidate = root / target.lstrip("/") if target.startswith("/") else path.parent / target
            target_resolved = _safe_resolve(candidate)
            if target_resolved is None:
                findings.append(
                    Finding(
                        "error",
                        "broken-link",
                        f"{shown}:{line_no}",
                        f"relative link does not resolve: {raw}",
                    )
                )
            else:
                try:
                    target_resolved.relative_to(root_resolved)
                except ValueError:
                    findings.append(
                        Finding(
                            "error",
                            "broken-link",
                            f"{shown}:{line_no}",
                            f"relative link escapes repository root: {raw}",
                        )
                    )
    return findings


def check_docs_layout(root: Path, skip_docs_rules: bool) -> list[Finding]:
    findings: list[Finding] = []
    root_resolved = root.resolve()
    docs_dir = root / "docs"

    # Always check links and private-notebook boundaries in root entrypoints.
    for name in ("README.md", "AGENTS.md"):
        p = root / name
        if p.exists() or p.is_symlink():
            findings.extend(check_links_in_file(root, root_resolved, p))

    if skip_docs_rules or not docs_dir.is_dir():
        return findings

    # Check immediate subdirectories under docs/ for banned drift folders.
    for entry in sorted(docs_dir.iterdir()):
        if entry.is_dir() and entry.name.lower() in BANNED_DOCS_DIRS:
            findings.append(
                Finding(
                    "error",
                    "banned-docs-dir",
                    rel_posix(root, entry),
                    f"docs/{entry.name}/ is disallowed by STD-0009; use specs/, runbooks/, reference/, decisions/, standards/, postmortems/, or diagrams/",
                )
            )

    # Reject a stray top-level docs/spec.md (any case); specs live in docs/specs/NNNN-slug.md.
    for entry in sorted(docs_dir.iterdir()):
        if (entry.is_file() or entry.is_symlink()) and entry.name.lower() == "spec.md":
            findings.append(
                Finding(
                    "error",
                    "stray-root-spec",
                    rel_posix(root, entry),
                    f"docs/{entry.name} is disallowed by STD-0009; put specs in docs/specs/NNNN-slug.md (or use docs/architecture.md for architecture overviews)",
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

    # Walk all docs/**/*.md for links, private-notebook links, and STD-0008 structure.
    for md in sorted(docs_dir.rglob("*.md")):
        if any(part in SKIP_DIRS for part in md.relative_to(root).parts):
            continue
        if md.is_dir():
            continue
        findings.extend(check_links_in_file(root, root_resolved, md))
        resolved_md = _safe_resolve(md)
        if resolved_md is None or not resolved_md.is_file():
            continue
        text = resolved_md.read_text(encoding="utf-8", errors="replace")
        shown = rel_posix(root, md)
        rel_docs = md.relative_to(docs_dir).as_posix()
        std_match = re.fullmatch(r"standards/(\d{4})-[a-z0-9-]+\.md", rel_docs)
        if std_match:
            findings.extend(check_standard_doc(shown, int(std_match.group(1)), text))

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
    unfenced = list(_iter_unfenced(body))

    # BCP 14 clause must appear between the H1 heading and the first ## section.
    preamble_lines: list[str] = []
    seen_h1 = False
    for _, line in unfenced:
        if line.startswith("# ") and not seen_h1:
            seen_h1 = True
            continue
        if seen_h1:
            if line.startswith("## "):
                break
            preamble_lines.append(line)
    if not BCP14_RE.search("\n".join(preamble_lines)):
        findings.append(
            Finding(
                "error",
                "std-missing-bcp14",
                shown,
                "STD-0008 rule 5 requires the BCP 14 (RFC 2119, RFC 8174) clause immediately beneath the H1",
            )
        )

    present_headings: set[str] = set()
    rule_lines: list[str] = []
    in_rule = False
    for _, line in unfenced:
        if line.startswith("## "):
            heading = line[3:].strip().rstrip("#").strip().lower()
            present_headings.add(heading)
            in_rule = heading == "rule"
            continue
        if in_rule:
            rule_lines.append(line)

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
    if "rule" in present_headings and not BCP14_KEYWORD_RE.search("\n".join(rule_lines)):
        findings.append(
            Finding(
                "error",
                "std-missing-bcp14-keyword",
                shown,
                "STD-0008 rule 5 requires uppercase BCP 14 key words (MUST, SHOULD, MAY) inside `## Rule`",
            )
        )
    return findings


def _config_enables_importlib(cfg: Path) -> bool:
    for line in cfg.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = line.strip()
        if stripped.startswith("#") or stripped.startswith(";"):
            continue
        if IMPORTLIB_MODE_RE.search(stripped):
            return True
    return False


def _has_importlib_in_ancestors(root: Path, directory: Path) -> bool:
    cur = directory
    while True:
        for name in PYTEST_CONFIG_FILES:
            cfg = cur / name
            if cfg.is_file() and _config_enables_importlib(cfg):
                return True
        if cur == root or cur.parent == cur:
            return False
        cur = cur.parent


def check_pytest_basenames(root: Path) -> list[Finding]:
    """Flag duplicate bare pytest test basenames when importlib mode is not configured."""
    if _has_importlib_in_ancestors(root, root):
        return []

    by_name: dict[str, list[Path]] = {}
    for current, _, files in walk(root):
        if "__init__.py" in files or _has_importlib_in_ancestors(root, current):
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


def check_repo(
    root: Path,
    archetype: str = "auto",
    max_agents_lines: int = 250,
    skip_docs_rules: bool = False,
) -> tuple[str, list[Finding]]:
    resolved_archetype = detect_archetype(root) if archetype == "auto" else archetype
    findings: list[Finding] = []
    findings.extend(check_entrypoints(root, max_agents_lines))
    findings.extend(check_placeholders(root))
    findings.extend(check_docs_layout(root, skip_docs_rules=skip_docs_rules))
    findings.extend(check_pytest_basenames(root))
    return resolved_archetype, findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Check a repository against STD-0008 and STD-0009.")
    parser.add_argument("root", nargs="?", default=".", help="repository root (default: .)")
    parser.add_argument(
        "--archetype",
        default="auto",
        choices=("auto", "platform", "app", "dotfiles", "skills", "library"),
        help="repository archetype (default: auto)",
    )
    parser.add_argument(
        "--skip-docs-rules",
        action="store_true",
        help="check root entrypoints/placeholders/pytest only (for repositories without code-repo docs/)",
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

    archetype, findings = check_repo(
        root,
        archetype=args.archetype,
        max_agents_lines=args.max_agents_lines,
        skip_docs_rules=args.skip_docs_rules,
    )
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
