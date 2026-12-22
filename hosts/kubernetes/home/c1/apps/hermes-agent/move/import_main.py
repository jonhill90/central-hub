#!/usr/bin/env python3
"""Import a Hermes move bundle into a pod home.

--extract reads the bundle (a path, or - for stdin), checks members, and
drops credential basenames and credential-name patterns that are still inside.
--role checks each recorded database, then runs doctor and sessions. A sibling
rewrite module is used only when that file is present.
"""

from __future__ import annotations

import hashlib
import hmac
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import tarfile
import time
import urllib.parse
from pathlib import Path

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
DROP_SUFFIXES = (".env", ".pem", ".key", ".p12", ".pfx", ".jks", ".age", ".kubeconfig")
DROP_PREFIXES = ("id_rsa", "id_ed25519", "id_ecdsa")
SKIP_TOP_DIRS = frozenset({"installs", "backups"})
_FOLDED_BASENAMES = frozenset(item.casefold() for item in DROP_BASENAMES)
_FOLDED_SUFFIXES = tuple(item.casefold() for item in DROP_SUFFIXES)
_FOLDED_PREFIXES = tuple(item.casefold() for item in DROP_PREFIXES)
_FOLDED_SKIP_TOP_DIRS = frozenset(item.casefold() for item in SKIP_TOP_DIRS)

DATA_ARCHIVE = "hermes-data.tar.gz"
VECTOR_ARCHIVE = "hermes-qdrant.tar"
MANIFEST_NAME = "hermes-move.manifest.json"
ALLOWED = frozenset({DATA_ARCHIVE, VECTOR_ARCHIVE, MANIFEST_NAME})
MAX_MEMBER_BYTES = 8 * (1 << 30)
MAX_TOTAL_BYTES = 32 * (1 << 30)
MAX_MEMBERS = 100_000
MAX_MANIFEST_BYTES = 32 * (1 << 20)
ROLES = frozenset({"smoke", "drill", "cutover", "vps"})
_REL = re.compile(r"[A-Za-z0-9_./-]{1,200}")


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


def _dropped_part(part: str) -> bool:
    folded = part.casefold()
    return (
        folded in _FOLDED_BASENAMES
        or folded.startswith(".env")
        or "token" in folded
        or "secret" in folded
        or folded.endswith("auth.json")
        or folded.endswith(_FOLDED_SUFFIXES)
        or folded.startswith(_FOLDED_PREFIXES)
    )


def _omitted(name: str) -> bool:
    parts = _parts(name)
    if parts is None:
        return False
    if parts[0].casefold() in _FOLDED_SKIP_TOP_DIRS:
        return True
    return any(_dropped_part(part) for part in parts)


def _safe_rel(name: str) -> str | None:
    parts = _parts(name)
    if parts is None:
        return None
    return "/".join(parts)


def _under(root: Path, child: Path) -> bool:
    root_text = str(root)
    child_text = str(child)
    return child_text == root_text or child_text.startswith(root_text + os.sep)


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


def _write_exact(path: Path, handle, size: int, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
    remaining = size
    try:
        while remaining > 0:
            chunk = handle.read(min(1 << 20, remaining))
            if not chunk:
                raise MoveFail("member")
            os.write(fd, chunk)
            remaining -= len(chunk)
    except MoveFail:
        raise
    except OSError:
        raise MoveFail("member") from None
    finally:
        os.close(fd)
    os.chmod(path, 0o700 if mode & 0o111 else 0o600)


def _copy_exact(path: Path, handle, size: int) -> str:
    digest = hashlib.sha256()
    fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
    remaining = size
    try:
        while remaining > 0:
            chunk = handle.read(min(1 << 20, remaining))
            if not chunk:
                raise MoveFail("member")
            os.write(fd, chunk)
            digest.update(chunk)
            remaining -= len(chunk)
        os.fsync(fd)
    except MoveFail:
        raise
    except OSError:
        raise MoveFail("member") from None
    finally:
        os.close(fd)
    os.chmod(path, 0o600)
    return digest.hexdigest()


def _read_exact(handle, size: int, cap: int) -> bytes:
    if size < 0 or size > cap:
        raise MoveFail("member")
    payload = handle.read(size + 1) if handle is not None else None
    if payload is None or len(payload) != size:
        raise MoveFail("member")
    return payload


def _open_tar(path: Path, mode: str):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    handle = os.fdopen(fd, "rb")
    try:
        return handle, tarfile.open(fileobj=handle, mode=mode)
    except Exception:
        handle.close()
        raise


def _walk_blocked(path: Path, gz: bool) -> None:
    mode = "r:gz" if gz else "r:"
    handle, archive = _open_tar(path, mode)
    total = 0
    count = 0
    try:
        for member in archive:
            count += 1
            if count > MAX_MEMBERS:
                raise MoveFail("member")
            if _is_root_dir(member):
                continue
            if member_blocked(member):
                raise MoveFail("member")
            total += member.size if member.isfile() else 0
            if total > MAX_TOTAL_BYTES:
                raise MoveFail("member")
    except MoveFail:
        raise
    except (tarfile.TarError, OSError, ValueError):
        raise MoveFail("member") from None
    finally:
        archive.close()
        handle.close()


def _extract_tree(archive_path: Path, tree: Path) -> int:
    handle, archive = _open_tar(archive_path, "r:gz")
    skipped = 0
    total = 0
    count = 0
    try:
        for member in archive:
            count += 1
            if count > MAX_MEMBERS:
                raise MoveFail("member")
            if _is_root_dir(member):
                continue
            if member_blocked(member):
                raise MoveFail("member")
            total += member.size if member.isfile() else 0
            if total > MAX_TOTAL_BYTES:
                raise MoveFail("member")
            if _omitted(member.name):
                skipped += 1
                if member.isfile():
                    payload = archive.extractfile(member)
                    if payload is None:
                        raise MoveFail("member")
                    _read_exact(payload, member.size, MAX_MEMBER_BYTES)
                continue
            rel = _safe_rel(member.name)
            if rel is None:
                raise MoveFail("member")
            dest = tree.joinpath(*rel.split("/"))
            if not _under(tree, dest):
                raise MoveFail("member")
            if member.isdir():
                dest.mkdir(parents=True, mode=0o700, exist_ok=True)
                os.chmod(dest, 0o700)
            elif member.isfile():
                payload = archive.extractfile(member)
                if payload is None:
                    raise MoveFail("member")
                _write_exact(dest, payload, member.size, member.mode)
            else:
                raise MoveFail("member")
    except MoveFail:
        raise
    except (tarfile.TarError, OSError, ValueError):
        raise MoveFail("member") from None
    finally:
        archive.close()
        handle.close()
    return skipped


def _purge(root: Path) -> int:
    removed = 0
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        kept = []
        for dirname in dirnames:
            path = Path(dirpath) / dirname
            try:
                st = os.lstat(path)
            except OSError:
                raise MoveFail("member") from None
            if stat.S_ISLNK(st.st_mode):
                raise MoveFail("member")
            if _dropped_part(dirname):
                shutil.rmtree(path)
                removed += 1
            else:
                kept.append(dirname)
        dirnames[:] = kept
        for filename in filenames:
            path = Path(dirpath) / filename
            try:
                st = os.lstat(path)
            except OSError:
                raise MoveFail("member") from None
            if stat.S_ISLNK(st.st_mode):
                raise MoveFail("member")
            if _dropped_part(filename):
                os.unlink(path)
                removed += 1
    return removed


def _contains_omitted(root: Path) -> bool:
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        for entry in (*dirnames, *filenames):
            path = Path(dirpath) / entry
            try:
                st = os.lstat(path)
            except OSError:
                raise MoveFail("member") from None
            if stat.S_ISLNK(st.st_mode):
                raise MoveFail("member")
            if _dropped_part(entry):
                return True
    return False


def _promote(tree: Path, home: Path) -> None:
    for dirpath, _dirnames, filenames in os.walk(tree):
        rel = Path(dirpath).relative_to(tree)
        target = home if rel == Path(".") else home.joinpath(*rel.parts)
        if not _under(home, target):
            raise MoveFail("member")
        if not target.exists():
            os.mkdir(target, 0o700)
        else:
            st = os.lstat(target)
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
                raise MoveFail("member")
        os.chmod(target, 0o700)
        for filename in filenames:
            src = Path(dirpath) / filename
            dst = target / filename
            if not _under(home, dst):
                raise MoveFail("member")
            st = os.lstat(src)
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                raise MoveFail("member")
            if dst.exists() or dst.is_symlink():
                dst_st = os.lstat(dst)
                if stat.S_ISLNK(dst_st.st_mode) or not stat.S_ISREG(dst_st.st_mode):
                    raise MoveFail("member")
                os.unlink(dst)
            os.rename(src, dst)
            os.chmod(dst, 0o700 if st.st_mode & 0o111 else 0o600)


def _extract(source: str, home: Path) -> None:
    try:
        os.lstat(home / "state.db")
    except FileNotFoundError:
        pass
    except OSError:
        raise MoveFail("dest") from None
    else:
        raise MoveFail("dest")
    work = home / ".import-work"
    if work.exists():
        raise MoveFail("dest")
    os.mkdir(work, 0o700)
    partial = home / ".manifest-partial"
    try:
        data_path = work / "data.tar.gz"
        vector_path = work / "vector.tar"
        manifest_bytes = None
        data_digest = vector_digest = None
        if source == "-":
            stream = sys.stdin.buffer
            own_stream = False
        else:
            try:
                fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW)
            except OSError:
                raise MoveFail("manifest") from None
            stream = os.fdopen(fd, "rb")
            own_stream = True
        try:
            try:
                with tarfile.open(fileobj=stream, mode="r|") as outer:
                    seen: set[str] = set()
                    for member in outer:
                        if member.name in seen or member.name not in ALLOWED or member_blocked(member):
                            raise MoveFail("member")
                        seen.add(member.name)
                        payload = outer.extractfile(member)
                        if payload is None:
                            raise MoveFail("member")
                        if member.name == DATA_ARCHIVE:
                            data_digest = _copy_exact(data_path, payload, member.size)
                        elif member.name == VECTOR_ARCHIVE:
                            vector_digest = _copy_exact(vector_path, payload, member.size)
                        else:
                            manifest_bytes = _read_exact(payload, member.size, MAX_MANIFEST_BYTES)
            except MoveFail:
                raise
            except (tarfile.TarError, OSError, ValueError):
                raise MoveFail("member") from None
        finally:
            if own_stream:
                stream.close()
        if manifest_bytes is None or data_digest is None:
            raise MoveFail("manifest")
        try:
            doc = json.loads(manifest_bytes.decode())
        except (UnicodeError, ValueError):
            raise MoveFail("manifest") from None
        if not isinstance(doc, dict):
            raise MoveFail("manifest")
        recorded = doc.get("data_sha256")
        if (not isinstance(recorded, str) or len(recorded) != len(data_digest)
                or not hmac.compare_digest(data_digest, recorded)):
            raise MoveFail("digest")
        if vector_digest is not None:
            recorded_vector = doc.get("qdrant_sha256")
            if (not isinstance(recorded_vector, str) or len(recorded_vector) != len(vector_digest)
                    or not hmac.compare_digest(vector_digest, recorded_vector)):
                raise MoveFail("digest")
            _walk_blocked(vector_path, gz=False)
        elif "qdrant_sha256" in doc:
            raise MoveFail("manifest")
        tree = work / "tree"
        tree.mkdir(mode=0o700)
        skipped = _extract_tree(data_path, tree)
        removed = _purge(tree)
        _promote(tree, home)
        if vector_digest is not None:
            carried = home / "carried"
            carried.mkdir(mode=0o700, exist_ok=True)
            placed = carried / VECTOR_ARCHIVE
            if placed.exists() or placed.is_symlink():
                raise MoveFail("member")
            os.rename(vector_path, placed)
            os.chmod(placed, 0o600)
        doc["import_stripped"] = skipped + removed
        encoded = (json.dumps(doc, indent=2, sort_keys=True) + "\n").encode()
        fd = os.open(partial, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        try:
            os.write(fd, encoded)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.chmod(partial, 0o600)
        os.replace(partial, home / MANIFEST_NAME)
    except Exception:
        try:
            if partial.exists():
                partial.unlink()
        except OSError:
            pass
        raise
    finally:
        shutil.rmtree(work, ignore_errors=True)
    _emit("hermes-move-import: extract ok")


def _check_db(home: Path, rel: str, info: object) -> None:
    if not isinstance(rel, str) or _safe_rel(rel) != rel or _REL.fullmatch(rel) is None or _omitted(rel):
        raise MoveFail("member")
    if not isinstance(info, dict):
        raise MoveFail("integrity")
    path = home.joinpath(*rel.split("/"))
    if not _under(home, path):
        raise MoveFail("member")
    try:
        st = os.lstat(path)
    except OSError:
        raise MoveFail("integrity") from None
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
        raise MoveFail("integrity")
    try:
        con = sqlite3.connect(f"file:{urllib.parse.quote(str(path))}?mode=ro", uri=True)
        try:
            row = con.execute("PRAGMA integrity_check").fetchone()
            if row is None or row[0] != "ok":
                raise MoveFail("integrity")
            names = [item[0] for item in con.execute("SELECT name FROM sqlite_master WHERE type='table'")]
            if len(names) != int(info.get("tables", -1)):
                raise MoveFail("integrity")
            rows = {}
            for table in names:
                if not isinstance(table, str) or table.startswith("sqlite_"):
                    continue
                quoted = '"' + table.replace('"', '""') + '"'
                rows[table] = int(con.execute(f"SELECT count(*) FROM {quoted}").fetchone()[0])
            if rows != (info.get("rows") or {}):
                raise MoveFail("integrity")
        finally:
            con.close()
    except MoveFail:
        raise
    except (sqlite3.Error, OSError, TypeError, ValueError):
        raise MoveFail("integrity") from None


def _maybe_rewrite(role: str, home: Path) -> None:
    path = Path(__file__).resolve().parent / "rewrite.py"
    if role == "vps":
        return
    if not path.is_file():
        if role == "cutover":
            raise MoveFail("rewrite")
        _emit("hermes-move-import: rewrite skipped")
        return
    spec = importlib.util.spec_from_file_location("hermes_move_rewrite", path)
    if spec is None or spec.loader is None:
        raise MoveFail("rewrite")
    module = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(module)
        apply = getattr(module, "apply", None)
        if not callable(apply):
            raise MoveFail("rewrite")
        result = apply(role, home)
    except MoveFail:
        raise
    except Exception:
        raise MoveFail("rewrite") from None
    if not isinstance(result, dict):
        raise MoveFail("rewrite")
    backend = result.get("terminal_backend")
    dispatch = result.get("dispatch")
    unchanged = result.get("soul_unchanged")
    if not isinstance(backend, str) or re.fullmatch(r"[A-Za-z0-9._-]{1,40}", backend) is None:
        raise MoveFail("rewrite")
    if not isinstance(dispatch, bool) or not isinstance(unchanged, int) or isinstance(unchanged, bool) or unchanged < 0:
        raise MoveFail("rewrite")
    flag = "true" if dispatch else "false"
    _emit(f"hermes-move-import: rewrite role={role} terminal.backend={backend} dispatch={flag}")
    _emit(f"hermes-move-import: soul unchanged {unchanged}")


def _doctor_with_temp_env(home: Path) -> int:
    """Run hermes doctor with a temporary empty 0600 .env if absent.

    Credentials arrive via Kubernetes envFrom, and _contains_omitted rejects a
    persisted .env file, so remove the empty marker right after doctor exits.
    """
    env_path = home / ".env"
    created = False
    try:
        fd = os.open(env_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        os.close(fd)
        created = True
    except FileExistsError:
        pass
    except OSError:
        raise MoveFail("env") from None
    try:
        return _command(["hermes", "doctor"], home)
    finally:
        if created:
            try:
                os.unlink(env_path)
            except OSError:
                pass


def _command(argv: list[str], home: Path) -> int:
    try:
        completed = subprocess.run(argv, cwd=str(home), capture_output=True)
    except OSError:
        return 127
    return completed.returncode


def _role(role: str, home: Path) -> None:
    if role not in ROLES:
        raise MoveFail("args")
    started = time.monotonic()
    st = os.lstat(home)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise MoveFail("dest")
    os.chmod(home, 0o700)
    if _contains_omitted(home):
        raise MoveFail("member")
    doc_path = home / MANIFEST_NAME
    try:
        fd = os.open(doc_path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise MoveFail("manifest") from None
    try:
        raw = os.read(fd, MAX_MANIFEST_BYTES + 1)
    finally:
        os.close(fd)
    if len(raw) > MAX_MANIFEST_BYTES:
        raise MoveFail("manifest")
    try:
        doc = json.loads(raw.decode())
    except (UnicodeError, ValueError):
        raise MoveFail("manifest") from None
    if not isinstance(doc, dict):
        raise MoveFail("manifest")
    sqlite_map = doc.get("sqlite") or {}
    if not isinstance(sqlite_map, dict):
        raise MoveFail("manifest")
    for rel in sorted(sqlite_map):
        _check_db(home, rel, sqlite_map[rel])
        _emit(f"hermes-move-import: integrity {rel} ok")
    count = doc.get("import_stripped", 0)
    if isinstance(count, bool) or not isinstance(count, int) or count < 0:
        raise MoveFail("manifest")
    _emit(f"hermes-move-import: stripped {count}")
    _maybe_rewrite(role, home)
    if _doctor_with_temp_env(home) != 0:
        raise MoveFail("doctor")
    _emit("hermes-move-import: doctor exit 0")
    if _command(["hermes", "sessions", "list"], home) != 0:
        raise MoveFail("sessions")
    _emit("hermes-move-import: sessions exit 0")
    elapsed = int(time.monotonic() - started)
    _emit(f"hermes-move-import: rto_seconds={elapsed}")
    _emit("hermes-move-import: pass")


def _parse(argv: list[str]) -> tuple[str | None, str | None, str]:
    extract = role = None
    home = "/opt/data"
    index = 0
    while index < len(argv):
        item = argv[index]
        if item == "--extract" and index + 1 < len(argv) and extract is None:
            extract = argv[index + 1]
            index += 2
            continue
        if item == "--role" and index + 1 < len(argv) and role is None:
            role = argv[index + 1]
            index += 2
            continue
        if item == "--home" and index + 1 < len(argv):
            home = argv[index + 1]
            index += 2
            continue
        raise MoveFail("args")
    if (extract is None) == (role is None):
        raise MoveFail("args")
    return extract, role, home


def main(argv: list[str] | None = None) -> int:
    try:
        extract, role, home_text = _parse(sys.argv[1:] if argv is None else argv)
        home = _real_dir(Path(home_text), "dest")
        if extract is not None:
            _extract(extract, home)
        else:
            assert role is not None
            _role(role, home)
    except MoveFail as exc:
        sys.stderr.write(f"hermes-move-import: fail {exc.code}\n")
        return 1
    except Exception:
        sys.stderr.write("hermes-move-import: fail member\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
