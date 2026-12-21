#!/usr/bin/python3 -I
"""Encrypt one Hermes move bundle to an age recipient and keep seven copies.

age is BSD-3-Clause (docs/standards/components.yaml). This file does not
vendor it and does not link it; it only execs the ``age`` binary on PATH.
Stdlib only. The recipient is a parameter from a mode-0600 file and is never
printed.

  python3 -I hermes-move-ship.py \\
      --bundle <hermes-move.tar> \\
      --recipient-file <mode 0600 file, not in git> \\
      --dest <directory> \\
      [--backup-dir <vps-backup folder>]

Spec section 5's example has the three required flags. ``--backup-dir`` is
optional and explicit: a destination inside that folder is refused. A
destination is also refused when it is the backup folder itself or nested in
a folder that directly holds a file named secrets.tar (that name is never
opened). A destination on the same device is allowed. The same-device warning
belongs to hermes-move-export, not to this tool.

On success the ciphertext is ``<dest>/hermes-move-<utc>.tar.age`` mode 0600
and the plaintext bundle is unlinked. The new ciphertext is checked (present,
regular, mode 0600, non-empty, same size and sha256) before the plaintext is
touched and again before success is reported. Retention never deletes the
new ciphertext: it keeps it plus six other generations, and a retention
failure leaves the plaintext bundle in place. A bundle equal to or inside
``--backup-dir`` is refused before encryption. On age failure, or if this
process is signalled while age is running, the partial ciphertext is removed
and the plaintext bundle stays in its own directory (the staging dir). It is
not copied into the destination.
"""

from __future__ import annotations

import fnmatch
import hashlib
import os
import shutil
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

RETAIN = 7
OUT_MODE = 0o600
BLOCKED_NAME = "secrets.tar"
GENERATION = "hermes-move-*.tar.age"


class Refuse(Exception):
    def __init__(self, line: str, code: int = 1) -> None:
        super().__init__(line)
        self.line = line
        self.code = code


def say(line: str) -> None:
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def parse(argv: list[str]) -> dict[str, Path]:
    flags = {
        "--bundle": "bundle",
        "--recipient-file": "recipient_file",
        "--dest": "dest",
        "--backup-dir": "backup_dir",
    }
    required = {"bundle", "recipient_file", "dest"}
    found: dict[str, Path] = {}
    index = 0
    while index < len(argv):
        flag = argv[index]
        if flag not in flags or flags[flag] in found:
            raise ValueError(flag)
        if index + 1 >= len(argv):
            raise ValueError(flag)
        value = argv[index + 1]
        if value == "" or value.startswith("-") or "\x00" in value:
            raise ValueError(flag)
        found[flags[flag]] = Path(value)
        index += 2
    if set(found) < required or not required <= set(found) <= required | {"backup_dir"}:
        raise ValueError("missing")
    return found


def find_age() -> str | None:
    found = shutil.which("age")
    if not found:
        return None
    try:
        st = os.stat(found)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode) or not os.access(found, os.X_OK):
        return None
    return found


def blocked(path: Path) -> bool:
    if path.name == BLOCKED_NAME:
        return True
    try:
        return path.resolve().name == BLOCKED_NAME
    except OSError:
        return False


def real_dir(path: Path) -> None:
    if blocked(path):
        raise Refuse("hermes-move-ship: refuse dest")
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise Refuse("hermes-move-ship: refuse dest") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise Refuse("hermes-move-ship: refuse dest")


def is_within(child: Path, parent: Path) -> bool:
    try:
        child_r = child.resolve()
        parent_r = parent.resolve()
    except OSError as exc:
        raise Refuse("hermes-move-ship: refuse dest") from exc
    return child_r == parent_r or parent_r in child_r.parents


def tree_holds_blocked(dest: Path) -> bool:
    """True when dest, or a parent directory, has a child named secrets.tar.

    Directory entries are compared by name only. The blocked file is not opened.
    """
    try:
        current = dest.resolve()
    except OSError as exc:
        raise Refuse("hermes-move-ship: refuse dest") from exc
    seen: set[Path] = set()
    for parent in (current, *current.parents):
        if parent in seen:
            break
        seen.add(parent)
        try:
            if not stat.S_ISDIR(os.lstat(parent).st_mode):
                continue
            with os.scandir(parent) as scan:
                for entry in scan:
                    if entry.name == BLOCKED_NAME:
                        return True
        except OSError:
            continue
    return False


def bundle_ident(path: Path) -> tuple[int, int]:
    if blocked(path):
        raise Refuse("hermes-move-ship: bad bundle")
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise Refuse("hermes-move-ship: bad bundle") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise Refuse("hermes-move-ship: bad bundle")
    return (st.st_dev, st.st_ino)


def read_recipient(path: Path) -> str:
    if blocked(path):
        raise Refuse("hermes-move-ship: refuse recipient")
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise Refuse("hermes-move-ship: refuse recipient") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise Refuse("hermes-move-ship: refuse recipient")
    if stat.S_IMODE(st.st_mode) & 0o077:
        raise Refuse("hermes-move-ship: refuse recipient")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as exc:
        raise Refuse("hermes-move-ship: refuse recipient") from exc
    try:
        raw = os.read(fd, 1_000_000)
        if os.read(fd, 1):
            raise Refuse("hermes-move-ship: refuse recipient")
    finally:
        os.close(fd)
    if b"\x00" in raw:
        raise Refuse("hermes-move-ship: refuse recipient")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise Refuse("hermes-move-ship: refuse recipient") from exc
    if text.endswith("\n"):
        text = text[:-1]
    if text.endswith("\r"):
        text = text[:-1]
    if text == "":
        raise Refuse("hermes-move-ship: refuse recipient")
    return text


def generation_name(name: str) -> bool:
    return fnmatch.fnmatchcase(name, GENERATION)


def pick_output(dest: Path) -> Path:
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    for count in range(100):
        suffix = "" if count == 0 else f"-{count}"
        name = f"hermes-move-{stamp}{suffix}.tar.age"
        if not generation_name(name):
            continue
        candidate = dest / name
        if candidate.name != name:
            raise Refuse("hermes-move-ship: fail")
        try:
            os.lstat(candidate)
        except FileNotFoundError:
            return candidate
        except OSError as exc:
            raise Refuse("hermes-move-ship: fail") from exc
    raise Refuse("hermes-move-ship: fail")


def run_age(age: str, recipient: str, bundle: Path, out: Path) -> int:
    argv = [age, "-r", recipient, "-o", str(out), str(bundle)]
    try:
        proc = subprocess.Popen(
            argv,
            shell=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as exc:
        raise Refuse("hermes-move-ship: plaintext retained") from exc
    stopped = False

    def _stop(signum: int, frame: object) -> None:
        nonlocal stopped
        stopped = True
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            try:
                proc.kill()
            except OSError:
                pass

    previous_term = signal.getsignal(signal.SIGTERM)
    previous_int = signal.getsignal(signal.SIGINT)
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    try:
        code = proc.wait()
    finally:
        signal.signal(signal.SIGTERM, previous_term)
        signal.signal(signal.SIGINT, previous_int)
    if stopped:
        discard(out)
        say("hermes-move-ship: plaintext retained")
        raise SystemExit(1)
    return code


def discard(path: Path) -> None:
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return
    except OSError:
        return
    if stat.S_ISLNK(st.st_mode) or stat.S_ISREG(st.st_mode):
        os.unlink(path)


def measure(path: Path) -> tuple[int, str]:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
        hasher = hashlib.sha256()
        total = 0
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            hasher.update(chunk)
            total += len(chunk)
    finally:
        os.close(fd)
    if total == 0:
        raise Refuse("hermes-move-ship: plaintext retained")
    return total, hasher.hexdigest()


def unlink_plaintext(path: Path, ident: tuple[int, int]) -> None:
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise Refuse("hermes-move-ship: plaintext retained")
    if (st.st_dev, st.st_ino) != ident:
        raise Refuse("hermes-move-ship: plaintext retained")
    os.unlink(path)


def verify_output(out: Path, expect: tuple[int, str] | None = None) -> tuple[int, str]:
    """Confirm out is a regular mode-0600 non-empty file with the expected size and digest."""
    try:
        st = os.lstat(out)
    except OSError as exc:
        raise Refuse("hermes-move-ship: fail") from exc
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise Refuse("hermes-move-ship: fail")
    if stat.S_IMODE(st.st_mode) != OUT_MODE:
        raise Refuse("hermes-move-ship: fail")
    try:
        size, digest = measure(out)
    except (OSError, Refuse) as exc:
        raise Refuse("hermes-move-ship: fail") from exc
    if expect is not None and (size, digest) != expect:
        raise Refuse("hermes-move-ship: fail")
    return size, digest


def prune(dest: Path, keep: Path) -> int:
    """Delete old generations, never the newly committed output; keep it plus six others."""
    try:
        keep_st = os.lstat(keep)
    except OSError as exc:
        raise Refuse("hermes-move-ship: retention failed") from exc
    if stat.S_ISLNK(keep_st.st_mode) or not stat.S_ISREG(keep_st.st_mode):
        raise Refuse("hermes-move-ship: retention failed")
    keep_ident = (keep_st.st_dev, keep_st.st_ino)
    keep_path = os.fspath(keep)
    protected: list[tuple[int, str, str, int, int]] = []
    others: list[tuple[int, str, str, int, int]] = []
    try:
        scan = os.scandir(dest)
    except OSError as exc:
        raise Refuse("hermes-move-ship: retention failed") from exc
    with scan:
        for entry in scan:
            name = entry.name
            if not generation_name(name):
                continue
            try:
                st = os.lstat(entry.path)
            except OSError:
                continue
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                continue
            row = (st.st_mtime_ns, name, entry.path, st.st_dev, st.st_ino)
            if entry.path == keep_path and (st.st_dev, st.st_ino) == keep_ident:
                protected.append(row)
            else:
                others.append(row)
    others.sort(key=lambda row: (row[0], row[1]), reverse=True)
    for _mtime, name, path, dev, ino in others[RETAIN - 1:]:
        if not generation_name(name) or os.path.basename(path) != name:
            continue
        try:
            st = os.lstat(path)
        except FileNotFoundError:
            continue
        except OSError as exc:
            raise Refuse("hermes-move-ship: retention failed") from exc
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            continue
        if (st.st_dev, st.st_ino) != (dev, ino):
            continue
        try:
            os.unlink(path)
        except FileNotFoundError:
            continue
        except OSError as exc:
            raise Refuse("hermes-move-ship: retention failed") from exc
    kept = 0
    try:
        with os.scandir(dest) as scan:
            for entry in scan:
                if not generation_name(entry.name):
                    continue
                try:
                    st = os.lstat(entry.path)
                except OSError:
                    continue
                if stat.S_ISREG(st.st_mode) and not stat.S_ISLNK(st.st_mode):
                    kept += 1
    except OSError as exc:
        raise Refuse("hermes-move-ship: retention failed") from exc
    if len(protected) != 1 or kept < 1:
        raise Refuse("hermes-move-ship: retention failed")
    return kept


def ship(opts: dict[str, Path], age: str) -> int:
    dest = opts["dest"]
    bundle = opts["bundle"]
    real_dir(dest)
    backup = opts.get("backup_dir")
    if backup is not None:
        real_dir(backup)
        if is_within(dest, backup):
            raise Refuse("hermes-move-ship: refuse dest")
    if tree_holds_blocked(dest):
        raise Refuse("hermes-move-ship: refuse dest")
    ident = bundle_ident(bundle)
    if backup is not None:
        try:
            inside_backup = is_within(bundle, backup)
        except Refuse as exc:
            raise Refuse("hermes-move-ship: bad bundle") from exc
        if inside_backup:
            raise Refuse("hermes-move-ship: bad bundle")
    recipient = read_recipient(opts["recipient_file"])
    out = pick_output(dest)
    code = run_age(age, recipient, bundle, out)
    if code != 0:
        discard(out)
        raise Refuse("hermes-move-ship: plaintext retained")
    try:
        st = os.lstat(out)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            raise Refuse("hermes-move-ship: plaintext retained")
        os.chmod(out, OUT_MODE)
    except Refuse:
        discard(out)
        raise
    except OSError as exc:
        discard(out)
        raise Refuse("hermes-move-ship: plaintext retained") from exc
    # Confirm the ciphertext is present and valid before retention and before the plaintext is touched.
    try:
        size, digest = verify_output(out)
    except Refuse as exc:
        discard(out)
        raise Refuse("hermes-move-ship: plaintext retained") from exc
    # Retention runs before the plaintext is unlinked, so a retention failure preserves the source.
    kept = prune(dest, out)
    try:
        verify_output(out, (size, digest))
    except Refuse as exc:
        discard(out)
        raise Refuse("hermes-move-ship: plaintext retained") from exc
    try:
        unlink_plaintext(bundle, ident)
    except Refuse:
        discard(out)
        raise
    except OSError as exc:
        discard(out)
        raise Refuse("hermes-move-ship: plaintext retained") from exc
    try:
        verify_output(out, (size, digest))
    except Refuse:
        say("hermes-move-ship: fail")
        return 1
    say(f"hermes-move-ship: age ok bytes={size} sha256={digest}")
    say("hermes-move-ship: plaintext removed")
    say(f"hermes-move-ship: retain {kept}")
    say("hermes-move-ship: pass")
    return 0


def main(argv: list[str] | None = None) -> int:
    if argv is None:
        argv = sys.argv[1:]
    try:
        opts = parse(list(argv))
    except ValueError:
        say("hermes-move-ship: bad args")
        return 1
    age = find_age()
    if age is None:
        say("hermes-move-ship: age missing")
        return 3
    try:
        return ship(opts, age)
    except Refuse as exc:
        say(exc.line)
        return exc.code


if __name__ == "__main__":
    sys.exit(main())
