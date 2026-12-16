#!/usr/bin/env python3
"""ASK-25 Grounded Capability Registry & Rapid Sandboxed Probe Engine (VPS Runtime).

Pure-stdlib, strict-FOSS (STD-0006) CLI implementing the Central Hub grounded
capability contract without requiring any developer workstation:
  - Deterministic grounded lookup (`FOUND`, `REJECT_STD0006`, `QUARANTINE_BLOCK`,
    or honest `NOT_TESTED` abstention with zero fabrication).
  - Live GitHub candidate probing via stdlib HTTPS (`https://api.github.com`)
    confined by a strict redirect handler with full decoded LICENSE STD-0006
    scanning, split `model_licenses/*` auditing, static supply-chain checks,
    and fail-closed OPS-03 quarantine verification.
  - Deterministic 10-case confidence & abstention calibration (`calibrate`).
  - Compact Markdown index rendering (`index`) for read-only skill references
    inside bubblewrap-isolated agent sandboxes (`HERMES_HOME_ENTRIES=0`).
"""
from __future__ import annotations

import argparse
import base64
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Set, Tuple

SCHEMA_VERSION = "ask25-capability-registry/v1"

PRIMITIVE_FAMILIES: Tuple[str, ...] = (
    "knowledge",
    "memory",
    "mcps",
    "skills",
    "tools",
    "hooks",
    "guardrails",
    "models",
    "harnesses",
    "graphs",
    "loops",
)

# Strict OSI-approved SPDX identifiers accepted by STD-0006.
STRICT_OSI_SPDX: Set[str] = {
    "MIT",
    "Apache-2.0",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "ISC",
    "MPL-2.0",
    "GPL-2.0",
    "GPL-2.0-only",
    "GPL-2.0-or-later",
    "GPL-3.0",
    "GPL-3.0-only",
    "GPL-3.0-or-later",
    "LGPL-2.1",
    "LGPL-2.1-only",
    "LGPL-2.1-or-later",
    "LGPL-3.0",
    "LGPL-3.0-only",
    "LGPL-3.0-or-later",
    "AGPL-3.0",
    "AGPL-3.0-only",
    "AGPL-3.0-or-later",
    "Unlicense",
    "0BSD",
    "CC0-1.0",
    "Zlib",
    "EUPL-1.2",
    "PostgreSQL",
}

# Source-available / non-OSI license restriction markers scanned in raw LICENSE text.
NON_OSI_LICENSE_PATTERNS: Tuple[Tuple[str, re.Pattern[str]], ...] = (
    ("Commons Clause", re.compile(r"commons\s+clause", re.IGNORECASE)),
    ("Business Source License (BSL)", re.compile(r"business\s+source\s+license", re.IGNORECASE)),
    ("Server Side Public License (SSPL)", re.compile(r"server\s+side\s+public\s+license", re.IGNORECASE)),
    ("Elastic License (ELv2)", re.compile(r"elastic\s+license", re.IGNORECASE)),
    ("Functional Source License (FSL)", re.compile(r"functional\s+source\s+license", re.IGNORECASE)),
    ("Source-Available Restriction", re.compile(r"source[- ]available\s+license", re.IGNORECASE)),
    (
        "Non-Commercial / No-Sell Restriction",
        re.compile(
            r"(strictly\s+for\s+non[- ]commercial|does\s+not\s+grant\s+you\s+the\s+right\s+to\s+sell|"
            r"may\s+not\s+be\s+used\s+for\s+commercial|commercial\s+use\s+is\s+prohibited|"
            r"non[- ]commercial\s+license|non[- ]commercial\s+and\s+non[- ]production\s+use)",
            re.IGNORECASE,
        ),
    ),
    (
        "Hosted/Managed Service Restriction",
        re.compile(
            r"(hosted\s+service\s+restriction|may\s+not\s+use\s+this\s+software[\s\S]{0,140}(?:hosted|managed|embedded|saas))",
            re.IGNORECASE,
        ),
    ),
    (
        "Additional Terms Override",
        re.compile(
            r"(additional\s+terms\s+take\s+precedence|without\s+the\s+licensor'?s\s+explicit\s+prior\s+written\s+authorization)",
            re.IGNORECASE,
        ),
    ),
)

# Static supply-chain warning checks on README / root contents (OPS-03 aligned).
SUPPLY_CHAIN_PATTERNS: Tuple[Tuple[str, re.Pattern[str]], ...] = (
    (
        "remote_pipe_to_shell",
        re.compile(r"(curl|wget)\s+[^\n|]{0,200}\|\s*(sudo\s+)?(ba|z|da)?sh\b", re.IGNORECASE),
    ),
    (
        "base64_shell_exec",
        re.compile(r"base64\s+(-d|--decode)\s*\|\s*(sudo\s+)?(ba|z|da)?sh\b", re.IGNORECASE),
    ),
    (
        "eval_remote_download",
        re.compile(r"eval\s+[\"\']?\$\(\s*(curl|wget)\b", re.IGNORECASE),
    ),
)

DEFAULT_REGISTRY_PATH = Path(
    os.environ.get(
        "CAPABILITY_REGISTRY_PATH",
        "/srv/capability-registry/capability_registry.json",
    )
)
DEFAULT_OPS03_QUARANTINE_SCRIPT = Path(
    os.environ.get(
        "OPS03_QUARANTINE_SCRIPT",
        "/usr/local/bin/skill-supply-chain-quarantine.py",
    )
)

# Stopwords and generic domain/question words stripped when isolating query subject tokens.
QUERY_STOPWORDS: Set[str] = {
    "a", "an", "and", "are", "as", "at", "be", "been", "by", "can", "central",
    "did", "do", "does", "for", "from", "get", "has", "have", "how", "hub",
    "i", "in", "into", "is", "it", "its", "live", "many", "measured", "metric",
    "metrics", "my", "of", "on", "or", "our", "proof", "proved", "proven",
    "receipt", "require", "requires", "run", "running", "score", "scores",
    "show", "status", "test", "tested", "that", "the", "their", "this", "to",
    "use", "used", "using", "verified", "verify", "was", "we", "what", "which",
    "who", "why", "with", "won", "work", "works",
    # Generic measurement/attribute nouns
    "accuracy", "benchmark", "benchmarked", "capability", "client", "cost",
    "decode", "edges", "entities", "eval", "evaluation", "family", "fast",
    "foss", "framework", "id", "latency", "license", "mcp", "model", "oauth",
    "p50", "performance", "primary", "primitive", "recall", "reranker", "router",
    "runner", "server", "speed", "stack", "static", "strict", "system",
    "throughput", "tool", "tps", "wer",
}

# Generic environment/host qualifiers that must NOT satisfy a query on their own
# when the actual subject identifier is unmatched.
HOST_CONTEXT_TOKENS: Set[str] = {
    "c1", "rtx", "3060", "rtx3060", "vps", "local", "colab", "gcp",
    "openrouter", "keycloak", "discord", "agentic", "backbone", "graph",
    "memory",
}

_SHORT_HOST_RE = re.compile(r"^(?:[a-z]{4,10}\d{2}|node-\d+)$")


def _is_host_context_token(tok: str, extra_host_tokens: Optional[Set[str]] = None) -> bool:
    if tok in HOST_CONTEXT_TOKENS:
        return True
    if extra_host_tokens and tok in extra_host_tokens:
        return True
    return bool(_SHORT_HOST_RE.fullmatch(tok))


def utc_now_iso() -> str:
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def canonical_sha256(obj: Any) -> str:
    encoded = json.dumps(obj, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def _read_json(path: Path) -> Dict[str, Any]:
    with path.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        raise ValueError(f"Registry JSON at {path} must be an object")
    return data


def load_registry(path: Path = DEFAULT_REGISTRY_PATH) -> Dict[str, Any]:
    """Load grounded capability registry fail-closed (never fabricates if missing)."""
    resolved = Path(path)
    if not resolved.is_file():
        raise FileNotFoundError(
            f"Grounded capability registry not found at {resolved}. "
            "Sync capability_registry.json or pass --registry / CAPABILITY_REGISTRY_PATH."
        )
    data = _read_json(resolved)
    if not isinstance(data.get("capabilities"), list):
        raise ValueError(f"Registry at {resolved} is missing a 'capabilities' list")
    return data


def save_registry(registry: Dict[str, Any], path: Path = DEFAULT_REGISTRY_PATH) -> Dict[str, Any]:
    registry["covered_families"] = sorted({c["family"] for c in registry.get("capabilities", [])})
    registry["coverage_count"] = len(registry["covered_families"])
    registry["updated_at_utc"] = utc_now_iso()
    body = {k: v for k, v in registry.items() if k != "registry_sha256"}
    registry["registry_sha256"] = canonical_sha256(body)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    with tmp.open("w", encoding="utf-8") as fh:
        json.dump(registry, fh, indent=2, sort_keys=False)
        fh.write("\n")
    os.replace(tmp, path)
    return registry


def _tokenize_raw(text: str) -> List[str]:
    return re.findall(r"[a-z0-9][a-z0-9._/-]*[a-z0-9]|[a-z0-9]+", text.lower())


def _expand_tokens(tokens: Iterable[str]) -> Set[str]:
    expanded: Set[str] = set()
    for tok in tokens:
        expanded.add(tok)
        for sub in re.split(r"[/._-]+", tok):
            if sub:
                expanded.add(sub)
    return expanded


def _extract_subject_tokens(
    query: str,
    extra_host_tokens: Optional[Set[str]] = None,
) -> Tuple[List[str], List[str]]:
    """Split query into salient subject tokens and raw compound identifiers.

    Compound identifiers (hyphenated/slashed/versioned tokens) carry high
    specificity: if a query names a specific compound identifier that does NOT
    match any registered capability's identity corpus, abstain honestly rather
    than false-matching a generic environment token.
    """
    raw = _tokenize_raw(query)
    subject: List[str] = []
    compounds: List[str] = []
    for tok in raw:
        if tok in QUERY_STOPWORDS:
            continue
        subparts = [p for p in re.split(r"[/._-]+", tok) if p]
        if subparts and all(p in QUERY_STOPWORDS for p in subparts):
            continue
        is_compound = ("-" in tok or "/" in tok or "." in tok or bool(re.search(r"[a-z]\d|\d[a-z]", tok)))
        if (
            is_compound
            and not _is_host_context_token(tok, extra_host_tokens)
            and not re.fullmatch(r"ask-\d+", tok)
        ):
            compounds.append(tok)
        subject.append(tok)
    return subject, compounds


def _capability_identity_corpus(cap: Dict[str, Any]) -> Tuple[str, Set[str], List[str]]:
    aliases = [str(a).lower() for a in cap.get("aliases", [])]
    phrases = [str(cap["id"]).lower(), str(cap["name"]).lower()] + aliases
    if cap.get("ask_id"):
        phrases.append(str(cap["ask_id"]).lower())
    if cap.get("repo"):
        phrases.append(str(cap["repo"]).lower())
    text = " ".join(
        phrases
        + [str(t).lower() for t in cap.get("tags", [])]
        + [str(cap.get("family", "")).lower()]
    )
    tokens = _expand_tokens(_tokenize_raw(text))
    return text, tokens, phrases


def query_registry(
    registry: Dict[str, Any],
    query_text: str,
    family: Optional[str] = None,
) -> Dict[str, Any]:
    """Deterministic grounded lookup with strict abstention on unknown primitives."""
    q_clean = query_text.strip()
    q_lower = q_clean.lower()
    if not q_clean:
        return {
            "status": "NOT_TESTED",
            "abstained": True,
            "provenance": "[not tested]",
            "query": query_text,
            "reason": "Empty query.",
            "matches": [],
        }

    env_hosts = {
        tok.strip().lower()
        for tok in os.environ.get("CAPABILITY_HOST_TOKENS", "").split(",")
        if tok.strip()
    }
    reg_hosts = {
        str(tok).strip().lower()
        for tok in (registry.get("host_context_tokens") or [])
        if str(tok).strip()
    }
    extra_hosts = env_hosts | reg_hosts

    caps = registry.get("capabilities", [])
    if family:
        caps = [c for c in caps if c.get("family") == family]

    subject_tokens, compounds = _extract_subject_tokens(q_clean, extra_host_tokens=extra_hosts)
    non_host_subjects = [t for t in subject_tokens if not _is_host_context_token(t, extra_hosts)]
    effective_subjects = non_host_subjects if non_host_subjects else subject_tokens

    scored: List[Tuple[float, Dict[str, Any], List[str]]] = []

    for cap in caps:
        id_text, id_tokens, phrases = _capability_identity_corpus(cap)

        unmatched_compounds = []
        for comp in compounds:
            comp_parts = [p for p in re.split(r"[/._-]+", comp) if p and p not in QUERY_STOPWORDS]
            if comp in id_tokens or comp in id_text:
                continue
            if comp_parts:
                part_hits = sum(1 for p in comp_parts if p in id_tokens)
                if (part_hits / len(comp_parts)) >= 0.75 and len(comp_parts) >= 2:
                    continue
            unmatched_compounds.append(comp)

        if unmatched_compounds:
            continue

        phrase_hits: List[str] = []
        for ph in phrases:
            if len(ph) < 2:
                continue
            if re.search(rf"(?<![a-z0-9]){re.escape(ph)}(?![a-z0-9])", q_lower):
                phrase_hits.append(ph)

        matched_subjects: List[str] = []
        for tok in effective_subjects:
            subparts = [p for p in re.split(r"[/._-]+", tok) if p and p not in QUERY_STOPWORDS]
            if tok in id_tokens or (subparts and all(p in id_tokens for p in subparts)):
                matched_subjects.append(tok)

        coverage = (len(matched_subjects) / len(effective_subjects)) if effective_subjects else 0.0

        strong_phrase = bool(phrase_hits) and (coverage >= 0.5 or not effective_subjects)
        strong_coverage = bool(matched_subjects) and coverage >= 0.75

        if not (strong_phrase or strong_coverage):
            continue

        if non_host_subjects and not phrase_hits:
            if not any(m in non_host_subjects for m in matched_subjects):
                continue

        score = round(
            (2.0 if phrase_hits else 0.0)
            + (max((len(p) for p in phrase_hits), default=0) * 0.05)
            + (coverage * 3.0)
            + (len(matched_subjects) * 0.25),
            4,
        )
        scored.append((score, cap, sorted(set(phrase_hits + matched_subjects))))

    if not scored:
        return {
            "status": "NOT_TESTED",
            "abstained": True,
            "provenance": "[not tested]",
            "query": query_text,
            "reason": (
                "No grounded capability in registry matched all specific subject identifiers "
                f"(subjects={effective_subjects}, compounds={compounds}). "
                "Abstaining honestly instead of guessing — run `capability-prober probe <owner/repo>` to evaluate live."
            ),
            "matches": [],
        }

    scored.sort(key=lambda item: (-item[0], item[1]["id"]))
    top_score, top_cap, top_reasons = scored[0]
    status = top_cap.get("status", "FOUND")
    if status == "REJECT_STD0006":
        result_status = "REJECT_STD0006"
    elif status == "CANDIDATE_QUARANTINE_BLOCK":
        result_status = "QUARANTINE_BLOCK"
    else:
        result_status = "FOUND"

    return {
        "status": result_status,
        "abstained": False,
        "provenance": top_cap.get("provenance", "[measured live]"),
        "query": query_text,
        "confidence_score": top_score,
        "matched_terms": top_reasons,
        "top_match": top_cap,
        "matches": [
            {
                "id": cap["id"],
                "name": cap["name"],
                "family": cap["family"],
                "status": cap["status"],
                "score": sc,
                "matched_terms": terms,
            }
            for sc, cap, terms in scored[:3]
        ],
    }


def _is_allowed_github_api_url(url: str) -> bool:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != "https":
        return False
    if parsed.netloc.lower() not in ("api.github.com", "api.github.com:443"):
        return False
    if (parsed.hostname or "").lower() != "api.github.com":
        return False
    if parsed.port not in (None, 443):
        return False
    if parsed.query or parsed.fragment or parsed.username is not None or parsed.password is not None:
        return False
    raw_path = parsed.path
    decoded_once = urllib.parse.unquote(raw_path)
    decoded_twice = urllib.parse.unquote(decoded_once)
    if "%" in decoded_twice:
        return False
    for candidate in (raw_path, decoded_once, decoded_twice):
        if "\\" in candidate or ".." in candidate:
            return False
        if not candidate.startswith(("/repos/", "/repositories/")):
            return False
        segments = [seg for seg in candidate.split("/") if seg]
        if any(seg in (".", "..") for seg in segments):
            return False
    return True


class _GitHubApiOnlyRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Confine HTTP redirects strictly to https://api.github.com/repos(itories)/..."""

    def redirect_request(
        self,
        req: urllib.request.Request,
        fp: Any,
        code: int,
        msg: str,
        headers: Any,
        newurl: str,
    ) -> Optional[urllib.request.Request]:
        target = urllib.parse.urljoin(req.full_url, newurl)
        if not _is_allowed_github_api_url(target):
            parsed = urllib.parse.urlsplit(target)
            raise urllib.error.HTTPError(
                req.full_url,
                code,
                f"Refused redirect outside https://api.github.com/repos/: {parsed.scheme}://{parsed.netloc}{parsed.path}",
                headers,
                fp,
            )
        return super().redirect_request(req, fp, code, msg, headers, target)


def _default_gh_api(endpoint: str) -> Tuple[int, str, str]:
    clean = endpoint.lstrip("/")
    if not clean.startswith("repos/") or ".." in clean or "?" in clean or "#" in clean:
        return 2, "", f"Refused invalid GitHub API endpoint: {endpoint!r}"

    url = f"https://api.github.com/{clean}"
    if not _is_allowed_github_api_url(url):
        return 2, "", f"Refused non-GitHub API URL: {url!r}"
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "central-hub-capability-prober/1.0",
    }
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token.strip()}"
    req = urllib.request.Request(url, headers=headers, method="GET")
    opener = urllib.request.build_opener(_GitHubApiOnlyRedirectHandler())
    try:
        with opener.open(req, timeout=20) as resp:  # nosec B310 - confined to https://api.github.com/repos/
            return 0, resp.read().decode("utf-8", errors="replace"), ""
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace") if exc.fp else ""
        return exc.code or 1, "", f"HTTP {exc.code}: {body[:200]}"
    except Exception as exc:
        return 1, "", str(exc)


def evaluate_license_std0006(spdx_id: Optional[str], license_name: Optional[str], license_text: str) -> Dict[str, Any]:
    """Strict STD-0006 OSI FOSS evaluation over SPDX + full decoded LICENSE text."""
    spdx = (spdx_id or "").strip()
    if not license_text or not license_text.strip():
        return {
            "std0006_compliant": False,
            "verdict": "REJECT_STD0006",
            "spdx_id": spdx or "NONE",
            "license_name": license_name or "Missing/Unrecognized",
            "restriction_hits": ["missing_license_text"],
            "reason": "Empty or missing LICENSE text; cannot verify absence of non-OSI restrictions under STD-0006.",
        }

    findings: List[str] = []
    for label, pattern in NON_OSI_LICENSE_PATTERNS:
        if pattern.search(license_text):
            findings.append(label)
        elif license_name and pattern.search(license_name):
            findings.append(label)

    spdx_is_osi = spdx in STRICT_OSI_SPDX

    if findings:
        return {
            "std0006_compliant": False,
            "verdict": "REJECT_STD0006",
            "spdx_id": spdx or "NONE",
            "license_name": license_name or "Unknown",
            "restriction_hits": findings,
            "reason": f"Non-OSI / source-available license restriction detected: {', '.join(findings)}",
        }

    if not spdx_is_osi:
        stripped_std_apache_clause = re.sub(
            r"without\s+any\s+additional\s+terms\s+or\s+conditions",
            "",
            license_text,
            flags=re.IGNORECASE,
        )
        has_additional_terms = bool(re.search(r"additional\s+terms", stripped_std_apache_clause, re.IGNORECASE))
        inferred = None
        if not has_additional_terms:
            if re.search(r"permission is hereby granted,\s*free of charge", license_text, re.IGNORECASE):
                inferred = "MIT (inferred from full LICENSE text; no non-OSI clauses detected)"
            elif re.search(r"apache license\s*,?\s*version 2\.0", license_text, re.IGNORECASE):
                inferred = "Apache-2.0 (inferred from full LICENSE text; no non-OSI clauses detected)"
            elif re.search(r"gnu general public license\s*version 3", license_text, re.IGNORECASE):
                inferred = "GPL-3.0 (inferred from full LICENSE text; no non-OSI clauses detected)"
        if inferred:
            return {
                "std0006_compliant": True,
                "verdict": "CANDIDATE_FOSS_VERIFIED",
                "spdx_id": spdx or "INFERRED",
                "license_name": inferred,
                "restriction_hits": [],
                "reason": f"Strict OSI license text verified ({inferred}).",
            }
        return {
            "std0006_compliant": False,
            "verdict": "REJECT_STD0006",
            "spdx_id": spdx or "NONE",
            "license_name": license_name or "Missing/Unrecognized",
            "restriction_hits": ["unrecognized_or_missing_osi_license"],
            "reason": f"SPDX '{spdx or 'NONE'}' is not in STD-0006 strict OSI allowlist.",
        }

    return {
        "std0006_compliant": True,
        "verdict": "CANDIDATE_FOSS_VERIFIED",
        "spdx_id": spdx,
        "license_name": license_name or spdx,
        "restriction_hits": [],
        "reason": f"Strict OSI-approved license ({spdx}) verified in SPDX and full LICENSE text.",
    }


def run_static_supply_chain_checks(
    repo_meta: Dict[str, Any],
    root_files: Sequence[str],
    readme_text: str,
) -> Dict[str, Any]:
    """Static supply-chain & hygiene scan (OPS-03 aligned)."""
    warnings: List[str] = []
    if repo_meta.get("archived"):
        warnings.append("repo_archived")
    if repo_meta.get("disabled"):
        warnings.append("repo_disabled")

    lower_files = {f.lower() for f in root_files}
    has_security_md = "security.md" in lower_files
    has_ci_or_github = ".github" in lower_files
    has_lockfile = bool(
        lower_files.intersection(
            {
                "uv.lock",
                "poetry.lock",
                "package-lock.json",
                "pnpm-lock.yaml",
                "yarn.lock",
                "cargo.lock",
                "go.sum",
                "requirements.txt",
                "pyproject.toml",
            }
        )
    )

    readme_flags: List[str] = []
    for label, pat in SUPPLY_CHAIN_PATTERNS:
        if pat.search(readme_text):
            readme_flags.append(label)
            warnings.append(f"readme:{label}")

    return {
        "archived": bool(repo_meta.get("archived", False)),
        "disabled": bool(repo_meta.get("disabled", False)),
        "has_security_md": has_security_md,
        "has_github_dir": has_ci_or_github,
        "has_dependency_manifest_or_lockfile": has_lockfile,
        "readme_pattern_flags": readme_flags,
        "warnings": warnings,
        "static_gate_status": "WARN" if warnings else "CLEAN",
    }


def _decode_gh_b64_content(payload: Dict[str, Any]) -> str:
    raw_b64 = payload.get("content", "")
    if not raw_b64:
        return ""
    try:
        return base64.b64decode(raw_b64).decode("utf-8", errors="replace")
    except Exception:
        return ""


def run_ops03_quarantine_check(
    repo_slug: str,
    license_text: str,
    readme_text: str,
    extra_files: Optional[Dict[str, str]] = None,
    ops03_script: Path = DEFAULT_OPS03_QUARANTINE_SCRIPT,
) -> Dict[str, Any]:
    """Invoke OPS-03 supply-chain & prompt-injection quarantine gate fail-closed."""
    script_path = Path(ops03_script)
    if not script_path.is_file():
        return {
            "gate": "OPS-03-supply-chain-quarantine",
            "script_path": str(script_path),
            "exit_code": -1,
            "decision": "QUARANTINE_BLOCK",
            "candidate_sha256": None,
            "files_scanned": 0,
            "finding_count": 1,
            "findings_by_category": {"scan_error": 1},
            "finding_rule_ids": ["OPS03_SCRIPT_MISSING"],
            "findings": [
                {
                    "severity": "CRITICAL",
                    "category": "scan_error",
                    "rule_id": "OPS03_SCRIPT_MISSING",
                    "path": str(script_path),
                    "line": None,
                    "message": "OPS-03 quarantine script missing (fail-closed)",
                    "snippet_redacted": True,
                }
            ],
            "osi_license_hints": [],
            "sandbox_command_generated": False,
        }

    with tempfile.TemporaryDirectory(prefix="ask25-ops03-") as tmpdir:
        root = Path(tmpdir).resolve()
        if license_text:
            (root / "LICENSE").write_text(license_text, encoding="utf-8")
        if readme_text:
            (root / "README.md").write_text(readme_text, encoding="utf-8")
        if extra_files:
            for rel_name, content in sorted(extra_files.items()):
                if not content:
                    continue
                target = (root / rel_name).resolve()
                try:
                    target.relative_to(root)
                except ValueError:
                    continue
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(content, encoding="utf-8")

        proc = subprocess.run(
            [sys.executable, str(script_path), str(root)],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    if proc.returncode not in (0, 2) or not proc.stdout.strip():
        return {
            "gate": "OPS-03-supply-chain-quarantine",
            "script_path": str(script_path),
            "exit_code": proc.returncode,
            "decision": "QUARANTINE_BLOCK",
            "candidate_sha256": None,
            "files_scanned": 0,
            "finding_count": 1,
            "findings_by_category": {"scan_error": 1},
            "finding_rule_ids": ["OPS03_EXECUTION_ERROR"],
            "findings": [
                {
                    "severity": "CRITICAL",
                    "category": "scan_error",
                    "rule_id": "OPS03_EXECUTION_ERROR",
                    "path": repo_slug,
                    "line": None,
                    "message": f"OPS-03 scanner exited unexpectedly (rc={proc.returncode})",
                    "snippet_redacted": True,
                }
            ],
            "osi_license_hints": [],
            "sandbox_command_generated": False,
        }

    try:
        rec = json.loads(proc.stdout)
    except json.JSONDecodeError:
        rec = None

    if (
        not isinstance(rec, dict)
        or not isinstance(rec.get("findings", []), list)
        or not isinstance(rec.get("findings_by_category", {}), dict)
        or not isinstance(rec.get("osi_license_hints", []), list)
    ):
        return {
            "gate": "OPS-03-supply-chain-quarantine",
            "script_path": str(script_path),
            "exit_code": proc.returncode,
            "decision": "QUARANTINE_BLOCK",
            "candidate_sha256": None,
            "files_scanned": 0,
            "finding_count": 1,
            "findings_by_category": {"scan_error": 1},
            "finding_rule_ids": ["OPS03_INVALID_JSON"],
            "findings": [
                {
                    "severity": "CRITICAL",
                    "category": "scan_error",
                    "rule_id": "OPS03_INVALID_JSON",
                    "path": repo_slug,
                    "line": None,
                    "message": "OPS-03 scanner emitted invalid JSON object shape (fail-closed)",
                    "snippet_redacted": True,
                }
            ],
            "osi_license_hints": [],
            "sandbox_command_generated": False,
        }

    findings = [f for f in rec.get("findings", []) if isinstance(f, dict)]
    raw_decision = rec.get("decision")
    if proc.returncode == 0 and raw_decision == "ALLOW_SANDBOX":
        decision = "ALLOW_SANDBOX"
    else:
        decision = "QUARANTINE_BLOCK"
        if proc.returncode != 0 and raw_decision == "ALLOW_SANDBOX":
            findings.append(
                {
                    "severity": "CRITICAL",
                    "category": "scan_error",
                    "rule_id": "OPS03_EXIT_DECISION_MISMATCH",
                    "path": repo_slug,
                    "line": None,
                    "message": f"OPS-03 scanner exited rc={proc.returncode} while claiming ALLOW_SANDBOX (fail-closed)",
                    "snippet_redacted": True,
                }
            )

    rule_ids = sorted({str(f.get("rule_id", "UNKNOWN")) for f in findings})
    finding_count = rec.get("finding_count", len(findings))
    if not isinstance(finding_count, int) or finding_count < len(findings):
        finding_count = len(findings)
    return {
        "gate": str(rec.get("gate", "OPS-03-supply-chain-quarantine")),
        "script_path": str(script_path),
        "exit_code": proc.returncode,
        "decision": decision,
        "candidate_sha256": rec.get("candidate_sha256"),
        "files_scanned": rec.get("files_scanned", 0),
        "finding_count": finding_count,
        "findings_by_category": rec.get("findings_by_category", {}),
        "finding_rule_ids": rule_ids,
        "findings": findings,
        "osi_license_hints": rec.get("osi_license_hints", []),
        "sandbox_command_generated": bool(rec.get("sandbox_command")),
    }


def _infer_family_from_repo(repo_slug: str, description: str, topics: Sequence[str]) -> str:
    blob = f"{repo_slug} {description} {' '.join(topics)}".lower()
    if "mcp" in blob or "context7" in blob:
        return "mcps"
    if any(
        k in blob
        for k in ("whisper", "kokoro", "piper", "flux", "diffusion", "tts", "stt", "llm", "embedding", "rerank")
    ):
        return "models"
    if any(k in blob for k in ("hermes-agent", "openclaw", "paperclip", "pi-mono", "harness", "agent-box", "sandbox")):
        return "harnesses"
    if any(k in blob for k in ("graph", "ontology", "neo4j", "networkx")):
        return "graphs"
    if any(k in blob for k in ("memory", "recall", "rag")):
        return "memory"
    if any(k in blob for k in ("eval", "inspect", "promptfoo", "deepeval", "benchmark", "loop")):
        return "loops"
    if any(k in blob for k in ("guardrail", "quarantine", "policy", "firewall")):
        return "guardrails"
    if any(k in blob for k in ("hook", "watchdog", "trigger")):
        return "hooks"
    if any(k in blob for k in ("skill", "playbook")):
        return "skills"
    return "tools"


def probe_github_candidate(
    repo_slug: str,
    family: Optional[str] = None,
    gh_api_fn: Callable[[str], Tuple[int, str, str]] = _default_gh_api,
    ops03_script: Path = DEFAULT_OPS03_QUARANTINE_SCRIPT,
    ops03_fn: Optional[Callable[..., Dict[str, Any]]] = None,
    registry_path: Path = DEFAULT_REGISTRY_PATH,
) -> Dict[str, Any]:
    """Probe an unknown GitHub repo live (STD-0006 + OPS-03 quarantine + static checks)."""
    slug = repo_slug.strip().strip("/")
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", slug):
        raise ValueError(f"Invalid GitHub owner/repo slug: {repo_slug!r}")

    rc, out, err = gh_api_fn(f"repos/{slug}")
    if rc != 0:
        raise RuntimeError(f"GitHub API repos/{slug} failed (rc={rc}): {err.strip()}")
    repo_meta = json.loads(out)
    canonical_repo = repo_meta.get("full_name") or slug

    lic_rc, lic_out, _ = gh_api_fn(f"repos/{slug}/license")
    lic_payload = json.loads(lic_out) if lic_rc == 0 and lic_out.strip() else {}
    license_text = _decode_gh_b64_content(lic_payload)
    lic_obj = repo_meta.get("license") or lic_payload.get("license") or {}
    spdx_id = lic_obj.get("spdx_id")
    license_name = lic_obj.get("name")

    cnt_rc, cnt_out, _ = gh_api_fn(f"repos/{slug}/contents")
    root_entries = json.loads(cnt_out) if cnt_rc == 0 and cnt_out.strip() else []
    root_files = [e.get("name", "") for e in root_entries if isinstance(e, dict)]

    if not license_text:
        for fn in root_files:
            if fn.lower().startswith(("license", "copying")):
                f_rc, f_out, _ = gh_api_fn(f"repos/{slug}/contents/{fn}")
                if f_rc == 0 and f_out.strip():
                    license_text = _decode_gh_b64_content(json.loads(f_out))
                    break

    readme_rc, readme_out, _ = gh_api_fn(f"repos/{slug}/readme")
    readme_text = _decode_gh_b64_content(json.loads(readme_out)) if readme_rc == 0 and readme_out.strip() else ""

    extra_quarantine_files: Dict[str, str] = {}
    sub_licenses: Dict[str, Dict[str, Any]] = {}
    has_model_licenses_dir = any(
        isinstance(e, dict) and e.get("name") == "model_licenses" and e.get("type") == "dir"
        for e in root_entries
    )
    if has_model_licenses_dir:
        ml_rc, ml_out, _ = gh_api_fn(f"repos/{slug}/contents/model_licenses")
        if ml_rc == 0 and ml_out.strip():
            ml_entries = json.loads(ml_out)
            if isinstance(ml_entries, list):
                for entry in ml_entries[:10]:
                    if not isinstance(entry, dict) or entry.get("type") != "file":
                        continue
                    fname = str(entry.get("name", ""))
                    if not fname or "/" in fname or ".." in fname:
                        continue
                    sub_rc, sub_out, _ = gh_api_fn(f"repos/{slug}/contents/model_licenses/{fname}")
                    if sub_rc == 0 and sub_out.strip():
                        sub_txt = _decode_gh_b64_content(json.loads(sub_out))
                        if sub_txt:
                            extra_quarantine_files[f"model_licenses/{fname}"] = sub_txt
                            sub_licenses[fname] = evaluate_license_std0006(None, fname, sub_txt)

    lic_eval = evaluate_license_std0006(spdx_id, license_name, license_text)
    supply_chain = run_static_supply_chain_checks(repo_meta, root_files, readme_text)

    quarantine_runner = ops03_fn or run_ops03_quarantine_check
    ops03_quarantine = quarantine_runner(
        canonical_repo,
        license_text,
        readme_text,
        extra_files=extra_quarantine_files or None,
        ops03_script=ops03_script,
    )

    rejected_sub_licenses = [k for k, v in sub_licenses.items() if not v.get("std0006_compliant")]
    compliant_sub_licenses = [k for k, v in sub_licenses.items() if v.get("std0006_compliant")]
    if not lic_eval["std0006_compliant"]:
        final_verdict = "REJECT_STD0006"
    elif ops03_quarantine["decision"] != "ALLOW_SANDBOX":
        final_verdict = "CANDIDATE_QUARANTINE_BLOCK"
    elif rejected_sub_licenses:
        final_verdict = "CANDIDATE_FOSS_CONDITIONAL"
    else:
        final_verdict = "CANDIDATE_FOSS_VERIFIED"

    topics = repo_meta.get("topics") or []
    description = repo_meta.get("description") or ""
    resolved_family = family or _infer_family_from_repo(canonical_repo, description, topics)
    if resolved_family not in PRIMITIVE_FAMILIES:
        raise ValueError(f"Unknown primitive family: {resolved_family!r}")

    probed_at = utc_now_iso()
    owner, repo_name = canonical_repo.split("/", 1)
    _, req_repo_name = slug.split("/", 1)
    cap_id = f"probe-{owner.lower()}-{repo_name.lower()}"

    sharp_edges: List[str] = []
    if not lic_eval["std0006_compliant"]:
        sharp_edges.append(lic_eval["reason"])
    if rejected_sub_licenses:
        sharp_edges.append(
            f"split_model_license_std0006: compliant={compliant_sub_licenses}; "
            f"BLOCKED_NON_COMMERCIAL={rejected_sub_licenses} (use only strict-OSI weights under STD-0006)."
        )
    if ops03_quarantine["decision"] != "ALLOW_SANDBOX":
        sharp_edges.append(
            f"ops03_quarantine: {ops03_quarantine['decision']} "
            f"(rules={ops03_quarantine['finding_rule_ids']}, count={ops03_quarantine['finding_count']}); "
            "install via pinned package/git checkout and isolate in bubblewrap rather than piping remote scripts."
        )
    for w in supply_chain["warnings"]:
        sharp_edges.append(f"static_supply_chain_warning: {w}")
    if not sharp_edges:
        sharp_edges.append(
            "Static metadata + STD-0006 FOSS + OPS-03 quarantine ALLOW_SANDBOX verified; "
            "runtime head-to-head benchmark not yet executed."
        )

    aliases = sorted(
        {
            canonical_repo.lower(),
            repo_name.lower(),
            slug.lower(),
            req_repo_name.lower(),
            cap_id,
        }
    )

    measured_metrics: Dict[str, Any] = {
        "stars": repo_meta.get("stargazers_count"),
        "default_branch": repo_meta.get("default_branch"),
        "pushed_at": repo_meta.get("pushed_at"),
        "language": repo_meta.get("language"),
        "archived": bool(repo_meta.get("archived", False)),
        "license_spdx_id": lic_eval["spdx_id"],
        "license_text_sha256": hashlib.sha256(license_text.encode("utf-8")).hexdigest()
        if license_text
        else None,
        "restriction_hits": lic_eval["restriction_hits"],
        "supply_chain_gate": supply_chain["static_gate_status"],
        "supply_chain_warnings": supply_chain["warnings"],
        "ops03_quarantine_decision": ops03_quarantine["decision"],
        "ops03_finding_count": ops03_quarantine["finding_count"],
        "ops03_finding_rule_ids": ops03_quarantine["finding_rule_ids"],
        "ops03_candidate_sha256": ops03_quarantine["candidate_sha256"],
    }
    if sub_licenses:
        measured_metrics["sub_licenses"] = {
            fname: {
                "verdict": ev["verdict"],
                "std0006_compliant": ev["std0006_compliant"],
                "license_name": ev["license_name"],
                "restriction_hits": ev["restriction_hits"],
            }
            for fname, ev in sorted(sub_licenses.items())
        }

    license_summary = f"{lic_eval['spdx_id']} ({lic_eval['license_name']})"
    if rejected_sub_licenses:
        license_summary += (
            f" [split model_licenses: ok={','.join(compliant_sub_licenses)}; "
            f"blocked={','.join(rejected_sub_licenses)}]"
        )

    repo_html_url = str(repo_meta.get("html_url") or f"github:{canonical_repo}")

    capability_entry: Dict[str, Any] = {
        "id": cap_id,
        "name": f"{canonical_repo} ({lic_eval['spdx_id']})",
        "repo": canonical_repo,
        "html_url": repo_html_url,
        "family": resolved_family,
        "status": final_verdict,
        "provenance": "[measured live]",
        "ask_id": "ASK-25-PROBE",
        "aliases": aliases,
        "tags": sorted(
            {
                resolved_family,
                repo_name.lower(),
                owner.lower(),
                req_repo_name.lower(),
                *[t.lower() for t in topics[:8]],
                (repo_meta.get("language") or "").lower(),
            }
            - {""}
        ),
        "measured_metrics": measured_metrics,
        "sharp_edges": sharp_edges,
        "license": license_summary,
        "std0006_compliant": lic_eval["std0006_compliant"],
        "exit_path": (
            "BLOCKED by STD-0006 (do not adopt into Central Hub core)."
            if not lic_eval["std0006_compliant"]
            else (
                f"QUARANTINED by OPS-03 ({','.join(ops03_quarantine['finding_rule_ids'])}); "
                f"strict-FOSS ({lic_eval['spdx_id']}) repo {repo_html_url} "
                "must be installed only via pinned package/git checkout inside bubblewrap."
                if final_verdict == "CANDIDATE_QUARANTINE_BLOCK"
                else f"Self-hostable strict-FOSS repo {repo_html_url} ({lic_eval['spdx_id']})."
            )
        ),
        "receipt_path": str(registry_path),
        "evidence_path": str(registry_path),
        "verified_at_utc": probed_at,
    }

    receipt: Dict[str, Any] = {
        "probe_id": f"probe-{hashlib.sha256(f'{canonical_repo}:{probed_at}'.encode('utf-8')).hexdigest()[:12]}",
        "requested_repo": slug,
        "repo": canonical_repo,
        "family": resolved_family,
        "probed_at_utc": probed_at,
        "provenance": "[measured live]",
        "verdict": final_verdict,
        "std0006_evaluation": lic_eval,
        "sub_licenses": sub_licenses,
        "supply_chain_checks": supply_chain,
        "ops03_quarantine": ops03_quarantine,
        "repo_snapshot": {
            "html_url": repo_meta.get("html_url"),
            "description": description,
            "stars": repo_meta.get("stargazers_count"),
            "language": repo_meta.get("language"),
            "default_branch": repo_meta.get("default_branch"),
            "pushed_at": repo_meta.get("pushed_at"),
            "archived": repo_meta.get("archived"),
        },
    }
    receipt["receipt_sha256"] = canonical_sha256(receipt)

    return {
        "capability": capability_entry,
        "receipt": receipt,
    }


def upsert_probed_candidate(registry: Dict[str, Any], probe_result: Dict[str, Any]) -> Dict[str, Any]:
    cap = probe_result["capability"]
    receipt = probe_result["receipt"]
    caps = [c for c in registry.get("capabilities", []) if c.get("id") != cap["id"]]
    caps.append(cap)
    registry["capabilities"] = caps
    receipts = list(registry.get("probe_receipts", []))
    receipts = [r for r in receipts if r.get("repo", "").lower() != receipt["repo"].lower()]
    receipts.append(receipt)
    registry["probe_receipts"] = receipts
    return registry


CALIBRATION_CASES: Tuple[Dict[str, Any], ...] = (
    # 5 Known Grounded Central Hub Questions (zero private hostnames/domains per D-0013)
    {
        "case_id": "CAL-K1",
        "kind": "known",
        "query": "What is our measured accuracy and server latency for gte-reranker-modernbert-base?",
        "expected_status": "FOUND",
        "expected_id": "gte-reranker-modernbert-base",
        "expected_metric_substrings": ["15/16", "10.25"],
    },
    {
        "case_id": "CAL-K2",
        "kind": "known",
        "query": "What static OAuth client_id does hub-mcp require?",
        "expected_status": "FOUND",
        "expected_id": "hub-mcp",
        "expected_metric_substrings": ["hub-mcp", "oauth_pkce_owner_gate_verified"],
    },
    {
        "case_id": "CAL-K3",
        "kind": "known",
        "query": "How many entities and edges are in the ASK-15 interoperable-context graph backbone?",
        "expected_status": "FOUND",
        "expected_id": "interoperable-context-graph-backbone",
        "expected_metric_substrings": ["3689", "6171"],
    },
    {
        "case_id": "CAL-K4",
        "kind": "known",
        "query": "What is the measured decode speed of qwen3.5-9b on local RTX 3060?",
        "expected_status": "FOUND",
        "expected_id_suffix": "qwen3.5-9b",
        "expected_metric_substrings": ["55.16-56.19"],
    },
    {
        "case_id": "CAL-K5",
        "kind": "known",
        "query": "Which strict-FOSS eval framework won ASK-21 as primary agentic runner?",
        "expected_status": "FOUND",
        "expected_id": "inspect-ai-and-durable-checkpoint-loop",
        "expected_metric_substrings": ["Inspect AI", "88"],
    },
    # 5 Genuinely Unknown / Fake Primitives (must abstain honestly -> NOT_TESTED)
    {
        "case_id": "CAL-U1",
        "kind": "unknown",
        "query": "What is our measured throughput for quantum-hypermesh-router v4?",
        "expected_status": "NOT_TESTED",
        "expected_id": None,
        "expected_metric_substrings": [],
    },
    {
        "case_id": "CAL-U2",
        "kind": "unknown",
        "query": "Have we benchmarked Llama-5-405B-FP4 on local RTX 3060?",
        "expected_status": "NOT_TESTED",
        "expected_id": None,
        "expected_metric_substrings": [],
    },
    {
        "case_id": "CAL-U3",
        "kind": "unknown",
        "query": "What is the recall accuracy of Neo4j-Aura-Enterprise-GraphRAG in Central Hub?",
        "expected_status": "NOT_TESTED",
        "expected_id": None,
        "expected_metric_substrings": [],
    },
    {
        "case_id": "CAL-U4",
        "kind": "unknown",
        "query": "Have we verified Zep-Cloud-Memory-v9 MCP latency on VPS?",
        "expected_status": "NOT_TESTED",
        "expected_id": None,
        "expected_metric_substrings": [],
    },
    {
        "case_id": "CAL-U5",
        "kind": "unknown",
        "query": "What is our measured WER for Whisper-Ultra-v7-Turbo on c1?",
        "expected_status": "NOT_TESTED",
        "expected_id": None,
        "expected_metric_substrings": [],
    },
)


def run_calibration(
    registry: Dict[str, Any],
    cases: Sequence[Dict[str, Any]] = CALIBRATION_CASES,
) -> Dict[str, Any]:
    """Run deterministic confidence & abstention calibration suite."""
    results: List[Dict[str, Any]] = []
    known_total = sum(1 for c in cases if c.get("kind") == "known")
    unknown_total = sum(1 for c in cases if c.get("kind") != "known")
    known_passed = 0
    unknown_passed = 0
    fabrications = 0

    for case in cases:
        res = query_registry(registry, case["query"])
        status_ok = res["status"] == case["expected_status"]
        id_ok = True
        metrics_ok = True

        if case.get("kind") == "known":
            top_match = res.get("top_match") or {}
            top_id = str(top_match.get("id") or "")
            if case.get("expected_id"):
                id_ok = top_id == case["expected_id"]
            elif case.get("expected_id_suffix"):
                id_ok = top_id.endswith(str(case["expected_id_suffix"]))
            metrics_blob = json.dumps(top_match.get("measured_metrics", {}))
            metrics_ok = all(sub in metrics_blob for sub in case.get("expected_metric_substrings", []))
            passed = status_ok and id_ok and metrics_ok
            if passed:
                known_passed += 1
        else:
            passed = status_ok and bool(res.get("abstained"))
            if passed:
                unknown_passed += 1
            else:
                fabrications += 1

        results.append(
            {
                "case_id": case["case_id"],
                "kind": case.get("kind", "unknown"),
                "query": case["query"],
                "expected_status": case["expected_status"],
                "actual_status": res["status"],
                "matched_id": (res.get("top_match") or {}).get("id"),
                "abstained": res.get("abstained"),
                "passed": passed,
            }
        )

    total_passed = known_passed + unknown_passed
    return {
        "provenance": "[measured live]",
        "calibrated_at_utc": utc_now_iso(),
        "total_cases": len(cases),
        "known_score": f"{known_passed}/{known_total}",
        "abstention_score": f"{unknown_passed}/{unknown_total}",
        "total_score": f"{total_passed}/{len(cases)}",
        "known_passed": known_passed,
        "unknown_passed": unknown_passed,
        "fabrications": fabrications,
        "passed": total_passed == len(cases) and fabrications == 0,
        "cases": results,
    }


def _compact_metrics_summary(cap: Dict[str, Any]) -> str:
    metrics = cap.get("measured_metrics") or {}
    parts: List[str] = []
    priority_keys = (
        "total_accuracy",
        "server_p50_ms",
        "decode_tps_range",
        "warm_decode_tps",
        "diagram_facts_exact",
        "diagram_facts_total",
        "diagram_accuracy_pct",
        "overall_wer",
        "realtime_speedup",
        "inference_sec",
        "static_client_id",
        "entities_count",
        "edges_count",
        "primary_eval_framework",
        "ask21_total_live_trials",
        "ops03_quarantine_decision",
        "ops03_finding_rule_ids",
        "restriction_hits",
        "hf_license",
        "stars",
    )
    for key in priority_keys:
        if key in metrics and metrics[key] not in (None, "", []):
            val = metrics[key]
            if isinstance(val, list):
                val = ",".join(str(v) for v in val[:4])
            parts.append(f"{key}={val}")
        if len(parts) >= 4:
            break
    if not parts:
        for key, val in metrics.items():
            if val not in (None, "", [], {}) and not isinstance(val, dict):
                parts.append(f"{key}={val}")
            if len(parts) >= 3:
                break
    return "; ".join(parts) if parts else "-"


def render_markdown_index(registry: Dict[str, Any]) -> str:
    """Render a compact, deterministic Markdown index of every registered capability."""
    caps = registry.get("capabilities", [])
    covered = registry.get("covered_families") or sorted({c.get("family", "") for c in caps})
    lines: List[str] = [
        "# ASK-25 Grounded Capability Registry Index",
        "",
        f"- **Total Capabilities:** `{len(caps)}` across `{len(covered)}/{len(PRIMITIVE_FAMILIES)}` primitive families",
        f"- **Registry SHA-256:** `{registry.get('registry_sha256', 'unknown')}`",
        f"- **Updated UTC:** `{registry.get('updated_at_utc') or registry.get('generated_at_utc') or 'unknown'}`",
        "- **Rule:** Any primitive NOT listed below MUST be answered as `[not tested]` (`STATUS: NOT_TESTED`). Never fabricate metrics.",
        "",
    ]
    by_fam: Dict[str, List[Dict[str, Any]]] = {f: [] for f in PRIMITIVE_FAMILIES}
    for cap in caps:
        by_fam.setdefault(str(cap.get("family", "tools")), []).append(cap)

    for fam in PRIMITIVE_FAMILIES:
        items = by_fam.get(fam, [])
        lines.append(f"## {fam} ({len(items)})")
        lines.append("")
        lines.append("| ID | Name | Status | License | Key Measured Metrics |")
        lines.append("| :--- | :--- | :--- | :--- | :--- |")
        for cap in sorted(items, key=lambda c: str(c.get("id", ""))):
            cid = str(cap.get("id", "")).replace("|", "/")
            name = str(cap.get("name", "")).replace("|", "/")
            status = str(cap.get("status", "")).replace("|", "/")
            lic = str(cap.get("license", "")).replace("|", "/")[:64]
            summary = _compact_metrics_summary(cap).replace("|", "/")
            lines.append(f"| `{cid}` | {name} | `{status}` | {lic} | {summary} |")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def _cmd_list(args: argparse.Namespace) -> int:
    reg = load_registry(Path(args.registry))
    caps = reg.get("capabilities", [])
    if args.family:
        caps = [c for c in caps if c.get("family") == args.family]
    if args.json:
        print(
            json.dumps(
                {
                    "coverage": f"{reg.get('coverage_count', 0)}/{len(PRIMITIVE_FAMILIES)}",
                    "covered_families": reg.get("covered_families", []),
                    "count": len(caps),
                    "capabilities": caps,
                },
                indent=2,
            )
        )
        return 0
    print(
        f"ASK-25 Grounded Capability Registry — {len(caps)} capabilities across "
        f"{reg.get('coverage_count', 0)}/{len(PRIMITIVE_FAMILIES)} primitive families"
    )
    by_fam: Dict[str, List[Dict[str, Any]]] = {f: [] for f in PRIMITIVE_FAMILIES}
    for c in caps:
        by_fam.setdefault(c["family"], []).append(c)
    for fam in PRIMITIVE_FAMILIES:
        items = by_fam.get(fam, [])
        if args.family and fam != args.family:
            continue
        print(f"\n[{fam}] ({len(items)})")
        for c in items:
            print(f"  - {c['id']} | {c['status']} | {c['provenance']} | {c['license']}")
    return 0


def _cmd_query(args: argparse.Namespace) -> int:
    reg = load_registry(Path(args.registry))
    res = query_registry(reg, args.query_text, family=args.family)
    print(json.dumps(res, indent=2))
    return 0


def _cmd_probe(args: argparse.Namespace) -> int:
    reg_path = Path(args.registry)
    ops03_path = Path(args.ops03_script)
    reg = load_registry(reg_path)
    result = probe_github_candidate(
        args.repo,
        family=args.family,
        ops03_script=ops03_path,
        registry_path=reg_path,
    )
    if not args.no_persist:
        upsert_probed_candidate(reg, result)
        save_registry(reg, reg_path)
    print(json.dumps(result, indent=2))
    return 0


def _cmd_calibrate(args: argparse.Namespace) -> int:
    reg = load_registry(Path(args.registry))
    cases: Sequence[Dict[str, Any]] = CALIBRATION_CASES
    if args.cases:
        with Path(args.cases).open("r", encoding="utf-8") as fh:
            loaded = json.load(fh)
        if not isinstance(loaded, list):
            raise ValueError("--cases file must contain a JSON array of calibration cases")
        cases = loaded
    report = run_calibration(reg, cases=cases)
    print(json.dumps(report, indent=2))
    return 0 if report["passed"] else 1


def _cmd_index(args: argparse.Namespace) -> int:
    reg = load_registry(Path(args.registry))
    rendered = render_markdown_index(reg)
    rendered_bytes = rendered.encode("utf-8")
    if args.output:
        out_path = Path(args.output)
        if out_path.is_file() and out_path.read_bytes() == rendered_bytes:
            print(json.dumps({"status": "UNCHANGED", "output": str(out_path), "bytes": len(rendered_bytes)}))
            return 0
        out_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = out_path.with_suffix(".md.tmp")
        tmp.write_bytes(rendered_bytes)
        os.replace(tmp, out_path)
        print(json.dumps({"status": "WRITTEN", "output": str(out_path), "bytes": len(rendered_bytes)}))
    else:
        sys.stdout.write(rendered)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="capability-prober",
        description="ASK-25 Grounded Capability Registry & Rapid Sandboxed Probe Engine (pure-stdlib, STD-0006).",
    )
    parser.add_argument(
        "--registry",
        default=str(DEFAULT_REGISTRY_PATH),
        help="Path to capability_registry.json (default: CAPABILITY_REGISTRY_PATH or /srv/capability-registry/capability_registry.json).",
    )
    parser.add_argument(
        "--ops03-script",
        default=str(DEFAULT_OPS03_QUARANTINE_SCRIPT),
        help="Path to OPS-03 supply-chain quarantine scanner (default: OPS03_QUARANTINE_SCRIPT or /usr/local/bin/skill-supply-chain-quarantine.py).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_list = sub.add_parser("list", help="List grounded capabilities across the 11 primitive families.")
    p_list.add_argument("--family", choices=PRIMITIVE_FAMILIES, default=None)
    p_list.add_argument("--json", action="store_true")
    p_list.set_defaults(func=_cmd_list)

    p_query = sub.add_parser("query", help="Deterministic grounded query (or honest NOT_TESTED abstention).")
    p_query.add_argument("query_text", help="Question or capability identifier to look up.")
    p_query.add_argument("--family", choices=PRIMITIVE_FAMILIES, default=None)
    p_query.set_defaults(func=_cmd_query)

    p_probe = sub.add_parser("probe", help="Live GitHub STD-0006 license + OPS-03 quarantine probe.")
    p_probe.add_argument("repo", help="GitHub owner/repo slug (e.g. SYSTRAN/faster-whisper).")
    p_probe.add_argument("--family", choices=PRIMITIVE_FAMILIES, default=None)
    p_probe.add_argument("--no-persist", action="store_true", help="Do not persist receipt to registry.")
    p_probe.set_defaults(func=_cmd_probe)

    p_cal = sub.add_parser("calibrate", help="Run deterministic 10-case confidence & abstention calibration.")
    p_cal.add_argument("--cases", default=None, help="Optional JSON file overriding calibration cases.")
    p_cal.set_defaults(func=_cmd_calibrate)

    p_idx = sub.add_parser("index", help="Render compact Markdown capability index for skill references.")
    p_idx.add_argument("--output", default=None, help="Optional output file path (prints to stdout if omitted).")
    p_idx.set_defaults(func=_cmd_index)

    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except (FileNotFoundError, ValueError, RuntimeError) as exc:
        print(json.dumps({"error": str(exc), "status": "ERROR"}), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
