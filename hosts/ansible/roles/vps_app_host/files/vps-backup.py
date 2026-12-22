#!/usr/bin/python3 -I
"""vps-backup: the VPS apps' backup, restore and runtime switch (docs/specs/0011-vps-docker-compose-caddy.md).

Installed by the vps_app_host role as /usr/local/sbin/vps-backup, root only. `deploy`'s sudo does not name it
(D-0046 rule 4): `vps-apply host` runs it as root, `backup` first on a cutover and then `switch`; the owner may
run `backup` from their own login too.

  vps-backup backup            one backup of whichever runtime runs, into a new root-only folder under
                               /var/lib/vps-apply/backups/: Paperclip's pg_dump, Valkey's RDB after a finished
                               BGSAVE, the apps' data and secrets files (and, under Docker, Mem0's
                               Qdrant folder) as tar files, and manifest.json
  vps-backup check-recent      exit 0 only if a `backup` (not a switch's final one) from the last six hours passed
  vps-backup addresses <rt>    write runtime <rt>'s addresses into the apps' secrets files and first-start configs
  vps-backup proofs            exit 0 only once `vps-apply status` shows a passed proof for every app (and, under
                               Docker, `hermes sandbox` and Caddy once its private file exists), waiting up to three minutes
  vps-backup switch <rt>       the cutover (docker) or the rollback (podman): stop the writers, take the final
                               backup, restore Valkey, PostgreSQL and Paperclip's data from it before any writer
                               starts, then start the writers and run every proof

It prints names, sizes and pass or fail only, never a value.
"""
import fcntl
import gzip
import grp
import hashlib
import json
import os
import pwd
import re
import shutil
import socket
import sqlite3
import stat
import subprocess
import sys
import tarfile
import time
import urllib.parse
from pathlib import Path

WORK = Path("/var/lib/vps-apply")
BACKUPS = WORK / "backups"
COMPOSE_DIR = Path("/opt/vps-apps")
COMPOSE = ["docker", "compose", "--project-directory", str(COMPOSE_DIR)]
HERMES_RO_VERIFY_BIN = "/usr/local/sbin/hermes-verify-ro-mounts"
CADDY_ENV = Path("/etc/vps-apps/caddy.env")
VALKEY_DATA = Path("/var/lib/valkey")
VALKEY_SECRET = Path("/etc/valkey/vps-secret.conf")
VALKEY_PORT = 6379
VPS_APPLY = "/usr/local/sbin/vps-apply"
# The writers, in the order they stop; they start in the reverse order. paperclip-db and Valkey keep running with
# no client while the final backup is taken.
WRITERS = ("paperclip", "openclaw", "hermes", "omniroute")
DATA_APPS = ("omniroute", "openclaw", "hermes")
QDRANT = "hermes-qdrant"
# The spec's proof that backups work on this host: an owner-run backup that passed, at most this old.
MAX_AGE = 6 * 3600
# Hermes data: regenerable or hot folders that stay out of its archive; SQLite files are snapshotted, not tarred live.
# `workspace` is excluded except workspace/pr-bundles (verified work products). `installs` stays in: no file in this
# repo shows installs/<hash> is rebuilt by apply or holds no state (D2).
HERMES_EXCLUDE_DIRS = ("workspace", "cache", "caches", ".cache", "logs", "bundles")
HERMES_KEEP_DIRS = {"workspace": "pr-bundles"}
HERMES_EXCLUDE_FILES = ("*.sock", "*.db-wal", "*.db-shm")
SQLITE_MAGIC = b"SQLite format 3\x00"
HERMES_SQLITE_TIMEOUT = 30
# A busy or locked database is retried this many attempts in total, with these short backoffs between attempts.
SQLITE_ATTEMPTS = 3
SQLITE_RETRY_SLEEP = (1, 3)
# Disk safety before a backup folder is made: free space must clear this floor and twice the last passing archive.
MIN_FREE_BYTES = 20 * 1024 ** 3
FREE_FACTOR = 2
# Passing owner backups kept after a pass; 7 fits the measured ~4.7G data tree compressed about 3x in 94 GiB free.
RETAIN_OWNER = 7
LOCK_NAME = "backup.lock"
WAIT = 180
# Each table's exact row count, as one "schema.table|count" line per table, from inside the database container.
ROWS_SQL = ("SELECT table_schema || '.' || table_name || '|' || (xpath('/row/c/text()', query_to_xml(format("
            "'SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text "
            "FROM information_schema.tables WHERE table_type = 'BASE TABLE' "
            "AND table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY 1")
# Each app's peer address in its secrets file and first-start config (vps-apply's peer()): the name holding it, the
# text before the host, the peer's name under Docker and the port after it. Hermes has no OPENAI_BASE_URL in its
# secrets file (it hung context compaction), so None: only model.base_url in its config.yaml is moved.
ADDRESS = {
    "omniroute": ("REDIS_URL", "@", "valkey", ":6379"),
    "openclaw": ("OPENAI_BASE_URL", "http://", "omniroute-llm", ":20128"),
    "hermes": (None, "http://", "omniroute-llm", ":20128"),
    # paperclip-db's alias on its internal network (vps-apply's DOCKER_PEER): the container name could resolve to
    # its vps-loop address, where the traffic is dropped.
    "paperclip": ("DATABASE_URL", "@", "paperclip-db-internal", ":5432"),
}
# A peer name an earlier version wrote, matched so a run moves it to the name above.
OLD_PEER = {"paperclip-db-internal": "paperclip-db", "omniroute-llm": "omniroute"}
CONFIGS = {"openclaw": "data/openclaw.json", "hermes": "data/config.yaml"}
USAGE = "usage: vps-backup backup | check-recent | proofs | addresses docker|podman | switch docker|podman"


class Fail(Exception):
    """A step that failed, named by a fixed label; never carries a value."""


def say(msg):
    print(f"vps-backup: {msg}", flush=True)


def run(argv, label, stdin=None, stdout=None, timeout=600):
    """Run a command from /; raise Fail(label) unless it exits 0. Its output is never printed. `vps-apply host`
    starts this inside root-only /var/lib/vps-apply, where an app user's rootless Podman cannot even read its cwd."""
    try:
        r = subprocess.run(argv, stdin=stdin, stdout=stdout or subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=timeout, cwd="/")
    except (OSError, subprocess.SubprocessError):
        raise Fail(label) from None
    if r.returncode != 0:
        raise Fail(label)
    return r.stdout.decode(errors="replace") if stdout is None else ""


# Tar exit 1 is success only for the Hermes data archive, and only when every stderr line is benign: a socket ignored,
# GNU tar's own closing line, or "file changed as we read it" for a path that is not a SQLite database or its sidecar.
TAR_SOCKET_RE = re.compile(r"^tar: (.+): socket ignored$")
TAR_CHANGED_RE = re.compile(r"^tar: (.+): file changed as we read it$")
TAR_CLOSING = "tar: Exiting with failure status due to previous errors"


def tar_stderr_benign(text):
    """True only when every non-empty stderr line is on the Hermes data allowlist; never prints the text."""
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line == TAR_CLOSING:
            continue
        if TAR_SOCKET_RE.match(line):
            continue
        m = TAR_CHANGED_RE.match(line)
        if m and not m.group(1).endswith((".db", ".db-wal", ".db-shm")):
            continue
        return False
    return True


def run_tar(argv, label, allow_file_changed=False):
    """Run tar from /; raise Fail(label) unless it exits 0 or, with allow_file_changed, exits 1 on allowlisted
    stderr. Other callers keep exit-0-only."""
    try:
        r = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=3600, cwd="/")
    except (OSError, subprocess.SubprocessError):
        raise Fail(label) from None
    if r.returncode == 0:
        return ""
    if allow_file_changed and r.returncode == 1:
        err = r.stderr.decode(errors="replace") if isinstance(r.stderr, bytes) else (r.stderr or "")
        if tar_stderr_benign(err):
            return ""
    raise Fail(label)


class _SqliteReason(Exception):
    """An internal fixed reason code for a hermes sqlite failure; its text is never printed."""

    def __init__(self, reason):
        self.reason = reason


def _sqlite_is_busy(exc):
    """True only for a SQLite lock or busy error, the one class of sqlite error worth retrying."""
    if not isinstance(exc, sqlite3.OperationalError):
        return False
    text = str(exc).lower()
    return "locked" in text or "busy" in text


def _sqlite_fail(rel, reason, attempt=1):
    """Raise Fail('hermes sqlite') after one fixed stderr detail line: relative path, exception class name or fixed
    reason code, and the attempt number. Never prints an exception message, file content, row data or an absolute path."""
    rel = Path(rel).as_posix()
    if rel.startswith("/") or ".." in Path(rel).parts:
        rel = Path(rel).name
    print(f"vps-backup: detail: hermes sqlite {rel} {reason} attempt {attempt}/{SQLITE_ATTEMPTS}",
          file=sys.stderr, flush=True)
    raise Fail("hermes sqlite")


def snapshot_sqlite(src, dst, rel=None):
    """Consistent copy of one live SQLite file via the online backup API, checked and replaced atomically; returns
    {integrity, tables, rows}. A file that vanished (FileNotFoundError) returns None so the walk can record it as
    skipped. A lock or busy error is retried up to SQLITE_ATTEMPTS times with a short backoff, recreating the partial
    file each time; corruption is never retried. Any other failure prints one fixed detail line and raises
    Fail('hermes sqlite'), leaving no partial or destination."""
    src, dst = Path(src), Path(dst)
    name = rel if rel is not None else src.name
    partial = dst.with_name(dst.name + ".partial")

    def cleanup():
        for p in (partial, dst):
            try:
                p.unlink()
            except OSError:
                pass

    try:
        st = os.lstat(src)
    except FileNotFoundError:
        return None
    except OSError as e:
        cleanup()
        _sqlite_fail(name, type(e).__name__, 1)
    if stat.S_ISLNK(st.st_mode):
        cleanup()
        _sqlite_fail(name, "symlink", 1)
    if not stat.S_ISREG(st.st_mode):
        cleanup()
        _sqlite_fail(name, "not_regular", 1)
    try:
        fd = os.open(src, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as f:
            magic = f.read(len(SQLITE_MAGIC))
    except FileNotFoundError:
        return None
    except OSError as e:
        cleanup()
        _sqlite_fail(name, type(e).__name__, 1)
    if magic != SQLITE_MAGIC:
        cleanup()
        _sqlite_fail(name, "bad_magic", 1)
    try:
        attempt = 0
        while True:
            attempt += 1
            try:
                dst.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                cleanup()
                source = sqlite3.connect(f"file:{urllib.parse.quote(str(src))}?mode=ro", uri=True,
                                         timeout=HERMES_SQLITE_TIMEOUT)
                try:
                    # A read applies the busy timeout to an exclusive lock; Python's backup() alone waits without one.
                    source.execute("SELECT count(*) FROM sqlite_master").fetchone()
                    deadline = time.monotonic() + HERMES_SQLITE_TIMEOUT

                    def progress(status, remaining, total):
                        if time.monotonic() >= deadline:
                            raise sqlite3.OperationalError("database is busy")

                    dest = sqlite3.connect(str(partial), timeout=HERMES_SQLITE_TIMEOUT)
                    try:
                        source.backup(dest, progress=progress)
                    finally:
                        dest.close()
                finally:
                    source.close()
                check = sqlite3.connect(str(partial), timeout=HERMES_SQLITE_TIMEOUT)
                try:
                    if check.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                        raise _SqliteReason("integrity")
                    names = [row[0] for row in check.execute("SELECT name FROM sqlite_master WHERE type='table'")]
                    rows = {}
                    for tname in names:
                        if tname.startswith("sqlite_"):
                            continue
                        quoted = '"' + tname.replace('"', '""') + '"'
                        rows[tname] = int(check.execute(f"SELECT count(*) FROM {quoted}").fetchone()[0])
                finally:
                    check.close()
                if partial.stat().st_size <= 0:
                    raise _SqliteReason("empty_snapshot")
                os.replace(partial, dst)
                return {"integrity": "ok", "tables": len(names), "rows": rows}
            except _SqliteReason as e:
                cleanup()
                _sqlite_fail(name, e.reason, attempt)
            except FileNotFoundError:
                cleanup()
                return None
            except Exception as e:
                cleanup()
                if _sqlite_is_busy(e) and attempt < SQLITE_ATTEMPTS:
                    time.sleep(SQLITE_RETRY_SLEEP[attempt - 1])
                    continue
                _sqlite_fail(name, type(e).__name__, attempt)
    except Fail:
        cleanup()
        raise


def _has_sqlite_magic(path, rel):
    """True or False for the SQLite magic header; None when the file vanished; other read errors fail closed."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as f:
            return f.read(len(SQLITE_MAGIC)) == SQLITE_MAGIC
    except FileNotFoundError:
        return None
    except OSError as e:
        _sqlite_fail(rel, type(e).__name__, 1)


def _hermes_walk(directory, rel, visit, skipped=None):
    """Walk Hermes data without following symlinks, skipping excluded folders (workspace keeps only pr-bundles at the
    top level) and excluded file patterns; visit(src, rel_path) is called for every regular *.db file. A *.db file
    that vanished is appended to skipped (when provided) instead of failing."""
    try:
        with os.scandir(directory) as it:
            entries = sorted(it, key=lambda e: e.name)
    except FileNotFoundError:
        return
    except OSError as e:
        _sqlite_fail(rel.as_posix(), type(e).__name__, 1)
    for entry in entries:
        name = entry.name
        relp = rel / name if str(rel) != "." else Path(name)
        try:
            st = os.lstat(entry.path)
        except FileNotFoundError:
            if name.endswith(".db") and skipped is not None:
                skipped.append(relp.as_posix())
            continue
        except OSError as e:
            _sqlite_fail(relp.as_posix(), type(e).__name__, 1)
        if stat.S_ISLNK(st.st_mode):
            if name.endswith(".db"):
                _sqlite_fail(relp.as_posix(), "symlink", 1)
            continue
        if stat.S_ISDIR(st.st_mode):
            if rel == Path(".") and name == "workspace":
                keep = HERMES_KEEP_DIRS["workspace"]
                child = Path(entry.path) / keep
                try:
                    cst = os.lstat(child)
                except OSError:
                    continue
                if stat.S_ISDIR(cst.st_mode) and not stat.S_ISLNK(cst.st_mode):
                    _hermes_walk(str(child), relp / keep, visit, skipped)
                continue
            if name in HERMES_EXCLUDE_DIRS:
                continue
            _hermes_walk(entry.path, relp, visit, skipped)
        elif stat.S_ISREG(st.st_mode):
            if any(entry.name.endswith(sfx) for sfx in (".sock", ".db-wal", ".db-shm")):
                continue
            if name.endswith(".db"):
                magic = _has_sqlite_magic(entry.path, relp.as_posix())
                if magic is None:
                    if skipped is not None:
                        skipped.append(relp.as_posix())
                elif magic:
                    visit(Path(entry.path), relp)


def backup_hermes_data(out, skipped=None):
    """Archive Hermes data under `out/hermes-data.tar.gz`: live files with excluded folders and SQLite files left out,
    workspace/pr-bundles appended, and each SQLite file replaced by an online snapshot at its own relative path.
    Returns the manifest's sqlite map (empty when no SQLite file was found); vanished files are appended to the
    optional `skipped` list as relative paths."""
    data = home("hermes") / "data"
    staging = out / ".hermes-sqlite"
    snapshots = {}
    rels = []

    def visit(src, relp):
        dst = staging / relp
        info = snapshot_sqlite(src, dst, relp.as_posix())
        if info is None:
            if skipped is not None:
                skipped.append(relp.as_posix())
            return
        snapshots[relp.as_posix()] = info
        rels.append(relp)

    if data.is_dir():
        _hermes_walk(str(data), Path("."), visit, skipped)
    raw = out / "hermes-data.tar"
    argv = ["tar", "-C", str(data)]
    for name in ("workspace", "cache", "caches", ".cache", "logs", "bundles"):
        argv.append(f"--exclude={name}")
    for pat in HERMES_EXCLUDE_FILES:
        argv.append(f"--exclude={pat}")
    for relp in sorted(rels):
        argv.append(f"--exclude=./{relp.as_posix()}")
    argv += ["-cf", str(raw), "."]
    run_tar(argv, "hermes data", allow_file_changed=True)
    prb = data / "workspace" / "pr-bundles"
    if prb.is_dir() and not prb.is_symlink():
        run_tar(["tar", "-C", str(data), "-rf", str(raw), "./workspace/pr-bundles"], "hermes data",
                allow_file_changed=True)
    if rels:
        run_tar(["tar", "-C", str(staging), "-rf", str(raw), "."], "hermes data", allow_file_changed=True)
    gz = out / "hermes-data.tar.gz"
    with raw.open("rb") as src, gzip.open(gz, "wb") as dst:
        for chunk in iter(lambda: src.read(1 << 20), b""):
            dst.write(chunk)
    raw.unlink()
    if staging.exists():
        shutil.rmtree(staging, ignore_errors=True)
    return snapshots


def free_bytes(path):
    st = os.statvfs(path)
    return st.f_bavail * st.f_frsize


def _manifest_int(value):
    """An integer manifest field, or None when its type or value is malformed."""
    if value is None or isinstance(value, bool):
        return None
    try:
        return int(value)
    except (TypeError, ValueError, OverflowError):
        return None


def previous_backup_bytes():
    """Total archive bytes of the newest passing backup manifest under BACKUPS, or 0 when none passed. A passing
    sibling with a malformed timestamp or size is not ordered by time, but its size is still counted, so a corrupt
    sibling can never lower the space guard."""
    if not BACKUPS.is_dir():
        return 0
    best = None
    unranked = 0
    for folder in BACKUPS.iterdir():
        mf = folder / "manifest.json"
        if not mf.is_file():
            continue
        try:
            m = json.loads(mf.read_text())
        except (OSError, ValueError):
            continue
        if not isinstance(m, dict) or m.get("result") != "pass":
            continue
        files = m.get("files")
        if files is None:
            files = {}
        if not isinstance(files, dict):
            continue
        sizes = [_manifest_int(f.get("size", 0)) if isinstance(f, dict) else None for f in files.values()]
        if any(size is None for size in sizes):
            continue
        total = sum(sizes)
        t = _manifest_int(m.get("time", 0))
        if t is None:
            unranked = max(unranked, total)
            continue
        key = (t, folder.name)
        if best is None or key > best[0]:
            best = (key, total)
    return max(best[1] if best else 0, unranked)


def check_backup_space():
    try:
        free = free_bytes(WORK)
    except OSError:
        raise Fail("backup space") from None
    if free < MIN_FREE_BYTES:
        raise Fail("backup space")
    if free < FREE_FACTOR * previous_backup_bytes():
        raise Fail("backup space")


def acquire_backup_lock():
    """Exclusive non-blocking flock under WORK for the whole backup; a second run fails closed with `backup busy`."""
    try:
        WORK.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = os.open(WORK / LOCK_NAME, os.O_RDWR | os.O_CREAT, 0o600)
    except OSError:
        raise Fail("backup busy") from None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        raise Fail("backup busy") from None
    return fd


def remove_backup_dir(path, ident):
    """Remove a backup folder only when it is still the real directory with the recorded device and inode."""
    try:
        st = os.lstat(path)
    except OSError:
        return
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        return
    if (st.st_dev, st.st_ino) != ident:
        return
    shutil.rmtree(path, ignore_errors=True)


def prune_owner_backups(keep=RETAIN_OWNER):
    """After a pass: remove manifest-less *-owner leftovers older than MAX_AGE (young ones may be in progress) and
    keep only the `keep` newest passing *-owner folders. Never touches *-final, other triggers, folders whose
    manifest is unreadable or has a malformed timestamp, or symlinks."""
    if not BACKUPS.is_dir():
        return
    now = time.time()
    owners = []
    for folder in BACKUPS.iterdir():
        try:
            st = os.lstat(folder)
        except OSError:
            continue
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            continue
        mf = folder / "manifest.json"
        if not mf.is_file():
            if folder.name.endswith("-owner") and now - st.st_mtime >= MAX_AGE:
                remove_backup_dir(folder, (st.st_dev, st.st_ino))
            continue
        try:
            m = json.loads(mf.read_text())
        except (OSError, ValueError):
            continue
        if not isinstance(m, dict):
            continue
        if folder.name.endswith("-owner") and m.get("result") == "pass":
            t = _manifest_int(m.get("time", 0))
            if t is None:
                continue
            owners.append((t, folder.name, folder, (st.st_dev, st.st_ino)))
    owners.sort(key=lambda item: (item[0], item[1]), reverse=True)
    for _, _, folder, ident in owners[keep:]:
        remove_backup_dir(folder, ident)


def drill_hermes_sqlite(folder, scratch):
    """Restore drill: check hermes-data.tar.gz's sha256, extract into an empty scratch directory, and require every
    manifest sqlite entry to open with integrity_check ok and the manifest's per-table row counts."""
    archive = checked(folder, "hermes-data.tar.gz")
    scratch = Path(scratch)
    scratch.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        with tarfile.open(archive, "r:gz") as tf:
            for member in tf.getmembers():
                p = Path(member.name)
                if p.is_absolute() or ".." in p.parts or member.issym() or member.islnk() or member.isdev():
                    raise Fail("hermes drill")
                tf.extract(member, scratch)
    except Fail:
        raise
    except Exception:
        raise Fail("hermes drill") from None
    sql = manifest(folder).get("sqlite") or {}
    for rel, info in sql.items():
        path = scratch / rel
        try:
            st = os.lstat(path)
            if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
                raise Fail("hermes drill")
            con = sqlite3.connect(str(path), timeout=HERMES_SQLITE_TIMEOUT)
            try:
                if con.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                    raise Fail("hermes drill")
                tables = [r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='table'")]
                if len(tables) != int(info.get("tables", -1)):
                    raise Fail("hermes drill")
                rows = {}
                for name in tables:
                    if name.startswith("sqlite_"):
                        continue
                    quoted = '"' + name.replace('"', '""') + '"'
                    rows[name] = int(con.execute(f"SELECT count(*) FROM {quoted}").fetchone()[0])
                if rows != (info.get("rows") or {}):
                    raise Fail("hermes drill")
            finally:
                con.close()
        except Fail:
            raise
        except Exception:
            raise Fail("hermes drill") from None


USER_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin"


def as_user(user, argv):
    """argv as `user`, in an emptied environment (`env -i`) holding only a fixed PATH and that user's own HOME, USER,
    LOGNAME and runtime folder: runuser keeps the caller's environment, HOME included (root-only /var/lib/vps-apply
    under `vps-apply host`), which rootless Podman cannot use."""
    pw = pwd.getpwnam(user)
    return ["runuser", "-u", user, "--", "env", "-i", f"PATH={USER_PATH}",
            f"HOME={pw.pw_dir}", f"USER={user}", f"LOGNAME={user}", f"XDG_RUNTIME_DIR=/run/user/{pw.pw_uid}", *argv]


def home(user):
    return Path(pwd.getpwnam(user).pw_dir)


def runtime():
    path = WORK / "runtime"
    return "docker" if path.is_file() and path.read_text().strip() == "docker" else "podman"


def set_runtime(rt):
    tmp = WORK / "runtime.new"
    tmp.write_text(rt + "\n")
    os.replace(tmp, WORK / "runtime")


def db_exec(rt, argv):
    """A command inside the paperclip-db container of runtime `rt`, reading stdin."""
    if rt == "docker":
        return ["docker", "exec", "-i", "paperclip-db", *argv]
    return as_user("paperclip", ["podman", "exec", "-i", "paperclip-db", *argv])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# Valkey, over its loopback port, which both runtimes publish.

def resp(conn, *args):
    """Send one command in RESP and read one reply: str, int or bytes. An error reply raises Fail."""
    conn.sendall(b"*%d\r\n" % len(args) + b"".join(b"$%d\r\n%s\r\n" % (len(a), a) for a in (x.encode() for x in args)))
    f = conn.makefile("rb")
    line = f.readline().rstrip(b"\r\n")
    kind, rest = line[:1], line[1:]
    if kind == b"+":
        return rest.decode()
    if kind == b":":
        return int(rest)
    if kind == b"$":
        return f.read(int(rest) + 2)[:-2]
    raise Fail(f"valkey {args[0].lower()}")


def valkey_bgsave(wait=WAIT):
    """BGSAVE, then wait until it finished and succeeded; refuse a save still running or failed."""
    m = re.search(r"^requirepass (\S+)$", VALKEY_SECRET.read_text(), re.M)
    if not m:
        raise Fail("valkey password")
    with socket.create_connection(("127.0.0.1", VALKEY_PORT), timeout=10) as c:
        resp(c, "AUTH", m.group(1))
        before = resp(c, "LASTSAVE")
        time.sleep(1)
        resp(c, "BGSAVE")
        deadline = time.monotonic() + wait
        while time.monotonic() < deadline:
            info = resp(c, "INFO", "persistence").decode()
            done = "rdb_bgsave_in_progress:0" in info and resp(c, "LASTSAVE") > before
            if done and "rdb_last_bgsave_status:ok" in info:
                return
            time.sleep(1)
    raise Fail("valkey bgsave not finished")


# Backup.

def pg_rows(rt):
    out = run(db_exec(rt, ["psql", "-U", "paperclip", "-d", "paperclip", "-At", "-c", ROWS_SQL]), "row counts")
    return dict(line.rsplit("|", 1) for line in out.splitlines() if "|" in line)


def paperclip_volume(name):
    out = run(as_user("paperclip", ["podman", "volume", "inspect", "-f", "{{.Mountpoint}}", name]), "podman volume")
    return out.strip()


def backup_qdrant(out):
    """Mem0's Qdrant folder (~hermes/qdrant), paused while tar reads it so every file is from one moment; Qdrant then
    recovers that copy from its write-ahead log as after a crash. Skipped before the folder first exists."""
    store = home("hermes") / "qdrant"
    if not store.is_dir():
        return
    pause = not docker_container_absent(QDRANT)
    if pause:
        run(["docker", "pause", QDRANT], "hermes qdrant")
    try:
        run_tar(["tar", "-C", str(store), "--sparse", "-cf", str(out / "hermes-qdrant.tar"), "."], "hermes qdrant")
    finally:
        if pause:
            run(["docker", "unpause", QDRANT], "hermes qdrant")


def backup(trigger):
    """One backup of the running runtime. Returns its folder; raises Fail, and writes no manifest, if a part fails.
    A failure removes only the folder this run created; only one run at a time holds the WORK lock."""
    rt = runtime()
    lock_fd = acquire_backup_lock()
    try:
        check_backup_space()
        BACKUPS.mkdir(mode=0o700, parents=True, exist_ok=True)
        out = BACKUPS / f"{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{trigger}"
        try:
            out.mkdir(mode=0o700)
        except FileExistsError:
            raise Fail("backup folder") from None
        st = os.lstat(out)
        ident = (st.st_dev, st.st_ino)
        try:
            dump = out / "paperclip.dump"
            with dump.open("wb") as f:
                run(db_exec(rt, ["pg_dump", "-U", "paperclip", "-Fc", "paperclip"]), "pg_dump", stdout=f)
            with dump.open("rb") as f:
                listing = run(db_exec(rt, ["pg_restore", "--list"]), "pg_restore --list", stdin=f)
            if not listing.strip():
                raise Fail("pg_restore --list")
            rows = pg_rows(rt)
            valkey_bgsave()
            shutil.copyfile(VALKEY_DATA / "dump.rdb", out / "valkey.rdb")
            hermes_sqlite = {}
            hermes_skipped = []
            for app in DATA_APPS:
                if app == "hermes":
                    hermes_sqlite = backup_hermes_data(out, hermes_skipped)
                else:
                    run(["tar", "-C", str(home(app) / "data"), "-cf", str(out / f"{app}-data.tar"), "."], f"{app} data")
            with (out / "paperclip-data.tar").open("wb") as f:
                if rt == "docker":
                    run(["tar", "-C", str(home("paperclip") / "data"), "-cf", "-", "."], "paperclip data", stdout=f)
                else:
                    mount = paperclip_volume("paperclip-data")
                    run(as_user("paperclip", ["podman", "unshare", "tar", "-C", mount, "-cf", "-", "."]), "paperclip data",
                        stdout=f)
            if rt == "docker":
                backup_qdrant(out)
            keep = [VALKEY_SECRET, *(home(a) / ".config/vps-apps/secrets.env" for a in (*DATA_APPS, "paperclip"))]
            try:
                keep.append(home("manifest") / ".config/vps-apps/secrets.env")
            except KeyError:
                pass
            try:
                keep.append(home("hermes") / ".config/vps-apps/qdrant.env")
            except KeyError:
                pass
            keep += [p for p in (CADDY_ENV,) if p.is_file()]
            run(["tar", "-C", "/", "-cf", str(out / "secrets.tar"), *(str(p).lstrip("/") for p in keep if p.is_file())],
                "secrets")
            files = {p.name: {"size": p.stat().st_size, "sha256": sha256(p)} for p in sorted(out.iterdir())}
            manifest = {"time": int(time.time()), "trigger": trigger, "runtime": rt, "result": "pass", "files": files,
                        "rows": rows}
            if hermes_sqlite:
                manifest["sqlite"] = hermes_sqlite
            if hermes_skipped:
                manifest["sqlite_skipped"] = sorted(hermes_skipped)
            (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
            for name, f in files.items():
                say(f"backup {out.name}: {name} {f['size']} bytes")
            say(f"backup {out.name}: pass ({len(rows)} tables counted)")
            prune_owner_backups(RETAIN_OWNER)
            return out
        except BaseException:
            remove_backup_dir(out, ident)
            raise
    finally:
        os.close(lock_fd)


def manifest(folder):
    return json.loads((folder / "manifest.json").read_text())


def check_recent():
    now = time.time()
    for folder in sorted(BACKUPS.glob("*-owner"), reverse=True) if BACKUPS.is_dir() else ():
        try:
            m = manifest(folder)
        except (OSError, ValueError):
            continue
        if m.get("result") == "pass" and now - m.get("time", 0) <= MAX_AGE:
            say(f"recent owner backup: {folder.name}: pass")
            return
    raise Fail("no owner-run backup that passed in the last six hours; run `vps-backup backup` first")


# Restore. Each checks the backup's own sha256 before anything is changed.

def checked(folder, name):
    path = folder / name
    if sha256(path) != manifest(folder)["files"][name]["sha256"]:
        raise Fail(f"{name} sha256")
    return path


def restore_valkey(folder, data=VALKEY_DATA):
    """dump.rdb from the backup, owned by valkey:valkey, mode 0600, its sha256 checked against the manifest after
    the copy; on a mismatch nothing replaces dump.rdb and no Valkey is started."""
    want = manifest(folder)["files"]["valkey.rdb"]["sha256"]
    tmp = data / "dump.rdb.restore"
    shutil.copyfile(folder / "valkey.rdb", tmp)
    os.chown(tmp, pwd.getpwnam("valkey").pw_uid, grp.getgrnam("valkey").gr_gid)
    os.chmod(tmp, 0o600)
    if sha256(tmp) != want:
        tmp.unlink()
        raise Fail("valkey.rdb sha256")
    os.replace(tmp, data / "dump.rdb")
    say("restore: valkey.rdb: pass (sha256 matches)")


def wait_db(rt):
    deadline = time.monotonic() + WAIT
    while time.monotonic() < deadline:
        try:
            run(db_exec(rt, ["pg_isready", "-U", "paperclip", "-d", "paperclip"]), "pg_isready", timeout=30)
            return
        except Fail:
            time.sleep(2)
    raise Fail("paperclip-db not ready")


def restore_pg(rt, folder):
    """The final dump into a fresh database, then every table's row count compared with the manifest."""
    wait_db(rt)
    with checked(folder, "paperclip.dump").open("rb") as f:
        run(db_exec(rt, ["pg_restore", "-U", "paperclip", "-d", "paperclip", "--exit-on-error", "--no-owner"]),
            "pg_restore", stdin=f)
    if pg_rows(rt) != manifest(folder)["rows"]:
        raise Fail("row counts differ")
    say("restore: paperclip.dump: pass (row counts match)")


def restore_paperclip_data(rt, folder):
    tar = checked(folder, "paperclip-data.tar")
    if rt == "docker":
        target = home("paperclip") / "data"
        shutil.rmtree(target, ignore_errors=True)
        target.mkdir(mode=0o700)
        run(["tar", "-C", str(target), "--no-same-owner", "-xf", str(tar)], "paperclip data")
        run(["chown", "-R", "paperclip:paperclip", str(target)], "paperclip data owner")
    else:
        # Unpacked as the container's root, which is the paperclip user; the image's entrypoint hands the folder
        # to its own user at start, as it did when the volume was first made (D-0046 rule 15).
        run(as_user("paperclip", ["podman", "volume", "rm", "-f", "paperclip-data"]), "podman volume")
        run(as_user("paperclip", ["podman", "volume", "create", "paperclip-data"]), "podman volume")
        with tar.open("rb") as f:
            run(as_user("paperclip", ["podman", "unshare", "tar", "-C", paperclip_volume("paperclip-data"),
                                      "--no-same-owner", "-xf", "-"]), "paperclip data", stdin=f)
    say("restore: paperclip-data.tar: pass (sha256 matches)")


# Addresses.

def rewrite(path, pattern, host):
    """Change one address in a file in place, keeping its owner and mode and the rest of the file."""
    if not path.is_file():
        return False
    text = path.read_text()
    new = re.sub(pattern, lambda m: m.group(1) + host + m.group(3), text)
    if new == text:
        return False
    st = path.stat()
    tmp = path.with_name(path.name + ".new")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(new)
    os.chown(tmp, st.st_uid, st.st_gid)
    os.chmod(tmp, st.st_mode & 0o7777)
    os.replace(tmp, path)
    return True


def addresses(rt):
    changed = []
    for app, (name, before, peer, port) in ADDRESS.items():
        host = peer if rt == "docker" else "127.0.0.1"
        names = [peer] + ([OLD_PEER[peer]] if peer in OLD_PEER else [])
        either = rf"(127\.0\.0\.1|{'|'.join(map(re.escape, names))})({re.escape(port)})"
        try:
            base = home(app)
        except KeyError:
            continue
        if name and rewrite(base / ".config/vps-apps/secrets.env", rf"(?m)^({name}=[^\n]*?{re.escape(before)})" + either,
                            host):
            changed.append(f"{app} secrets")
        if app in CONFIGS and rewrite(base / CONFIGS[app], rf"({re.escape(before)})" + either, host):
            changed.append(f"{app} config")
    say(f"addresses ({rt}): changed {', '.join(changed) or 'none'}")


# The switch.

def compose(*args, label="compose"):
    profile = ["--profile", "edge"] if CADDY_ENV.is_file() else []
    return run([*COMPOSE, *profile, *args], label, timeout=1800)


def quadlet(app, *args):
    return run(as_user(app, ["systemctl", "--user", *args]), f"{app} {args[0]}", timeout=300)


MANIFEST_HEX_KEY = re.compile(r"^[0-9a-f]{64}$")


def open_directory_chain(path):
    """Open an absolute directory path without following a symlink in any component."""
    if not path.is_absolute():
        raise ValueError("directory path must be absolute")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open("/", flags)
    try:
        for component in path.parts[1:]:
            next_fd = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except Exception:
        os.close(fd)
        raise


def manifest_local_state():
    """Classify local Manifest state fail-closed:
    - 'ready': manifest user resolves, home and db/ (if present) are symlink-free readable directories, and
      secrets.env (via symlink-free .config/vps-apps) is a regular file with valid 64-hex durable keys.
    - 'bootstrap': manifest user resolves, home/db/ (if present) is symlink-free and empty/absent, and secrets.env
      (plus any existing parent dirs) is symlink-free and absent.
    - 'invalid': missing manifest account, any symlink/unreadable/non-dir component in home, db/, .config,
      .config/vps-apps, or secrets.env, empty/truncated keys, or missing secrets.env with non-empty db/."""
    try:
        base = home("manifest")
    except KeyError:
        return "invalid"
    try:
        base_fd = open_directory_chain(base)
    except FileNotFoundError:
        return "bootstrap"
    except OSError:
        return "invalid"
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    try:
        db_nonempty = False
        try:
            db_fd = os.open("db", flags, dir_fd=base_fd)
        except FileNotFoundError:
            db_fd = None
        except OSError:
            return "invalid"
        if db_fd is not None:
            try:
                db_nonempty = bool(os.listdir(db_fd))
            except OSError:
                return "invalid"
            finally:
                os.close(db_fd)
        cur = base_fd
        try:
            for part in (".config", "vps-apps"):
                try:
                    nxt = os.open(part, flags, dir_fd=cur)
                except FileNotFoundError:
                    if cur != base_fd:
                        os.close(cur)
                        cur = base_fd
                    return "invalid" if db_nonempty else "bootstrap"
                except OSError:
                    return "invalid"
                if cur != base_fd:
                    os.close(cur)
                cur = nxt
            try:
                os.lstat("secrets.env", dir_fd=cur)
            except FileNotFoundError:
                return "invalid" if db_nonempty else "bootstrap"
            except OSError:
                return "invalid"
            try:
                fd = os.open("secrets.env", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=cur)
                with os.fdopen(fd, "r") as f:
                    if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                        return "invalid"
                    env = {}
                    for line in f.read().splitlines():
                        if "=" in line and not line.startswith("#"):
                            k, v = line.split("=", 1)
                            env[k] = v
            except OSError:
                return "invalid"
            if (MANIFEST_HEX_KEY.fullmatch(env.get("POSTGRES_PASSWORD", "")) and
                    MANIFEST_HEX_KEY.fullmatch(env.get("MANIFEST_ENCRYPTION_KEY", ""))):
                return "ready"
            return "invalid"
        finally:
            if cur != base_fd:
                os.close(cur)
    finally:
        os.close(base_fd)


def manifest_expected(status_lines=None):
    """Fail-closed check for whether Manifest proofs are required. Exempts Manifest ONLY with positive evidence of
    pre-bootstrap state: manifest_local_state() == 'bootstrap' AND explicit pre-bootstrap `off` lines for both
    Manifest containers from `vps-apply status`."""
    if manifest_local_state() != "bootstrap":
        return True
    lines = set(status_lines or ())
    return not (
        "vps-apply: manifest-db: off (no manifest secrets.env yet)" in lines
        and "vps-apply: manifest-gateway: off (no manifest secrets.env yet)" in lines
    )


def required_proofs(status_lines=None):
    """Every proof the running runtime must show: one per app, and under Docker every Hermes profile held in its
    bubblewrap sandbox (the role's sandbox task runs only there), Manifest once bootstrapped, and Caddy once its
    file exists."""
    names = ["valkey", "omniroute", "openclaw", "hermes", "paperclip-db", "paperclip"]
    if runtime() == "docker":
        names.insert(names.index("hermes"), "hermes-qdrant")
        names.insert(names.index("hermes") + 1, "hermes sandbox")
        if manifest_expected(status_lines):
            names += ["manifest-db", "manifest-gateway"]
        if CADDY_ENV.is_file():
            names.append("caddy")
    return names


def proofs(wait=WAIT):
    """vps-apply status until it shows `<name> proof: pass` for every required proof, or `wait` seconds. Under Docker,
    invalid local Manifest state (missing account, symlinked secrets/db chain, truncated secrets, or db without
    secrets) independently vetoes success even if status reports passing proofs."""
    deadline = time.monotonic() + wait
    while True:
        if runtime() == "docker" and manifest_local_state() == "invalid":
            raise Fail("manifest secrets")
        out = run([VPS_APPLY, "status"], "status").splitlines()
        req = required_proofs(out)
        def passed(n):
            lines = [x for x in out if x.startswith(f"vps-apply: {n} proof:")]
            return len(lines) == 1 and lines[0].startswith(f"vps-apply: {n} proof: pass")
        missing = [n for n in req if not passed(n)]
        if not missing:
            say(f"proofs: pass ({', '.join(req)})")
            return
        if time.monotonic() >= deadline:
            raise Fail(f"proofs: no pass for {', '.join(missing)}")
        time.sleep(5)


def empty(path, owner):
    """Move a non-empty folder aside (kept, never deleted) and make an empty one owned by `owner`."""
    if path.exists() and any(path.iterdir()):
        path.rename(path.with_name(f"{path.name}.before-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}"))
    path.mkdir(mode=0o700, exist_ok=True)
    shutil.chown(path, owner, owner)


def docker_container_absent(name):
    """True ONLY when `docker inspect` positively reports the container does not exist. Any existing container,
    daemon error, timeout, or OS error returns False (fail closed)."""
    try:
        r = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", name],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30, cwd="/")
    except (OSError, subprocess.SubprocessError):
        return False
    if r.returncode == 0:
        return False
    err = (r.stderr.decode(errors="replace") if isinstance(r.stderr, bytes) else (r.stderr or "")).lower()
    return "no such object" in err or "no such container" in err


def docker_daemon_active():
    """True if systemd reports docker.service active; returns None if systemctl itself cannot be checked."""
    try:
        r = subprocess.run(["systemctl", "is-active", "--quiet", "docker"],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15, cwd="/")
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode == 0:
        return True
    # Exit 3 = inactive, 4 = unit not found (fresh Podman host before Docker starts); other codes fail closed.
    return False if r.returncode in (3, 4) else None


def verify_manifest_containers_absent():
    """Fail closed unless Docker positively confirms neither Manifest container exists."""
    for name in ("manifest-db", "manifest-gateway"):
        if not docker_container_absent(name):
            raise Fail("manifest secrets")


def manifest_cutover_mode():
    """Pre-flight Manifest state before stopping any writer in to_docker(). Returns 'ready' when local state is valid
    (64-hex keys AND symlink-free readable home/db/secrets chains), 'bootstrap' when secrets.env is absent, db/ is
    readable and empty/absent, and (whenever Docker is already active or its state is indeterminate) Docker positively
    confirms neither Manifest container exists; otherwise raises Fail('manifest secrets') so a broken Manifest state
    never stops writers or leaves a half cutover."""
    state = manifest_local_state()
    if state == "invalid":
        raise Fail("manifest secrets")
    if state == "ready":
        return "ready"
    active = docker_daemon_active()
    if active is None:
        raise Fail("manifest secrets")
    if active:
        verify_manifest_containers_absent()
    return "bootstrap"


def verify_hermes_ro_mounts(require_running=True):
    """Verify Hermes's /opt/hermes-ro/* bind mounts via the shared verifier (fails closed on mismatch,
    distinguishing confirmed containment rc=10 from containment failure rc=20, rc=1, or execution error)."""
    try:
        argv = [HERMES_RO_VERIFY_BIN, str(home("hermes")), "true" if require_running else "false"]
        r = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
    except (KeyError, OSError, subprocess.SubprocessError) as exc:
        raise Fail("hermes ro-mounts CONTAINMENT FAILED") from exc
    if r.returncode == 0:
        return
    # Only explicit EXIT_CONTAINED (10) proves containment; generic crash rc=1 or rc=20 is CONTAINMENT FAILED.
    if r.returncode == 10:
        raise Fail("hermes ro-mounts (container stopped)")
    raise Fail("hermes ro-mounts CONTAINMENT FAILED")


def to_docker():
    check_recent()
    mf_mode = manifest_cutover_mode()
    for app in WRITERS:
        quadlet(app, "stop", f"{app}.service")
    final = backup("final")
    quadlet("paperclip", "stop", "paperclip-db.service")
    run(["systemctl", "disable", "--now", "valkey"], "valkey stop")
    run(["systemctl", "enable", "--now", "docker"], "docker start")
    if mf_mode == "bootstrap":
        verify_manifest_containers_absent()
    run(["systemctl", "enable", "vps-apps-docker-user"], "guard")
    run(["systemctl", "restart", "vps-apps-docker-user"], "guard")
    addresses("docker")
    restore_valkey(final)
    compose("up", "-d", "--wait", "valkey")
    empty(home("paperclip") / "db", "paperclip")
    compose("up", "-d", "--wait", "paperclip-db")
    restore_pg("docker", final)
    restore_paperclip_data("docker", final)
    # Under Podman, Hermes ran with no keep-id map, so its files are owned by a subuid; under Docker it runs as the
    # hermes user, and its entrypoint skips its own chown when the folder itself is already that user's.
    run(["chown", "-R", "hermes:hermes", str(home("hermes") / "data")], "hermes data owner")
    set_runtime("docker")
    try:
        if mf_mode == "ready":
            compose("up", "-d")
        else:
            svcs = ["valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "paperclip-db", "paperclip"]
            if CADDY_ENV.is_file():
                svcs += ["matrix", "caddy"]
            compose("up", "-d", *svcs)
    except BaseException:
        verify_hermes_ro_mounts(require_running=False)
        raise
    verify_hermes_ro_mounts(require_running=True)
    for app in (*DATA_APPS, "paperclip"):
        for unit in (home(app) / ".config/containers/systemd").glob("*.container"):
            unit.unlink()
        quadlet(app, "daemon-reload")
    proofs()


def to_podman():
    compose("stop", *WRITERS)
    final = backup("final")
    compose("down")
    run(["systemctl", "disable", "--now", "vps-apps-docker-user", "docker.socket", "docker"], "docker stop")
    addresses("podman")
    restore_valkey(final)
    run(["systemctl", "enable", "--now", "valkey"], "valkey start")
    run(as_user("paperclip", ["podman", "volume", "rm", "-f", "paperclip-db"]), "podman volume")
    quadlet("paperclip", "start", "paperclip-db.service")
    restore_pg("podman", final)
    restore_paperclip_data("podman", final)
    set_runtime("podman")
    for app in reversed(WRITERS):
        quadlet(app, "start", f"{app}.service")
    proofs()


def main(argv):
    if os.geteuid() != 0:
        print("vps-backup: run it as root", file=sys.stderr)
        return 2
    try:
        match argv:
            case ["backup"]:
                backup("owner")
            case ["check-recent"]:
                check_recent()
            case ["proofs"]:
                proofs()
            case ["addresses", "docker" | "podman" as rt]:
                addresses(rt)
            case ["switch", "docker" | "podman" as rt]:
                if runtime() == rt:
                    say(f"switch: {rt} already runs; nothing to do")
                else:
                    (to_docker if rt == "docker" else to_podman)()
                    say(f"switch: {rt}: pass")
            case _:
                print(USAGE, file=sys.stderr)
                return 2
    except Fail as e:
        print(f"vps-backup: FAIL: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
