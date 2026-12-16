#!/usr/bin/env python3
"""Fail-closed OPS-03 supply-chain quarantine intake wrapper for external VPS skills/plugins.

Strict FOSS (Python 3 standard library only). Runs skill-supply-chain-quarantine.py
as a fail-closed pre-flight gate before installing an external skill or plugin directory
into a runtime skills folder (when invoked; does not intercept direct filesystem writes).

Exit codes:
  0 - ALLOW_SANDBOX (verified and installed, or check-only passed)
  2 - QUARANTINE_BLOCK or validation refusal (target directory untouched)
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

DEFAULT_QUARANTINE_BIN = "/usr/local/bin/skill-supply-chain-quarantine.py"
SAFE_SKILL_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
EXIT_ALLOW = 0
EXIT_BLOCK = 2


def _validate_skill_name(raw_name: str) -> str:
    name = raw_name.strip()
    if not SAFE_SKILL_NAME_RE.fullmatch(name) or ".." in name:
        raise ValueError("skill_name must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ without '..'")
    return name


def _run_quarantine_gate(
    quarantine_bin: Path,
    candidate_dir: Path,
    *,
    require_osi_license: bool,
) -> tuple[bool, dict[str, Any]]:
    if not quarantine_bin.is_file() or not os.access(quarantine_bin, os.X_OK):
        return False, {"decision": "QUARANTINE_BLOCK", "error_code": "quarantine_binary_missing"}

    cmd = [sys.executable, str(quarantine_bin), str(candidate_dir)]
    if require_osi_license:
        cmd.append("--require-osi-license")

    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, check=False, timeout=120)
    except (OSError, subprocess.SubprocessError):
        return False, {"decision": "QUARANTINE_BLOCK", "error_code": "quarantine_exec_failed"}

    try:
        receipt = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return False, {"decision": "QUARANTINE_BLOCK", "error_code": "quarantine_invalid_json"}

    if not isinstance(receipt, dict):
        return False, {"decision": "QUARANTINE_BLOCK", "error_code": "quarantine_invalid_receipt"}

    allowed = proc.returncode == 0 and receipt.get("decision") == "ALLOW_SANDBOX"
    return allowed, receipt


def _copy_verified_tree(
    src_dir: Path,
    dest_dir: Path,
    receipt: dict[str, Any],
    *,
    force: bool,
) -> None:
    if dest_dir.is_symlink():
        raise ValueError("destination skill path must not be a symlink")
    if dest_dir.exists() and not force:
        raise FileExistsError("destination skill already exists (pass --force to replace)")

    parent = dest_dir.parent
    if parent.is_symlink():
        raise ValueError("target skills directory must not be a symlink")
    parent.mkdir(parents=True, exist_ok=True)

    stage_root = Path(tempfile.mkdtemp(prefix=".skill-intake-", dir=str(parent)))
    staged_copy = stage_root / dest_dir.name
    backup_copy = stage_root / f"{dest_dir.name}.prev"
    backed_up = False
    preserve_backup = False
    try:
        shutil.copytree(src_dir, staged_copy, symlinks=True)
        receipt_out = staged_copy / ".quarantine-receipt.json"
        receipt_out.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.chmod(receipt_out, 0o644)
        if dest_dir.exists():
            os.replace(dest_dir, backup_copy)
            backed_up = True
        try:
            os.replace(staged_copy, dest_dir)
        except Exception:
            if backed_up and backup_copy.exists() and not dest_dir.exists():
                try:
                    os.replace(backup_copy, dest_dir)
                except OSError:
                    preserve_backup = True
            raise
    finally:
        if preserve_backup:
            if staged_copy.exists():
                shutil.rmtree(staged_copy, ignore_errors=True)
        elif stage_root.exists():
            shutil.rmtree(stage_root, ignore_errors=True)


def intake_skill(
    *,
    candidate_path: Path,
    target_dir: Path | None,
    skill_name: str | None,
    quarantine_bin: Path,
    require_osi_license: bool,
    check_only: bool,
    force: bool,
) -> tuple[dict[str, Any], int]:
    if candidate_path.is_symlink():
        return (
            {
                "gate": "OPS-03-skill-intake",
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "error_code": "candidate_root_symlink_rejected",
            },
            EXIT_BLOCK,
        )
    if not candidate_path.is_dir():
        return (
            {
                "gate": "OPS-03-skill-intake",
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "error_code": "candidate_not_directory",
            },
            EXIT_BLOCK,
        )

    effective_name = skill_name or candidate_path.name
    try:
        validated_name = _validate_skill_name(effective_name)
    except ValueError:
        return (
            {
                "gate": "OPS-03-skill-intake",
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "error_code": "invalid_skill_name",
            },
            EXIT_BLOCK,
        )

    allowed, receipt = _run_quarantine_gate(
        quarantine_bin,
        candidate_path,
        require_osi_license=require_osi_license,
    )
    if not allowed:
        return (
            {
                "gate": "OPS-03-skill-intake",
                "skill_name": validated_name,
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "quarantine_receipt": receipt,
            },
            EXIT_BLOCK,
        )

    if check_only:
        return (
            {
                "gate": "OPS-03-skill-intake",
                "skill_name": validated_name,
                "decision": "ALLOW_SANDBOX",
                "installed": False,
                "check_only": True,
                "candidate_sha256": receipt.get("candidate_sha256"),
                "quarantine_receipt": receipt,
            },
            EXIT_ALLOW,
        )

    if target_dir is None:
        return (
            {
                "gate": "OPS-03-skill-intake",
                "skill_name": validated_name,
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "error_code": "target_dir_required",
            },
            EXIT_BLOCK,
        )

    dest_dir = target_dir / validated_name
    try:
        _copy_verified_tree(candidate_path, dest_dir, receipt, force=force)
    except (OSError, ValueError) as exc:
        return (
            {
                "gate": "OPS-03-skill-intake",
                "skill_name": validated_name,
                "decision": "QUARANTINE_BLOCK",
                "installed": False,
                "error_code": f"install_failed:{type(exc).__name__}",
            },
            EXIT_BLOCK,
        )

    return (
        {
            "gate": "OPS-03-skill-intake",
            "skill_name": validated_name,
            "decision": "ALLOW_SANDBOX",
            "installed": True,
            "installed_path": str(dest_dir),
            "candidate_sha256": receipt.get("candidate_sha256"),
            "quarantine_receipt": receipt,
        },
        EXIT_ALLOW,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Fail-closed OPS-03 supply-chain quarantine intake gate for external skills/plugins.",
    )
    parser.add_argument("candidate", help="Path to candidate skill/plugin directory")
    parser.add_argument(
        "--target-dir",
        default=None,
        help="Destination skills root directory (required unless --check-only is set)",
    )
    parser.add_argument(
        "--skill-name",
        default=None,
        help="Optional safe skill folder name override (defaults to candidate basename)",
    )
    parser.add_argument(
        "--quarantine-bin",
        default=DEFAULT_QUARANTINE_BIN,
        help="Path to skill-supply-chain-quarantine.py (default: %(default)s)",
    )
    parser.add_argument(
        "--allow-unlicensed-internal",
        action="store_true",
        help="Skip --require-osi-license for vetted internal skills that omit LICENSE files",
    )
    parser.add_argument(
        "--check-only",
        action="store_true",
        help="Run quarantine verification without installing into --target-dir",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Replace an existing skill folder at <target-dir>/<skill-name> after passing quarantine",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    report, code = intake_skill(
        candidate_path=Path(args.candidate),
        target_dir=Path(args.target_dir) if args.target_dir else None,
        skill_name=args.skill_name,
        quarantine_bin=Path(args.quarantine_bin),
        require_osi_license=not args.allow_unlicensed_internal,
        check_only=bool(args.check_only),
        force=bool(args.force),
    )
    sys.stdout.write(json.dumps(report, indent=2, sort_keys=True) + "\n")
    return code


if __name__ == "__main__":
    raise SystemExit(main())
