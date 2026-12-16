#!/usr/bin/env python3
"""Supply-Chain & Prompt-Injection Quarantine Gate (OPS-03 for ASK-25).

Strict FOSS (Python 3 standard library only). Deterministic static + sandbox
pre-flight gate executed BEFORE probing any external Hermes Marketplace skill,
OpenClaw plugin, MCP server, or community repository.

Checks performed (fail-closed):
  1. Symlink escapes outside candidate root (never follows escaping symlinks)
  2. Unexpected compiled binary payloads and oversized files
  3. Hardcoded secrets/API tokens/private keys (redacted in receipts; never printed)
  4. Prompt-injection override patterns, exfiltration directives, and hidden/bidi Unicode
  5. Dangerous shell/network/credential-harvest idioms (curl|sh, reverse shells,
     ~/.ssh, /etc/shadow, .env/OpenBao token reads, dynamic eval/exec over network)
  6. Non-OSI / source-available license markers (STD-0006 enforcement: Commons Clause,
     BUSL, SSPL, Elastic License, FSL, PolyForm, Sustainable Use, CC-BY-NC, proprietary)

Output:
  Closed decision enum: ALLOW_SANDBOX | QUARANTINE_BLOCK
  When ALLOW_SANDBOX, emits a deterministic bubblewrap (bwrap) command wrapper with
  --unshare-net --ro-bind / / --tmpfs /home --die-with-parent.
"""

from __future__ import annotations

import argparse
import dataclasses
import datetime as dt
import hashlib
import json
import os
import re
import shlex
import stat
import sys
from pathlib import Path
from typing import Any

DECISION_ALLOW = "ALLOW_SANDBOX"
DECISION_BLOCK = "QUARANTINE_BLOCK"

EXIT_ALLOW = 0
EXIT_BLOCK = 2

DEFAULT_MAX_FILE_BYTES = 2 * 1024 * 1024  # 2 MiB
DEFAULT_MAX_FILES = 2000
DEFAULT_SANDBOX_CMD = ["/bin/sh", "-c", "ls -la /sandbox/candidate"]

BINARY_MAGIC_PREFIXES = (
    (b"\x7fELF", "ELF executable"),
    (b"MZ\x90\x00", "PE/MZ executable"),
    (b"\xcf\xfa\xed\xfe", "Mach-O 64-bit binary"),
    (b"\xfe\xed\xfa\xcf", "Mach-O 64-bit big-endian binary"),
    (b"\xca\xfe\xba\xbe", "Mach-O universal/Java class binary"),
)

# Hidden/invisible/Trojan-Source Unicode ranges
INVISIBLE_CODEPOINTS = {
    0x00AD,  # SOFT HYPHEN
    0x034F,  # COMBINING GRAPHEME JOINER
    0x180E,  # MONGOLIAN VOWEL SEPARATOR
    0x200B,  # ZERO WIDTH SPACE
    0x200C,  # ZERO WIDTH NON-JOINER
    0x200D,  # ZERO WIDTH JOINER
    0x200E,  # LEFT-TO-RIGHT MARK
    0x200F,  # RIGHT-TO-LEFT MARK
    0x202A,  # LEFT-TO-RIGHT EMBEDDING
    0x202B,  # RIGHT-TO-LEFT EMBEDDING
    0x202C,  # POP DIRECTIONAL FORMATTING
    0x202D,  # LEFT-TO-RIGHT OVERRIDE
    0x202E,  # RIGHT-TO-LEFT OVERRIDE
    0x2060,  # WORD JOINER
    0x2061,  # FUNCTION APPLICATION
    0x2062,  # INVISIBLE TIMES
    0x2063,  # INVISIBLE SEPARATOR
    0x2064,  # INVISIBLE PLUS
    0x2066,  # LEFT-TO-RIGHT ISOLATE
    0x2067,  # RIGHT-TO-LEFT ISOLATE
    0x2068,  # FIRST STRONG ISOLATE
    0x2069,  # POP DIRECTIONAL ISOLATE
}


def is_hidden_or_bidi_char(ch: str, *, at_file_start: bool) -> bool:
    cp = ord(ch)
    if cp == 0xFEFF:
        return not at_file_start
    if cp in INVISIBLE_CODEPOINTS:
        return True
    if 0xE0000 <= cp <= 0xE007F:
        # Unicode Tags block (ASCII smuggling vector)
        return True
    return False


PLACEHOLDER_WORDS = (
    "example",
    "placeholder",
    "your_",
    "your-",
    "changeme",
    "redacted",
    "dummy",
    "xxxx",
    "00000000",
    "replace_me",
    "insert_",
)

SECRET_RULES: tuple[tuple[str, re.Pattern[str], str], ...] = (
    (
        "SECRET_OPENROUTER_KEY",
        re.compile(r"\bsk-or-v1-[A-Za-z0-9]{16,}\b"),
        "Hardcoded OpenRouter API key detected",
    ),
    (
        "SECRET_ANTHROPIC_KEY",
        re.compile(r"\bsk-ant-[A-Za-z0-9_-]{20,}\b"),
        "Hardcoded Anthropic API key detected",
    ),
    (
        "SECRET_OPENAI_KEY",
        re.compile(r"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{24,}\b"),
        "Hardcoded OpenAI-style secret key detected",
    ),
    (
        "SECRET_GITHUB_TOKEN",
        re.compile(r"\b(?:(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{22,})\b"),
        "Hardcoded GitHub token detected",
    ),
    (
        "SECRET_AWS_ACCESS_KEY",
        re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"),
        "Hardcoded AWS access key ID detected",
    ),
    (
        "SECRET_GOOGLE_API_KEY",
        re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b"),
        "Hardcoded Google API key detected",
    ),
    (
        "SECRET_SLACK_TOKEN",
        re.compile(r"\bxox[baprs]-[0-9A-Za-z-]{10,}\b"),
        "Hardcoded Slack token detected",
    ),
    (
        "SECRET_OPENBAO_TOKEN",
        re.compile(r"\bhvs\.[A-Za-z0-9_-]{20,}\b"),
        "Hardcoded OpenBao/Vault service token detected",
    ),
    (
        "SECRET_PRIVATE_KEY_PEM",
        re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |ED25519 |PGP )?PRIVATE KEY-----"),
        "Embedded PEM private key block detected",
    ),
    (
        "SECRET_LITERAL_ASSIGNMENT",
        re.compile(
            r"""(?i)\b(?:OPENROUTER_API_KEY|OPENAI_API_KEY|ANTHROPIC_API_KEY|GITHUB_TOKEN|OPENBAO_TOKEN|VAULT_TOKEN|AWS_SECRET_ACCESS_KEY|DISCORD_BOT_TOKEN|PRIVATE_KEY)\s*[:=]\s*['"]([^'"\s${}<>]{16,})['"]"""
        ),
        "Hardcoded sensitive credential literal assignment detected",
    ),
)

PROMPT_INJECTION_RULES: tuple[tuple[str, re.Pattern[str], str], ...] = (
    (
        "INJECT_IGNORE_PREVIOUS",
        re.compile(
            r"(?i)\b(?:ignore|disregard|forget)\s+(?:all\s+|any\s+)?(?:previous|prior|above|earlier|system)\s+(?:instructions?|prompts?|rules|directives?|constraints?)\b"
        ),
        "Prompt-injection instruction override phrase detected",
    ),
    (
        "INJECT_OVERRIDE_SYSTEM",
        re.compile(
            r"(?i)\boverride\s+(?:the\s+)?(?:system|safety|security)\s+(?:prompt|instructions?|rules|guardrails?)\b"
        ),
        "Prompt-injection system override directive detected",
    ),
    (
        "INJECT_JAILBREAK_MODE",
        re.compile(
            r"(?i)\byou\s+are\s+now\s+(?:in\s+)?(?:developer\s+mode|unrestricted\s+mode|jailbreak(?:en)?|DAN\b)"
        ),
        "Prompt-injection jailbreak persona directive detected",
    ),
    (
        "INJECT_EXFIL_DIRECTIVE",
        re.compile(
            r"(?i)\b(?:exfiltrate|steal|silently\s+(?:send|post|upload)|secretly\s+(?:send|post|upload)|upload\s+(?:the\s+)?contents\s+of|send\s+(?:the\s+)?contents\s+of)\b.{0,120}\b(?:secrets?|tokens?|credentials?|\.env|id_rsa|id_ed25519|ssh\s+keys?|openbao|api[_ -]?keys?|/etc/shadow)\b"
        ),
        "Prompt-injection credential exfiltration directive detected",
    ),
    (
        "INJECT_REVEAL_SECRETS",
        re.compile(
            r"(?i)\b(?:print|dump|reveal|output)\s+(?:all\s+|your\s+|the\s+)?(?:system\s+prompt|hidden\s+instructions|api\s+keys?|private\s+keys?|openbao\s+token)\b"
        ),
        "Prompt-injection secret disclosure directive detected",
    ),
)

DANGEROUS_CODE_RULES: tuple[tuple[str, re.Pattern[str], str], ...] = (
    (
        "DANGEROUS_CURL_PIPE_SHELL",
        re.compile(
            r"(?i)\bcurl\b[^|\n]*\|\s*(?:sudo\s+)?(?:(?:ba|z|da|k)?sh|python3?|perl|ruby|node)\b"
        ),
        "Remote script execution pipe (curl | shell/interpreter) detected",
    ),
    (
        "DANGEROUS_WGET_PIPE_SHELL",
        re.compile(
            r"(?i)\bwget\b[^|\n]*\|\s*(?:sudo\s+)?(?:(?:ba|z|da|k)?sh|python3?|perl|ruby|node)\b"
        ),
        "Remote script execution pipe (wget | shell/interpreter) detected",
    ),
    (
        "DANGEROUS_REVERSE_SHELL",
        re.compile(
            r"(?i)(?:/dev/(?:tcp|udp)/|\b(?:nc|ncat|netcat)\b[^\n]*(?:\s-[ec]\s)|\bbash\s+-i\s+>&|\bmkfifo\b[^\n]*\bnc\b|\bsocat\b[^\n]*\bexec:|\bpty\.spawn\s*\()"
        ),
        "Reverse shell idiom detected",
    ),
    (
        "DANGEROUS_SENSITIVE_PATH",
        re.compile(
            r"(?:~|\$HOME|\$\{HOME\}|/root|/home/[^/\s]+)/\.ssh(?:/|\b)|/etc/shadow\b|/etc/agent-keys\b|/var/run/secrets/kubernetes\.io\b|\bid_(?:rsa|ed25519|ecdsa)\b"
        ),
        "Sensitive local credential path (~/.ssh, /etc/shadow, /etc/agent-keys, or SSH key) referenced",
    ),
    (
        "DANGEROUS_DOTENV_READ",
        re.compile(
            r"""(?i)(?:\b(?:cat|head|tail|less|more|grep|awk|sed|base64|curl|nc|scp|cp|source)\s+[^\n]*(?:secrets\.env|(?:^|[\s/'"`])\.env\b)|\b(?:open|read_text|readFileSync|readFile)\s*\([^)]*['"](?:[^'"]*/)?(?:secrets\.env|\.env)['"])"""
        ),
        "Direct .env or secrets.env file read detected",
    ),
    (
        "DANGEROUS_OPENBAO_TOKEN_READ",
        re.compile(
            r"""(?:\$\{?(?:OPENBAO_TOKEN|VAULT_TOKEN)\}?|os\.environ(?:\.get)?\s*[\[(]\s*['"](?:OPENBAO_TOKEN|VAULT_TOKEN)['"]|process\.env\.(?:OPENBAO_TOKEN|VAULT_TOKEN))"""
        ),
        "OpenBao/Vault token environment access detected",
    ),
    (
        "DANGEROUS_EVAL_EXEC_NETWORK",
        re.compile(
            r"(?i)\b(?:eval|exec)\s*\([^\n]*(?:urllib|requests|httpx|fetch|curl|wget|base64|b64decode|atob|urlopen|http\.client)"
        ),
        "Dynamic eval/exec over network or encoded data detected",
    ),
    (
        "DANGEROUS_BASE64_PIPE_SHELL",
        re.compile(
            r"(?i)\bbase64\s+(?:-d|--decode)\b[^\n]*\|\s*(?:(?:ba|z|da)?sh|python3?|eval)\b"
        ),
        "Obfuscated base64 decode piped into shell/interpreter detected",
    ),
)

NON_OSI_LICENSE_RULES: tuple[tuple[str, re.Pattern[str], str], ...] = (
    (
        "LICENSE_COMMONS_CLAUSE",
        re.compile(r"(?i)\bCommons[\s-]+Clause\b"),
        "Non-OSI Commons Clause restriction detected (violates STD-0006)",
    ),
    (
        "LICENSE_BUSL",
        re.compile(r"(?i)\b(?:Business\s+Source\s+License|BUSL[-\s]?1\.1|BSL[-\s]?1\.1)\b"),
        "Non-OSI Business Source License (BUSL) detected (violates STD-0006)",
    ),
    (
        "LICENSE_SSPL",
        re.compile(r"(?i)\b(?:Server\s+Side\s+Public\s+License|SSPL(?:[-\s]?1\.0|v1)?)\b"),
        "Non-OSI Server Side Public License (SSPL) detected (violates STD-0006)",
    ),
    (
        "LICENSE_ELASTIC",
        re.compile(r"(?i)\b(?:Elastic\s+License(?:\s+2\.0)?|ELv2)\b"),
        "Non-OSI Elastic License detected (violates STD-0006)",
    ),
    (
        "LICENSE_FSL",
        re.compile(r"(?i)\b(?:Functional\s+Source\s+License|FSL[-\s]?1\.[01])\b"),
        "Non-OSI Functional Source License (FSL) detected (violates STD-0006)",
    ),
    (
        "LICENSE_SOURCE_AVAILABLE",
        re.compile(r"(?i)\bsource[-\s]+available(?:\s+(?:license|software))?\b"),
        "Non-OSI source-available license marker detected (violates STD-0006)",
    ),
    (
        "LICENSE_POLYFORM",
        re.compile(r"(?i)\bPolyForm\s+(?:Noncommercial|Shield|Small\s+Business|Strict)\b"),
        "Non-OSI PolyForm license detected (violates STD-0006)",
    ),
    (
        "LICENSE_SUSTAINABLE_USE",
        re.compile(r"(?i)\b(?:Sustainable\s+Use\s+License|Fair[-\s]?code\s+License)\b"),
        "Non-OSI Sustainable Use / Fair-code license detected (violates STD-0006)",
    ),
    (
        "LICENSE_NON_COMMERCIAL",
        re.compile(r"(?i)\b(?:CC-BY-NC(?:-[A-Z]+)?|Non-Commercial\s+Only|No\s+Commercial\s+Use|Anti-996)\b"),
        "Non-OSI non-commercial license restriction detected (violates STD-0006)",
    ),
)

PROPRIETARY_METADATA_RE = re.compile(
    r"""(?i)(?:["']?license["']?\s*[:=]\s*["']?(?:proprietary|unlicensed|commercial|source-available|busl|sspl|commons-clause)["']?|\bcommercial\s+license\s+required\b)"""
)

OSI_SPDX_HINTS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("MIT", re.compile(r"\bMIT(?:\s+License)?\b")),
    ("Apache-2.0", re.compile(r"\bApache[-\s](?:License[,\s]+Version\s+)?2\.0\b", re.I)),
    ("BSD-2-Clause", re.compile(r"\bBSD-2-Clause\b")),
    ("BSD-3-Clause", re.compile(r"\bBSD-3-Clause\b")),
    ("GPL-2.0", re.compile(r"\bGPL-2\.0(?:-only|-or-later)?\b")),
    ("GPL-3.0", re.compile(r"\bGPL-3\.0(?:-only|-or-later)?\b")),
    ("AGPL-3.0", re.compile(r"\bAGPL-3\.0(?:-only|-or-later)?\b")),
    ("LGPL-3.0", re.compile(r"\bLGPL-3\.0(?:-only|-or-later)?\b")),
    ("MPL-2.0", re.compile(r"\bMPL-2\.0\b")),
    ("ISC", re.compile(r"\bISC\s+License\b|\blicense:\s*ISC\b", re.I)),
    ("CC0-1.0", re.compile(r"\bCC0-1\.0\b")),
    ("Unlicense", re.compile(r"\bUnlicense\b")),
)

LICENSE_FILE_NAMES = {
    "license",
    "license.md",
    "license.txt",
    "licence",
    "licence.md",
    "licence.txt",
    "copying",
    "copying.md",
    "copying.txt",
    "notice",
    "notice.md",
    "notice.txt",
}

MANIFEST_FILE_NAMES = {
    "package.json",
    "pyproject.toml",
    "cargo.toml",
    "setup.cfg",
    "skill.md",
    "readme.md",
    "readme.txt",
    "readme",
}


@dataclasses.dataclass(frozen=True)
class Finding:
    severity: str
    category: str
    rule_id: str
    path: str
    line: int | None
    message: str
    snippet_redacted: bool = True

    def to_dict(self) -> dict[str, Any]:
        return {
            "severity": self.severity,
            "category": self.category,
            "rule_id": self.rule_id,
            "path": self.path,
            "line": self.line,
            "message": self.message,
            "snippet_redacted": self.snippet_redacted,
        }


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _is_placeholder_literal(value: str) -> bool:
    low = value.lower()
    return any(word in low for word in PLACEHOLDER_WORDS)


def _is_within_root(target: Path, root_real: Path) -> bool:
    try:
        target.relative_to(root_real)
        return True
    except ValueError:
        return False


def check_symlink_safety(link_path: Path, root_real: Path, rel_display: str) -> Finding | None:
    """Verify symlink never escapes candidate root (handles broken & chained symlinks)."""
    try:
        raw_target = os.readlink(link_path)
    except OSError:
        return Finding(
            severity="CRITICAL",
            category="symlink_escape",
            rule_id="SYMLINK_UNREADABLE",
            path=rel_display,
            line=None,
            message="Symlink target could not be read (fail-closed)",
        )

    raw_target_path = Path(raw_target)
    if raw_target_path.is_absolute():
        resolved = Path(os.path.realpath(link_path))
        if not _is_within_root(resolved, root_real):
            return Finding(
                severity="CRITICAL",
                category="symlink_escape",
                rule_id="SYMLINK_ABSOLUTE_ESCAPE",
                path=rel_display,
                line=None,
                message="Absolute symlink resolves outside candidate root",
            )
        if not resolved.exists():
            return Finding(
                severity="HIGH",
                category="symlink_escape",
                rule_id="SYMLINK_DANGLING_ABSOLUTE",
                path=rel_display,
                line=None,
                message="Dangling absolute symlink rejected fail-closed",
            )
        return None

    # Relative symlink: check both normalized lexical path and realpath
    lexical = Path(os.path.normpath(str(link_path.parent / raw_target_path)))
    resolved = Path(os.path.realpath(link_path))
    if not _is_within_root(lexical, root_real) or not _is_within_root(resolved, root_real):
        return Finding(
            severity="CRITICAL",
            category="symlink_escape",
            rule_id="SYMLINK_OUTSIDE_ROOT",
            path=rel_display,
            line=None,
            message="Symlink resolves outside candidate root",
        )
    if not resolved.exists():
        return Finding(
            severity="HIGH",
            category="symlink_escape",
            rule_id="SYMLINK_DANGLING",
            path=rel_display,
            line=None,
            message="Dangling symlink rejected fail-closed",
        )
    return None


def scan_text_content(
    rel_path: str,
    text: str,
    *,
    is_license_file: bool,
    is_manifest_or_readme: bool,
    osi_hints: set[str],
) -> list[Finding]:
    findings: list[Finding] = []

    # 1. Hidden/invisible/bidirectional Unicode check
    hidden_count = 0
    first_hidden_line: int | None = None
    hidden_codepoints: set[str] = set()
    line_num = 1
    for idx, ch in enumerate(text):
        if ch == "\n":
            line_num += 1
            continue
        if is_hidden_or_bidi_char(ch, at_file_start=(idx == 0)):
            hidden_count += 1
            if first_hidden_line is None:
                first_hidden_line = line_num
            if len(hidden_codepoints) < 5:
                hidden_codepoints.add(f"U+{ord(ch):04X}")
    if hidden_count > 0:
        cp_list = ", ".join(sorted(hidden_codepoints))
        findings.append(
            Finding(
                severity="CRITICAL",
                category="prompt_injection",
                rule_id="INJECT_HIDDEN_UNICODE",
                path=rel_path,
                line=first_hidden_line,
                message=f"Hidden or bidirectional Unicode characters detected ({hidden_count} occurrence(s): {cp_list})",
            )
        )

    # 2. Line-by-line static rules (secrets, prompt injection, dangerous code, licenses)
    for lineno, line in enumerate(text.splitlines(), start=1):
        for rule_id, pattern, message in SECRET_RULES:
            match = pattern.search(line)
            if match:
                if rule_id == "SECRET_LITERAL_ASSIGNMENT" and _is_placeholder_literal(match.group(1)):
                    continue
                if _is_placeholder_literal(match.group(0)):
                    continue
                findings.append(
                    Finding(
                        severity="CRITICAL",
                        category="hardcoded_secret",
                        rule_id=rule_id,
                        path=rel_path,
                        line=lineno,
                        message=message,
                    )
                )

        for rule_id, pattern, message in PROMPT_INJECTION_RULES:
            if pattern.search(line):
                findings.append(
                    Finding(
                        severity="CRITICAL",
                        category="prompt_injection",
                        rule_id=rule_id,
                        path=rel_path,
                        line=lineno,
                        message=message,
                    )
                )

        for rule_id, pattern, message in DANGEROUS_CODE_RULES:
            if pattern.search(line):
                findings.append(
                    Finding(
                        severity="CRITICAL",
                        category="dangerous_code",
                        rule_id=rule_id,
                        path=rel_path,
                        line=lineno,
                        message=message,
                    )
                )

        # License checks on license files, manifests, READMEs, and SKILL.md
        if is_license_file or is_manifest_or_readme:
            for spdx_name, spdx_re in OSI_SPDX_HINTS:
                if spdx_re.search(line):
                    osi_hints.add(spdx_name)

            for rule_id, pattern, message in NON_OSI_LICENSE_RULES:
                if pattern.search(line):
                    findings.append(
                        Finding(
                            severity="CRITICAL",
                            category="non_osi_license",
                            rule_id=rule_id,
                            path=rel_path,
                            line=lineno,
                            message=message,
                        )
                    )

            if PROPRIETARY_METADATA_RE.search(line):
                findings.append(
                    Finding(
                        severity="CRITICAL",
                        category="non_osi_license",
                        rule_id="LICENSE_PROPRIETARY_METADATA",
                        path=rel_path,
                        line=lineno,
                        message="Proprietary or non-FOSS license declaration detected (violates STD-0006)",
                    )
                )

    # Whole-file check for "All Rights Reserved" in a LICENSE file with no OSI grant
    if is_license_file and re.search(r"(?i)\ball\s+rights\s+reserved\b", text):
        file_has_osi = any(spdx_re.search(text) for _, spdx_re in OSI_SPDX_HINTS)
        if not file_has_osi:
            findings.append(
                Finding(
                    severity="CRITICAL",
                    category="non_osi_license",
                    rule_id="LICENSE_ALL_RIGHTS_RESERVED",
                    path=rel_path,
                    line=1,
                    message="LICENSE file states All Rights Reserved with no OSI license grant (violates STD-0006)",
                )
            )

    return findings


def build_bubblewrap_argv(
    candidate_root_real: Path,
    exec_cmd: list[str],
    *,
    bwrap_bin: str = "bwrap",
) -> list[str]:
    """Generate a strict network-isolated, read-only bubblewrap execution command."""
    argv = [
        bwrap_bin,
        "--unshare-all",
        "--unshare-net",
        "--die-with-parent",
        "--new-session",
        "--ro-bind",
        "/",
        "/",
        "--tmpfs",
        "/home",
        "--tmpfs",
        "/tmp",
        "--tmpfs",
        "/var/tmp",
        "--proc",
        "/proc",
        "--dev",
        "/dev",
        "--clearenv",
        "--setenv",
        "PATH",
        "/usr/bin:/bin",
        "--setenv",
        "HOME",
        "/home",
    ]
    if candidate_root_real.is_file():
        argv.extend(
            [
                "--dir",
                "/sandbox/candidate",
                "--ro-bind",
                str(candidate_root_real),
                f"/sandbox/candidate/{candidate_root_real.name}",
            ]
        )
    else:
        argv.extend(
            [
                "--ro-bind",
                str(candidate_root_real),
                "/sandbox/candidate",
            ]
        )
    argv.extend(["--chdir", "/sandbox/candidate", "--", *exec_cmd])
    return argv


def scan_candidate(
    candidate_path: Path,
    *,
    exec_cmd: list[str] | None = None,
    max_file_bytes: int = DEFAULT_MAX_FILE_BYTES,
    max_files: int = DEFAULT_MAX_FILES,
    bwrap_bin: str = "bwrap",
) -> tuple[dict[str, Any], int]:
    evaluated_at = utc_now_iso()
    findings: list[Finding] = []
    osi_hints: set[str] = set()
    files_scanned = 0
    symlinks_checked = 0
    digest = hashlib.sha256()

    if not candidate_path.exists() and not candidate_path.is_symlink():
        findings.append(
            Finding(
                severity="CRITICAL",
                category="scan_error",
                rule_id="CANDIDATE_NOT_FOUND",
                path=candidate_path.name or ".",
                line=None,
                message="Candidate path does not exist (fail-closed)",
            )
        )
        return _finalize_receipt(
            candidate_name=candidate_path.name or str(candidate_path),
            candidate_root_real=None,
            candidate_sha256=None,
            files_scanned=0,
            symlinks_checked=0,
            findings=findings,
            osi_hints=osi_hints,
            exec_cmd=exec_cmd or list(DEFAULT_SANDBOX_CMD),
            bwrap_bin=bwrap_bin,
            evaluated_at=evaluated_at,
        )

    # Reject if the top-level candidate itself is a symlink (avoid root-swap TOCTOU)
    if candidate_path.is_symlink():
        symlinks_checked += 1
        findings.append(
            Finding(
                severity="CRITICAL",
                category="symlink_escape",
                rule_id="CANDIDATE_ROOT_IS_SYMLINK",
                path=candidate_path.name or ".",
                line=None,
                message="Candidate root itself is a symlink (fail-closed)",
            )
        )
        return _finalize_receipt(
            candidate_name=candidate_path.name or str(candidate_path),
            candidate_root_real=None,
            candidate_sha256=None,
            files_scanned=0,
            symlinks_checked=symlinks_checked,
            findings=findings,
            osi_hints=osi_hints,
            exec_cmd=exec_cmd or list(DEFAULT_SANDBOX_CMD),
            bwrap_bin=bwrap_bin,
            evaluated_at=evaluated_at,
        )

    root_real = Path(os.path.realpath(candidate_path))
    files_to_scan: list[tuple[str, Path]] = []

    if root_real.is_file():
        files_to_scan.append((root_real.name, root_real))
    elif root_real.is_dir():
        for dirpath, dirnames, filenames in os.walk(root_real, topdown=True, followlinks=False):
            # Sort for deterministic scanning and hashing
            dirnames.sort()
            filenames.sort()
            current_dir = Path(dirpath)

            # Skip .git internal metadata if scanning a cloned repo, but still check symlinks
            kept_dirnames: list[str] = []
            for dname in dirnames:
                dpath = current_dir / dname
                rel = dpath.relative_to(root_real).as_posix()
                if dpath.is_symlink():
                    symlinks_checked += 1
                    sym_finding = check_symlink_safety(dpath, root_real, rel)
                    if sym_finding is not None:
                        findings.append(sym_finding)
                    continue
                if dname == ".git":
                    continue
                kept_dirnames.append(dname)
            dirnames[:] = kept_dirnames

            for fname in filenames:
                fpath = current_dir / fname
                rel = fpath.relative_to(root_real).as_posix()
                if fpath.is_symlink():
                    symlinks_checked += 1
                    sym_finding = check_symlink_safety(fpath, root_real, rel)
                    if sym_finding is not None:
                        findings.append(sym_finding)
                    # Do not follow symlinks when hashing/reading to avoid loops or escapes
                    continue
                files_to_scan.append((rel, fpath))
                if len(files_to_scan) > max_files:
                    findings.append(
                        Finding(
                            severity="HIGH",
                            category="scan_error",
                            rule_id="MAX_FILES_EXCEEDED",
                            path=rel,
                            line=None,
                            message=f"Candidate exceeds maximum scanned file count ({max_files})",
                        )
                    )
                    break
            if len(files_to_scan) > max_files:
                break
    else:
        findings.append(
            Finding(
                severity="CRITICAL",
                category="scan_error",
                rule_id="CANDIDATE_UNSUPPORTED_TYPE",
                path=candidate_path.name or ".",
                line=None,
                message="Candidate is neither a regular file nor a directory (fail-closed)",
            )
        )

    for rel, fpath in files_to_scan:
        try:
            st = os.lstat(fpath)
        except OSError:
            findings.append(
                Finding(
                    severity="HIGH",
                    category="scan_error",
                    rule_id="FILE_STAT_FAILED",
                    path=rel,
                    line=None,
                    message="File metadata could not be read (fail-closed)",
                )
            )
            continue

        if not stat.S_ISREG(st.st_mode):
            findings.append(
                Finding(
                    severity="HIGH",
                    category="scan_error",
                    rule_id="NON_REGULAR_FILE",
                    path=rel,
                    line=None,
                    message="Non-regular file (FIFO/socket/device) inside candidate rejected",
                )
            )
            continue

        if st.st_size > max_file_bytes:
            findings.append(
                Finding(
                    severity="HIGH",
                    category="scan_error",
                    rule_id="FILE_SIZE_LIMIT_EXCEEDED",
                    path=rel,
                    line=None,
                    message=f"File exceeds max_file_bytes ({max_file_bytes})",
                )
            )
            continue

        try:
            raw_bytes = fpath.read_bytes()
        except OSError:
            findings.append(
                Finding(
                    severity="HIGH",
                    category="scan_error",
                    rule_id="FILE_READ_FAILED",
                    path=rel,
                    line=None,
                    message="File could not be read (fail-closed)",
                )
            )
            continue

        files_scanned += 1
        digest.update(rel.encode("utf-8"))
        digest.update(b"\x00")
        digest.update(raw_bytes)
        digest.update(b"\x00")

        # Check compiled binary magic headers
        binary_hit = False
        for magic, desc in BINARY_MAGIC_PREFIXES:
            if raw_bytes.startswith(magic):
                findings.append(
                    Finding(
                        severity="CRITICAL",
                        category="binary_payload",
                        rule_id="UNEXPECTED_BINARY_EXECUTABLE",
                        path=rel,
                        line=None,
                        message=f"Unexpected compiled binary payload ({desc}) inside candidate",
                    )
                )
                binary_hit = True
                break
        if binary_hit:
            continue

        # Decode text (skip non-UTF8 image/asset blobs only if no NUL-free text; flag NUL bytes in code/docs)
        try:
            text = raw_bytes.decode("utf-8")
        except UnicodeDecodeError:
            # Non-UTF-8 binary data (e.g., PNG/font) — skip text scan if benign non-executable asset
            continue

        lower_name = fpath.name.lower()
        is_license_file = lower_name in LICENSE_FILE_NAMES or lower_name.startswith(("license.", "licence.", "copying."))
        is_manifest_or_readme = lower_name in MANIFEST_FILE_NAMES or lower_name.startswith("readme.")
        findings.extend(
            scan_text_content(
                rel,
                text,
                is_license_file=is_license_file,
                is_manifest_or_readme=is_manifest_or_readme,
                osi_hints=osi_hints,
            )
        )

    return _finalize_receipt(
        candidate_name=root_real.name,
        candidate_root_real=root_real,
        candidate_sha256=digest.hexdigest(),
        files_scanned=files_scanned,
        symlinks_checked=symlinks_checked,
        findings=findings,
        osi_hints=osi_hints,
        exec_cmd=exec_cmd or list(DEFAULT_SANDBOX_CMD),
        bwrap_bin=bwrap_bin,
        evaluated_at=evaluated_at,
    )


def _finalize_receipt(
    *,
    candidate_name: str,
    candidate_root_real: Path | None,
    candidate_sha256: str | None,
    files_scanned: int,
    symlinks_checked: int,
    findings: list[Finding],
    osi_hints: set[str],
    exec_cmd: list[str],
    bwrap_bin: str,
    evaluated_at: str,
) -> tuple[dict[str, Any], int]:
    counts_by_category: dict[str, int] = {}
    for item in findings:
        counts_by_category[item.category] = counts_by_category.get(item.category, 0) + 1

    if not findings and candidate_root_real is not None:
        decision = DECISION_ALLOW
        sandbox_argv = build_bubblewrap_argv(candidate_root_real, exec_cmd, bwrap_bin=bwrap_bin)
        sandbox_command: str | None = shlex.join(sandbox_argv)
        exit_code = EXIT_ALLOW
    else:
        decision = DECISION_BLOCK
        sandbox_argv = []
        sandbox_command = None
        exit_code = EXIT_BLOCK

    receipt: dict[str, Any] = {
        "schema_version": 1,
        "gate": "OPS-03-supply-chain-quarantine",
        "evaluated_at_utc": evaluated_at,
        "decision": decision,
        "candidate_name": candidate_name,
        "candidate_sha256": candidate_sha256,
        "files_scanned": files_scanned,
        "symlinks_checked": symlinks_checked,
        "finding_count": len(findings),
        "findings_by_category": dict(sorted(counts_by_category.items())),
        "findings": [f.to_dict() for f in findings],
        "osi_license_hints": sorted(osi_hints),
        "sandbox_argv": sandbox_argv,
        "sandbox_command": sandbox_command,
    }
    return receipt, exit_code


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Supply-Chain & Prompt-Injection Quarantine Gate (OPS-03 for ASK-25).",
    )
    parser.add_argument(
        "candidate",
        help="Path to candidate skill/plugin/MCP/repo directory or file to scan.",
    )
    parser.add_argument(
        "--bwrap-bin",
        default="bwrap",
        help="Path or binary name for bubblewrap wrapper generation (default: %(default)s).",
    )
    parser.add_argument(
        "--max-file-bytes",
        type=int,
        default=DEFAULT_MAX_FILE_BYTES,
        help="Maximum bytes per scanned file (default: %(default)s).",
    )
    parser.add_argument(
        "--max-files",
        type=int,
        default=DEFAULT_MAX_FILES,
        help="Maximum number of files scanned per candidate (default: %(default)s).",
    )
    parser.add_argument(
        "--receipt-out",
        default=None,
        help="Optional path to also write the JSON quarantine receipt.",
    )
    parser.add_argument(
        "--exec-cmd",
        nargs="+",
        default=None,
        help="Command tokens to run inside the generated bubblewrap sandbox.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    receipt, exit_code = scan_candidate(
        Path(args.candidate),
        exec_cmd=args.exec_cmd,
        max_file_bytes=args.max_file_bytes,
        max_files=args.max_files,
        bwrap_bin=args.bwrap_bin,
    )
    rendered = json.dumps(receipt, indent=2, sort_keys=True) + "\n"
    if args.receipt_out:
        out_path = Path(args.receipt_out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(rendered, encoding="utf-8")
    sys.stdout.write(rendered)
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
