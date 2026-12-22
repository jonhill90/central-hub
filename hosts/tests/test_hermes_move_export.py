"""Offline tests for the Hermes move export and the drill pod render.

Synthetic backups only. A passing run repacks hermes-data.tar.gz without the
credential basenames, refuses a bad digest or an unsafe tar member, and the
renderer prints the c1 and GKE drill pods.

Mutations this file must catch:
- emptying DROP_BASENAMES (credential basenames remain in the bundle)
- skipping the sha256 compare (a valid archive with a wrong digest is accepted)
- allowing a ".." member (that backup is accepted and a bundle is left behind)
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import json
import os
import signal
import sqlite3
import stat
import subprocess
import sys
import tarfile
import tempfile
import types
import unittest
from pathlib import Path

import yaml

sys.dont_write_bytecode = True

REPO_ROOT = Path(__file__).resolve().parents[2]
EXPORT = REPO_ROOT / "hosts/ansible/roles/vps_app_host/files/hermes-move-export.py"
IMPORT = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/move/import_main.py"
RENDER = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/move/render_import_job.py"
VALUES = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml"
C1_YAML = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml"
GKE_YAML = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-gke-drill.yaml"

# The move spec's basename list, widened with the moved credential suffixes and
# prefixes. Hard-coded here so emptying the tool's copy fails this file.
SPEC_OMIT = frozenset({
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
SPEC_SUFFIXES = (".env", ".pem", ".key", ".p12", ".pfx", ".jks", ".age", ".kubeconfig")
SPEC_PREFIXES = ("id_rsa", "id_ed25519", "id_ecdsa")
MARKER = b"CREDENTIAL-MARKER"
IPV4 = __import__("re").compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")


def _load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _sqlite_bytes() -> bytes:
    fd, name = tempfile.mkstemp(suffix=".db")
    os.close(fd)
    path = Path(name)
    try:
        con = sqlite3.connect(path)
        try:
            con.execute('CREATE TABLE items (v TEXT)')
            con.executemany('INSERT INTO items (v) VALUES (?)', [("r0",), ("r1",)])
            con.commit()
        finally:
            con.close()
        return path.read_bytes()
    finally:
        path.unlink()


def _member(kind: str, name: str, payload: bytes = b"", mode: int | None = None) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name)
    info.mtime = 0
    if mode is not None:
        info.mode = mode
    if kind == "file":
        info.type = tarfile.REGTYPE
        info.size = len(payload)
    elif kind == "dir":
        info.type = tarfile.DIRTYPE
        info.size = 0
    elif kind == "symlink":
        info.type = tarfile.SYMTYPE
        info.linkname = payload.decode() if payload else "state.db"
    elif kind == "hardlink":
        info.type = tarfile.LNKTYPE
        info.linkname = payload.decode() if payload else "state.db"
    elif kind == "device":
        info.type = tarfile.CHRTYPE
        info.devmajor = 1
        info.devminor = 3
    else:
        raise AssertionError(kind)
    return info


def _gzip_with(path: Path, entries: list[tuple]) -> None:
    with tarfile.open(path, "w:gz") as archive:
        for entry in entries:
            if len(entry) == 4:
                kind, name, payload, mode = entry
            else:
                kind, name, payload = entry
                mode = None
            info = _member(kind, name, payload, mode)
            fileobj = io.BytesIO(payload) if kind == "file" else None
            archive.addfile(info, fileobj)


def _plain_tar(path: Path, name: str, payload: bytes) -> None:
    info = _member("file", name, payload)
    with tarfile.open(path, "w") as archive:
        archive.addfile(info, io.BytesIO(payload))


class BackupFixture:
    def __init__(self, root: Path, entries: list[tuple[str, str, bytes]], *,
                 result: str = "pass", digest: str | None = None,
                 sqlite: dict | None = None, skipped: list | None = None,
                 vector: bool = False, vector_digest: str | None = None,
                 rows: dict | None = None):
        self.root = root
        self.root.mkdir(mode=0o700)
        data = root / "hermes-data.tar.gz"
        _gzip_with(data, entries)
        files = {
            "hermes-data.tar.gz": {"size": data.stat().st_size, "sha256": digest if digest is not None else _sha256(data)},
        }
        (root / "secrets.tar").write_bytes(b"SEALED-MARKER")
        (root / "paperclip.dump").write_bytes(b"DUMP-MARKER")
        (root / "omniroute-data.tar").write_bytes(b"OTHER-APP")
        if vector:
            vector_path = root / "hermes-qdrant.tar"
            _plain_tar(vector_path, "collection.json", b"vectors")
            files["hermes-qdrant.tar"] = {
                "size": vector_path.stat().st_size,
                "sha256": vector_digest if vector_digest is not None else _sha256(vector_path),
            }
        manifest = {
            "result": result,
            "files": files,
            "rows": {"users": "9"} if rows is None else rows,
        }
        if sqlite is not None:
            manifest["sqlite"] = sqlite
        if skipped is not None:
            manifest["sqlite_skipped"] = skipped
        (root / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")


def _passing_entries(db: bytes) -> list[tuple[str, str, bytes]]:
    omitted = [
        ("auth.json", MARKER),
        ("nested/auth.json", MARKER),
        ("nested/./.env", MARKER),
        ("dot/./auth.json", MARKER),
        (".credentials.json", MARKER),
        ("dir/credentials.json", MARKER),
        ("secrets.env", MARKER),
        ("sub/qdrant.env", MARKER),
        ("id_rsa", MARKER),
        ("id_ed25519", MARKER),
        ("id_ecdsa", MARKER),
        ("Auth.json", MARKER),
        ("profiles/default/mem0.json", MARKER),
        (".env.local", MARKER),
        (".envrc", MARKER),
        ("nested/.ENV.bak", MARKER),
        ("profiles/builder/.env.production", MARKER),
        ("hermes.env", MARKER),
        ("foo.env", MARKER),
        ("keys/private.pem", MARKER),
        ("tls.pem", MARKER),
        ("keys/server.key", MARKER),
        ("priv.key", MARKER),
        ("keys/client.p12", MARKER),
        ("keys/old.age", MARKER),
        ("id_rsa.pub", MARKER),
        ("id_ed25519_sk", MARKER),
        ("home/.ssh/id_custom", MARKER),
        ("kube/config.kubeconfig", MARKER),
        ("token.json", MARKER),
        ("api_token.json", MARKER),
        ("secrets.json", MARKER),
        ("my-secret.yaml", MARKER),
        ("notes/secrets.json.bak", MARKER),
    ]
    kept = [
        ("state.db", db),
        ("keep.txt", b"kept-marker"),
        ("notes/auth.json.bak", b"not-a-basename-match"),
        ("notes/public.key.txt", b"near-miss-suffix"),
        ("notes/env.md", b"near-miss-env"),
        ("notes/config.yaml", b"kept-config"),
        ("SOUL.md", b"kept-soul"),
        ("skills/foo/SKILL.md", b"kept-skill"),
        ("kanban.db", b"kept-kanban"),
        ("lcm.db", b"kept-lcm"),
    ]
    return [("file", name, payload) for name, payload in (*kept, *omitted)]


def _sqlite_manifest() -> dict:
    return {"state.db": {"integrity": "ok", "tables": 1, "rows": {"items": 2}}}


def _run(script: Path, args: list[str], *, cwd: Path | None = None,
         env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-I", str(script), *args],
        cwd=cwd or REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


def _basenames(names: list[str]) -> set[str]:
    found = set()
    for name in names:
        parts = [part for part in name.split("/") if part not in ("", ".")]
        if parts:
            found.add(parts[-1])
    return found


def _name_omitted(name: str) -> bool:
    parts = [part for part in name.split("/") if part not in ("", ".")]
    folded = {item.casefold() for item in SPEC_OMIT}
    suffixes = tuple(item.casefold() for item in SPEC_SUFFIXES)
    prefixes = tuple(item.casefold() for item in SPEC_PREFIXES)
    for part in parts:
        low = part.casefold()
        if (
            low in folded
            or low.startswith(".env")
            or "token" in low
            or "secret" in low
            or low.endswith(suffixes)
            or low.startswith(prefixes)
        ):
            return True
    return False


class ExportTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="hermes-move-test.")
        self.tmp = Path(self._tmp.name)
        self.db = _sqlite_bytes()

    def tearDown(self):
        self._tmp.cleanup()

    def _backup(self, **kwargs) -> BackupFixture:
        entries = kwargs.pop("entries", _passing_entries(self.db))
        sqlite = kwargs.pop("sqlite", _sqlite_manifest())
        return BackupFixture(self.tmp / "backup-pass", entries, sqlite=sqlite, skipped=["vanished.db"], **kwargs)

    def _export(self, backup: Path, dest: Path | None = None) -> tuple[subprocess.CompletedProcess[str], Path]:
        out = dest or (self.tmp / "out")
        out.mkdir(mode=0o700, exist_ok=True)
        proc = _run(EXPORT, ["--backup-dir", str(backup), "--dest", str(out)])
        return proc, out

    def test_omit_list_matches_the_spec(self):
        export = _load("hermes_move_export_list", EXPORT)
        importer = _load("hermes_move_import_list", IMPORT)
        self.assertEqual(export.DROP_BASENAMES, SPEC_OMIT)
        self.assertEqual(importer.DROP_BASENAMES, SPEC_OMIT)
        self.assertEqual(export.DROP_SUFFIXES, SPEC_SUFFIXES)
        self.assertEqual(importer.DROP_SUFFIXES, SPEC_SUFFIXES)
        self.assertEqual(export.DROP_PREFIXES, SPEC_PREFIXES)
        self.assertEqual(importer.DROP_PREFIXES, SPEC_PREFIXES)
        self.assertEqual(export.MAX_MEMBER_BYTES, importer.MAX_MEMBER_BYTES)
        self.assertGreater(export.MAX_MEMBER_BYTES, 1 << 30)

    def test_passing_backup_repacks_without_credential_basenames(self):
        backup = self._backup()
        before = sorted(path.name for path in backup.root.iterdir())
        sealed = (backup.root / "secrets.tar").read_bytes()
        proc, out = self._export(backup.root)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        lines = proc.stdout.splitlines()
        self.assertEqual(lines[0], "hermes-move-export: source backup-pass pass")
        self.assertEqual(lines[1], "hermes-move-export: stripped 34")
        self.assertIn("hermes-move-export: warn same-device", lines)
        self.assertRegex(lines[-2], r"^hermes-move-export: bundle bytes=\d+ sha256=[0-9a-f]{64}$")
        self.assertEqual(lines[-1], "hermes-move-export: pass")
        for needle in (MARKER.decode(), "auth.json", "secrets.tar", "paperclip.dump", str(backup.root)):
            self.assertNotIn(needle, proc.stdout)
            self.assertNotIn(needle, proc.stderr)
        bundle = out / "hermes-move.tar"
        self.assertTrue(bundle.is_file())
        self.assertEqual(stat.S_IMODE(bundle.stat().st_mode), 0o600)
        self.assertNotIn(MARKER, bundle.read_bytes())
        self.assertNotIn(b"SEALED-MARKER", bundle.read_bytes())
        self.assertNotIn(b"DUMP-MARKER", bundle.read_bytes())
        digest = lines[-2].rsplit("sha256=", 1)[1]
        size = int(lines[-2].split("bytes=", 1)[1].split()[0])
        self.assertEqual(digest, _sha256(bundle))
        self.assertEqual(size, bundle.stat().st_size)
        with tarfile.open(bundle) as outer:
            outer_names = outer.getnames()
            self.assertEqual(sorted(outer_names), ["hermes-data.tar.gz", "hermes-move.manifest.json"])
            manifest = json.loads(outer.extractfile("hermes-move.manifest.json").read().decode())
            data = outer.extractfile("hermes-data.tar.gz").read()
        self.assertNotIn("rows", manifest)
        self.assertEqual(manifest["source_folder"], "backup-pass")
        self.assertEqual(manifest["source_sha256"], _sha256(backup.root / "hermes-data.tar.gz"))
        self.assertEqual(manifest["data_sha256"], hashlib.sha256(data).hexdigest())
        self.assertEqual(manifest["stripped"], 34)
        self.assertEqual(manifest["sqlite"], _sqlite_manifest())
        self.assertEqual(manifest["sqlite_skipped"], ["vanished.db"])
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as inner:
            names = inner.getnames()
        bases = _basenames(names)
        self.assertTrue(SPEC_OMIT.isdisjoint(bases))
        self.assertNotIn("auth.json", {base.casefold() for base in bases})
        self.assertFalse(any(_name_omitted(name) for name in names))
        for stripped_name in (
            ".envrc",
            "nested/.ENV.bak",
            "foo.env",
            "api_token.json",
            "my-secret.yaml",
            "tls.pem",
            "priv.key",
            "notes/secrets.json.bak",
        ):
            self.assertNotIn(stripped_name, names)
        self.assertIn("state.db", names)
        self.assertIn("keep.txt", names)
        for kept_name in (
            "notes/auth.json.bak",
            "notes/public.key.txt",
            "notes/env.md",
            "notes/config.yaml",
            "SOUL.md",
            "skills/foo/SKILL.md",
            "kanban.db",
            "lcm.db",
        ):
            self.assertIn(kept_name, names)
        db_bytes = _member_bytes(data, "state.db")
        db_path = self.tmp / "restored.db"
        db_path.write_bytes(db_bytes)
        con = sqlite3.connect(db_path)
        try:
            self.assertEqual(con.execute("SELECT count(*) FROM items").fetchone()[0], 2)
        finally:
            con.close()
        self.assertEqual(sorted(path.name for path in backup.root.iterdir()), before)
        self.assertEqual((backup.root / "secrets.tar").read_bytes(), sealed)

    def test_does_not_open_sibling_archives(self):
        backup = self._backup()
        dest = self.tmp / "out"
        dest.mkdir(mode=0o700)
        export = _load("hermes_move_export_open", EXPORT)
        opened: list[str] = []
        real_open = export.os.open

        def tracing(path, flags, mode=0o777, *args, **kwargs):
            text = os.fsdecode(path)
            opened.append(text)
            base = os.path.basename(text)
            if base in {"secrets.tar", "paperclip.dump", "omniroute-data.tar"}:
                raise AssertionError(base)
            return real_open(path, flags, mode, *args, **kwargs)

        export.os.open = tracing
        buf = io.StringIO()
        try:
            with contextlib.redirect_stdout(buf):
                code = export.main(["--backup-dir", str(backup.root), "--dest", str(dest)])
        finally:
            export.os.open = real_open
        self.assertEqual(code, 0, buf.getvalue())
        self.assertTrue(any(path.endswith("hermes-data.tar.gz") for path in opened))
        self.assertFalse(any(path.endswith("secrets.tar") for path in opened))

    def test_flipped_byte_leaves_no_bundle(self):
        backup = self._backup()
        data = backup.root / "hermes-data.tar.gz"
        flipped = bytearray(data.read_bytes())
        flipped[-1] ^= 0xFF
        data.write_bytes(flipped)
        proc, out = self._export(backup.root)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail digest", proc.stderr)
        self.assertEqual(list(out.iterdir()), [])
        self.assertNotIn("hermes-move-export: pass", proc.stdout)

    def test_wrong_digest_on_a_valid_archive_is_rejected(self):
        backup = self._backup(digest="0" * 64)
        proc, out = self._export(backup.root)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail digest", proc.stderr)
        self.assertEqual(list(out.iterdir()), [])

    def test_non_pass_result_is_rejected(self):
        backup = self._backup(result="fail")
        proc, out = self._export(backup.root)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail manifest", proc.stderr)
        self.assertEqual(list(out.iterdir()), [])

    def test_rejects_unsafe_members(self):
        cases = {
            "dotdot": ("file", "profiles/../../outside.txt", b"OUTSIDE"),
            "absolute": ("file", "/outside.txt", b"OUTSIDE"),
            "symlink": ("symlink", "profiles/link", b"state.db"),
            "hardlink": ("hardlink", "profiles/alias", b"state.db"),
            "device": ("device", "profiles/device", b""),
        }
        for kind, entry in cases.items():
            with self.subTest(kind=kind):
                root = self.tmp / f"bad-{kind}"
                entries = [("file", "state.db", self.db), entry]
                BackupFixture(root, entries, sqlite=_sqlite_manifest())
                proc, out = self._export(root, self.tmp / f"out-{kind}")
                self.assertNotEqual(proc.returncode, 0, proc.stdout)
                self.assertIn("fail member", proc.stderr)
                self.assertEqual(list(out.iterdir()), [])
                self.assertFalse((out.parent / "outside.txt").exists())

    def test_low_space_leaves_no_bundle(self):
        backup = self._backup()
        dest = self.tmp / "tight"
        dest.mkdir(mode=0o700)
        export = _load("hermes_move_export_space", EXPORT)
        real_statvfs = os.statvfs
        export.os.statvfs = lambda path: types.SimpleNamespace(f_bavail=0, f_frsize=1)
        err = io.StringIO()
        try:
            with contextlib.redirect_stderr(err):
                code = export.main(["--backup-dir", str(backup.root), "--dest", str(dest)])
        finally:
            export.os.statvfs = real_statvfs
        self.assertNotEqual(code, 0)
        self.assertIn("fail space", err.getvalue())
        self.assertEqual(list(dest.iterdir()), [])

    def test_different_device_omits_the_warning(self):
        backup = self._backup()
        dest = self.tmp / "other"
        dest.mkdir(mode=0o700)
        export = _load("hermes_move_export_dev", EXPORT)
        export._same_device = lambda left, right: False
        out = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = export.main(["--backup-dir", str(backup.root), "--dest", str(dest)])
        self.assertEqual(code, 0, err.getvalue())
        self.assertNotIn("warn same-device", out.getvalue())
        self.assertIn("hermes-move-export: pass", out.getvalue())

    def test_refuses_a_dest_inside_the_backup_dir(self):
        backup = self._backup()
        dest = backup.root / "outbox"
        dest.mkdir(mode=0o700)
        proc, _out = self._export(backup.root, dest)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail dest", proc.stderr)
        self.assertFalse((dest / "hermes-move.tar").exists())
        self.assertFalse((backup.root / "hermes-move.tar").exists())

    def test_refuses_to_replace_an_existing_bundle(self):
        backup = self._backup()
        dest = self.tmp / "existing"
        dest.mkdir(mode=0o700)
        final = dest / "hermes-move.tar"
        final.write_bytes(b"ORIGINAL-BUNDLE")
        proc, _out = self._export(backup.root, dest)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail dest", proc.stderr)
        self.assertEqual(final.read_bytes(), b"ORIGINAL-BUNDLE")
        self.assertEqual([path.name for path in dest.iterdir()], ["hermes-move.tar"])
        self.assertNotIn("hermes-move-export: pass", proc.stdout)

    def test_sweeps_a_stale_work_dir_without_printing_paths(self):
        backup = self._backup()
        dest = self.tmp / "sweep"
        dest.mkdir(mode=0o700)
        child = subprocess.Popen([sys.executable, "-c", "pass"])
        child.wait()
        stale = dest / f".move-{child.pid}"
        stale.mkdir(mode=0o700)
        (stale / "hermes-data.tar.gz").write_bytes(b"STALE")
        proc, _out = self._export(backup.root, dest)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(stale.exists())
        self.assertEqual([path.name for path in dest.iterdir()], ["hermes-move.tar"])
        for text in (proc.stdout, proc.stderr):
            self.assertNotIn(".move-", text)
            self.assertNotIn(str(dest), text)

    def test_sigterm_removes_the_work_dir(self):
        backup = self._backup()
        dest = self.tmp / "term"
        dest.mkdir(mode=0o700)
        export = _load("hermes_move_export_term", EXPORT)

        def interrupted(src, dst):
            os.kill(os.getpid(), signal.SIGTERM)
            raise AssertionError("SIGTERM was not delivered")

        export._repack = interrupted
        out = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            with self.assertRaises(SystemExit) as caught:
                export.main(["--backup-dir", str(backup.root), "--dest", str(dest)])
        self.assertNotEqual(caught.exception.code, 0)
        self.assertEqual(list(dest.iterdir()), [])
        self.assertNotIn(str(dest), out.getvalue() + err.getvalue())
        self.assertNotIn(".move-", out.getvalue() + err.getvalue())

    def test_carries_vector_archive_when_the_manifest_lists_it(self):
        backup = self._backup(vector=True)
        proc, out = self._export(backup.root)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        with tarfile.open(out / "hermes-move.tar") as outer:
            self.assertIn("hermes-qdrant.tar", outer.getnames())
            manifest = json.loads(outer.extractfile("hermes-move.manifest.json").read().decode())
        self.assertEqual(manifest["qdrant_sha256"], _sha256(backup.root / "hermes-qdrant.tar"))

    def test_export_source_does_not_name_docker_or_the_live_data_root(self):
        text = EXPORT.read_text(encoding="utf-8")
        self.assertNotIn("/opt/data", text)
        self.assertNotIn("docker", text.lower())
        self.assertNotIn("http://", text)

    def test_substring_secret_and_token_tradeoff_is_intentional(self):
        export = _load("hermes_move_export_tradeoff", EXPORT)
        importer = _load("hermes_move_import_tradeoff", IMPORT)
        for dropped in ("tokenizer.json", "skills/token-count/SKILL.md", "notes/secrets.json.bak", ".env-prod"):
            self.assertTrue(export._omitted(dropped), dropped)
            self.assertTrue(importer._omitted(dropped), dropped)
        for kept in (
            "state.db",
            "config.yaml",
            "keep.txt",
            "notes/auth.json.bak",
            "SOUL.md",
            "skills/foo/SKILL.md",
            "kanban.db",
            "lcm.db",
        ):
            self.assertFalse(export._omitted(kept), kept)
            self.assertFalse(importer._omitted(kept), kept)


def _member_bytes(gzip_bytes: bytes, name: str) -> bytes:
    with tarfile.open(fileobj=io.BytesIO(gzip_bytes), mode="r:gz") as inner:
        extracted = inner.extractfile(name)
        if extracted is None:
            raise AssertionError(name)
        return extracted.read()


class ImportTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(prefix="hermes-move-import.")
        self.tmp = Path(self._tmp.name)
        self.db = _sqlite_bytes()

    def tearDown(self):
        self._tmp.cleanup()

    def _bundle_from_export(self) -> Path:
        backup = self.tmp / "backup-pass"
        BackupFixture(
            backup, _passing_entries(self.db), sqlite=_sqlite_manifest(), skipped=["vanished.db"], vector=True,
        )
        dest = self.tmp / "exported"
        dest.mkdir(mode=0o700)
        proc = _run(EXPORT, ["--backup-dir", str(backup), "--dest", str(dest)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return dest / "hermes-move.tar"

    def test_extract_then_role_checks_rows_and_stops_without_the_tool(self):
        bundle = self._bundle_from_export()
        home = self.tmp / "home"
        home.mkdir(mode=0o700)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), ["hermes-move-import: extract ok"])
        self.assertTrue((home / "state.db").is_file())
        self.assertTrue((home / "keep.txt").is_file())
        self.assertTrue((home / "carried" / "hermes-qdrant.tar").is_file())
        self.assertFalse(any(_name_omitted(path.relative_to(home).as_posix())
                             for path in home.rglob("*") if path.is_file()))
        self.assertNotIn(MARKER, b"".join(path.read_bytes() for path in home.rglob("*") if path.is_file()
                                          and path.suffix != ".tar"))
        role = _run(IMPORT, ["--role", "smoke", "--home", str(home)])
        self.assertIn("hermes-move-import: integrity state.db ok", role.stdout.splitlines())
        self.assertIn("hermes-move-import: stripped 0", role.stdout.splitlines())
        if (IMPORT.parent / "rewrite.py").is_file():
            self.assertIn(
                "hermes-move-import: rewrite role=smoke terminal.backend=local dispatch=false",
                role.stdout.splitlines(),
            )
        else:
            self.assertNotIn("rewrite role", role.stdout)
        tool = __import__("shutil").which("hermes")
        if tool is None:
            self.assertNotEqual(role.returncode, 0)
            self.assertNotIn("hermes-move-import: pass", role.stdout)
            self.assertIn("fail doctor", role.stderr)
        self.assertEqual(stat.S_IMODE(home.stat().st_mode), 0o700)

    def test_executable_bits_survive_export_then_import(self):
        backup = self.tmp / "backup-exec"
        entries = [
            ("dir", "hooks", b"", 0o755),
            ("file", "state.db", self.db),
            ("file", "hooks/central_hub_guard.sh", b"#!/bin/sh\nexit 0\n", 0o755),
            ("file", "skills/x/run.py", b"#!/usr/bin/env python3\n", 0o750),
            ("file", "bin/plain", b"x", 0o700),
            ("file", "notes/readme.md", b"x", 0o644),
        ]
        BackupFixture(backup, entries, sqlite=_sqlite_manifest())
        dest = self.tmp / "exported-exec"
        dest.mkdir(mode=0o700)
        proc = _run(EXPORT, ["--backup-dir", str(backup), "--dest", str(dest)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        bundle = dest / "hermes-move.tar"
        with tarfile.open(bundle) as outer:
            data = outer.extractfile("hermes-data.tar.gz").read()
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as inner:
            modes = {member.name: stat.S_IMODE(member.mode) for member in inner.getmembers()}
        self.assertEqual(modes["hooks"], 0o700)
        self.assertEqual(modes["hooks/central_hub_guard.sh"], 0o700)
        self.assertEqual(modes["skills/x/run.py"], 0o700)
        self.assertEqual(modes["bin/plain"], 0o700)
        self.assertEqual(modes["notes/readme.md"], 0o600)
        home = self.tmp / "home-exec"
        home.mkdir(mode=0o700)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(stat.S_IMODE((home / "hooks").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((home / "hooks/central_hub_guard.sh").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((home / "skills/x/run.py").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((home / "bin/plain").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((home / "notes/readme.md").stat().st_mode), 0o600)

    def test_extract_refuses_a_home_that_already_holds_state_db(self):
        bundle = self._bundle_from_export()
        home = self.tmp / "home"
        home.mkdir(mode=0o700)
        original = b"EXISTING-STATE"
        (home / "state.db").write_bytes(original)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail dest", proc.stderr)
        self.assertEqual((home / "state.db").read_bytes(), original)
        self.assertFalse((home / "keep.txt").exists())
        self.assertFalse((home / "hermes-move.manifest.json").exists())
        self.assertEqual([path.name for path in home.iterdir()], ["state.db"])

    def test_role_without_rewrite_prints_skipped_for_smoke_and_refuses_cutover(self):
        tool = self.tmp / "tool"
        tool.mkdir(mode=0o700)
        copy = tool / "import_main.py"
        copy.write_bytes(IMPORT.read_bytes())
        bundle = self._bundle_from_export()
        home = self.tmp / "home"
        home.mkdir(mode=0o700)
        proc = _run(copy, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        bindir = self.tmp / "bin"
        bindir.mkdir(mode=0o700)
        fake = bindir / "hermes"
        fake.write_text("#!/bin/sh\nif [ \"$1\" = \"doctor\" ]; then test -f .env && test ! -s .env || exit 9; fi\nexit 0\n")
        os.chmod(fake, 0o700)
        env = dict(os.environ)
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        smoke = _run(copy, ["--role", "smoke", "--home", str(home)], env=env)
        self.assertEqual(smoke.returncode, 0, smoke.stderr)
        self.assertFalse((home / ".env").exists())
        self.assertIn("hermes-move-import: rewrite skipped", smoke.stdout.splitlines())
        self.assertIn("hermes-move-import: pass", smoke.stdout.splitlines())
        cutover = _run(copy, ["--role", "cutover", "--home", str(home)], env=env)
        self.assertNotEqual(cutover.returncode, 0)
        self.assertIn("fail rewrite", cutover.stderr)
        self.assertNotIn("hermes-move-import: pass", cutover.stdout)

    def test_doctor_temp_env_fails_closed_on_collision_and_unlink_error(self):
        import importlib.util
        from unittest import mock

        spec = importlib.util.spec_from_file_location("import_main_env_test", IMPORT)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        home = self.tmp / "env-fail-home"
        home.mkdir(mode=0o700)
        with mock.patch.object(mod.os, "open", side_effect=FileExistsError), \
             mock.patch.object(mod, "_command_capture") as cmd:
            with self.assertRaises(mod.MoveFail) as ctx:
                mod._doctor_with_temp_env(home)
        self.assertEqual(ctx.exception.code, "env")
        cmd.assert_not_called()
        with mock.patch.object(mod.os, "unlink", side_effect=PermissionError), \
             mock.patch.object(mod, "_command_capture", return_value=(0, "", "")) as cmd:
            with self.assertRaises(mod.MoveFail) as ctx:
                mod._doctor_with_temp_env(home)
        self.assertEqual(ctx.exception.code, "env")
        cmd.assert_called_once()
        env_path = home / ".env"
        if env_path.exists():
            env_path.unlink()
        (home / ".env").symlink_to(self.tmp / "nonexistent-target")
        with mock.patch.object(mod, "_command_capture") as cmd:
            with self.assertRaises(mod.MoveFail) as ctx:
                mod._doctor_with_temp_env(home)
        self.assertEqual(ctx.exception.code, "env")
        cmd.assert_not_called()
        (home / ".env").unlink()
        with mock.patch.object(mod.os, "close", side_effect=OSError("close")), \
             mock.patch.object(mod, "_command_capture", return_value=(0, "", "")) as cmd:
            with self.assertRaises(mod.MoveFail) as ctx:
                mod._doctor_with_temp_env(home)
        self.assertEqual(ctx.exception.code, "env")
        cmd.assert_not_called()
        self.assertFalse((home / ".env").exists())

    def test_doctor_evaluation_accepts_optional_advisories_and_fails_closed(self):
        mod = _load("import_main_doctor_eval", IMPORT)
        home = self.tmp / "doctor-eval-home"
        home.mkdir(mode=0o700)
        (home / "state.db").write_bytes(self.db)

        advisory_stdout = (
            "\x1b[36m┌─────────────────────────────────────────────────────────┐\x1b[0m\n"
            "\x1b[36m│                 🩺 Hermes Doctor                        │\x1b[0m\n"
            "\x1b[36m└─────────────────────────────────────────────────────────┘\x1b[0m\n"
            "\n"
            "◆ Configuration Files\n"
            "  \x1b[32m✓\x1b[0m ~/./.env file exists\n"
            "  \x1b[32m✓\x1b[0m API key or custom endpoint configured (for provider 'openrouter')\n"
            "  \x1b[32m✓\x1b[0m ~/./config.yaml exists\n"
            "  \x1b[33m⚠\x1b[0m Config version outdated (v57 → v59) (new settings available)\n"
            "\n"
            "◆ Directory Structure\n"
            "  \x1b[32m✓\x1b[0m ~/./state.db exists (97 sessions)\n"
            "\n"
            "◆ API Connectivity\n"
            "  Running 43 connectivity checks in parallel…\r                                        \r\n"
            "  \x1b[32m✓\x1b[0m IPv6 route (no IPv6 route — IPv4 only)\n"
            "  \x1b[32m✓\x1b[0m OpenRouter API\n"
            "\n"
            "◆ Tool Availability\n"
            "  \x1b[33m⚠\x1b[0m discord (missing DISCORD_BOT_TOKEN)\n"
            "  \x1b[33m⚠\x1b[0m image_gen (image generation unavailable)\n"
            "  \x1b[33m⚠\x1b[0m x_search (missing XAI_API_KEY)\n"
            "\n"
            "◆ Memory Provider\n"
            "  \x1b[32m✓\x1b[0m Built-in memory active (no external provider configured — this is fine)\n"
            "\n"
            "────────────────────────────────────────────────────────────\n"
            "  \x1b[33mFound 1 issue(s) to address:\x1b[0m\n"
            "\n"
            "  1. Run 'hermes setup' to configure missing API keys for full tool access\n"
            "\n"
            "  Tip: run 'hermes doctor --fix' to auto-fix what's possible.\n"
        )
        # (a) rc=0 passes immediately
        self.assertEqual(mod._evaluate_doctor(0, "", "", home), 0)
        # (b) rc=1 with allowlisted optional-key advisory passes
        self.assertEqual(mod._evaluate_doctor(1, advisory_stdout, "⚠ install out of sync\n", home), 1)
        # rc=1 with both allowlisted advisories (tool keys + config migrate) passes
        two_advisories = advisory_stdout.replace(
            "Found 1 issue(s) to address:\x1b[0m\n\n  1. Run 'hermes setup' to configure missing API keys for full tool access",
            "Found 2 issue(s) to address:\x1b[0m\n\n"
            "  1. Run 'hermes doctor --fix' or 'hermes setup' to migrate config\n"
            "  2. Run 'hermes setup' to configure missing API keys for full tool access",
        )
        self.assertEqual(mod._evaluate_doctor(1, two_advisories, "", home), 2)

        # (c) Core failures, unrecognized X lines, tracebacks, unknown issues, and DB failures fail closed
        fail_cases = {
            "empty_output": (1, "", ""),
            "whitespace_only": (1, "   \n\t\n", ""),
            "rc_2": (2, advisory_stdout, ""),
            "rc_127": (127, "", ""),
            "rc_124_timeout": (124, "", ""),
            "rc_signal": (-9, advisory_stdout, ""),
            "cross_in_stdout": (1, advisory_stdout.replace("OpenRouter API", "✗ OpenRouter API (invalid API key)"), ""),
            "cross_hidden_before_cr": (1, advisory_stdout.replace(
                "Running 43 connectivity checks in parallel…\r",
                "✗ Hidden failure\rRunning 43 connectivity checks in parallel…\r",
            ), ""),
            "cross_in_stderr": (1, advisory_stdout, "  ✗ Fatal error on stderr\n"),
            "traceback_stdout": (1, advisory_stdout + "\nTraceback (most recent call last):\n", ""),
            "traceback_stderr": (1, advisory_stdout, "Traceback (most recent call last):\nRuntimeError: boom\n"),
            "missing_openrouter_ok": (1, advisory_stdout.replace("  \x1b[32m✓\x1b[0m OpenRouter API\n", ""), ""),
            "openrouter_warn": (1, advisory_stdout.replace("  \x1b[32m✓\x1b[0m OpenRouter API", "  ⚠ OpenRouter API (not configured)"), ""),
            "missing_config_ok": (1, advisory_stdout.replace("  \x1b[32m✓\x1b[0m ~/./config.yaml exists\n", ""), ""),
            "config_validate_warn": (1, advisory_stdout.replace(
                "Config version outdated (v57 → v59) (new settings available)",
                "Could not validate model/provider config (bad yaml)",
            ), ""),
            "missing_cred_ok": (1, advisory_stdout.replace(
                "  \x1b[32m✓\x1b[0m API key or custom endpoint configured (for provider 'openrouter')\n", ""
            ), ""),
            "missing_memory_ok": (1, advisory_stdout.replace(
                "  \x1b[32m✓\x1b[0m Built-in memory active (no external provider configured — this is fine)\n", ""
            ), ""),
            "missing_state_db_ok": (1, advisory_stdout.replace("  \x1b[32m✓\x1b[0m ~/./state.db exists (97 sessions)\n", ""), ""),
            "state_db_warn": (1, advisory_stdout + "", ""),
            "core_api_key_issue": (1, advisory_stdout.replace(
                "Run 'hermes setup' to configure missing API keys for full tool access",
                "Run 'hermes setup' to configure API keys",
            ), ""),
            "unknown_summary_issue": (1, advisory_stdout.replace(
                "Run 'hermes setup' to configure missing API keys for full tool access",
                "Check OPENROUTER_API_KEY in .env",
            ), ""),
            "summary_count_mismatch": (1, advisory_stdout.replace("Found 1 issue(s)", "Found 2 issue(s)"), ""),
            "missing_summary": (1, advisory_stdout.split("────")[0], ""),
            "missing_banner": (1, advisory_stdout.replace("Hermes Doctor", "Other Tool"), ""),
            "extra_line_after_tip": (1, advisory_stdout + "\n  2. Unexpected extra line\n", ""),
            "rc0_with_cross": (0, "  ✗ Broken provider\n", ""),
            "rc0_with_traceback": (0, "", "Traceback (most recent call last):\nRuntimeError: boom\n"),
            "rc0_with_core_warn_stderr": (0, "", "  ⚠ state.db write-health probe could not run\n"),
            "rc0_with_summary_issues": (0, advisory_stdout, ""),
            "alt_provider_openrouter_warn": (1, advisory_stdout.replace(
                "API key or custom endpoint configured (for provider 'openrouter')",
                "API key or custom endpoint configured (for provider 'google-ai-ultra')",
            ).replace(
                "  \x1b[32m✓\x1b[0m OpenRouter API",
                "  \x1b[33m⚠\x1b[0m OpenRouter API (not configured)",
            ), ""),
            "core_warn_on_stderr": (1, advisory_stdout, "  ⚠ state.db write-health probe could not run\n"),
            "osc_concealed_cross": (1, "\x1b]0;✗ hidden failure\r\x07" + advisory_stdout, ""),
            "non_sgr_escape": (1, "\x1b]0;title\x07" + advisory_stdout, ""),
            "pre_banner_duplicate_summary": (1, (
                "  Found 1 issue(s) to address:\n"
                "  1. Check OPENROUTER_API_KEY in .env\n"
                + advisory_stdout
            ), ""),
            "duplicate_summary_after_banner": (1, advisory_stdout + "\n  Found 1 issue(s) to address:\n", ""),
            "summary_on_stderr_rc0": (0, "", "  Found 1 issue(s) to address:\n  1. Broken config\n"),
            "summary_on_stderr_rc1": (1, advisory_stdout, "  Found 1 issue(s) to address:\n  1. Broken config\n"),
            "warning_variation_selector_rc0": (0, "", "  \u26a0\ufe0f OpenRouter API (not configured)\n"),
            "warning_variation_selector_rc1": (1, advisory_stdout, "  \u26a0\ufe0f Could not validate config\n"),
        }
        fail_cases["state_db_warn"] = (
            1,
            advisory_stdout.replace(
                "  \x1b[32m✓\x1b[0m ~/./state.db exists (97 sessions)",
                "  \x1b[32m✓\x1b[0m ~/./state.db exists (97 sessions)\n  ⚠ ~/./state.db write-health probe could not run",
            ),
            "",
        )
        for label, (rc, out, err) in fail_cases.items():
            with self.subTest(case=label):
                with self.assertRaises(mod.MoveFail) as ctx:
                    mod._evaluate_doctor(rc, out, err, home)
                self.assertEqual(ctx.exception.code, "doctor")

        # VPS role (require_openrouter=False) may use another provider when OpenRouter is not configured.
        vps_stdout = advisory_stdout.replace(
            "API key or custom endpoint configured (for provider 'openrouter')",
            "API key or custom endpoint configured (for provider 'google-ai-ultra')",
        ).replace(
            "  \x1b[32m✓\x1b[0m OpenRouter API",
            "  \x1b[33m⚠\x1b[0m OpenRouter API (not configured)",
        )
        self.assertEqual(mod._evaluate_doctor(1, vps_stdout, "", home, require_openrouter=False), 1)

    def test_role_emits_non_secret_advisory_summary_on_rc1_without_raw_echo(self):
        bundle = self._bundle_from_export()
        home = self.tmp / "home-doctor-advisory"
        home.mkdir(mode=0o700)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        bindir = self.tmp / "bin-doctor-advisory"
        bindir.mkdir(mode=0o700)
        fake = bindir / "hermes"
        fake.write_text(
            "#!/bin/sh\n"
            'if [ "$1" = "doctor" ]; then\n'
            '  test -f .env && test ! -s .env || exit 9\n'
            "  cat <<'EOF'\n"
            "│ Hermes Doctor │\n"
            "◆ Configuration Files\n"
            "  ✓ ~/./.env file exists\n"
            "  ✓ API key or custom endpoint configured (for provider 'openrouter')\n"
            "  ✓ ~/./config.yaml exists\n"
            "◆ Directory Structure\n"
            "  ✓ ~/./state.db exists (2 sessions)\n"
            "◆ API Connectivity\n"
            "  ✓ OpenRouter API\n"
            "◆ Tool Availability\n"
            "  ⚠ discord (missing DISCORD_BOT_TOKEN)\n"
            "  ⚠ x_search (missing XAI_API_KEY)\n"
            "  ⚠ image_gen (image generation unavailable)\n"
            "◆ Memory Provider\n"
            "  ✓ Built-in memory active (no external provider configured)\n"
            "  Found 1 issue(s) to address:\n"
            "  1. Run 'hermes setup' to configure missing API keys for full tool access\n"
            "EOF\n"
            '  printf "%s\\n" "DOCTOR-RAW-STDERR-MARKER" >&2\n'
            "  exit 1\n"
            "fi\n"
            "exit 0\n",
            encoding="utf-8",
        )
        os.chmod(fake, 0o700)
        env = dict(os.environ)
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        role = _run(IMPORT, ["--role", "smoke", "--home", str(home)], env=env)
        self.assertEqual(role.returncode, 0, role.stderr)
        lines = role.stdout.splitlines()
        self.assertIn("hermes-move-import: doctor ok (rc=1, advisories=1)", lines)
        self.assertNotIn("hermes-move-import: doctor exit 0", lines)
        self.assertIn("hermes-move-import: pass", lines)
        for leaked in ("DISCORD_BOT_TOKEN", "XAI_API_KEY", "DOCTOR-RAW-STDERR-MARKER", "Hermes Doctor"):
            self.assertNotIn(leaked, role.stdout)
            self.assertNotIn(leaked, role.stderr)

    def test_rewrite_failure_is_labelled_and_stops_the_import(self):
        tool = self.tmp / "tool-bad-rewrite"
        tool.mkdir(mode=0o700)
        copy = tool / "import_main.py"
        copy.write_bytes(IMPORT.read_bytes())
        fake_rewrite = tool / "rewrite.py"
        fake_rewrite.write_text(
            "class RewriteFail(Exception):\n"
            "    def __init__(self, code):\n"
            "        super().__init__(code)\n"
            "        self.code = code\n"
            "def apply(role, root):\n"
            "    raise RewriteFail('model')\n",
            encoding="utf-8",
        )
        bundle = self._bundle_from_export()
        home = self.tmp / "home-bad-rewrite"
        home.mkdir(mode=0o700)
        proc = _run(copy, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        bindir = self.tmp / "bin-bad-rewrite"
        bindir.mkdir(mode=0o700)
        marker = self.tmp / "hermes-was-called"
        fake = bindir / "hermes"
        fake.write_text(f"#!/bin/sh\ntouch '{marker}'\nexit 0\n", encoding="utf-8")
        os.chmod(fake, 0o700)
        env = dict(os.environ)
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        role = _run(copy, ["--role", "smoke", "--home", str(home)], env=env)
        self.assertNotEqual(role.returncode, 0)
        self.assertIn("fail rewrite", role.stderr)
        self.assertNotIn("fail member", role.stderr)
        self.assertNotIn("hermes-move-import: pass", role.stdout)
        self.assertNotIn("doctor exit 0", role.stdout)
        self.assertFalse(marker.exists())

    def test_extract_drops_a_basename_the_bundle_still_holds(self):
        gzip_path = self.tmp / "data.tar.gz"
        _gzip_with(gzip_path, [
            ("file", "state.db", self.db),
            ("file", "SOUL.md", b"kept-soul"),
            ("file", "skills/foo/SKILL.md", b"kept-skill"),
            ("file", "kanban.db", b"kept-kanban"),
            ("file", "lcm.db", b"kept-lcm"),
            ("file", "a/./auth.json", MARKER),
            ("file", ".env.local", MARKER),
            ("file", ".envrc", MARKER),
            ("file", "nested/.ENV.bak", MARKER),
            ("file", "foo.env", MARKER),
            ("file", "api_token.json", MARKER),
            ("file", "my-secret.yaml", MARKER),
            ("file", "tls.pem", MARKER),
            ("file", "priv.key", MARKER),
            ("file", "keys/private.pem", MARKER),
            ("file", "home/.ssh/id_custom", MARKER),
            ("file", "profiles/default/mem0.json", MARKER),
        ])
        digest = _sha256(gzip_path)
        manifest = {
            "source_folder": "backup-pass",
            "source_sha256": digest,
            "data_sha256": digest,
            "sqlite": _sqlite_manifest(),
            "stripped": 0,
        }
        bundle = self.tmp / "hermes-move.tar"
        with tarfile.open(bundle, "w") as outer:
            outer.add(gzip_path, arcname="hermes-data.tar.gz")
            info = tarfile.TarInfo("hermes-move.manifest.json")
            payload = (json.dumps(manifest) + "\n").encode()
            info.size = len(payload)
            outer.addfile(info, io.BytesIO(payload))
        home = self.tmp / "home"
        home.mkdir(mode=0o700)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse((home / "a" / "auth.json").exists())
        self.assertFalse((home / ".env.local").exists())
        self.assertFalse((home / ".envrc").exists())
        self.assertFalse((home / "nested" / ".ENV.bak").exists())
        self.assertFalse((home / "foo.env").exists())
        self.assertFalse((home / "api_token.json").exists())
        self.assertFalse((home / "my-secret.yaml").exists())
        self.assertFalse((home / "tls.pem").exists())
        self.assertFalse((home / "priv.key").exists())
        self.assertFalse((home / "keys" / "private.pem").exists())
        self.assertFalse((home / "home" / ".ssh").exists())
        self.assertFalse((home / "profiles" / "default" / "mem0.json").exists())
        for kept_rel in ("SOUL.md", "skills/foo/SKILL.md", "kanban.db", "lcm.db"):
            self.assertTrue((home / kept_rel).is_file(), kept_rel)
        self.assertNotIn(MARKER, (home / "state.db").read_bytes())
        role = _run(IMPORT, ["--role", "smoke", "--home", str(home)])
        self.assertIn("hermes-move-import: stripped 12", role.stdout)

    def test_extract_rejects_a_dotdot_member_and_writes_nothing_outside(self):
        gzip_path = self.tmp / "data.tar.gz"
        _gzip_with(gzip_path, [("file", "profiles/../../escaped.txt", b"OUTSIDE")])
        digest = _sha256(gzip_path)
        manifest = {"data_sha256": digest, "source_folder": "backup-pass", "source_sha256": digest}
        bundle = self.tmp / "hermes-move.tar"
        with tarfile.open(bundle, "w") as outer:
            outer.add(gzip_path, arcname="hermes-data.tar.gz")
            payload = json.dumps(manifest).encode()
            info = tarfile.TarInfo("hermes-move.manifest.json")
            info.size = len(payload)
            outer.addfile(info, io.BytesIO(payload))
        parent = self.tmp / "parent"
        home = parent / "home"
        home.mkdir(parents=True, mode=0o700)
        proc = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail member", proc.stderr)
        self.assertFalse((parent / "escaped.txt").exists())
        self.assertFalse((home / "escaped.txt").exists())
        self.assertFalse((self.tmp / "escaped.txt").exists())

    def test_role_rejects_a_row_count_mismatch(self):
        bundle = self._bundle_from_export()
        home = self.tmp / "home"
        home.mkdir(mode=0o700)
        self.assertEqual(_run(IMPORT, ["--extract", str(bundle), "--home", str(home)]).returncode, 0)
        doc_path = home / "hermes-move.manifest.json"
        doc = json.loads(doc_path.read_text())
        doc["sqlite"]["state.db"]["rows"] = {"items": 0}
        doc_path.write_text(json.dumps(doc) + "\n")
        role = _run(IMPORT, ["--role", "smoke", "--home", str(home)])
        self.assertNotEqual(role.returncode, 0)
        self.assertIn("fail integrity", role.stderr)
        self.assertNotIn("hermes-move-import: pass", role.stdout)

    def test_huge_declared_size_is_blocked(self):
        export = _load("hermes_move_export_bomb", EXPORT)
        importer = _load("hermes_move_import_bomb", IMPORT)
        info = tarfile.TarInfo("big.bin")
        info.size = export.MAX_MEMBER_BYTES + 1
        self.assertTrue(export.member_blocked(info))
        self.assertTrue(importer.member_blocked(info))
        info.size = 1
        self.assertFalse(export.member_blocked(info))

    def test_export_filters_stripped_sqlite_entries_and_import_smoke_passes(self):
        backup = self.tmp / "backup-sqlite-filter"
        entries = [
            ("file", "state.db", self.db),
            ("file", "profiles/a/token_usage.db", self.db),
        ]
        sqlite_map = {
            "state.db": {"integrity": "ok", "tables": 1, "rows": {"items": 2}},
            "profiles/a/token_usage.db": {"integrity": "ok", "tables": 1, "rows": {"items": 2}},
        }
        BackupFixture(
            backup,
            entries,
            sqlite=sqlite_map,
            skipped=["vanished.db", "profiles/a/secret_vanished.db"],
        )
        dest = self.tmp / "exported-sqlite-filter"
        dest.mkdir(mode=0o700)
        proc = _run(EXPORT, ["--backup-dir", str(backup), "--dest", str(dest)])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("hermes-move-export: stripped 1", proc.stdout.splitlines())
        for leaked in ("token_usage.db", "secret_vanished.db"):
            self.assertNotIn(leaked, proc.stdout)
            self.assertNotIn(leaked, proc.stderr)
        bundle = dest / "hermes-move.tar"
        with tarfile.open(bundle) as outer:
            manifest = json.loads(outer.extractfile("hermes-move.manifest.json").read().decode())
            data = outer.extractfile("hermes-data.tar.gz").read()
        self.assertEqual(list(manifest["sqlite"]), ["state.db"])
        self.assertEqual(manifest["sqlite_skipped"], ["vanished.db"])
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as inner:
            self.assertNotIn("profiles/a/token_usage.db", inner.getnames())
        home = self.tmp / "home-sqlite-filter"
        home.mkdir(mode=0o700)
        ext = _run(IMPORT, ["--extract", str(bundle), "--home", str(home)])
        self.assertEqual(ext.returncode, 0, ext.stderr)
        self.assertFalse((home / "profiles/a/token_usage.db").exists())
        bindir = self.tmp / "bin-sqlite-filter"
        bindir.mkdir(mode=0o700)
        fake = bindir / "hermes"
        fake.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(fake, 0o700)
        env = dict(os.environ)
        env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
        role = _run(IMPORT, ["--role", "smoke", "--home", str(home)], env=env)
        self.assertEqual(role.returncode, 0, role.stderr)
        self.assertIn("hermes-move-import: integrity state.db ok", role.stdout.splitlines())
        self.assertIn("hermes-move-import: pass", role.stdout.splitlines())


class RenderTests(unittest.TestCase):
    def _render(self, target: str, claim: str = "hermes-agent-drill", *extra: str) -> str:
        proc = _run(RENDER, ["--target", target, "--claim", claim, *extra])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        return proc.stdout

    def _assert_common(self, text: str):
        values = VALUES.read_text(encoding="utf-8")
        repository = tag = None
        for line in values.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            if stripped.startswith("repository:"):
                repository = stripped.split(":", 1)[1].strip()
            elif stripped.startswith("tag:"):
                tag = stripped.split(":", 1)[1].strip().strip("\"'")
        pinned = f"{repository}:{tag}"
        self.assertIn(pinned, text)
        self.assertIn("sha256:23c880e74ba785f7a6a39455a712bf2a1d4c798d63aa29034919a1464383c68f", text)
        for needle in ("runAsUser: 10000", "runAsGroup: 10000", "fsGroup: 10000",
                       "readOnlyRootFilesystem: true", "allowPrivilegeEscalation: false",
                       "automountServiceAccountToken: false", "restartPolicy: Never",
                       "subPath: hermes-home", "medium: Memory", "sizeLimit: 64Mi",
                       "mountPath: /opt/move", "readOnly: true"):
            self.assertIn(needle, text, needle)
        self.assertRegex(text, r"(?m)^[ ]+- ALL$")
        self.assertIn("type: RuntimeDefault", text)
        self.assertIn("sleep", text)
        self.assertIn("\"1800\"", text)
        self.assertIn("claimName: hermes-agent-drill", text)
        self.assertNotRegex(text, r"(?m)^[ ]*claimName: hermes-agent$")
        self.assertNotRegex(text, r"(?m)^[ ]*name: hermes-agent$")
        self.assertNotIn("omniroute-llm", text)
        self.assertNotIn("http://", text)
        self.assertIsNone(IPV4.search(text), IPV4.search(text).group(0) if IPV4.search(text) else "")
        for banned in ("hostPath:", "hostNetwork:", "privileged:"):
            self.assertNotIn(banned, text)
        self.assertIn("kind: PersistentVolumeClaim", text)
        self.assertIn("storage: 10Gi", text)
        self.assertIn("def main", text)

    def test_c1_drill_matches_the_committed_manifest(self):
        text = self._render("c1")
        self._assert_common(text)
        self.assertNotIn("runtimeClassName", text)
        self.assertNotIn("gvisor", text)
        self.assertIn("storageClassName: local-path", text)
        self.assertEqual(text, C1_YAML.read_text(encoding="utf-8"))

    def test_gke_drill_matches_the_committed_manifest(self):
        text = self._render("gke")
        self._assert_common(text)
        self.assertIn("runtimeClassName: gvisor", text)
        self.assertIn("storageClassName: standard-rwo", text)
        self.assertEqual(text, GKE_YAML.read_text(encoding="utf-8"))

    def test_drill_pod_has_resources_init_container_and_deadline(self):
        for target in ("c1", "gke"):
            with self.subTest(target=target):
                docs = [doc for doc in yaml.safe_load_all(self._render(target)) if doc]
                pod = next(doc for doc in docs if doc.get("kind") == "Pod")
                self.assertEqual(pod["spec"]["activeDeadlineSeconds"], 3600)
                self.assertEqual(pod["spec"]["restartPolicy"], "Never")
                init = pod["spec"]["initContainers"]
                self.assertEqual([item["name"] for item in init], ["prepare-hermes-home"])
                prep = init[0]
                self.assertIs(prep["securityContext"]["allowPrivilegeEscalation"], False)
                self.assertIs(prep["securityContext"]["readOnlyRootFilesystem"], True)
                self.assertEqual(prep["securityContext"]["capabilities"]["drop"], ["ALL"])
                self.assertIn("mountPath: /mnt/data", self._render(target))
                mounts = {mount["name"]: mount for mount in prep["volumeMounts"]}
                self.assertEqual(mounts["home"]["mountPath"], "/mnt/data")
                self.assertIn("mkdir -p /mnt/data/hermes-home && chmod 0700 /mnt/data/hermes-home",
                              " ".join(prep["args"]))
                expected = {
                    "requests": {"cpu": "25m", "memory": "512Mi"},
                    "limits": {"cpu": "1", "memory": "1Gi"},
                }
                self.assertEqual(prep["resources"], expected)
                main = pod["spec"]["containers"][0]
                self.assertEqual(main["name"], "move")
                self.assertEqual(main["resources"], expected)
                main_mounts = {mount["name"]: mount for mount in main["volumeMounts"]}
                self.assertEqual(main_mounts["home"]["mountPath"], "/opt/data")
                self.assertEqual(main_mounts["home"]["subPath"], "hermes-home")

    def test_create_claim_emits_a_pvc_for_any_claim_name(self):
        text = self._render("c1", "hermes-agent-live", "--create-claim")
        self.assertIn("kind: PersistentVolumeClaim", text)
        self.assertIn("name: hermes-agent-live", text)
        self.assertIn("claimName: hermes-agent-live", text)
        self.assertIn("storageClassName: local-path", text)
        gke = self._render("gke", "hermes-agent-live", "--create-claim")
        self.assertIn("kind: PersistentVolumeClaim", gke)
        self.assertIn("storageClassName: standard-rwo", gke)

    def test_live_claim_without_create_claim_is_a_pod_only(self):
        text = self._render("c1", "hermes-agent-live")
        self.assertIn("claimName: hermes-agent-live", text)
        self.assertNotIn("kind: PersistentVolumeClaim", text)
        self.assertNotIn("omniroute-llm", text)
        self.assertNotIn("http://", text)
        self.assertIsNone(IPV4.search(text))

    def test_pilot_claim_is_refused(self):
        for target in ("c1", "gke"):
            for extra in ((), ("--create-claim",)):
                with self.subTest(target=target, extra=extra):
                    proc = _run(RENDER, ["--target", target, "--claim", "hermes-agent", *extra])
                    self.assertNotEqual(proc.returncode, 0)
                    self.assertIn("fail claim", proc.stderr)
                    self.assertEqual(proc.stdout, "")


class SkipTopDirsTests(unittest.TestCase):
    def test_drops_top_level_installs_and_backups_including_symlinks_and_sqlite_entries(self):
        export = _load("export_skip_top_dirs", EXPORT)
        importer = _load("import_skip_top_dirs", IMPORT)
        self.assertEqual(export.SKIP_TOP_DIRS, importer.SKIP_TOP_DIRS)
        self.assertTrue(export._omitted("installs/abc/python"))
        self.assertTrue(export._omitted("Backups/old/state.db"))
        self.assertTrue(importer._omitted("installs/abc/python"))
        self.assertFalse(export._omitted("profiles/ops/backups/keep.db"))
        self.assertFalse(importer._omitted("profiles/ops/backups/keep.db"))

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            backup_dir = root / "20261222T000000Z-owner"
            backup_dir.mkdir(mode=0o700)
            dest = root / "out"
            dest.mkdir(mode=0o700)
            src_tar = backup_dir / "hermes-data.tar.gz"
            with tarfile.open(src_tar, "w:gz") as tf:
                for kind, name, payload in (
                    ("dir", ".", b""),
                    ("dir", "./", b""),
                    ("file", "state.db", b"STATE"),
                    ("file", "installs/venv/bin/python", b"BIN"),
                    ("symlink", "installs/venv/bin/python3", b"python"),
                    ("symlink", "backups/old/link", b"target"),
                    ("file", "backups/old/state.db", b"OLD"),
                    ("file", "shared/provider-auth.json", b"SECRET-AUTH"),
                    ("file", "profiles/ops/backups/keep.db", b"KEEP"),
                ):
                    info = _member(kind, name, payload)
                    tf.addfile(info, io.BytesIO(payload) if kind == "file" else None)
            manifest = {
                "result": "pass",
                "files": {"hermes-data.tar.gz": {"sha256": _sha256(src_tar)}},
                "sqlite": {
                    "state.db": {"integrity": "ok"},
                    "backups/old/state.db": {"integrity": "ok"},
                    "profiles/ops/backups/keep.db": {"integrity": "ok"},
                },
            }
            (backup_dir / "manifest.json").write_text(json.dumps(manifest))

            proc = _run(EXPORT, ["--backup-dir", str(backup_dir), "--dest", str(dest)])
            self.assertEqual(proc.returncode, 0, proc.stderr)
            bundle = dest / "hermes-move.tar"
            with tarfile.open(bundle, "r") as outer:
                inner_manifest = json.loads(outer.extractfile("hermes-move.manifest.json").read())
                self.assertEqual(
                    sorted(inner_manifest["sqlite"].keys()),
                    ["profiles/ops/backups/keep.db", "state.db"],
                )
                inner_bytes = outer.extractfile("hermes-data.tar.gz").read()
            with tarfile.open(fileobj=io.BytesIO(inner_bytes), mode="r:gz") as inner:
                names = [m.name for m in inner.getmembers()]
                self.assertEqual(sorted(names), ["profiles/ops/backups/keep.db", "state.db"])
                self.assertTrue(all(not m.issym() for m in inner.getmembers()))

            # Top-level symlink named "installs" must still fail closed.
            bad_dir = root / "20261222T000001Z-owner"
            bad_dir.mkdir(mode=0o700)
            bad_out = root / "bad-out"
            bad_out.mkdir(mode=0o700)
            bad_tar = bad_dir / "hermes-data.tar.gz"
            with tarfile.open(bad_tar, "w:gz") as tf:
                info = _member("symlink", "installs", b"/etc")
                tf.addfile(info, None)
            (bad_dir / "manifest.json").write_text(json.dumps({
                "result": "pass",
                "files": {"hermes-data.tar.gz": {"sha256": _sha256(bad_tar)}},
            }))
            bad_proc = _run(EXPORT, ["--backup-dir", str(bad_dir), "--dest", str(bad_out)])
            self.assertNotEqual(bad_proc.returncode, 0)
            self.assertIn("fail member", bad_proc.stderr)


if __name__ == "__main__":
    unittest.main()
