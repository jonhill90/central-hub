#!/usr/bin/env python3
"""Filter one passing backup folder into a portable Hermes move bundle.

Reads that folder and writes only under --dest. Stdlib only. The live data
root and the container runtime are not contacted. Sibling archives other than
the Hermes data archive (and the vector archive, when the manifest lists it)
are not opened. Credential basenames, env variants, key stores and private
keys are stripped from the repacked data archive at every depth.
"""

from __future__ import annotations

import hashlib
import hmac
import io
import json
import os
import re
import shutil
import signal
import stat
import sys
import tarfile
from pathlib import Path

# Basenames removed while repacking the data archive. Neutral name on purpose:
# nothing that reaches stdout is allowed to carry a credential-shaped identifier.
DROP_BASENAMES = frozenset({
    "auth.json",
    ".env",
    ".credentials.json",
    "credentials.json",
    "secrets.env",
    "qdrant.env",
    "mem0.json",
    "id_rsa",
    "id_ed25519",
    "id_ecdsa",
    "age.key",
    ".netrc",
    ".pgpass",
    ".git-credentials",
    ".npmrc",
    ".pypirc",
    "kubeconfig",
    "token.json",
    "tokens.json",
    "secrets.json",
    ".ssh",
})
# Suffix and prefix matches widen the stripped set beyond exact basenames, so a
# renamed credential (profiles/a/.env.local, keys/private.pem, id_rsa.pub) is
# still dropped at any depth. Kept next to the basenames so the import tool and
# the pod manifest carry the same rules.
DROP_SUFFIXES = (".env", ".pem", ".key", ".p12", ".pfx", ".jks", ".age", ".kubeconfig")
DROP_PREFIXES = ("id_rsa", "id_ed25519", "id_ecdsa")
# Top-level host-runtime caches and nested backup trees that are neither
# portable state nor guaranteed symlink-free (e.g. Python/Node venvs under
# installs/ and historical backup snapshots under backups/). Dropped before
# packing so portable bundles fit 10Gi PVCs without weakening symlink refusal
# anywhere in actual Hermes state.
SKIP_TOP_DIRS = frozenset({"installs", "backups"})
_FOLDED_BASENAMES = frozenset(item.casefold() for item in DROP_BASENAMES)
_FOLDED_SUFFIXES = tuple(item.casefold() for item in DROP_SUFFIXES)
_FOLDED_PREFIXES = tuple(item.casefold() for item in DROP_PREFIXES)
_FOLDED_SKIP_TOP_DIRS = frozenset(item.casefold() for item in SKIP_TOP_DIRS)

DATA_ARCHIVE = "hermes-data.tar.gz"
VECTOR_ARCHIVE = "hermes-qdrant.tar"
BUNDLE_NAME = "hermes-move.tar"
MANIFEST_NAME = "hermes-move.manifest.json"
# Above the known compressed archive and below a declared-size bomb.
MAX_MEMBER_BYTES = 8 * (1 << 30)
MAX_TOTAL_BYTES = 32 * (1 << 30)
MAX_MEMBERS = 100_000
MAX_RAW_MEMBERS = 1_000_000
MAX_MANIFEST_BYTES = 32 * (1 << 20)
_FOLDER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}")
_HEX = re.compile(r"[0-9a-f]{64}")
_WORK_DIR = re.compile(r"\.move-([0-9]{1,10})")


class MoveFail(Exception):
    def __init__(self, code: str) -> None:
        self.code = code


def _emit(line: str) -> None:
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def _parts(name: str) -> list[str] | None:
    if not isinstance(name, str) or "\\" in name or "\x00" in name or "\n" in name or name.startswith("/"):
        return None
    if any(part == ".." for part in name.split("/")):
        return None
    parts = [part for part in name.split("/") if part not in ("", ".")]
    if not parts or any(len(part) > 255 for part in parts):
        return None
    return parts


def _is_root_dir(member: tarfile.TarInfo) -> bool:
    """True for the harmless '.' or './' root directory entry emitted by `tar -C dir .`."""
    return member.isdir() and member.name in (".", "./") and member.size == 0


def member_blocked(member: tarfile.TarInfo) -> bool:
    """True for a tar member the move must refuse rather than copy."""
    if _parts(member.name) is None:
        return True
    if member.issym() or member.islnk() or member.isdev() or member.isfifo():
        return True
    if not member.isdir() and not member.isfile():
        return True
    if member.size < 0 or member.size > MAX_MEMBER_BYTES:
        return True
    return False


def _in_skip_top_dir(name: str) -> bool:
    parts = _parts(name)
    return parts is not None and parts[0].casefold() in _FOLDED_SKIP_TOP_DIRS


# Case-insensitive .env*, *token*, and *secret* segment matching deliberately
# prioritizes zero-leakage over arbitrary filenames like tokenizer.json or
# skills/token-count/SKILL.md (zero hits in tracked Hermes profiles and skills).
def _omitted(name: str) -> bool:
    parts = _parts(name)
    if parts is None:
        return False
    if parts[0].casefold() in _FOLDED_SKIP_TOP_DIRS:
        return True
    for part in parts:
        folded = part.casefold()
        if (
            folded in _FOLDED_BASENAMES
            or folded.startswith(".env")
            or "token" in folded
            or "secret" in folded
            or folded.endswith("auth.json")
            or folded.endswith(_FOLDED_SUFFIXES)
            or folded.startswith(_FOLDED_PREFIXES)
        ):
            return True
    return False


def _safe_rel(name: str) -> str | None:
    parts = _parts(name)
    if parts is None:
        return None
    return "/".join(parts)


def _clean(name: str, kind: str, size: int, mode: int = 0o600) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name)
    info.type = tarfile.DIRTYPE if kind == "dir" else tarfile.REGTYPE
    info.size = 0 if kind == "dir" else size
    if kind == "dir":
        info.mode = 0o700
    else:
        info.mode = 0o700 if mode & 0o111 else 0o600
    info.uid = 10000
    info.gid = 10000
    info.mtime = 0
    info.uname = ""
    info.gname = ""
    return info


def _discard(handle, size: int) -> None:
    remaining = size
    while remaining > 0:
        chunk = handle.read(min(1 << 20, remaining))
        if not chunk:
            raise MoveFail("member")
        remaining -= len(chunk)


def _sha256(path: Path) -> str:
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise MoveFail("manifest") from None
    digest = hashlib.sha256()
    try:
        while True:
            chunk = os.read(fd, 1 << 20)
            if not chunk:
                break
            digest.update(chunk)
    except OSError:
        raise MoveFail("manifest") from None
    finally:
        os.close(fd)
    return digest.hexdigest()


def _regular(path: Path, code: str) -> os.stat_result:
    try:
        st = os.lstat(path)
    except OSError:
        raise MoveFail(code) from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise MoveFail(code)
    return st


def _real_dir(path: Path, code: str) -> Path:
    if not path.is_absolute():
        path = Path.cwd() / path
    path = Path(os.path.abspath(path))
    current = Path(path.anchor)
    leaf = None
    for part in path.parts[1:]:
        if part in ("", ".", ".."):
            raise MoveFail(code)
        current = current / part
        try:
            leaf = os.lstat(current)
        except OSError:
            raise MoveFail(code) from None
        if stat.S_ISLNK(leaf.st_mode):
            raise MoveFail(code)
    if leaf is None or not stat.S_ISDIR(leaf.st_mode):
        raise MoveFail(code)
    return current


def _nested(child: Path, parent: Path) -> bool:
    try:
        child.relative_to(parent)
    except ValueError:
        return False
    return child != parent


def _same_device(left: Path, right: Path) -> bool:
    return os.lstat(left).st_dev == os.lstat(right).st_dev


def _read_json(path: Path) -> dict:
    st = _regular(path, "manifest")
    if st.st_size > MAX_MANIFEST_BYTES:
        raise MoveFail("manifest")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise MoveFail("manifest") from None
    try:
        raw = os.read(fd, st.st_size + 1)
    except OSError:
        raise MoveFail("manifest") from None
    finally:
        os.close(fd)
    if len(raw) != st.st_size:
        raise MoveFail("manifest")
    try:
        doc = json.loads(raw.decode())
    except (UnicodeError, ValueError):
        raise MoveFail("manifest") from None
    if not isinstance(doc, dict):
        raise MoveFail("manifest")
    return doc


def _recorded_digest(entry: object) -> str | None:
    if not isinstance(entry, dict):
        return None
    value = entry.get("sha256")
    if not isinstance(value, str) or _HEX.fullmatch(value) is None:
        return None
    return value


def _scan(path: Path) -> None:
    """Refuse an archive whose members are unsafe. Does not rewrite it."""
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    total = 0
    count = 0
    try:
        with os.fdopen(fd, "rb") as handle:
            try:
                with tarfile.open(fileobj=handle, mode="r:") as archive:
                    for member in archive:
                        if _is_root_dir(member):
                            count += 1
                            if count > MAX_MEMBERS:
                                raise MoveFail("member")
                            continue
                        count += 1
                        if count > MAX_MEMBERS or member_blocked(member):
                            raise MoveFail("member")
                        total += member.size if member.isfile() else 0
                        if total > MAX_TOTAL_BYTES:
                            raise MoveFail("member")
            except MoveFail:
                raise
            except (tarfile.TarError, OSError, ValueError):
                raise MoveFail("member") from None
    except MoveFail:
        raise
    except OSError:
        raise MoveFail("member") from None


def _repack(src: Path, dst: Path) -> int:
    stripped = 0
    total = 0
    raw_total = 0
    count = 0
    raw_count = 0
    src_fd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW)
    dst_fd = os.open(dst, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(src_fd, "rb") as src_fh, os.fdopen(dst_fd, "wb") as dst_fh:
            try:
                with tarfile.open(fileobj=src_fh, mode="r:gz") as src_tf, tarfile.open(fileobj=dst_fh, mode="w:gz") as dst_tf:
                    for member in src_tf:
                        raw_count += 1
                        if raw_count > MAX_RAW_MEMBERS:
                            raise MoveFail("member")
                        if _is_root_dir(member):
                            continue
                        if _parts(member.name) is None:
                            raise MoveFail("member")
                        if member.size < 0 or member.size > MAX_MEMBER_BYTES:
                            raise MoveFail("member")
                        if member.islnk() or member.isdev() or member.isfifo():
                            raise MoveFail("member")
                        raw_total += member.size if member.isfile() else 0
                        if raw_total > MAX_TOTAL_BYTES:
                            raise MoveFail("member")
                        if _in_skip_top_dir(member.name):
                            # Host-runtime caches/snapshots (installs/, backups/) are omitted
                            # completely; symlinks are only tolerated on descendant paths
                            # (len(parts) >= 2) and never reach the portable bundle.
                            parts = _parts(member.name)
                            if member.issym() and (parts is None or len(parts) < 2):
                                raise MoveFail("member")
                            if not (member.isdir() or member.isfile() or member.issym()):
                                raise MoveFail("member")
                            stripped += 1
                            if member.isfile():
                                payload = src_tf.extractfile(member)
                                if payload is None:
                                    raise MoveFail("member")
                                _discard(payload, member.size)
                            continue
                        count += 1
                        if count > MAX_MEMBERS or member_blocked(member):
                            raise MoveFail("member")
                        total += member.size if member.isfile() else 0
                        if total > MAX_TOTAL_BYTES:
                            raise MoveFail("member")
                        if _omitted(member.name):
                            stripped += 1
                            if member.isfile():
                                payload = src_tf.extractfile(member)
                                if payload is None:
                                    raise MoveFail("member")
                                _discard(payload, member.size)
                            continue
                        rel = _safe_rel(member.name)
                        if rel is None:
                            raise MoveFail("member")
                        if member.isdir():
                            dst_tf.addfile(_clean(rel, "dir", 0))
                        elif member.isfile():
                            payload = src_tf.extractfile(member)
                            if payload is None:
                                raise MoveFail("member")
                            dst_tf.addfile(_clean(rel, "file", member.size, member.mode), payload)
                        else:
                            raise MoveFail("member")
            except MoveFail:
                raise
            except (tarfile.TarError, OSError, ValueError):
                raise MoveFail("member") from None
    except MoveFail:
        raise
    except OSError:
        raise MoveFail("member") from None
    os.chmod(dst, 0o600)
    return stripped


def _add_bytes(archive: tarfile.TarFile, name: str, payload: bytes) -> None:
    info = _clean(name, "file", len(payload))
    archive.addfile(info, io.BytesIO(payload))


def _add_path(archive: tarfile.TarFile, path: Path, name: str) -> None:
    st = _regular(path, "member")
    info = _clean(name, "file", st.st_size)
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as handle:
        archive.addfile(info, handle)


def _pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        return True
    return True


def _sweep_stale(dest: Path) -> None:
    try:
        names = os.listdir(dest)
    except OSError:
        return
    for name in names:
        match = _WORK_DIR.fullmatch(name)
        if match is None:
            continue
        pid = int(match.group(1))
        if pid == os.getpid() or _pid_alive(pid):
            continue
        path = dest / name
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISDIR(st.st_mode):
            continue
        shutil.rmtree(path, ignore_errors=True)


def _parse(argv: list[str]) -> tuple[str, str]:
    backup = dest = None
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--backup-dir" and index + 1 < len(argv) and backup is None:
            backup = argv[index + 1]
            index += 2
            continue
        if item == "--dest" and index + 1 < len(argv) and dest is None:
            dest = argv[index + 1]
            index += 2
            continue
        raise MoveFail("args")
    if not backup or not dest:
        raise MoveFail("args")
    return backup, dest


def _run(argv: list[str]) -> None:
    backup_text, dest_text = _parse(argv)
    backup = _real_dir(Path(backup_text), "manifest")
    dest = _real_dir(Path(dest_text), "dest")
    if backup == dest or _nested(dest, backup) or _nested(backup, dest):
        raise MoveFail("dest")
    _sweep_stale(dest)
    final = dest / BUNDLE_NAME
    if final.exists() or final.is_symlink():
        raise MoveFail("dest")
    if _FOLDER.fullmatch(backup.name) is None:
        raise MoveFail("manifest")
    manifest = _read_json(backup / "manifest.json")
    if manifest.get("result") != "pass":
        raise MoveFail("manifest")
    files = manifest.get("files")
    if not isinstance(files, dict) or DATA_ARCHIVE not in files:
        raise MoveFail("manifest")
    data_path = backup / DATA_ARCHIVE
    _regular(data_path, "manifest")
    source_digest = _sha256(data_path)
    recorded = _recorded_digest(files.get(DATA_ARCHIVE))
    if recorded is None or len(recorded) != len(source_digest) or not hmac.compare_digest(source_digest, recorded):
        raise MoveFail("digest")
    vector_path = None
    vector_digest = None
    if VECTOR_ARCHIVE in files:
        vector_path = backup / VECTOR_ARCHIVE
        _regular(vector_path, "manifest")
        vector_digest = _sha256(vector_path)
        recorded_vector = _recorded_digest(files.get(VECTOR_ARCHIVE))
        if recorded_vector is None or len(recorded_vector) != len(vector_digest) or not hmac.compare_digest(vector_digest, recorded_vector):
            raise MoveFail("digest")
        _scan(vector_path)
    sqlite_map = manifest.get("sqlite")
    if sqlite_map is not None and not isinstance(sqlite_map, dict):
        raise MoveFail("manifest")
    if "sqlite_skipped" in manifest and not isinstance(manifest.get("sqlite_skipped"), list):
        raise MoveFail("manifest")
    data_size = os.lstat(data_path).st_size
    vector_size = os.lstat(vector_path).st_size if vector_path is not None else 0
    room = os.statvfs(dest)
    if room.f_bavail * room.f_frsize < 2 * (data_size + vector_size) + (1 << 30):
        raise MoveFail("space")
    work = dest / f".move-{os.getpid()}"
    if work.exists():
        raise MoveFail("dest")
    os.mkdir(work, 0o700)
    placed = False
    try:
        repacked = work / DATA_ARCHIVE
        stripped = _repack(data_path, repacked)
        data_digest = _sha256(repacked)
        move = {
            "source_folder": backup.name,
            "source_sha256": source_digest,
            "data_sha256": data_digest,
            "stripped": stripped,
        }
        if sqlite_map is not None:
            move["sqlite"] = {
                rel: info for rel, info in sqlite_map.items()
                if not (isinstance(rel, str) and _omitted(rel))
            }
        if "sqlite_skipped" in manifest:
            move["sqlite_skipped"] = [
                item for item in manifest["sqlite_skipped"]
                if not (isinstance(item, str) and _omitted(item))
            ]
        if vector_digest is not None:
            move["qdrant_sha256"] = vector_digest
        payload = (json.dumps(move, indent=2, sort_keys=True) + "\n").encode()
        bundle = work / BUNDLE_NAME
        fd = os.open(bundle, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "wb") as handle:
            with tarfile.open(fileobj=handle, mode="w") as archive:
                _add_path(archive, repacked, DATA_ARCHIVE)
                if vector_path is not None:
                    _add_path(archive, vector_path, VECTOR_ARCHIVE)
                _add_bytes(archive, MANIFEST_NAME, payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(bundle, 0o600)
        bundle_digest = _sha256(bundle)
        bundle_size = os.lstat(bundle).st_size
        try:
            os.link(bundle, final)
        except FileExistsError:
            raise MoveFail("dest") from None
        placed = True
        os.chmod(final, 0o600)
        lines = [
            f"hermes-move-export: source {backup.name} pass",
            f"hermes-move-export: stripped {stripped}",
        ]
        if _same_device(backup, dest):
            lines.append("hermes-move-export: warn same-device")
        lines.append(f"hermes-move-export: bundle bytes={bundle_size} sha256={bundle_digest}")
        lines.append("hermes-move-export: pass")
        for line in lines:
            _emit(line)
    except Exception:
        if placed:
            try:
                os.unlink(final)
            except OSError:
                pass
        raise
    finally:
        shutil.rmtree(work, ignore_errors=True)


def _terminate(signum, _frame) -> None:
    raise SystemExit(128 + signum)


def main(argv: list[str] | None = None) -> int:
    try:
        previous = signal.signal(signal.SIGTERM, _terminate)
    except (OSError, ValueError):
        previous = None
    try:
        try:
            _run(sys.argv[1:] if argv is None else argv)
        except MoveFail as exc:
            sys.stderr.write(f"hermes-move-export: fail {exc.code}\n")
            return 1
        except Exception:
            sys.stderr.write("hermes-move-export: fail member\n")
            return 1
        return 0
    finally:
        if previous is not None:
            try:
                signal.signal(signal.SIGTERM, previous)
            except (OSError, ValueError):
                pass


if __name__ == "__main__":
    sys.exit(main())
