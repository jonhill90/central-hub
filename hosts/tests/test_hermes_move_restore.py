"""Offline tests for the c1 nightly-backup restore script and committed pod.

Synthetic SQLite snapshots in a temporary directory only. A passing run copies
the accepted CronJob DB name shapes into a fresh home, unflattens
profiles__<p>__state.db, checks integrity, seeds config.yaml only when absent,
runs the fake hermes commands and prints the acceptance lines.

Mutations this file must catch:
- restore accepts a source path with `..`
- restore copies into a home that already holds state.db
- restore accepts a symlink or an unknown snapshot name
- the committed restore pod mounts the live claim read-write
"""

from __future__ import annotations

import importlib.util
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

sys.dont_write_bytecode = True

REPO_ROOT = Path(__file__).resolve().parents[2]
MOVE_DIR = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/move"
RESTORE = MOVE_DIR / "restore_main.py"
RESTORE_POD = MOVE_DIR / "restore-c1-backup-pod.yaml"
RENDER_RESTORE = MOVE_DIR / "render_restore_pod.py"
VALUES = REPO_ROOT / "hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml"
IPV4 = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
CREDENTIAL_NAMES = ("auth.json", ".env", ".credentials.json", "credentials.json",
                    "secrets.env", "qdrant.env", "secrets.tar", "id_rsa", "id_ed25519", "id_ecdsa")


def _sqlite_bytes(marker: str) -> bytes:
    fd, name = tempfile.mkstemp(suffix=".db")
    os.close(fd)
    path = Path(name)
    try:
        con = sqlite3.connect(path)
        try:
            con.execute("CREATE TABLE items (v TEXT)")
            con.executemany("INSERT INTO items (v) VALUES (?)", [(marker,), ("r1",)])
            con.commit()
        finally:
            con.close()
        return path.read_bytes()
    finally:
        path.unlink()


def _write(path: Path, payload: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    path.write_bytes(payload)
    os.chmod(path, mode)


def _pinned_image() -> str:
    repository = tag = None
    for line in VALUES.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        if stripped.startswith("repository:"):
            repository = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("tag:"):
            tag = stripped.split(":", 1)[1].strip().strip("\"'")
    if not repository or not tag:
        raise AssertionError("values-hardened.yaml has no pinned image")
    return f"{repository}:{tag}"


class RestoreTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="hermes-c1-restore.")
        self.tmp = Path(self._tmp.name).resolve()
        self.home = self.tmp / "home"
        self.home.mkdir(mode=0o700)
        self.seed = self.tmp / "seed" / "config.yaml"
        _write(self.seed, b"terminal:\n  backend: local\n")
        self.bindir = self.tmp / "bin"
        self.bindir.mkdir(mode=0o700)
        self.log = self.tmp / "hermes.log"
        self._write_hermes()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _write_hermes(self, sessions_rc: int = 0, doctor_rc: int = 0) -> None:
        script = self.bindir / "hermes"
        script.write_text(
            "#!/bin/sh\n"
            f'printf "%s\\n" "$*" >> "{self.log}"\n'
            f'if [ "$1" = "sessions" ]; then exit {sessions_rc}; fi\n'
            f'if [ "$1" = "doctor" ]; then test -f .env && test ! -s .env || exit 9; exit {doctor_rc}; fi\n'
            "exit 0\n",
            encoding="utf-8",
        )
        os.chmod(script, 0o700)

    def _stamp(self, name: str, files: dict[str, bytes]) -> Path:
        stamp = self.tmp / "source" / name
        stamp.mkdir(parents=True, mode=0o700)
        for filename, payload in files.items():
            _write(stamp / filename, payload)
        return stamp

    def _valid_files(self) -> dict[str, bytes]:
        return {
            "state.db": _sqlite_bytes("state-marker"),
            "lcm.db": _sqlite_bytes("lcm-marker"),
            "kanban.db": _sqlite_bytes("kanban-marker"),
            "profiles__builder__state.db": _sqlite_bytes("builder-marker"),
            "profiles__ops__state.db": _sqlite_bytes("ops-marker"),
        }

    def _run(self, source: Path | str, home: Path | None = None, seed: Path | None = None):
        env = dict(os.environ)
        env["PATH"] = str(self.bindir) + os.pathsep + env.get("PATH", "")
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        args = [sys.executable, "-I", str(RESTORE),
                "--source", str(source), "--home", str(home or self.home),
                "--seed", str(seed or self.seed)]
        return subprocess.run(args, cwd=REPO_ROOT, env=env, capture_output=True, text=True, check=False)

    def test_restore_copies_unflattens_checks_and_prints_acceptance_lines(self):
        files = self._valid_files()
        stamp = self._stamp("20261222T031500Z", files)
        proc = self._run(stamp)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        lines = proc.stdout.splitlines()
        expected_head = [
            "hermes-c1-restore: stamp 20261222T031500Z",
            "hermes-c1-restore: copied 5 file(s)",
            "hermes-c1-restore: integrity state.db ok",
            "hermes-c1-restore: integrity lcm.db ok",
            "hermes-c1-restore: integrity kanban.db ok",
            "hermes-c1-restore: integrity profiles/builder/state.db ok",
            "hermes-c1-restore: integrity profiles/ops/state.db ok",
            "hermes-c1-restore: config seeded",
            "hermes-c1-restore: sessions exit 0",
            "hermes-c1-restore: doctor exit 0",
        ]
        self.assertEqual(lines[:-2], expected_head)
        self.assertRegex(lines[-2], r"^hermes-c1-restore: restore_rto_seconds=\d+$")
        self.assertEqual(lines[-1], "hermes-c1-restore: pass")
        for needle in (str(self.tmp), "state-marker", "lcm-marker", "builder-marker"):
            self.assertNotIn(needle, proc.stdout)
            self.assertNotIn(needle, proc.stderr)
        for rel, payload in (
            ("state.db", files["state.db"]),
            ("lcm.db", files["lcm.db"]),
            ("kanban.db", files["kanban.db"]),
            ("profiles/builder/state.db", files["profiles__builder__state.db"]),
            ("profiles/ops/state.db", files["profiles__ops__state.db"]),
        ):
            target = self.home / rel
            self.assertTrue(target.is_file(), rel)
            self.assertEqual(target.read_bytes(), payload)
            self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE((self.home / "profiles").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.home / "profiles/builder").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((self.home / "config.yaml").stat().st_mode), 0o600)
        self.assertEqual((self.home / "config.yaml").read_bytes(), self.seed.read_bytes())
        self.assertEqual(self.log.read_text(encoding="utf-8").splitlines(), ["sessions list", "doctor"])

    def test_config_is_seeded_only_when_absent(self):
        existing = b"existing: true\n"
        _write(self.home / "config.yaml", existing)
        stamp = self._stamp("20261222T031500Z", {"state.db": _sqlite_bytes("m")})
        proc = self._run(stamp)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("hermes-c1-restore: config present", proc.stdout.splitlines())
        self.assertNotIn("hermes-c1-restore: config seeded", proc.stdout.splitlines())
        self.assertEqual((self.home / "config.yaml").read_bytes(), existing)

    def test_refuses_a_source_path_with_dotdot(self):
        stamp = self._stamp("20261222T031500Z", {"state.db": _sqlite_bytes("m")})
        weird = f"{stamp}/../{stamp.name}"
        proc = self._run(weird)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail source", proc.stderr)
        self.assertNotIn("hermes-c1-restore: pass", proc.stdout)
        self.assertFalse((self.home / "state.db").exists())

    def test_refuses_symlink_and_unknown_names(self):
        outside = self.tmp / "outside.db"
        _write(outside, _sqlite_bytes("outside"))
        cases = {
            "symlink": {"state.db": None},
            "config.yaml": {"config.yaml": b"secret: no\n"},
            "auth.json": {"auth.json": b"{}"},
            "secrets.tar": {"secrets.tar": b"sealed"},
            "dotdot-profile": {"profiles__..__state.db": _sqlite_bytes("x")},
            "profile-lcm": {"profiles__builder__lcm.db": _sqlite_bytes("x")},
        }
        for label, entries in cases.items():
            with self.subTest(case=label):
                stamp = self.tmp / f"source-{label}"
                stamp.mkdir(mode=0o700)
                home = self.tmp / f"home-{label}"
                home.mkdir(mode=0o700)
                for name, payload in entries.items():
                    if payload is None:
                        os.symlink(outside, stamp / name)
                    else:
                        _write(stamp / name, payload)
                proc = self._run(stamp, home=home)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("fail member", proc.stderr)
                self.assertNotIn("hermes-c1-restore: pass", proc.stdout)
                self.assertEqual(list(home.iterdir()), [])

    def test_refuses_a_symlinked_profile_directory_in_the_target(self):
        outside = self.tmp / "outside-dir"
        outside.mkdir(mode=0o700)
        os.symlink(outside, self.home / "profiles")
        stamp = self._stamp("20261222T031500Z", {"profiles__builder__state.db": _sqlite_bytes("m")})
        proc = self._run(stamp)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail dest", proc.stderr)
        self.assertEqual(list(outside.iterdir()), [])

    def test_refuses_a_corrupt_database(self):
        stamp = self._stamp("20261222T031500Z", {
            "state.db": _sqlite_bytes("good"),
            "lcm.db": b"this is not a sqlite database",
        })
        proc = self._run(stamp)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail integrity", proc.stderr)
        self.assertNotIn("hermes-c1-restore: pass", proc.stdout)
        self.assertNotIn("hermes-c1-restore: restore_rto_seconds", proc.stdout)

    def test_refuses_an_existing_state_db_without_touching_it(self):
        original = b"ORIGINAL-STATE-DB"
        _write(self.home / "state.db", original)
        files = self._valid_files()
        stamp = self._stamp("20261222T031500Z", files)
        proc = self._run(stamp)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail dest", proc.stderr)
        self.assertEqual((self.home / "state.db").read_bytes(), original)
        self.assertFalse((self.home / "lcm.db").exists())
        self.assertFalse((self.home / "profiles").exists())
        self.assertNotIn("hermes-c1-restore: pass", proc.stdout)

    def test_hermes_command_failures_stop_before_pass(self):
        stamp = self._stamp("20261222T031500Z", {"state.db": _sqlite_bytes("m")})
        for label, kwargs, code in (
            ("sessions", {"sessions_rc": 1}, "fail sessions"),
            ("doctor", {"doctor_rc": 1}, "fail doctor"),
        ):
            with self.subTest(case=label):
                home = self.tmp / f"home-{label}"
                home.mkdir(mode=0o700)
                self._write_hermes(**kwargs)
                proc = self._run(stamp, home=home)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn(code, proc.stderr)
                self.assertNotIn("hermes-c1-restore: pass", proc.stdout)
                self.assertNotIn("hermes-c1-restore: restore_rto_seconds", proc.stdout)

    def test_missing_seed_with_no_config_fails(self):
        stamp = self._stamp("20261222T031500Z", {"state.db": _sqlite_bytes("m")})
        missing = self.tmp / "missing-seed" / "config.yaml"
        proc = self._run(stamp, seed=missing)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail seed", proc.stderr)
        self.assertNotIn("hermes-c1-restore: pass", proc.stdout)

    def test_restore_script_uses_stdlib_only(self):
        text = RESTORE.read_text(encoding="utf-8")
        for banned in ("import requests", "import yaml", "http://", "urllib.request"):
            self.assertNotIn(banned, text)


class RestoreManifestTests(unittest.TestCase):
    def setUp(self) -> None:
        self.text = RESTORE_POD.read_text(encoding="utf-8")
        self.docs = [doc for doc in yaml.safe_load_all(self.text) if doc]
        self.by_kind = {doc["kind"]: doc for doc in self.docs}

    def test_manifest_documents_and_names(self):
        self.assertEqual(len(self.docs), 3)
        self.assertEqual(set(self.by_kind), {"PersistentVolumeClaim", "ConfigMap", "Pod"})
        pvc = self.by_kind["PersistentVolumeClaim"]
        self.assertEqual(pvc["metadata"], {"name": "hermes-agent-restore", "namespace": "hermes-agent"})
        self.assertEqual(pvc["spec"]["accessModes"], ["ReadWriteOnce"])
        self.assertEqual(pvc["spec"]["storageClassName"], "local-path")
        self.assertEqual(pvc["spec"]["resources"]["requests"]["storage"], "10Gi")
        cm = self.by_kind["ConfigMap"]
        self.assertEqual(cm["metadata"]["name"], "hermes-restore")
        self.assertEqual(cm["metadata"]["namespace"], "hermes-agent")
        self.assertEqual(set(cm["data"]), {"restore_main.py"})
        self.assertEqual(cm["data"]["restore_main.py"].encode("utf-8"), RESTORE.read_bytes())

    def test_pod_is_pss_restricted_co_scheduled_and_has_25m_request(self):
        pod = self.by_kind["Pod"]
        self.assertEqual(pod["metadata"]["name"], "hermes-restore-drill")
        self.assertEqual(pod["metadata"]["namespace"], "hermes-agent")
        spec = pod["spec"]
        self.assertEqual(spec["restartPolicy"], "Never")
        self.assertIs(spec["automountServiceAccountToken"], False)
        self.assertEqual(spec["activeDeadlineSeconds"], 3600)
        affinity = spec["affinity"]["podAffinity"]["requiredDuringSchedulingIgnoredDuringExecution"]
        self.assertEqual(len(affinity), 1)
        self.assertEqual(affinity[0]["topologyKey"], "kubernetes.io/hostname")
        self.assertEqual(affinity[0]["labelSelector"]["matchLabels"], {
            "app.kubernetes.io/name": "hermes-agent",
            "app.kubernetes.io/instance": "hermes-agent",
        })
        psc = spec["securityContext"]
        self.assertIs(psc["runAsNonRoot"], True)
        self.assertEqual(psc["runAsUser"], 10000)
        self.assertEqual(psc["runAsGroup"], 10000)
        self.assertEqual(psc["fsGroup"], 10000)
        self.assertEqual(psc["seccompProfile"]["type"], "RuntimeDefault")
        self.assertEqual(len(spec["containers"]), 1)
        main = spec["containers"][0]
        self.assertEqual(main["name"], "restore")
        self.assertEqual(main["image"], _pinned_image())
        self.assertEqual(main["command"], ["sleep", "1800"])
        sc = main["securityContext"]
        self.assertIs(sc["allowPrivilegeEscalation"], False)
        self.assertIs(sc["readOnlyRootFilesystem"], True)
        self.assertEqual(sc["capabilities"]["drop"], ["ALL"])
        self.assertEqual(main["resources"], {
            "requests": {"cpu": "25m", "memory": "512Mi"},
            "limits": {"cpu": "1", "memory": "1Gi"},
        })
        mounts = {mount["name"]: mount for mount in main["volumeMounts"]}
        self.assertEqual(mounts["source"]["mountPath"], "/opt/source")
        self.assertEqual(mounts["source"]["subPath"], "hermes-home")
        self.assertIs(mounts["source"]["readOnly"], True)
        self.assertEqual(mounts["data"]["mountPath"], "/opt/data")
        self.assertEqual(mounts["data"]["subPath"], "hermes-home")
        self.assertFalse(mounts["data"].get("readOnly"))
        self.assertIs(mounts["seed"]["readOnly"], True)
        self.assertIs(mounts["move"]["readOnly"], True)
        self.assertEqual(mounts["tmp"]["mountPath"], "/tmp")
        vols = {vol["name"]: vol for vol in spec["volumes"]}
        self.assertEqual(vols["source"]["persistentVolumeClaim"]["claimName"], "hermes-agent")
        self.assertEqual(vols["data"]["persistentVolumeClaim"]["claimName"], "hermes-agent-restore")
        self.assertEqual(vols["seed"]["configMap"]["name"], "hermes-agent-config")
        self.assertEqual(vols["move"]["configMap"]["name"], "hermes-restore")
        self.assertEqual(vols["tmp"]["emptyDir"], {"medium": "Memory", "sizeLimit": "64Mi"})
        self.assertEqual(main.get("envFrom"), [{"secretRef": {"name": "hermes-agent-env"}}])
        self.assertNotIn("env", main)

    def test_manifest_carries_no_secret_values_or_private_address(self):
        import ast

        docs = [doc for doc in yaml.safe_load_all(self.text) if doc]
        cm = next(doc for doc in docs if doc["kind"] == "ConfigMap")
        script_text = cm["data"]["restore_main.py"]
        tree = ast.parse(script_text)
        helpers = [
            n for n in tree.body
            if isinstance(n, ast.FunctionDef) and n.name == "_doctor_with_temp_env"
        ]
        self.assertEqual(len(helpers), 1)
        fn = helpers[0]
        script_lines = script_text.splitlines(keepends=True)
        helper_block = "".join(script_lines[fn.lineno - 1:fn.end_lineno])
        indented_helper = "".join("    " + line if line != "\n" else line for line in helper_block.splitlines(keepends=True))
        # Strip only the single indented _doctor_with_temp_env body from raw manifest text so
        # YAML comments, ConfigMap metadata, PVC specs, Pod specs, and all other script lines stay scanned.
        self.assertEqual(self.text.count(indented_helper), 1)
        scanned = self.text.replace(indented_helper, "", 1)
        for name in CREDENTIAL_NAMES:
            self.assertNotIn(name, scanned)
        self.assertIn('env_path = home / ".env"', helper_block)
        self.assertIsNone(IPV4.search(self.text))
        self.assertNotIn("http://", self.text)
        self.assertNotIn("hostPath:", self.text)
        self.assertNotIn("privileged:", self.text)
        self.assertNotIn("hostNetwork:", self.text)
        self.assertNotIn("kind: Secret", self.text)

    def test_mutation_source_mount_read_write_fails_the_invariant(self):
        docs = [doc for doc in yaml.safe_load_all(self.text) if doc]
        pod = next(doc for doc in docs if doc["kind"] == "Pod")
        mounts = {mount["name"]: mount for mount in pod["spec"]["containers"][0]["volumeMounts"]}
        self.assertIs(mounts["source"].get("readOnly"), True)
        mounts["source"].pop("readOnly", None)
        self.assertIsNot(mounts["source"].get("readOnly"), True)


class RestoreRendererTests(unittest.TestCase):
    def _run(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", str(RENDER_RESTORE), *args],
            cwd=REPO_ROOT, capture_output=True, text=True, check=False,
        )

    def test_default_output_is_byte_identical_to_the_committed_pod(self):
        proc = self._run()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        self.assertEqual(proc.stdout, RESTORE_POD.read_text(encoding="utf-8"))

    def test_custom_source_claim_renders_and_stays_read_only(self):
        proc = self._run("--source-claim", "hermes-agent-live")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        docs = [doc for doc in yaml.safe_load_all(proc.stdout) if doc]
        self.assertEqual([doc["kind"] for doc in docs],
                         ["PersistentVolumeClaim", "ConfigMap", "Pod"])
        pod = docs[2]
        main = pod["spec"]["containers"][0]
        mounts = {mount["name"]: mount for mount in main["volumeMounts"]}
        vols = {vol["name"]: vol for vol in pod["spec"]["volumes"]}
        self.assertEqual(vols["source"]["persistentVolumeClaim"]["claimName"], "hermes-agent-live")
        self.assertEqual(vols["data"]["persistentVolumeClaim"]["claimName"], "hermes-agent-restore")
        self.assertIs(mounts["source"]["readOnly"], True)
        self.assertEqual(mounts["source"]["mountPath"], "/opt/source")
        self.assertEqual(mounts["source"]["subPath"], "hermes-home")
        self.assertFalse(mounts["data"].get("readOnly"))
        self.assertEqual(main["image"], _pinned_image())
        self.assertIsNone(IPV4.search(proc.stdout))

    def test_invalid_source_claim_is_refused(self):
        for bad in ("../hermes-agent-live", "Hermes-Live", "hermes_agent", ""):
            with self.subTest(claim=bad):
                proc = self._run("--source-claim", bad)
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(proc.stdout, "")


class RestoreModuleTests(unittest.TestCase):
    def test_classify_maps_only_the_four_cronjob_shapes(self):
        spec = importlib.util.spec_from_file_location("hermes_c1_restore_classify", RESTORE)
        self.assertIsNotNone(spec)
        assert spec and spec.loader
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        self.assertEqual(module.classify("state.db"), "state.db")
        self.assertEqual(module.classify("lcm.db"), "lcm.db")
        self.assertEqual(module.classify("kanban.db"), "kanban.db")
        self.assertEqual(module.classify("profiles__builder__state.db"), "profiles/builder/state.db")
        for bad in ("config.yaml", "profiles__builder__lcm.db", "profiles__..__state.db",
                    "/state.db", "../state.db", "profiles/a/state.db", "profiles____state.db",
                    "profiles__a__state.db.bak", "auth.json", "secrets.tar"):
            with self.subTest(name=bad):
                self.assertIsNone(module.classify(bad))

    def test_doctor_with_temp_env_creates_0600_marker_and_removes_it(self):
        from unittest import mock

        spec = importlib.util.spec_from_file_location("hermes_c1_restore_env", RESTORE)
        self.assertIsNotNone(spec)
        assert spec and spec.loader
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        with tempfile.TemporaryDirectory() as raw:
            home = Path(raw).resolve()
            seen = {}

            def fake_cmd(argv, h):
                env_p = h / ".env"
                st = os.lstat(env_p)
                seen["mode"] = st.st_mode & 0o777
                seen["size"] = st.st_size
                return 0, "", ""

            with mock.patch.object(mod, "_command_capture", fake_cmd):
                self.assertEqual(mod._doctor_with_temp_env(home), (0, "", ""))
            self.assertEqual(seen, {"mode": 0o600, "size": 0})
            self.assertFalse((home / ".env").exists())

            # Collision: existing regular file preserved and refused.
            (home / ".env").write_text("keep")
            with self.assertRaises(mod.RestoreFail):
                mod._doctor_with_temp_env(home)
            self.assertEqual((home / ".env").read_text(), "keep")
            (home / ".env").unlink()

            # Symlink collision refused.
            target = home / "target"
            target.write_text("safe")
            (home / ".env").symlink_to(target)
            with self.assertRaises(mod.RestoreFail):
                mod._doctor_with_temp_env(home)
            self.assertTrue((home / ".env").is_symlink())
            self.assertEqual(target.read_text(), "safe")
            (home / ".env").unlink()

            # os.close() failure still unlinks the marker and raises RestoreFail.
            with mock.patch.object(mod.os, "close", side_effect=OSError("close")), \
                 mock.patch.object(mod, "_command_capture", return_value=(0, "", "")):
                with self.assertRaises(mod.RestoreFail):
                    mod._doctor_with_temp_env(home)
            self.assertFalse((home / ".env").exists())

            # os.unlink() failure fails closed.
            with mock.patch.object(mod.os, "unlink", side_effect=OSError("unlink")), \
                 mock.patch.object(mod, "_command_capture", return_value=(0, "", "")):
                with self.assertRaises(mod.RestoreFail):
                    mod._doctor_with_temp_env(home)
            if (home / ".env").exists():
                (home / ".env").unlink()

    def test_doctor_evaluation_accepts_optional_advisories_and_fails_closed(self):
        spec = importlib.util.spec_from_file_location("hermes_c1_restore_doctor_eval", RESTORE)
        self.assertIsNotNone(spec)
        assert spec and spec.loader
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        with tempfile.TemporaryDirectory() as raw:
            home = Path(raw).resolve()
            (home / "state.db").write_bytes(_sqlite_bytes("restore-eval"))
            advisory_stdout = (
                "│                 🩺 Hermes Doctor                        │\n"
                "◆ Configuration Files\n"
                "  ✓ ~/./.env file exists\n"
                "  ✓ API key or custom endpoint configured (for provider 'openrouter')\n"
                "  ✓ ~/./config.yaml exists\n"
                "  ⚠ Config version outdated (v0 → v59) (new settings available)\n"
                "◆ Directory Structure\n"
                "  ✓ ~/./state.db exists (2 sessions)\n"
                "◆ API Connectivity\n"
                "  ✓ OpenRouter API\n"
                "◆ Tool Availability\n"
                "  ⚠ discord (missing DISCORD_BOT_TOKEN)\n"
                "  ⚠ image_gen (image generation unavailable)\n"
                "  ⚠ x_search (missing XAI_API_KEY)\n"
                "◆ Memory Provider\n"
                "  ✓ Built-in memory active (no external provider configured — this is fine)\n"
                "────────────────────────────────────────────────────────────\n"
                "  Found 2 issue(s) to address:\n"
                "\n"
                "  1. Run 'hermes doctor --fix' or 'hermes setup' to migrate config\n"
                "  2. Run 'hermes setup' to configure missing API keys for full tool access\n"
                "\n"
                "  Tip: run 'hermes doctor --fix' to auto-fix what's possible.\n"
            )
            self.assertEqual(mod._evaluate_doctor(0, "", "", home), 0)
            self.assertEqual(mod._evaluate_doctor(1, advisory_stdout, "", home), 2)

            fail_cases = {
                "empty_output": (1, "", ""),
                "rc_2": (2, advisory_stdout, ""),
                "rc_127": (127, "", ""),
                "rc_124_timeout": (124, "", ""),
                "unknown_cross": (1, advisory_stdout.replace("✓ OpenRouter API", "✗ OpenRouter API (invalid API key)"), ""),
                "traceback": (1, advisory_stdout, "Traceback (most recent call last):\nOSError: fail\n"),
                "core_missing_api_key": (1, advisory_stdout.replace(
                    "Run 'hermes setup' to configure missing API keys for full tool access",
                    "Run 'hermes setup' to configure API keys",
                ), ""),
                "missing_state_db_ok": (1, advisory_stdout.replace("  ✓ ~/./state.db exists (2 sessions)\n", ""), ""),
                "openrouter_missing": (1, advisory_stdout.replace("  ✓ OpenRouter API\n", ""), ""),
                "missing_memory_ok": (1, advisory_stdout.replace(
                    "  ✓ Built-in memory active (no external provider configured — this is fine)\n", ""
                ), ""),
                "summary_count_mismatch": (1, advisory_stdout.replace("Found 2 issue(s)", "Found 1 issue(s)"), ""),
                "rc0_with_cross": (0, "  ✗ Broken provider\n", ""),
                "rc0_with_traceback": (0, "", "Traceback (most recent call last):\nRuntimeError: boom\n"),
                "rc0_with_core_warn_stderr": (0, "", "  ⚠ state.db write-health probe could not run\n"),
                "rc0_with_summary_issues": (0, advisory_stdout, ""),
                "alt_provider_openrouter_warn": (1, advisory_stdout.replace(
                    "API key or custom endpoint configured (for provider 'openrouter')",
                    "API key or custom endpoint configured (for provider 'google-ai-ultra')",
                ).replace(
                    "  ✓ OpenRouter API",
                    "  ⚠ OpenRouter API (not configured)",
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
            for label, (rc, out, err) in fail_cases.items():
                with self.subTest(case=label):
                    with self.assertRaises(mod.RestoreFail) as ctx:
                        mod._evaluate_doctor(rc, out, err, home)
                    self.assertEqual(ctx.exception.code, "doctor")

    def test_restore_cli_passes_with_optional_doctor_advisories_without_echoing_raw_output(self):
        with tempfile.TemporaryDirectory() as raw:
            root = Path(raw).resolve()
            home = root / "home"
            home.mkdir(mode=0o700)
            seed = root / "seed" / "config.yaml"
            _write(seed, b"model:\n  provider: openrouter\nterminal:\n  backend: local\n")
            stamp = root / "source" / "20261222T031501Z"
            stamp.mkdir(parents=True, mode=0o700)
            _write(stamp / "state.db", _sqlite_bytes("restore-advisory"))
            bindir = root / "bin"
            bindir.mkdir(mode=0o700)
            script = bindir / "hermes"
            script.write_text(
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
                "◆ Memory Provider\n"
                "  ✓ Built-in memory active (no external provider configured)\n"
                "  Found 2 issue(s) to address:\n"
                "  1. Run 'hermes doctor --fix' or 'hermes setup' to migrate config\n"
                "  2. Run 'hermes setup' to configure missing API keys for full tool access\n"
                "EOF\n"
                '  printf "%s\\n" "RESTORE-RAW-STDERR-MARKER" >&2\n'
                "  exit 1\n"
                "fi\n"
                "exit 0\n",
                encoding="utf-8",
            )
            os.chmod(script, 0o700)
            env = dict(os.environ)
            env["PATH"] = str(bindir) + os.pathsep + env.get("PATH", "")
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            proc = subprocess.run(
                [sys.executable, "-I", str(RESTORE), "--source", str(stamp), "--home", str(home), "--seed", str(seed)],
                cwd=REPO_ROOT, env=env, capture_output=True, text=True, check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            lines = proc.stdout.splitlines()
            self.assertIn("hermes-c1-restore: doctor ok (rc=1, advisories=2)", lines)
            self.assertNotIn("hermes-c1-restore: doctor exit 0", lines)
            self.assertIn("hermes-c1-restore: pass", lines)
            for leaked in ("DISCORD_BOT_TOKEN", "XAI_API_KEY", "RESTORE-RAW-STDERR-MARKER", "Hermes Doctor"):
                self.assertNotIn(leaked, proc.stdout)
                self.assertNotIn(leaked, proc.stderr)


if __name__ == "__main__":
    unittest.main()
