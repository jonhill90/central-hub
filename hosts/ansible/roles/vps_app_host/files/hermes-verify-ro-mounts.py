#!/usr/bin/python3 -I
"""Verify Hermes's /opt/hermes-ro/* bind mounts against host ~hermes/data/* directories.

Closes any symlink-swap TOCTOU window between pre-compose directory validation and Docker
mounting /opt/hermes-ro/*:
  1. Resolves the running hermes container PID via `docker inspect`.
  2. Parses /proc/<pid>/mountinfo and requires every /opt/hermes-ro/* target to be mounted `ro`.
  3. Opens each host source directory under <hermes_home>/data/ with O_NOFOLLOW|O_DIRECTORY
     and compares its kernel (st_dev, st_ino) against /proc/<pid>/root/opt/hermes-ro/<name>.
  4. On any mismatch, symlink substitution, unreadable/invalid mountinfo, or unexpected error,
     attempts `docker stop hermes`, independently confirms `State.Running == false` (or absent),
     and exits non-zero (explicitly reporting CONTAINMENT FAILED if stop cannot be confirmed).

Usage:
  hermes-verify-ro-mounts <hermes_home> [require_running: true|false] [proc_root]
"""

from __future__ import annotations

import os
import re
import stat
import subprocess
import sys

# Distinct non-1 exit codes so a generic Python crash (exit 1) can NEVER alias confirmed containment.
EXIT_CONTAINED = 10
EXIT_CONTAINMENT_FAILED = 20
HERMES_ABSENT_LINE_RE = re.compile(r"^(?:error(?:\s+response\s+from\s+daemon)?:\s*)?no such (?:object|container):\s*hermes$", re.I)
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def is_hermes_absent(stdout: str, stderr: str) -> bool:
    """True only when docker inspect unambiguously reports hermes absent with no stdout or secondary error."""
    if (stdout or "").strip():
        return False
    lines = [line.strip() for line in (stderr or "").splitlines() if line.strip()]
    return len(lines) == 1 and bool(HERMES_ABSENT_LINE_RE.fullmatch(lines[0]))
MOUNTS = (
    (("knowledge", "agent-notebook"), "agent-notebook"),
    (("knowledge", "graphify-out"), "graphify-out"),
    (("knowledge", "interoperable-context"), "interoperable-context"),
    (("workspace", "repos"), "repos"),
    (("workspace", "worktrees"), "worktrees"),
    (("workspace", "pr-bundles"), "pr-bundles"),
    (("kanban", "attachments"), "kanban-attachments"),
)


def fail_stop(reason: str) -> None:
    stopped = False
    detail = ""
    try:
        sr = subprocess.run(
            ["docker", "stop", "hermes"],
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
            timeout=30,
        )
        if sr.returncode == 0:
            ir = subprocess.run(
                ["docker", "inspect", "-f", "{{.State.Running}}", "hermes"],
                capture_output=True,
                text=True,
                errors="replace",
                check=False,
                timeout=30,
            )
            if ir.returncode == 0 and (ir.stdout or "").strip() == "false":
                stopped = True
            elif ir.returncode != 0 and is_hermes_absent(ir.stdout, ir.stderr):
                stopped = True
            else:
                detail = f"post-stop inspect rc={ir.returncode} running={(ir.stdout or '').strip()!r}"
        else:
            detail = f"docker stop rc={sr.returncode}"
    except Exception as exc:
        detail = f"stop/inspect error: {type(exc).__name__}"
    if stopped:
        print("hermes ro-mount verification failed (container stopped and confirmed): " + reason, file=sys.stderr)
        raise SystemExit(EXIT_CONTAINED)
    print(
        f"hermes ro-mount verification failed (CONTAINMENT FAILED: could not confirm hermes stopped; {detail}): {reason}",
        file=sys.stderr,
    )
    raise SystemExit(EXIT_CONTAINMENT_FAILED)


def open_chain(base_fd: int, parts: tuple[str, ...] | list[str], label: str) -> int:
    fd = os.dup(base_fd)
    for part in parts:
        try:
            nfd = os.open(part, DIR_FLAGS, dir_fd=fd)
        except OSError:
            os.close(fd)
            fail_stop(f"{label} missing, symlinked, or non-directory at {part}")
        os.close(fd)
        fd = nfd
    return fd


def verify(home: str, require_running: bool = True, proc_root: str = "/proc") -> None:
    if not home or not home.startswith("/"):
        fail_stop(f"invalid hermes home path: {home!r}")
    try:
        r = subprocess.run(
            ["docker", "inspect", "-f", "{{.State.Running}} {{.State.Pid}}", "hermes"],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=30,
        )
    except Exception as exc:
        fail_stop(f"docker inspect failed: {type(exc).__name__}")
    if r.returncode != 0:
        if not require_running and is_hermes_absent(r.stdout, r.stderr):
            return
        fail_stop(f"docker inspect returned rc={r.returncode}")
    parts_out = (r.stdout or "").strip().split()
    running = parts_out[0] if len(parts_out) >= 1 else ""
    pid_str = parts_out[1] if len(parts_out) >= 2 else ""
    if running == "false" and not require_running:
        return
    if running != "true" or not pid_str.isdigit() or int(pid_str) <= 0:
        fail_stop(f"could not resolve running hermes container PID (running={running!r} pid={pid_str!r})")
    pid = int(pid_str)
    mi_path = os.path.join(proc_root, str(pid), "mountinfo")
    try:
        with open(mi_path, "r", encoding="utf-8") as f:
            mi_lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        fail_stop(f"could not read {mi_path}: {type(exc).__name__}")
    ro_targets: dict[str, list[str]] = {}
    for line in mi_lines:
        fields = line.split(" ")
        if len(fields) >= 6:
            ro_targets[fields[4]] = fields[5].split(",")
    root_fd = os.open("/", DIR_FLAGS)
    try:
        data_fd = open_chain(root_fd, [p for p in home.split("/") if p] + ["data"], "host hermes data")
        croot_fd = -1
        try:
            # /proc/<pid>/root is a kernel magic symlink into the container's mount namespace.
            try:
                croot_fd = os.open(os.path.join(proc_root, str(pid), "root"), os.O_RDONLY | os.O_DIRECTORY)
            except OSError as exc:
                fail_stop(f"could not open container root for PID {pid}: {type(exc).__name__}")
            for rel, name in MOUNTS:
                target = f"/opt/hermes-ro/{name}"
                opts = ro_targets.get(target)
                if not opts or "ro" not in opts:
                    fail_stop(f"{target} is not mounted read-only in mountinfo")
                hfd = open_chain(data_fd, rel, f"host {'/'.join(rel)}")
                try:
                    hst = os.fstat(hfd)
                finally:
                    os.close(hfd)
                cfd = open_chain(croot_fd, ("opt", "hermes-ro", name), f"container {target}")
                try:
                    cst = os.fstat(cfd)
                finally:
                    os.close(cfd)
                if not stat.S_ISDIR(hst.st_mode) or not stat.S_ISDIR(cst.st_mode):
                    fail_stop(f"{target} is not a directory")
                if (hst.st_dev, hst.st_ino) != (cst.st_dev, cst.st_ino):
                    fail_stop(f"{target} dev:ino mismatch against host {'/'.join(rel)} (possible symlink swap)")
        finally:
            if croot_fd >= 0:
                os.close(croot_fd)
            os.close(data_fd)
    finally:
        os.close(root_fd)


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if not args:
        fail_stop("missing hermes home directory argument")
    home = args[0]
    require_running = (args[1] if len(args) > 1 else "true").lower() == "true"
    proc_root = args[2] if len(args) > 2 and args[2] else "/proc"
    try:
        verify(home, require_running=require_running, proc_root=proc_root)
    except SystemExit:
        raise
    except Exception as exc:
        fail_stop(f"unexpected verification error: {type(exc).__name__}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
