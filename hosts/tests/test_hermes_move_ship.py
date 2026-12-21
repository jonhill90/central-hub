"""Offline tests for hermes-move-ship.

A fake ``age`` on ``PATH`` stands in for the real BSD-3-Clause binary. No
network, no real recipient, and no file named secrets.tar is opened by the
tool (the fixture creates one; the audit hook watches ``open``).
"""

from __future__ import annotations

import importlib.util
import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
SHIP = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "hermes-move-ship.py"
BLOCKED_NAME = "secrets.tar"


def _load_ship():
    spec = importlib.util.spec_from_file_location("hermes_move_ship", SHIP)
    if spec is None or spec.loader is None:
        raise AssertionError(f"missing {SHIP}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


FAKE_AGE = """\
#!/usr/bin/python3
import os
import sys
from pathlib import Path

args = sys.argv[1:]
record = os.environ.get("AGE_ARGV_FILE", "")
if record:
    Path(record).write_bytes(b"\\0".join(arg.encode() for arg in args))
out = None
if "-o" in args:
    out = args[args.index("-o") + 1]
src = args[-1] if args else ""
payload = b"AGED" + (Path(src).read_bytes() if src and Path(src).is_file() else b"")
if os.environ.get("AGE_FAIL") == "1":
    if out:
        fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o666)
        os.write(fd, b"partial")
        os.close(fd)
    sys.exit(1)
if os.environ.get("AGE_HOLD") == "1":
    if out:
        fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o666)
        os.write(fd, b"partial")
        os.close(fd)
    import time
    time.sleep(30)
    if out:
        fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o666)
        os.write(fd, b"rewritten-after-hold")
        os.close(fd)
    sys.exit(0)
if out:
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o666)
    os.write(fd, payload)
    os.close(fd)
else:
    sys.stdout.buffer.write(payload)
sys.exit(0)
"""


class ShipTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.backup = self.root / "backup"
        self.dest = self.root / "dest"
        self.bundle_dir = self.root / "staging"
        self.bin = self.root / "bin"
        for folder in (self.backup, self.dest, self.bundle_dir, self.bin):
            folder.mkdir(mode=0o700)
        self.bundle = self.bundle_dir / "hermes-move.tar"
        self.bundle.write_bytes(b"opaque-bundle-bytes")
        os.chmod(self.bundle, 0o600)
        blocked = self.backup / BLOCKED_NAME
        blocked.write_bytes(b"do-not-open")
        os.chmod(blocked, 0o600)
        self.recipient_value = "age1testonlynotarealrecipient"
        self.recipient = self.root / "recipient"
        self.recipient.write_bytes(self.recipient_value.encode() + b"\n")
        os.chmod(self.recipient, 0o600)
        self.argv_file = self.root / "age.argv"
        self.dest_mode = os.lstat(self.dest).st_mode
        self._old_umask = os.umask(0o022)

    def tearDown(self) -> None:
        os.umask(self._old_umask)
        self._tmp.cleanup()

    def _install_age(self) -> None:
        path = self.bin / "age"
        path.write_text(FAKE_AGE)
        os.chmod(path, 0o755)

    def _env(self, **extra: str) -> dict[str, str]:
        env = {
            "PATH": str(self.bin),
            "AGE_ARGV_FILE": str(self.argv_file),
            "TMPDIR": str(self.root),
        }
        env.update(extra)
        return env

    def _args(self, dest: Path | None = None, backup: Path | None = None) -> list[str]:
        return [
            "--bundle",
            str(self.bundle),
            "--recipient-file",
            str(self.recipient),
            "--dest",
            str(self.dest if dest is None else dest),
            "--backup-dir",
            str(self.backup if backup is None else backup),
        ]

    def _args_with_bundle(self, bundle: Path) -> list[str]:
        args = self._args()
        args[args.index("--bundle") + 1] = str(bundle)
        return args

    def _run(self, args: list[str] | None = None, **extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", str(SHIP), *(self._args() if args is None else args)],
            env=self._env(**extra),
            capture_output=True,
            text=True,
            cwd=str(self.root),
        )

    def _recorded_args(self) -> list[str]:
        raw = self.argv_file.read_bytes()
        if not raw:
            return []
        return [part.decode() for part in raw.split(b"\0")]

    def test_missing_age_exits_3_and_leaves_dest_empty(self) -> None:
        proc = self._run()
        self.assertEqual(proc.returncode, 3, proc.stderr + proc.stdout)
        self.assertEqual(list(self.dest.iterdir()), [])
        self.assertIn("hermes-move-ship: age missing", proc.stdout)
        self.assertNotIn(self.recipient_value, proc.stdout + proc.stderr)
        self.assertTrue(self.bundle.is_file())

    def test_fake_age_receives_recipient_as_an_argument(self) -> None:
        self._install_age()
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        recorded = self._recorded_args()
        self.assertIn("-r", recorded)
        self.assertEqual(recorded[recorded.index("-r") + 1], self.recipient_value)
        self.assertNotIn("-i", recorded)
        joined = " ".join(recorded)
        self.assertNotIn("sh -c", joined)
        self.assertNotIn(self.recipient_value, proc.stdout)
        self.assertNotIn(self.recipient_value, proc.stderr)

    def test_output_mode_is_0600_and_dest_mode_stays(self) -> None:
        self._install_age()
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        produced = [p for p in self.dest.iterdir() if p.name.endswith(".tar.age")]
        self.assertEqual(len(produced), 1)
        mode = stat.S_IMODE(os.lstat(produced[0]).st_mode)
        self.assertEqual(mode, 0o600)
        self.assertEqual(os.lstat(self.dest).st_mode, self.dest_mode)
        self.assertTrue(stat.S_ISREG(os.lstat(produced[0]).st_mode))

    def test_plaintext_bundle_unlinked_on_success(self) -> None:
        self._install_age()
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertFalse(self.bundle.exists())
        self.assertIn("hermes-move-ship: plaintext removed", proc.stdout)
        self.assertIn("hermes-move-ship: pass", proc.stdout)

    def test_eighth_older_removed_and_foreign_names_kept(self) -> None:
        self._install_age()
        now = time.time()
        oldest = None
        for index in range(7):
            path = self.dest / f"hermes-move-20200101T0000{index:02d}Z.tar.age"
            path.write_bytes(f"old-{index}".encode())
            stamp = now - (80 - index)
            os.utime(path, (stamp, stamp))
            if oldest is None:
                oldest = path
        foreign = self.dest / "notes.txt"
        foreign.write_bytes(b"keep-me")
        near = self.dest / "hermes-move-x.tar.age.bak"
        near.write_bytes(b"near-miss")
        old = now - 1000
        os.utime(foreign, (old, old))
        os.utime(near, (old, old))
        target = self.root / "link-target"
        target.write_bytes(b"target-bytes")
        link = self.dest / "hermes-move-19990101T000000Z.tar.age"
        link.symlink_to(target)
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertIsNotNone(oldest)
        assert oldest is not None
        self.assertFalse(oldest.exists())
        kept = [
            p
            for p in self.dest.iterdir()
            if p.is_file() and not p.is_symlink() and p.name.startswith("hermes-move-") and p.name.endswith(".tar.age")
        ]
        self.assertEqual(len(kept), 7)
        self.assertEqual(foreign.read_bytes(), b"keep-me")
        self.assertEqual(near.read_bytes(), b"near-miss")
        self.assertTrue(link.is_symlink())
        self.assertEqual(target.read_bytes(), b"target-bytes")
        self.assertRegex(proc.stdout, r"hermes-move-ship: retain 7\n")

    def test_seven_future_mtime_generations_keep_the_new_ciphertext(self) -> None:
        # Regression: prune ranked by mtime and deleted the just-written ciphertext
        # after the plaintext had been unlinked, yet reported pass.
        self._install_age()
        future = time.time() + 10000
        old_names: list[str] = []
        for index in range(7):
            path = self.dest / f"hermes-move-2099010{index}T000000Z.tar.age"
            path.write_bytes(f"future-{index}".encode())
            os.utime(path, (future + index, future + index))
            old_names.append(path.name)
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertFalse(self.bundle.exists())
        produced = [
            p
            for p in self.dest.iterdir()
            if p.is_file() and not p.is_symlink() and p.name not in old_names
        ]
        self.assertEqual(len(produced), 1, proc.stdout)
        out = produced[0]
        self.assertRegex(out.name, r"^hermes-move-\d{8}T\d{6}Z(-\d+)?\.tar\.age$")
        self.assertTrue(stat.S_ISREG(os.lstat(out).st_mode))
        self.assertEqual(stat.S_IMODE(os.lstat(out).st_mode), 0o600)
        self.assertEqual(out.read_bytes(), b"AGEDopaque-bundle-bytes")
        self.assertIn("hermes-move-ship: pass", proc.stdout)
        self.assertIn("hermes-move-ship: retain 7", proc.stdout)
        import hashlib

        digest = hashlib.sha256(out.read_bytes()).hexdigest()
        self.assertIn(f"sha256={digest}", proc.stdout)
        kept_old = [name for name in old_names if (self.dest / name).exists()]
        # Six other generations survive alongside the committed output; the oldest is pruned.
        self.assertEqual(len(kept_old), 6)
        self.assertNotIn(old_names[0], kept_old)
        kept = [
            p
            for p in self.dest.iterdir()
            if p.is_file() and not p.is_symlink() and p.name.startswith("hermes-move-") and p.name.endswith(".tar.age")
        ]
        self.assertEqual(len(kept), 7)

    def test_bundle_equal_to_or_inside_backup_dir_is_refused_before_encryption(self) -> None:
        # Regression: a bundle inside --backup-dir was encrypted and then unlinked.
        self._install_age()
        inside = self.backup / "hermes-data.tar.gz"
        inside.write_bytes(b"backup-bytes")
        os.chmod(inside, 0o600)
        os.utime(inside, (1_600_000_000, 1_600_000_000))
        stamp = os.lstat(inside).st_mtime_ns
        for bundle_arg in (inside, self.backup):
            proc = self._run(args=self._args_with_bundle(bundle_arg))
            self.assertEqual(proc.returncode, 1, proc.stderr + proc.stdout)
            self.assertIn("hermes-move-ship: bad bundle", proc.stdout)
            self.assertNotIn("hermes-move-ship: pass", proc.stdout)
            self.assertNotIn("hermes-move-ship: age ok", proc.stdout)
            self.assertNotIn(self.recipient_value, proc.stdout + proc.stderr)
            self.assertEqual(list(self.dest.iterdir()), [])
            self.assertTrue(inside.is_file())
            self.assertEqual(inside.read_bytes(), b"backup-bytes")
            self.assertFalse(self.argv_file.exists(), "age must not be invoked")
        self.assertEqual(os.lstat(inside).st_mtime_ns, stamp)

    def test_retention_failure_preserves_the_plaintext_bundle(self) -> None:
        self._install_age()
        module = _load_ship()

        def failing_prune(dest: Path, keep: Path) -> int:
            raise module.Refuse("hermes-move-ship: retention failed")

        module.prune = failing_prune
        previous = os.environ.get("PATH")
        os.environ["PATH"] = str(self.bin)
        os.environ["AGE_ARGV_FILE"] = str(self.argv_file)
        try:
            code = module.main(self._args())
        finally:
            if previous is None:
                os.environ.pop("PATH", None)
            else:
                os.environ["PATH"] = previous
        self.assertEqual(code, 1)
        self.assertTrue(self.bundle.is_file())
        self.assertEqual(self.bundle.read_bytes(), b"opaque-bundle-bytes")
        produced = [p for p in self.dest.iterdir() if p.name.endswith(".tar.age")]
        self.assertEqual(len(produced), 1)

    def test_dest_inside_backup_is_refused(self) -> None:
        self._install_age()
        inside = self.backup / "nested"
        inside.mkdir(mode=0o700)
        proc = self._run(args=self._args(dest=inside))
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(proc.returncode, 3)
        self.assertIn("hermes-move-ship: refuse dest", proc.stdout)
        self.assertEqual(list(inside.iterdir()), [])
        self.assertEqual((self.backup / BLOCKED_NAME).read_bytes(), b"do-not-open")
        self.assertTrue(self.bundle.is_file())
        self.assertNotIn(self.recipient_value, proc.stdout + proc.stderr)
        self.assertNotIn(str(self.backup), proc.stdout + proc.stderr)
        own = self._run(args=self._args(dest=self.backup))
        self.assertNotEqual(own.returncode, 0)
        self.assertEqual((self.backup / BLOCKED_NAME).read_bytes(), b"do-not-open")
        self.assertTrue(self.bundle.is_file())

    def test_spec_cli_without_backup_dir(self) -> None:
        self._install_age()
        inside = self.backup / "nested-plain"
        inside.mkdir(mode=0o700)
        refused = self._run(
            args=[
                "--bundle",
                str(self.bundle),
                "--recipient-file",
                str(self.recipient),
                "--dest",
                str(inside),
            ]
        )
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("hermes-move-ship: refuse dest", refused.stdout)
        self.assertEqual(list(inside.iterdir()), [])
        self.assertTrue(self.bundle.is_file())
        proc = self._run(
            args=[
                "--bundle",
                str(self.bundle),
                "--recipient-file",
                str(self.recipient),
                "--dest",
                str(self.dest),
            ]
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertFalse(self.bundle.exists())

    def test_same_device_dest_outside_backup_is_allowed(self) -> None:
        # Spec section 5 refuses only a dest inside the backup directory.
        # Same-device warn-and-continue belongs to hermes-move-export, not ship.
        self._install_age()
        self.assertEqual(os.lstat(self.dest).st_dev, os.lstat(self.backup).st_dev)
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)

    def test_secrets_tar_is_never_opened(self) -> None:
        self._install_age()
        module = _load_ship()
        hits: list[str] = []

        def hook(event: str, args: tuple) -> None:
            if event != "open" or not args:
                return
            raw = args[0]
            if isinstance(raw, bytes):
                text = os.fsdecode(raw)
            else:
                text = str(raw)
            if os.path.basename(text) == BLOCKED_NAME:
                hits.append(text)

        sys.addaudithook(hook)
        previous = os.environ.get("PATH")
        os.environ["PATH"] = str(self.bin)
        os.environ["AGE_ARGV_FILE"] = str(self.argv_file)
        try:
            code = module.main(self._args())
            nested = self.backup / "nested"
            nested.mkdir(mode=0o700)
            refuse = module.main(self._args(dest=nested))
            blocked_args = self._args()
            blocked_args[blocked_args.index("--bundle") + 1] = str(self.backup / BLOCKED_NAME)
            blocked_bundle = module.main(blocked_args)
        finally:
            if previous is None:
                os.environ.pop("PATH", None)
            else:
                os.environ["PATH"] = previous
        self.assertEqual(code, 0)
        self.assertNotEqual(refuse, 0)
        self.assertNotEqual(blocked_bundle, 0)
        self.assertEqual(hits, [])

    def test_age_failure_retains_plaintext_and_drops_partial(self) -> None:
        self._install_age()
        proc = self._run(AGE_FAIL="1")
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(proc.returncode, 3)
        self.assertTrue(self.bundle.is_file())
        self.assertEqual(self.bundle.read_bytes(), b"opaque-bundle-bytes")
        self.assertEqual(list(self.dest.iterdir()), [])
        self.assertIn("hermes-move-ship: plaintext retained", proc.stdout)
        self.assertNotIn("hermes-move-ship: pass", proc.stdout)
        self.assertNotIn(self.recipient_value, proc.stdout + proc.stderr)

    def test_sigterm_during_age_keeps_plaintext_and_removes_partial(self) -> None:
        self._install_age()
        proc = subprocess.Popen(
            [sys.executable, "-I", str(SHIP), *self._args()],
            env=self._env(AGE_HOLD="1"),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            cwd=str(self.root),
        )
        deadline = time.time() + 5
        partial = None
        while time.time() < deadline:
            found = list(self.dest.glob("hermes-move-*.tar.age"))
            if found:
                partial = found[0]
                break
            if proc.poll() is not None:
                break
            time.sleep(0.05)
        self.assertIsNotNone(partial, "age did not create a partial ciphertext")
        assert partial is not None
        proc.send_signal(signal.SIGTERM)
        stdout, stderr = proc.communicate(timeout=5)
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(proc.returncode, 3)
        self.assertTrue(self.bundle.is_file())
        self.assertEqual(self.bundle.read_bytes(), b"opaque-bundle-bytes")
        self.assertEqual(list(self.dest.iterdir()), [])
        self.assertFalse(partial.exists())
        self.assertIn("hermes-move-ship: plaintext retained", stdout)
        self.assertNotIn(self.recipient_value, stdout + stderr)

    def test_hostile_recipient_is_not_shelled_or_printed(self) -> None:
        self._install_age()
        nasty = "-dash ; $(touch pwned) `id` mid dle\nembedded"
        self.recipient.write_bytes(nasty.encode() + b"\n")
        os.chmod(self.recipient, 0o600)
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(self._recorded_args()[self._recorded_args().index("-r") + 1], nasty)
        blob = proc.stdout + proc.stderr
        self.assertNotIn(nasty, blob)
        self.assertNotIn("embedded", blob)
        self.assertNotIn("-dash", blob)
        self.assertFalse((self.root / "pwned").exists())
        self.assertFalse((self.dest / "pwned").exists())
        names = " ".join(p.name for p in self.dest.iterdir())
        self.assertNotIn("dash", names)
        self.assertNotIn("embedded", names)

    def test_acceptance_line_has_size_and_sha256_only(self) -> None:
        self._install_age()
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        lines = [line for line in proc.stdout.splitlines() if line]
        self.assertEqual(
            lines[0].split(" ", 3)[0:3],
            ["hermes-move-ship:", "age", "ok"],
        )
        self.assertRegex(lines[0], r"^hermes-move-ship: age ok bytes=\d+ sha256=[0-9a-f]{64}$")
        produced = next(self.dest.iterdir())
        import hashlib

        digest = hashlib.sha256(produced.read_bytes()).hexdigest()
        self.assertIn(f"sha256={digest}", lines[0])
        self.assertIn(f"bytes={produced.stat().st_size}", lines[0])
        self.assertNotIn(str(self.dest), proc.stdout)
        self.assertNotIn(str(self.bundle_dir), proc.stdout)
        self.assertNotIn(self.recipient_value, proc.stdout)


if __name__ == "__main__":
    unittest.main()
