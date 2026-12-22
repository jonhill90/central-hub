#!/usr/bin/env python3
"""Restore one c1 nightly SQLite snapshot directory into a pod home.

The c1 backup CronJob writes flat snapshots under backups/<UTC stamp>/:
state.db, lcm.db, kanban.db and profiles__<profile>__state.db. This script
copies one stamp into --home, unflattens profile databases to
profiles/<profile>/state.db, refuses anything else (symlinks, `..`, absolute
or unknown names, and an existing state.db), checks PRAGMA integrity_check on
every copy, seeds config.yaml from the mounted chart config only when absent,
then runs `hermes sessions list` and `hermes doctor`. Stdlib only.
"""

from __future__ import annotations

import os
import re
import sqlite3
import stat
import subprocess
import sys
import time
import urllib.parse
from pathlib import Path

PLAIN_NAMES = frozenset({"state.db", "lcm.db", "kanban.db"})
CANONICAL_ORDER = ("state.db", "lcm.db", "kanban.db")
_PROFILE = re.compile(r"profiles__([A-Za-z0-9][A-Za-z0-9._-]{0,63})__state\.db")
_PROFILE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
_STAMP = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
DEFAULT_SEED = "/opt/seed/config.yaml"
MAX_BYTES = 8 * (1 << 30)


class RestoreFail(Exception):
    def __init__(self, code: str) -> None:
        self.code = code


def _emit(line: str) -> None:
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def _real_dir(text: str, code: str) -> Path:
    if not isinstance(text, str) or "\x00" in text or "\n" in text or "\\" in text:
        raise RestoreFail(code)
    raw = text
    if any(part == ".." for part in raw.split("/")):
        raise RestoreFail(code)
    path = Path(raw)
    if not path.is_absolute():
        path = Path.cwd() / path
    current = Path(path.anchor)
    leaf = None
    for part in path.parts[1:]:
        if part in ("", ".", ".."):
            raise RestoreFail(code)
        current = current / part
        try:
            leaf = os.lstat(current)
        except OSError:
            raise RestoreFail(code) from None
        if stat.S_ISLNK(leaf.st_mode):
            raise RestoreFail(code)
    if leaf is None or not stat.S_ISDIR(leaf.st_mode):
        raise RestoreFail(code)
    return current


def classify(name: str) -> str | None:
    """Map a snapshot basename to its home-relative path, or None when refused."""
    if not isinstance(name, str) or not name:
        return None
    if name in (".", "..") or ".." in name or "\x00" in name or "\n" in name or "\\" in name:
        return None
    if name.startswith("/") or os.path.isabs(name) or "/" in name:
        return None
    if name in PLAIN_NAMES:
        return name
    match = _PROFILE.fullmatch(name)
    if match is None:
        return None
    profile = match.group(1)
    if profile in (".", "..") or _PROFILE_NAME.fullmatch(profile) is None:
        return None
    return f"profiles/{profile}/state.db"


def _real_target_dir(home: Path, parts: list[str]) -> Path:
    current = home
    for part in parts:
        current = current / part
        try:
            st = os.lstat(current)
        except FileNotFoundError:
            os.mkdir(current, 0o700)
            st = os.lstat(current)
        except OSError:
            raise RestoreFail("dest") from None
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            raise RestoreFail("dest")
        os.chmod(current, 0o700)
    return current


def _copy_file(src: Path, dst: Path) -> None:
    try:
        st = os.lstat(src)
    except OSError:
        raise RestoreFail("member") from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode) or st.st_size < 0 or st.st_size > MAX_BYTES:
        raise RestoreFail("member")
    try:
        in_fd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise RestoreFail("member") from None
    try:
        try:
            out_fd = os.open(dst, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        except OSError:
            raise RestoreFail("dest") from None
        remaining = st.st_size
        try:
            while remaining > 0:
                chunk = os.read(in_fd, min(1 << 20, remaining))
                if not chunk:
                    raise RestoreFail("member")
                os.write(out_fd, chunk)
                remaining -= len(chunk)
            os.fsync(out_fd)
        except RestoreFail:
            raise
        except OSError:
            raise RestoreFail("member") from None
        finally:
            os.close(out_fd)
    finally:
        os.close(in_fd)
    os.chmod(dst, 0o600)


def _integrity(path: Path) -> None:
    try:
        con = sqlite3.connect(f"file:{urllib.parse.quote(str(path))}?mode=ro", uri=True)
        try:
            row = con.execute("PRAGMA integrity_check").fetchone()
            if row is None or row[0] != "ok":
                raise RestoreFail("integrity")
        finally:
            con.close()
    except RestoreFail:
        raise
    except (sqlite3.Error, OSError, ValueError):
        raise RestoreFail("integrity") from None


def _exists(path: Path) -> bool:
    try:
        os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError:
        raise RestoreFail("dest") from None
    return True


def _seed(config_target: Path, seed: Path) -> None:
    if _exists(config_target):
        st = os.lstat(config_target)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise RestoreFail("seed")
        _emit("hermes-c1-restore: config present")
        return
    try:
        seed_st = os.lstat(seed)
    except OSError:
        raise RestoreFail("seed") from None
    if stat.S_ISLNK(seed_st.st_mode) or not stat.S_ISREG(seed_st.st_mode):
        raise RestoreFail("seed")
    try:
        in_fd = os.open(seed, os.O_RDONLY | os.O_NOFOLLOW)
        out_fd = os.open(config_target, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
    except OSError:
        raise RestoreFail("seed") from None
    try:
        while True:
            chunk = os.read(in_fd, 1 << 20)
            if not chunk:
                break
            os.write(out_fd, chunk)
        os.fsync(out_fd)
    except OSError:
        raise RestoreFail("seed") from None
    finally:
        os.close(out_fd)
        os.close(in_fd)
    os.chmod(config_target, 0o600)
    _emit("hermes-c1-restore: config seeded")


DOCTOR_TIMEOUT_SECONDS = 180
_ANSI_SGR_RE = re.compile(r"\x1b\[[0-9;]*m")
_DOCTOR_SUMMARY_HEADER_RE = re.compile(r"^Found\s+(\d+)\s+issue\(s\)\s+to\s+address:$")
_DOCTOR_SUMMARY_ITEM_RE = re.compile(r"^(\d+)\.\s+(.+)$")
_DOCTOR_ADVISORY_ISSUES = frozenset({
    "Run 'hermes setup' to configure missing API keys for full tool access",
    "Run 'hermes doctor --fix' or 'hermes setup' to migrate config",
})
_DOCTOR_TIP_LINE = "Tip: run 'hermes doctor --fix' to auto-fix what's possible."
_DOCTOR_FATAL_MARKERS = (
    "Traceback (most recent call last):",
    "SyntaxError:",
    "ImportError:",
    "ModuleNotFoundError:",
    "PermissionError:",
    "DatabaseError",
    "OperationalError",
    "IntegrityError",
    "CorruptStoreError",
)
_DOCTOR_CORE_WARN_PREFIXES = (
    "Could not validate ",
    "No API key found",
    "config.yaml not found",
    "Config backend ",
    "SQLite version probe failed",
    "Could not list Hermes databases",
    "The disk holding ",
    "Security advisory check failed",
    "MCP security check failed",
    "Could not check tool availability",
    "WAL file is large",
)


def _doctor_lines(text: str) -> list[str]:
    if "✗" in text or any(marker in text for marker in _DOCTOR_FATAL_MARKERS):
        raise RestoreFail("doctor")
    cleaned = _ANSI_SGR_RE.sub("", text).replace("\r\n", "\n")
    if "\x1b" in cleaned:
        raise RestoreFail("doctor")
    lines: list[str] = []
    for raw in cleaned.split("\n"):
        for part in raw.split("\r"):
            lines.append(part.strip())
    return lines


def _check_doctor_hard_lines(lines: list[str]) -> bool:
    """Reject fatal markers, ✗ lines, or core warnings; return True if OpenRouter warned."""
    openrouter_warned = False
    for line in lines:
        if not line:
            continue
        if "✗" in line or any(marker in line for marker in _DOCTOR_FATAL_MARKERS):
            raise RestoreFail("doctor")
        if line.startswith("⚠"):
            body = line[1:].lstrip("\ufe0e\ufe0f").strip()
            if any(body.startswith(prefix) for prefix in _DOCTOR_CORE_WARN_PREFIXES):
                raise RestoreFail("doctor")
            if "state.db" in body:
                raise RestoreFail("doctor")
            if body == "OpenRouter API" or body.startswith("OpenRouter API "):
                openrouter_warned = True
                raise RestoreFail("doctor")
    return openrouter_warned


def _evaluate_doctor(rc: int, stdout: str, stderr: str, home: Path) -> int:
    """Validate hermes doctor exit status and output fail-closed.

    Returns 0 when rc == 0 (after verifying no fatal/core failure lines or
    non-SGR escape sequences appeared in stdout/stderr), or the count of
    allowlisted non-core advisories when rc == 1 and every core check passed
    with zero hard failures. Raises RestoreFail("doctor") on any core failure,
    unknown issue, crash, or empty rc == 1 output without echoing raw output.
    """
    if rc not in (0, 1):
        raise RestoreFail("doctor")
    out_lines = _doctor_lines(stdout)
    err_lines = _doctor_lines(stderr)
    if any(_DOCTOR_SUMMARY_HEADER_RE.fullmatch(line) for line in err_lines if line):
        raise RestoreFail("doctor")
    has_openrouter_warn = _check_doctor_hard_lines([*out_lines, *err_lines])
    if rc == 0:
        if any(_DOCTOR_SUMMARY_HEADER_RE.fullmatch(line) for line in out_lines if line):
            raise RestoreFail("doctor")
        return 0
    if not any(out_lines):
        raise RestoreFail("doctor")
    has_banner = False
    has_config_ok = False
    has_cred_ok = False
    has_openrouter_ok = False
    has_memory_ok = False
    has_state_db_ok = False
    summary_idx: int | None = None
    summary_expected = 0
    for idx, line in enumerate(out_lines):
        if not line:
            continue
        header_match = _DOCTOR_SUMMARY_HEADER_RE.fullmatch(line)
        if header_match is not None:
            if not has_banner or summary_idx is not None:
                raise RestoreFail("doctor")
            summary_idx = idx
            summary_expected = int(header_match.group(1))
            continue
        if not has_banner:
            if "Hermes Doctor" in line:
                has_banner = True
                continue
            if line.startswith(("✓", "⚠")) or _DOCTOR_SUMMARY_ITEM_RE.fullmatch(line):
                raise RestoreFail("doctor")
            continue
        if summary_idx is not None:
            continue
        if line.startswith("✓"):
            body = line[1:].strip()
            if "config.yaml exists" in body or body.startswith("Config backend:"):
                has_config_ok = True
            if body.startswith("API key or custom endpoint configured"):
                has_cred_ok = True
            if body == "OpenRouter API" or body.startswith("OpenRouter API "):
                has_openrouter_ok = True
            if (body == "Built-in memory active"
                    or body.startswith("Built-in memory active ")
                    or body.endswith(" provider active")):
                has_memory_ok = True
            if "state.db exists (" in body:
                has_state_db_ok = True
    if not (has_banner and has_config_ok and has_cred_ok and has_openrouter_ok and has_memory_ok) or has_openrouter_warn:
        raise RestoreFail("doctor")
    try:
        has_state_db_file = stat.S_ISREG(os.lstat(home / "state.db").st_mode)
    except OSError:
        has_state_db_file = False
    if has_state_db_file and not has_state_db_ok:
        raise RestoreFail("doctor")
    if summary_idx is None or summary_expected < 1:
        raise RestoreFail("doctor")
    issues: list[str] = []
    expected_num = 1
    saw_tip = False
    for line in out_lines[summary_idx + 1 :]:
        if not line:
            continue
        if line == _DOCTOR_TIP_LINE:
            if saw_tip or len(issues) != summary_expected:
                raise RestoreFail("doctor")
            saw_tip = True
            continue
        if saw_tip:
            raise RestoreFail("doctor")
        item_match = _DOCTOR_SUMMARY_ITEM_RE.fullmatch(line)
        if item_match is None or int(item_match.group(1)) != expected_num:
            raise RestoreFail("doctor")
        issue_text = item_match.group(2).strip()
        if issue_text not in _DOCTOR_ADVISORY_ISSUES:
            raise RestoreFail("doctor")
        issues.append(issue_text)
        expected_num += 1
    if len(issues) != summary_expected:
        raise RestoreFail("doctor")
    return len(issues)


def _doctor_with_temp_env(home: Path) -> tuple[int, str, str]:
    """Run hermes doctor with a temporary empty 0600 .env marker.

    Credentials arrive via Kubernetes envFrom, and the nightly DB-only backup
    never contains .env, so fail closed on any collision or unlink error.
    """
    env_path = home / ".env"
    try:
        fd = os.open(env_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except OSError:
        raise RestoreFail("env") from None
    close_failed = False
    unlink_failed = False
    result: tuple[int, str, str] = (1, "", "")
    try:
        try:
            os.close(fd)
        except OSError:
            close_failed = True
        if not close_failed:
            result = _command_capture(["hermes", "doctor"], home)
    finally:
        try:
            os.unlink(env_path)
        except OSError:
            unlink_failed = True
    if close_failed or unlink_failed:
        raise RestoreFail("env")
    return result


def _command_capture(argv: list[str], home: Path) -> tuple[int, str, str]:
    try:
        completed = subprocess.run(
            argv,
            cwd=str(home),
            capture_output=True,
            timeout=DOCTOR_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        return 124, "", ""
    except OSError:
        return 127, "", ""
    stdout = completed.stdout.decode("utf-8", errors="replace") if completed.stdout else ""
    stderr = completed.stderr.decode("utf-8", errors="replace") if completed.stderr else ""
    return completed.returncode, stdout, stderr


def _command(argv: list[str], home: Path) -> int:
    try:
        completed = subprocess.run(argv, cwd=str(home), capture_output=True)
    except OSError:
        return 127
    return completed.returncode


def _restore(source_text: str, home_text: str, seed_text: str) -> None:
    started = time.monotonic()
    source = _real_dir(source_text, "source")
    stamp = source.name
    if _STAMP.fullmatch(stamp) is None or stamp in (".", ".."):
        raise RestoreFail("source")
    home = _real_dir(home_text, "dest")
    seed = _real_dir(str(Path(seed_text).parent), "seed") / Path(seed_text).name
    if any(part == ".." for part in seed_text.split("/")):
        raise RestoreFail("seed")

    try:
        os.chmod(home, 0o700)
    except OSError:
        raise RestoreFail("dest") from None

    try:
        entries = sorted(os.scandir(source), key=lambda entry: entry.name)
    except OSError:
        raise RestoreFail("member") from None
    if not entries:
        raise RestoreFail("member")

    plan: list[tuple[str, Path, str]] = []
    seen: set[str] = set()
    for entry in entries:
        name = entry.name
        rel = classify(name)
        if rel is None:
            raise RestoreFail("member")
        try:
            st = os.lstat(entry.path)
        except OSError:
            raise RestoreFail("member") from None
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise RestoreFail("member")
        if rel in seen:
            raise RestoreFail("member")
        seen.add(rel)
        plan.append((name, Path(entry.path), rel))

    if _exists(home / "state.db"):
        raise RestoreFail("dest")
    for _name, _src, rel in plan:
        parts = rel.split("/")
        if _exists(home.joinpath(*parts)):
            raise RestoreFail("dest")

    copied = 0
    for _name, src, rel in plan:
        parts = rel.split("/")
        target_dir = _real_target_dir(home, parts[:-1]) if len(parts) > 1 else home
        if len(parts) > 1:
            os.chmod(target_dir, 0o700)
        dst = target_dir / parts[-1]
        _copy_file(src, dst)
        copied += 1
    _emit(f"hermes-c1-restore: stamp {stamp}")
    _emit(f"hermes-c1-restore: copied {copied} file(s)")

    by_rel = {rel: home.joinpath(*rel.split("/")) for _name, _src, rel in plan}
    ordered = [rel for rel in CANONICAL_ORDER if rel in by_rel]
    ordered += sorted(rel for rel in by_rel if rel not in PLAIN_NAMES)
    for rel in ordered:
        _integrity(by_rel[rel])
        _emit(f"hermes-c1-restore: integrity {rel} ok")

    _seed(home / "config.yaml", seed)

    if _command(["hermes", "sessions", "list"], home) != 0:
        raise RestoreFail("sessions")
    _emit("hermes-c1-restore: sessions exit 0")
    doctor_rc, doctor_stdout, doctor_stderr = _doctor_with_temp_env(home)
    advisories = _evaluate_doctor(doctor_rc, doctor_stdout, doctor_stderr, home)
    if doctor_rc == 0:
        _emit("hermes-c1-restore: doctor exit 0")
    else:
        _emit(f"hermes-c1-restore: doctor ok (rc=1, advisories={advisories})")
    elapsed = int(time.monotonic() - started)
    _emit(f"hermes-c1-restore: restore_rto_seconds={elapsed}")
    _emit("hermes-c1-restore: pass")


def _parse(argv: list[str]) -> tuple[str, str, str]:
    source = home = None
    seed = DEFAULT_SEED
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--source" and index + 1 < len(argv) and source is None:
            source = argv[index + 1]
            index += 2
            continue
        if item == "--home" and index + 1 < len(argv) and home is None:
            home = argv[index + 1]
            index += 2
            continue
        if item == "--seed" and index + 1 < len(argv) and seed == DEFAULT_SEED:
            seed = argv[index + 1]
            index += 2
            continue
        raise RestoreFail("args")
    if source is None or home is None:
        raise RestoreFail("args")
    return source, home, seed


def main(argv: list[str] | None = None) -> int:
    try:
        source, home, seed = _parse(sys.argv[1:] if argv is None else argv)
        _restore(source, home, seed)
    except RestoreFail as exc:
        sys.stderr.write(f"hermes-c1-restore: fail {exc.code}\n")
        return 1
    except Exception:
        sys.stderr.write("hermes-c1-restore: fail member\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
