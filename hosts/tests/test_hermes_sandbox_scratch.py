"""The Hermes sandbox gate must fail closed when mktemp cannot create a directory.

A failed ``mktemp -d`` used to be wrapped as ``cd "$(mktemp -d)"``. Bash leaves
the current directory in place for ``cd ""``, so the cleanup trap's path became
the worktree and ``rm -rf`` started at ``.git``. These tests call only the
script's scratch self-test. They do not run the native-build suite.
"""

from __future__ import annotations

import os
import stat
import subprocess
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT = REPO_ROOT / ".github" / "hosts-check" / "tests" / "test_vps_hermes_sandbox.sh"


def _run(fake_repo: Path, tmp: Path) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    env["TMPDIR"] = str(tmp)
    return subprocess.run(
        ["bash", str(SCRIPT), "--scratch-selftest", str(fake_repo)],
        cwd=str(fake_repo),
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


class HermesSandboxScratchTests(unittest.TestCase):
    def setUp(self):
        base = REPO_ROOT.parent / f"tmp-{self.id().split('.')[-1]}"
        # Keep the fixture next to the worktree, never inside it, so a bad
        # cleanup cannot be confused with the checkout under test.
        self.base = base
        if self.base.exists():
            self._remove_tree(self.base)
        self.fake = self.base / "fake-repo"
        self.fake.mkdir(parents=True)
        (self.fake / ".git").write_text("gitdir: sentinel\n", encoding="utf-8")
        (self.fake / "marker").write_text("keep\n", encoding="utf-8")

    def tearDown(self):
        self._remove_tree(self.base)

    def _remove_tree(self, path: Path) -> None:
        if not path.exists() and not path.is_symlink():
            return
        for root, dirs, files in os.walk(path, topdown=False, followlinks=False):
            for name in files:
                target = Path(root) / name
                target.chmod(target.stat().st_mode | stat.S_IWUSR)
                target.unlink()
            for name in dirs:
                target = Path(root) / name
                if target.is_symlink():
                    target.unlink()
                else:
                    target.chmod(target.stat().st_mode | stat.S_IWUSR)
                    target.rmdir()
        path.chmod(path.stat().st_mode | stat.S_IWUSR)
        path.rmdir()

    def _survives(self) -> None:
        self.assertEqual((self.fake / "marker").read_text(encoding="utf-8"), "keep\n")
        self.assertTrue((self.fake / ".git").is_file())

    def test_mktemp_failure_leaves_the_worktree_and_prints_no_path(self):
        readonly = self.base / "readonly-tmp"
        readonly.mkdir()
        readonly.chmod(0o555)
        result = _run(self.fake, readonly)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(str(self.fake), result.stdout)
        self.assertNotIn("ASSIGNED", result.stdout)
        self._survives()
        self.assertFalse(any(self.fake.glob("tmp.*")))

    def test_scratch_inside_the_repo_is_refused_and_only_the_temp_child_is_removed(self):
        result = _run(self.fake, self.fake)
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "")
        self._survives()
        self.assertFalse(any(self.fake.glob("tmp.*")))

    def test_success_is_a_private_directory_outside_the_repo(self):
        tmp = self.base / "writable-tmp"
        tmp.mkdir()
        result = _run(self.fake, tmp)
        self.assertEqual(result.returncode, 0, result.stderr)
        scratch = Path(result.stdout.strip())
        self.assertTrue(scratch.is_dir())
        self.assertFalse(scratch.is_symlink())
        self.assertEqual(stat.S_IMODE(scratch.stat().st_mode), 0o700)
        resolved_tmp = tmp.resolve()
        self.assertTrue(scratch.resolve().is_relative_to(resolved_tmp))
        self.assertFalse(scratch.resolve().is_relative_to(self.fake.resolve()))
        self.assertNotEqual(scratch.resolve(), REPO_ROOT.resolve())
        self._survives()

    def test_script_does_not_arm_cleanup_from_an_unchecked_mktemp(self):
        text = SCRIPT.read_text(encoding="utf-8")
        self.assertNotIn('t=$(cd "$(mktemp -d)" && pwd -P)', text)
        self.assertNotIn("trap 'rm -rf \"$t\"' EXIT", text)
        acquire_at = text.index("t=$(acquire_private_scratch")
        trap_at = text.index("trap cleanup_private_scratch EXIT")
        self.assertLess(acquire_at, trap_at)
        self.assertLess(text.index('= "--scratch-selftest"'), acquire_at)
