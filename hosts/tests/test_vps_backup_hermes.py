"""Live-safe Hermes backup tests (spec comment 75 on t_e3d5d97c, deltas D1-D6).

Loads vps-backup.py the same way hosts/tests/test_vps_ops_guards.py loads the role's scripts and keeps every path
under a temporary directory: no /opt/hermes, no root, no live host, no network. A test that would touch the live
host skips unless VPS_BACKUP_REQUIRE_LIVE=1.
"""

from __future__ import annotations

import contextlib
import gzip
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
VPS_ROLE = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host"
BACKUP_SRC = VPS_ROLE / "files" / "vps-backup.py"
APPLY_SRC = VPS_ROLE / "files" / "vps-apply.py"


def _load(name: str, path: Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def _gzip_member_names(path: Path) -> list[str]:
    with tarfile.open(path, "r:gz") as tf:
        return tf.getnames()


def _name(name: str) -> str:
    while name.startswith("./"):
        name = name[2:]
    return name.rstrip("/")


class FakeSubprocess:
    """A subprocess module whose run() answers with a chosen CompletedProcess."""

    PIPE = subprocess.PIPE
    SubprocessError = subprocess.SubprocessError

    def __init__(self, returncode: int, stderr: bytes = b"", stdout: bytes = b""):
        self.returncode, self.stderr, self.stdout = returncode, stderr, stdout
        self.calls: list[list[str]] = []

    def run(self, argv, **kwargs):
        self.calls.append([str(a) for a in argv])
        return subprocess.CompletedProcess(argv, self.returncode, self.stdout, self.stderr)


class BackupCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="vps-backup-test.")
        self.tmp = Path(self._tmp.name)
        self.m = _load("vps_backup_under_test", BACKUP_SRC)
        self.m.WORK = self.tmp / "work"
        self.m.WORK.mkdir(mode=0o700)
        self.m.BACKUPS = self.m.WORK / "backups"
        self.homes = self.tmp / "homes"
        self.homes.mkdir()
        self.m.home = lambda user: self.homes / user
        self.m.free_bytes = lambda path: 100 * 1024 ** 3
        self.m.docker_container_absent = lambda name: True
        self.m.docker_daemon_active = lambda: False

    def tearDown(self):
        self._tmp.cleanup()

    def hermes_data(self) -> Path:
        data = self.homes / "hermes" / "data"
        data.mkdir(parents=True, exist_ok=True)
        return data

    def make_db(self, path: Path, rows: int = 2, table: str = "items") -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        con = sqlite3.connect(str(path))
        with con:
            con.execute(f'CREATE TABLE "{table}" (v TEXT)')
            con.executemany(f'INSERT INTO "{table}" (v) VALUES (?)', [(f"r{i}",) for i in range(rows)])
        con.close()

    def track_sleep(self) -> list:
        """Replace the module's sleep with a recorder so retry backoff is asserted, not waited."""
        sleeps: list = []
        self.m.time = types.SimpleNamespace(
            sleep=sleeps.append, time=time.time, monotonic=time.monotonic,
            strftime=time.strftime, gmtime=time.gmtime)
        return sleeps

    def run_capturing_stderr(self, fn, *args, **kwargs):
        """Run fn; return (result, Fail raised or None, stderr text)."""
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            try:
                result, exc = fn(*args, **kwargs), None
            except self.m.Fail as e:
                result, exc = None, e
        return result, exc, err.getvalue()


class TarPolicyTests(BackupCase):
    def test_tar_exit_1_file_changed_passes_only_for_hermes_data(self):
        benign = b"tar: .: file changed as we read it\n"
        self.m.subprocess = FakeSubprocess(1, benign)
        self.m.run_tar(["tar", "-cf", "x", "."], "hermes data", allow_file_changed=True)
        with self.assertRaises(self.m.Fail) as cm:
            self.m.run_tar(["tar", "-cf", "x", "."], "hermes data", allow_file_changed=False)
        self.assertEqual(str(cm.exception), "hermes data")
        for label in ("omniroute data", "openclaw data", "paperclip data", "secrets", "hermes qdrant"):
            with self.assertRaises(self.m.Fail) as cm:
                self.m.run_tar(["tar", "-cf", "x", "."], label)
            self.assertEqual(str(cm.exception), label)

    def test_tar_exit_1_rejects_sqlite_path_and_foreign_errors(self):
        self.m.subprocess = FakeSubprocess(1, b"tar: ./state.db: file changed as we read it\n")
        with self.assertRaises(self.m.Fail):
            self.m.run_tar(["tar"], "hermes data", allow_file_changed=True)
        self.m.subprocess = FakeSubprocess(1, b"tar: ./profiles/a/state.db: file changed as we read it\n")
        with self.assertRaises(self.m.Fail):
            self.m.run_tar(["tar"], "hermes data", allow_file_changed=True)
        self.m.subprocess = FakeSubprocess(1, b"tar: ./x: Cannot open: Permission denied\n")
        with self.assertRaises(self.m.Fail):
            self.m.run_tar(["tar"], "hermes data", allow_file_changed=True)
        self.m.subprocess = FakeSubprocess(2, b"tar: .: file changed as we read it\n")
        with self.assertRaises(self.m.Fail):
            self.m.run_tar(["tar"], "hermes data", allow_file_changed=True)
        self.m.subprocess = FakeSubprocess(0, b"tar: ./gateway.sock: socket ignored\n")
        self.assertEqual(self.m.run_tar(["tar"], "hermes data", allow_file_changed=True), "")
        self.m.subprocess = FakeSubprocess(
            1, b"tar: ./gateway.sock: socket ignored\ntar: .: file changed as we read it\n"
               b"tar: Exiting with failure status due to previous errors\n")
        self.m.run_tar(["tar"], "hermes data", allow_file_changed=True)


class SqliteTests(BackupCase):
    def test_corrupt_sqlite_fails_closed(self):
        sleeps = self.track_sleep()
        src = self.tmp / "bad.db"
        src.write_bytes(self.m.SQLITE_MAGIC + b"not a real database" * 20)
        dst = self.tmp / "out" / "bad.db"
        result, exc, err = self.run_capturing_stderr(self.m.snapshot_sqlite, src, dst)
        self.assertIsNone(result)
        self.assertIsInstance(exc, self.m.Fail)
        self.assertEqual(str(exc), "hermes sqlite")
        self.assertEqual(sleeps, [], "corruption is never retried")
        lines = err.splitlines()
        self.assertEqual(len(lines), 1, err)
        self.assertRegex(lines[0], r"^vps-backup: detail: hermes sqlite bad\.db [A-Za-z_]+ attempt 1/3$")
        self.assertNotIn("file is not a database", err, "never print exception messages")
        self.assertNotIn(str(self.tmp), err, "never print absolute paths")
        self.assertFalse(dst.exists())
        self.assertFalse(dst.with_name(dst.name + ".partial").exists())

    def test_sqlite_integrity_gate_rejects_damaged_snapshot(self):
        # Damage an index page so the online backup copies it and the table scan still works: only the integrity
        # gate can fail this snapshot.
        src = self.tmp / "indexed.db"
        con = sqlite3.connect(str(src))
        try:
            con.execute("PRAGMA page_size=4096")
            con.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT)")
            con.execute("CREATE INDEX items_v ON items(v)")
            con.executemany("INSERT INTO items (v) VALUES (?)",
                            [(f"value-{i:05d}-" + "x" * 80,) for i in range(500)])
            con.commit()
        finally:
            con.close()
        raw = src.read_bytes()
        page_size = 4096
        damaged = None
        for page in range(2, len(raw) // page_size + 1):
            candidate = bytearray(raw)
            base = (page - 1) * page_size
            candidate[base + 100:base + 160] = b"\xff" * 60
            cand = self.tmp / f"damaged-{page}.db"
            cand.write_bytes(candidate)
            check = sqlite3.connect(str(cand))
            try:
                clean = check.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
                names = check.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
                count = check.execute('SELECT count(*) FROM "items"').fetchone()[0]
            except sqlite3.DatabaseError:
                clean, names, count = True, None, None
            finally:
                check.close()
            if not clean and names == [("items",)] and count == 500:
                damaged = cand
                break
        self.assertIsNotNone(damaged, "could not build an index-damaged SQLite database")
        sleeps = self.track_sleep()
        dst = self.tmp / "out" / "damaged.db"
        result, exc, err = self.run_capturing_stderr(self.m.snapshot_sqlite, damaged, dst, "profiles/damaged.db")
        self.assertIsNone(result)
        self.assertIsInstance(exc, self.m.Fail)
        self.assertEqual(str(exc), "hermes sqlite")
        self.assertEqual(sleeps, [], "failed integrity is corruption and is never retried")
        self.assertEqual(err.splitlines(),
                         ["vps-backup: detail: hermes sqlite profiles/damaged.db integrity attempt 1/3"])
        self.assertFalse(dst.exists())
        self.assertFalse(dst.with_name(dst.name + ".partial").exists())

    def test_sqlite_snapshot_integrity_and_row_parity(self):
        src = self.tmp / "state.db"
        self.make_db(src, rows=2, table="items")
        dst = self.tmp / "out" / "state.db"
        info = self.m.snapshot_sqlite(src, dst)
        self.assertEqual(info["integrity"], "ok")
        self.assertEqual(info["tables"], 1)
        self.assertEqual(info["rows"], {"items": 2})
        self.assertTrue(dst.is_file() and dst.stat().st_size > 0)
        con = sqlite3.connect(str(dst))
        self.assertEqual(con.execute("PRAGMA integrity_check").fetchone()[0], "ok")
        self.assertEqual(con.execute('SELECT count(*) FROM "items"').fetchone()[0], 2)
        con.close()

    def test_symlink_sqlite_source_fails_closed(self):
        real = self.tmp / "real.db"
        self.make_db(real)
        link = self.tmp / "link.db"
        link.symlink_to(real)
        with self.assertRaises(self.m.Fail) as cm:
            self.m.snapshot_sqlite(link, self.tmp / "out" / "link.db")
        self.assertEqual(str(cm.exception), "hermes sqlite")

    def test_non_sqlite_member_not_passed_to_sqlite(self):
        data = self.hermes_data()
        (data / "state.db").write_bytes(b"hermes data")
        (data / "config.yaml").write_text("model: {}\n")
        self.make_db(data / "lcm.db", rows=3, table="events")
        out = self.tmp / "out"
        out.mkdir()
        info = self.m.backup_hermes_data(out)
        self.assertEqual(sorted(info), ["lcm.db"])
        self.assertEqual(info["lcm.db"]["rows"], {"events": 3})
        archive = out / "hermes-data.tar.gz"
        with tarfile.open(archive, "r:gz") as tf:
            names = [_name(n) for n in tf.getnames()]
            self.assertIn("state.db", names)
            self.assertEqual(tf.extractfile("./state.db").read(), b"hermes data")
            extracted = tf.extractfile("./lcm.db").read()
        self.assertNotIn(".hermes-sqlite", " ".join(names))
        tmpdb = self.tmp / "extracted.db"
        tmpdb.write_bytes(extracted)
        con = sqlite3.connect(str(tmpdb))
        self.assertEqual(con.execute("PRAGMA integrity_check").fetchone()[0], "ok")
        self.assertEqual(con.execute('SELECT count(*) FROM "events"').fetchone()[0], 3)
        con.close()


class HotSqliteTests(BackupCase):
    """Hot or vanishing SQLite files under Hermes data: skip what vanished, retry locks, name the failing file."""

    def hold_exclusive(self, path: Path):
        """A second connection holds BEGIN EXCLUSIVE (with a write) on a rollback-journal DB until release is set."""
        release = threading.Event()
        ready = threading.Event()

        def holder():
            con = sqlite3.connect(str(path), timeout=5, isolation_level=None)
            try:
                con.execute("BEGIN EXCLUSIVE")
                con.execute("INSERT INTO items (v) VALUES ('held')")
                ready.set()
                release.wait(15)
                con.execute("ROLLBACK")
            finally:
                con.close()

        thread = threading.Thread(target=holder, daemon=True)
        thread.start()
        self.assertTrue(ready.wait(5), "the lock holder did not take the exclusive lock")
        return release, thread

    def stub_backup_host(self) -> None:
        """Stand-ins so backup('owner') runs end to end against temporary folders with the real Hermes walk and tar."""
        self.m.runtime = lambda: "docker"
        self.m.DATA_APPS = ("hermes",)
        self.m.db_exec = lambda rt, argv: ["stand-in-db"]
        self.m.valkey_bgsave = lambda: None
        self.m.VALKEY_DATA = self.tmp / "valkey-data"
        self.m.VALKEY_DATA.mkdir(parents=True, exist_ok=True)
        (self.m.VALKEY_DATA / "dump.rdb").write_bytes(b"rdb")
        self.m.VALKEY_SECRET = self.tmp / "vps-secret.conf"
        self.m.VALKEY_SECRET.write_text("requirepass placeholder\n")
        self.m.CADDY_ENV = self.tmp / "caddy.env"
        (self.homes / "paperclip" / "data").mkdir(parents=True, exist_ok=True)

        def fake_run(argv, label, stdin=None, stdout=None, timeout=600):
            if stdout is not None:
                stdout.write(b"stand-in")
            if label == "pg_restore --list":
                return "1; TABLE\n"
            if label == "row counts":
                return "public.items|1\n"
            return ""

        self.m.run = fake_run

    def test_vanished_db_is_skipped_and_recorded_in_manifest(self):
        data = self.hermes_data()
        self.make_db(data / "keep.db", rows=2)
        gone = data / "profiles" / "builder" / "scratch.db"
        self.make_db(gone, rows=1)
        real_snapshot = self.m.snapshot_sqlite

        def vanishing(src, dst, *args, **kwargs):
            if Path(src).name == "scratch.db":
                Path(src).unlink()
            return real_snapshot(src, dst, *args, **kwargs)

        self.m.snapshot_sqlite = vanishing
        self.stub_backup_host()
        err = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(io.StringIO()):
            folder = self.m.backup("owner")
        manifest = json.loads((folder / "manifest.json").read_text())
        self.assertEqual(manifest["sqlite_skipped"], ["profiles/builder/scratch.db"])
        self.assertEqual(sorted(manifest["sqlite"]), ["keep.db"])
        self.assertEqual(manifest["sqlite"]["keep.db"]["rows"], {"items": 2})
        self.assertNotIn("detail:", err.getvalue(), "a vanished file is skipped, not a failure")

    def test_vanished_file_snapshot_returns_skip_without_detail(self):
        src = self.tmp / "vanished.db"
        self.make_db(src, rows=1)
        src.unlink()
        dst = self.tmp / "out" / "vanished.db"
        result, exc, err = self.run_capturing_stderr(self.m.snapshot_sqlite, src, dst, "profiles/vanished.db")
        self.assertIsNone(result)
        self.assertIsNone(exc)
        self.assertEqual(err, "")
        self.assertFalse(dst.exists())

    def test_existing_bad_magic_and_symlink_fail_closed_without_retry(self):
        sleeps = self.track_sleep()
        plain = self.tmp / "plain.db"
        plain.write_bytes(b"not a sqlite database")
        result, exc, err = self.run_capturing_stderr(self.m.snapshot_sqlite, plain, self.tmp / "out" / "plain.db")
        self.assertIsNone(result)
        self.assertIsInstance(exc, self.m.Fail)
        self.assertEqual(str(exc), "hermes sqlite")
        self.assertEqual(err.splitlines(),
                         ["vps-backup: detail: hermes sqlite plain.db bad_magic attempt 1/3"])
        real = self.tmp / "real.db"
        self.make_db(real)
        link = self.tmp / "link.db"
        link.symlink_to(real)
        result, exc, err = self.run_capturing_stderr(self.m.snapshot_sqlite, link, self.tmp / "out" / "link.db")
        self.assertIsInstance(exc, self.m.Fail)
        self.assertEqual(err.splitlines(),
                         ["vps-backup: detail: hermes sqlite link.db symlink attempt 1/3"])
        self.assertEqual(sleeps, [], "corruption is never retried")
        self.assertNotIn(str(self.tmp), err)

    def test_zero_table_sqlite_is_backed_up(self):
        data = self.hermes_data()
        empty = data / "empty.db"
        con = sqlite3.connect(str(empty))
        con.execute("VACUUM")  # writes a valid header with zero tables
        con.close()
        out = self.tmp / "out"
        out.mkdir()
        info = self.m.backup_hermes_data(out)
        self.assertEqual(info, {"empty.db": {"integrity": "ok", "tables": 0, "rows": {}}})
        with tarfile.open(out / "hermes-data.tar.gz", "r:gz") as tf:
            extracted = tf.extractfile("./empty.db").read()
        check = self.tmp / "extracted-empty.db"
        check.write_bytes(extracted)
        con = sqlite3.connect(str(check))
        try:
            self.assertEqual(con.execute("PRAGMA integrity_check").fetchone()[0], "ok")
            self.assertEqual(con.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall(), [])
        finally:
            con.close()

    def test_transient_lock_is_retried_until_released(self):
        src = self.tmp / "state.db"
        self.make_db(src, rows=2)
        self.m.HERMES_SQLITE_TIMEOUT = 0.2
        dst = self.tmp / "out" / "state.db"
        dst.parent.mkdir()
        partial = dst.with_name(dst.name + ".partial")
        partial.write_bytes(b"stale partial from an earlier attempt")
        release, thread = self.hold_exclusive(src)
        timer = threading.Timer(2.0, release.set)
        timer.start()
        try:
            info = self.m.snapshot_sqlite(src, dst, "profiles/builder/state.db")
        finally:
            release.set()
            timer.cancel()
            thread.join(10)
        self.assertEqual(info, {"integrity": "ok", "tables": 1, "rows": {"items": 2}})
        self.assertTrue(dst.is_file())
        self.assertFalse(partial.exists())
        con = sqlite3.connect(str(dst))
        try:
            self.assertEqual(con.execute("PRAGMA integrity_check").fetchone()[0], "ok")
            self.assertEqual(con.execute('SELECT count(*) FROM "items"').fetchone()[0], 2)
        finally:
            con.close()

    def test_lock_held_past_all_attempts_fails_with_detail_line(self):
        sleeps = self.track_sleep()
        src = self.tmp / "state.db"
        self.make_db(src, rows=2)
        self.m.HERMES_SQLITE_TIMEOUT = 0.2
        dst = self.tmp / "out" / "state.db"
        release, thread = self.hold_exclusive(src)
        try:
            result, exc, err = self.run_capturing_stderr(
                self.m.snapshot_sqlite, src, dst, "profiles/builder/state.db")
        finally:
            release.set()
            thread.join(10)
        self.assertIsNone(result)
        self.assertIsInstance(exc, self.m.Fail)
        self.assertEqual(str(exc), "hermes sqlite")
        self.assertEqual(sleeps, [1, 3], "three attempts with short backoff between them")
        self.assertEqual(err.splitlines(),
                         ["vps-backup: detail: hermes sqlite profiles/builder/state.db OperationalError attempt 3/3"])
        self.assertNotIn("database is locked", err, "never print exception messages")
        self.assertNotIn(str(self.tmp), err, "never print absolute paths")
        self.assertFalse(dst.exists())
        self.assertFalse(dst.with_name(dst.name + ".partial").exists())


class HermesArchiveTests(BackupCase):
    def test_workspace_pr_bundles_archived_but_repos_excluded(self):
        data = self.hermes_data()
        (data / "top.txt").write_text("keep\n")
        (data / "workspace" / "repos").mkdir(parents=True)
        (data / "workspace" / "repos" / "repo.txt").write_text("no\n")
        (data / "workspace" / "pr-bundles").mkdir(parents=True)
        (data / "workspace" / "pr-bundles" / "bundle.json").write_text("yes\n")
        for name in ("cache", "caches", ".cache", "logs", "bundles"):
            (data / name).mkdir()
            (data / name / "skip.txt").write_text("no\n")
        (data / "profiles" / "builder" / "logs").mkdir(parents=True)
        (data / "profiles" / "builder" / "logs" / "skip.txt").write_text("no\n")
        (data / "profiles" / "builder" / "config.yaml").write_text("ok\n")
        (data / "state.db-wal").write_bytes(b"wal")
        (data / "state.db-shm").write_bytes(b"shm")
        (data / "gateway.sock").write_bytes(b"not a socket but must be excluded by name")
        out = self.tmp / "out"
        out.mkdir()
        self.m.backup_hermes_data(out)
        archive = out / "hermes-data.tar.gz"
        self.assertEqual(archive.read_bytes()[:2], b"\x1f\x8b")
        names = [_name(n) for n in _gzip_member_names(archive)]
        joined = "\n".join(names)
        self.assertIn("workspace/pr-bundles/bundle.json", names)
        self.assertNotIn("workspace/repos", joined)
        for bad in ("cache/skip.txt", "caches/skip.txt", ".cache/skip.txt", "logs/skip.txt", "bundles/skip.txt",
                    "profiles/builder/logs/skip.txt", "state.db-wal", "state.db-shm", "gateway.sock"):
            self.assertNotIn(bad, joined)
        self.assertIn("profiles/builder/config.yaml", names)
        self.assertIn("top.txt", names)

    def test_qdrant_tar_uses_sparse(self):
        store = self.homes / "hermes" / "qdrant"
        store.mkdir(parents=True)
        calls = []
        self.m.run_tar = lambda argv, label, allow_file_changed=False: calls.append((list(argv), label, allow_file_changed))
        out = self.tmp / "out"
        out.mkdir()
        self.m.backup_qdrant(out)
        self.assertEqual(len(calls), 1)
        argv, label, allow = calls[0]
        self.assertIn("--sparse", argv)
        self.assertEqual(label, "hermes qdrant")
        self.assertFalse(allow)


class FailureSafetyTests(BackupCase):
    def test_failed_backup_removes_only_its_own_folder(self):
        self.m.runtime = lambda: "podman"
        self.m.db_exec = lambda rt, argv: ["stand-in-db"]
        self.m.BACKUPS.mkdir(mode=0o700)
        sibling = self.m.BACKUPS / "20260101T000000Z-owner"
        sibling.mkdir(mode=0o700)
        (sibling / "manifest.json").write_text(json.dumps({"time": 1, "result": "pass", "files": {}}))

        def boom(argv, label, **kwargs):
            raise self.m.Fail("pg_dump")

        self.m.run = boom
        with self.assertRaises(self.m.Fail) as cm:
            self.m.backup("owner")
        self.assertEqual(str(cm.exception), "pg_dump")
        self.assertEqual([p.name for p in self.m.BACKUPS.iterdir()], [sibling.name])

    def test_backup_space_fails_before_creating_folder(self):
        self.m.runtime = lambda: "podman"
        self.m.free_bytes = lambda path: 19 * 1024 ** 3
        with self.assertRaises(self.m.Fail) as cm:
            self.m.backup("owner")
        self.assertEqual(str(cm.exception), "backup space")
        self.assertFalse(self.m.BACKUPS.exists())
        # 2x the previous passing backup's size is required as well.
        self.m.BACKUPS.mkdir(mode=0o700)
        prev = self.m.BACKUPS / "20260101T000000Z-owner"
        prev.mkdir(mode=0o700)
        big = {"time": 1, "result": "pass", "files": {"hermes-data.tar.gz": {"size": 30 * 1024 ** 3, "sha256": "0"}}}
        (prev / "manifest.json").write_text(json.dumps(big))
        self.m.free_bytes = lambda path: 50 * 1024 ** 3
        with self.assertRaises(self.m.Fail) as cm:
            self.m.backup("owner")
        self.assertEqual(str(cm.exception), "backup space")
        self.assertEqual([p.name for p in self.m.BACKUPS.iterdir()], [prev.name])

    def test_check_backup_space_rejects_insufficient_free_space(self):
        self.m.free_bytes = lambda path: self.m.MIN_FREE_BYTES - 1
        with self.assertRaises(self.m.Fail) as cm:
            self.m.check_backup_space()
        self.assertEqual(str(cm.exception), "backup space")
        self.m.free_bytes = lambda path: self.m.MIN_FREE_BYTES
        self.m.check_backup_space()
        self.m.BACKUPS.mkdir(mode=0o700)
        prev = self.m.BACKUPS / "20260101T000000Z-owner"
        prev.mkdir(mode=0o700)
        (prev / "manifest.json").write_text(json.dumps(
            {"time": 1, "result": "pass", "files": {"a": {"size": 11 * 1024 ** 3}}}))
        self.m.free_bytes = lambda path: 22 * 1024 ** 3 - 1
        with self.assertRaises(self.m.Fail) as cm:
            self.m.check_backup_space()
        self.assertEqual(str(cm.exception), "backup space")
        self.m.free_bytes = lambda path: 22 * 1024 ** 3
        self.m.check_backup_space()

    def test_same_second_collision_refused_and_existing_folder_survives(self):
        self.m.runtime = lambda: "podman"
        self.m.time = types.SimpleNamespace(
            time=time.time, monotonic=time.monotonic, strftime=lambda fmt, t: "20260101T000000Z",
            gmtime=time.gmtime, sleep=lambda s: None)
        self.m.BACKUPS.mkdir(mode=0o700)
        existing = self.m.BACKUPS / "20260101T000000Z-owner"
        existing.mkdir(mode=0o700)
        marker = existing / "keep.txt"
        marker.write_text("existing restore point")
        with self.assertRaises(self.m.Fail) as cm:
            self.m.backup("owner")
        self.assertEqual(str(cm.exception), "backup folder")
        self.assertEqual(marker.read_text(), "existing restore point")
        self.assertEqual([p.name for p in self.m.BACKUPS.iterdir()], [existing.name])

    def test_remove_backup_dir_refuses_symlink_and_inode_swap(self):
        victim = self.tmp / "victim"
        victim.mkdir()
        (victim / "keep.txt").write_text("keep")
        st = os.lstat(victim)
        ident = (st.st_dev, st.st_ino)
        swapped = self.tmp / "swapped"
        victim.rename(swapped)
        replacement = self.tmp / "replacement"
        replacement.mkdir()
        (replacement / "keep.txt").write_text("new occupant")
        victim.symlink_to(replacement, target_is_directory=True)
        self.m.remove_backup_dir(victim, ident)
        self.assertTrue(victim.is_symlink(), "a symlink at the path is never removed")
        self.assertEqual((replacement / "keep.txt").read_text(), "new occupant")
        victim.unlink()
        victim.mkdir()
        (victim / "keep.txt").write_text("different inode")
        self.m.remove_backup_dir(victim, ident)
        self.assertEqual((victim / "keep.txt").read_text(), "different inode")
        self.m.remove_backup_dir(swapped, ident)
        self.assertFalse(swapped.exists())

    def test_prune_never_removes_old_non_owner_or_final_folders(self):
        self.m.BACKUPS.mkdir(mode=0o700)
        stale = time.time() - self.m.MAX_AGE - 60
        preserved = []
        for name in ("20250101T000000Z-final", "20250101T000000Z-manual", "20250101T000000Z-testremvirtual"):
            folder = self.m.BACKUPS / name
            folder.mkdir(mode=0o700)
            os.utime(folder, (stale, stale))
            preserved.append(folder)
        old_owner = self.m.BACKUPS / "20250101T000000Z-owner"
        old_owner.mkdir(mode=0o700)
        os.utime(old_owner, (stale, stale))
        self.m.prune_owner_backups(7)
        for folder in preserved:
            self.assertTrue(folder.exists(), f"old manifest-less non-owner folder preserved: {folder.name}")
        self.assertFalse(old_owner.exists(), "old manifest-less owner leftover is pruned")

    def test_prune_tolerates_malformed_sibling_timestamp_and_preserves_it(self):
        self.m.BACKUPS.mkdir(mode=0o700)
        corrupt = []
        for i, bad in enumerate(("not-a-timestamp", None, [1, 2], {"t": 1})):
            folder = self.m.BACKUPS / f"2026010{i + 1}T000000Z-owner"
            folder.mkdir(mode=0o700)
            (folder / "manifest.json").write_text(json.dumps({"time": bad, "result": "pass", "files": {}}))
            corrupt.append(folder)
        broken = self.m.BACKUPS / "20260105T000000Z-owner"
        broken.mkdir(mode=0o700)
        (broken / "manifest.json").write_text("{not json")
        corrupt.append(broken)
        bad_final = self.m.BACKUPS / "20250102T000000Z-final"
        bad_final.mkdir(mode=0o700)
        (bad_final / "manifest.json").write_text("{not json")
        corrupt.append(bad_final)
        stale = time.time() - self.m.MAX_AGE - 60
        for folder in (corrupt[0], broken, bad_final):
            os.utime(folder, (stale, stale))
        owners = []
        for i in range(8):
            folder = self.m.BACKUPS / f"2026011{i + 1}T000000Z-owner"
            folder.mkdir(mode=0o700)
            (folder / "manifest.json").write_text(json.dumps({"time": i + 1, "result": "pass", "files": {}}))
            owners.append(folder)
        self.m.prune_owner_backups(7)
        for folder in corrupt:
            self.assertTrue(folder.exists(), f"invalid sibling preserved: {folder.name}")
        self.assertFalse(owners[0].exists(), "oldest valid passing owner past retention is pruned")
        for folder in owners[1:]:
            self.assertTrue(folder.exists(), folder.name)

    def test_previous_backup_bytes_tolerates_malformed_timestamps_without_bypass(self):
        self.m.BACKUPS.mkdir(mode=0o700)
        good = self.m.BACKUPS / "20260101T000000Z-owner"
        good.mkdir(mode=0o700)
        (good / "manifest.json").write_text(json.dumps(
            {"time": 10, "result": "pass", "files": {"a": {"size": 1024}}}))
        malformed_size = 30 * 1024 ** 3
        for i, bad in enumerate(("not-a-timestamp", None, [1, 2], {"t": 1})):
            folder = self.m.BACKUPS / f"2026010{i + 2}T000000Z-owner"
            folder.mkdir(mode=0o700)
            (folder / "manifest.json").write_text(json.dumps(
                {"time": bad, "result": "pass", "files": {"a": {"size": malformed_size}}}))
        self.assertEqual(self.m.previous_backup_bytes(), malformed_size)
        self.m.free_bytes = lambda path: 50 * 1024 ** 3
        with self.assertRaises(self.m.Fail) as cm:
            self.m.check_backup_space()
        self.assertEqual(str(cm.exception), "backup space")
        self.m.free_bytes = lambda path: self.m.MIN_FREE_BYTES
        with self.assertRaises(self.m.Fail):
            self.m.check_backup_space()
        self.m.free_bytes = lambda path: 2 * malformed_size
        self.m.check_backup_space()

    def test_second_concurrent_run_refused(self):
        import fcntl
        self.m.runtime = lambda: "podman"
        lock = self.m.WORK / "backup.lock"
        fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with self.assertRaises(self.m.Fail) as cm:
                self.m.backup("owner")
            self.assertEqual(str(cm.exception), "backup busy")
            self.assertFalse(self.m.BACKUPS.exists())
        finally:
            os.close(fd)

    def test_prune_keeps_young_manifest_less_folder_and_removes_old(self):
        self.m.BACKUPS.mkdir(mode=0o700)
        young = self.m.BACKUPS / "20990101T000000Z-owner"
        young.mkdir(mode=0o700)
        old = self.m.BACKUPS / "20250101T000000Z-owner"
        old.mkdir(mode=0o700)
        stale = time.time() - self.m.MAX_AGE - 60
        os.utime(old, (stale, stale))
        owners = []
        for i in range(8):
            folder = self.m.BACKUPS / f"2026010{i + 1}T000000Z-owner"
            folder.mkdir(mode=0o700)
            (folder / "manifest.json").write_text(json.dumps({"time": i + 1, "result": "pass", "files": {}}))
            owners.append(folder)
        final = self.m.BACKUPS / "20260109T000000Z-final"
        final.mkdir(mode=0o700)
        (final / "manifest.json").write_text(json.dumps({"time": 9, "result": "pass", "files": {}}))
        other = self.m.BACKUPS / "20260110T000000Z-testremvirtual"
        other.mkdir(mode=0o700)
        (other / "manifest.json").write_text(json.dumps({"time": 10, "result": "pass", "files": {}}))
        self.m.prune_owner_backups(7)
        self.assertTrue(young.exists(), "a young manifest-less folder may belong to a run in progress")
        self.assertFalse(old.exists(), "an old manifest-less leftover is pruned")
        self.assertFalse(owners[0].exists(), "the oldest passing owner folder past the retention count is pruned")
        for folder in owners[1:]:
            self.assertTrue(folder.exists(), folder.name)
        self.assertTrue(final.exists())
        self.assertTrue(other.exists())


class RestoreDrillTests(BackupCase):
    def build_backup(self) -> Path:
        data = self.hermes_data()
        self.make_db(data / "lcm.db", rows=4, table="messages")
        self.make_db(data / "profiles" / "builder" / "state.db", rows=2, table="sessions")
        folder = self.m.BACKUPS / "20260101T000000Z-owner"
        folder.mkdir(parents=True, mode=0o700)
        sqlite_info = self.m.backup_hermes_data(folder)
        archive = folder / "hermes-data.tar.gz"
        manifest = {"time": 1, "trigger": "owner", "runtime": "podman", "result": "pass",
                    "files": {"hermes-data.tar.gz": {"size": archive.stat().st_size,
                                                     "sha256": self.m.sha256(archive)}},
                    "rows": {}, "sqlite": sqlite_info}
        (folder / "manifest.json").write_text(json.dumps(manifest))
        return folder

    def test_restore_drill_integrity_and_row_parity(self):
        folder = self.build_backup()
        scratch = self.tmp / "scratch"
        scratch.mkdir()
        self.m.drill_hermes_sqlite(folder, scratch)
        self.assertTrue((scratch / "lcm.db").is_file())
        self.assertTrue((scratch / "profiles" / "builder" / "state.db").is_file())
        # A manifest count that disagrees fails the drill.
        manifest = json.loads((folder / "manifest.json").read_text())
        original = json.dumps(manifest)
        manifest["sqlite"]["lcm.db"]["rows"]["messages"] = 99
        (folder / "manifest.json").write_text(json.dumps(manifest))
        with self.assertRaises(self.m.Fail):
            self.m.drill_hermes_sqlite(folder, self.tmp / "scratch2")
        (folder / "manifest.json").write_text(original)
        # A flipped archived byte fails the sha256 check before extraction.
        archive = folder / "hermes-data.tar.gz"
        original_bytes = archive.read_bytes()
        archive.write_bytes(original_bytes[:-4] + b"XXXX")
        with self.assertRaises(self.m.Fail) as cm:
            self.m.drill_hermes_sqlite(folder, self.tmp / "scratch3")
        self.assertEqual(str(cm.exception), "hermes-data.tar.gz sha256")
        archive.write_bytes(original_bytes)


class LiveHostTests(unittest.TestCase):
    @unittest.skipUnless(os.environ.get("VPS_BACKUP_REQUIRE_LIVE") == "1",
                         "live host backup; set VPS_BACKUP_REQUIRE_LIVE=1 to run")
    def test_live_backup_requires_explicit_env(self):
        r = subprocess.run(["/usr/local/sbin/vps-backup", "backup"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr[-200:])


class StatusAndUnitTests(unittest.TestCase):
    def test_backup_proof_lines(self):
        m = _load("vps_apply_backup_proof_under_test", APPLY_SRC)
        for rc, stdout, expected in (
            (0, "vps-backup: recent owner backup: 20261220T000000Z-owner: pass\n",
             "pass (20261220T000000Z-owner)"),
            (1, "", "fail (no owner-run backup that passed in the last six hours)"),
        ):
            fake = types.SimpleNamespace(
                run=lambda argv, **kw: subprocess.CompletedProcess(argv, rc, stdout, "secret-stderr"),
                SubprocessError=subprocess.SubprocessError)
            m.subprocess = fake
            self.assertEqual(m.backup_proof(), expected)
            self.assertNotIn("secret-stderr", m.backup_proof())

        def raises(argv, **kw):
            raise OSError("boom")

        m.subprocess = types.SimpleNamespace(run=raises, SubprocessError=subprocess.SubprocessError)
        self.assertEqual(m.backup_proof(), "fail (check-recent OSError)")
        labels = m.BACKUP_FAIL_LABELS
        for label in ("backup busy", "backup space", "backup folder", "hermes sqlite", "hermes drill",
                      "hermes-data.tar.gz sha256"):
            self.assertIn(label, labels)

    def test_timer_units_and_tasks(self):
        timer = (VPS_ROLE / "templates" / "vps-backup.timer.j2").read_text()
        service = (VPS_ROLE / "templates" / "vps-backup.service.j2").read_text()
        main = (VPS_ROLE / "tasks" / "main.yml").read_text()
        defaults = (VPS_ROLE / "defaults" / "main.yml").read_text()
        self.assertIn("OnCalendar=*-*-* 00/4:15:00", timer)
        self.assertIn("Persistent=true", timer)
        self.assertIn("WantedBy=timers.target", timer)
        self.assertIn("ExecStart={{ vps_app_host_backup_path }} backup", service)
        self.assertIn("Type=oneshot", service)
        self.assertNotIn("ProtectHome", service)
        self.assertNotIn("ProtectSystem", service)
        for unit in ("vps-backup.service", "vps-backup.timer"):
            self.assertIn(unit, main)
        self.assertIn("vps-backup.timer", main)
        self.assertNotIn("vps_app_host_backup_timer", defaults)
        self.assertNotIn("vps_app_host_backup_schedule", defaults)


if __name__ == "__main__":
    unittest.main()
