"""Offline tests for the Hermes move target rewrite.

Synthetic extracted homes are copied from the real Git profile configs into a
temporary root. The rewrite must make every config safe to boot in the pod
without touching the repository, any SOUL.md, the guard script, or the hook
command. PyYAML is expected in the interpreter that runs this file (the pod
image has it and the gate puts graphify's venv first on PATH).
"""

from __future__ import annotations

import hashlib
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import yaml

sys.dont_write_bytecode = True

REPO_ROOT = Path(__file__).resolve().parents[2]
PROFILES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes" / "profiles"
GUARD_SOURCE = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "central_hub_guard.sh"
MOVE_DIR = REPO_ROOT / "hosts" / "kubernetes" / "home" / "c1" / "apps" / "hermes-agent" / "move"
REWRITE = MOVE_DIR / "rewrite.py"
IMPORT = MOVE_DIR / "import_main.py"
C1_YAML = MOVE_DIR / "import-pod-c1-drill.yaml"
GKE_YAML = MOVE_DIR / "import-pod-gke-drill.yaml"
GUARD_REL = Path("hooks") / "central_hub_guard.sh"
SOUL_UNCHANGED = "hermes-move-import: soul unchanged"


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _load_rewrite():
    spec = importlib.util.spec_from_file_location("hermes_move_rewrite", REWRITE)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {REWRITE}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _profile_names() -> list[str]:
    return sorted(
        path.name
        for path in PROFILES_DIR.iterdir()
        if path.is_dir() and (path / "config.yaml").is_file()
    )


def _write(path: Path, payload: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    path.write_bytes(payload)
    os.chmod(path, mode)


def _snapshot(root: Path) -> dict[str, tuple[str, int, int]]:
    state: dict[str, tuple[str, int, int]] = {}
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        dirnames.sort()
        for filename in sorted(filenames):
            path = Path(dirpath) / filename
            st = os.lstat(path)
            state[str(path.relative_to(root))] = (
                _sha256(path),
                st.st_mtime_ns,
                st.st_mode,
            )
    return state


def _iter_dicts(value: object):
    if isinstance(value, dict):
        yield value
        for item in value.values():
            yield from _iter_dicts(item)
    elif isinstance(value, list):
        for item in value:
            yield from _iter_dicts(item)


def _has_omniroute_provider(value: object) -> bool:
    return any(item.get("provider") == "omni" + "route" for item in _iter_dicts(value))


def _repointed(entry: dict) -> dict:
    """Expected direct-OpenRouter form of an OmniRoute entry."""
    result = dict(entry)
    result["provider"] = "openrouter"
    for key in ("model", "default"):
        value = result.get(key)
        if isinstance(value, str) and value.startswith("openrouter/"):
            result[key] = value[len("openrouter/"):]
            break
    return result


def _repo_hashes() -> dict[Path, str]:
    paths = [GUARD_SOURCE]
    for name in _profile_names():
        folder = PROFILES_DIR / name
        for item in ("config.yaml", "SOUL.md", "mem0.json", "distribution.yaml"):
            candidate = folder / item
            if candidate.is_file():
                paths.append(candidate)
    return {path: _sha256(path) for path in paths}


class RewriteFixture(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory(prefix="hermes-move-rewrite.")
        self.tmp = Path(self._tmp.name)
        self.root = self.tmp / "home"
        self.root.mkdir(mode=0o700)
        self.repo_before = _repo_hashes()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def build_home(self, profiles: list[str] | None = None, *, default: bool = True,
                   guard: bool = True) -> None:
        selected = _profile_names() if profiles is None else profiles
        if guard:
            _write(self.root / GUARD_REL, GUARD_SOURCE.read_bytes(), 0o700)
        for name in selected:
            src = PROFILES_DIR / name
            if name == "default":
                if not default:
                    continue
                dest = self.root
            else:
                dest = self.root / "profiles" / name
            dest.mkdir(parents=True, exist_ok=True, mode=0o700)
            _write(dest / "config.yaml", (src / "config.yaml").read_bytes(), 0o600)
            soul = src / "SOUL.md"
            if soul.is_file():
                _write(dest / "SOUL.md", soul.read_bytes(), 0o600)
            mem0 = src / "mem0.json"
            if mem0.is_file():
                _write(dest / "mem0.json", mem0.read_bytes(), 0o600)
            distribution = src / "distribution.yaml"
            if distribution.is_file():
                _write(dest / "distribution.yaml", distribution.read_bytes(), 0o600)

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", str(REWRITE), *args],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )

    def rewrite_smoke(self) -> subprocess.CompletedProcess[str]:
        return self.run_cli("--role", "smoke", "--root", str(self.root))

    def config_paths(self) -> list[Path]:
        found = []
        if (self.root / "config.yaml").is_file():
            found.append(self.root / "config.yaml")
        profiles = self.root / "profiles"
        if profiles.is_dir():
            found.extend(sorted(p / "config.yaml" for p in profiles.iterdir() if (p / "config.yaml").is_file()))
        return found

    def assert_repo_unchanged(self) -> None:
        after = _repo_hashes()
        self.assertEqual(after, self.repo_before)

    def assert_no_forbidden_text(self) -> None:
        for config in self.config_paths():
            raw = config.read_bytes()
            self.assertNotIn(b"omniroute-llm", raw, str(config))
            self.assertNotIn(b"hermes-qdrant", raw, str(config))
        for live in self.root.rglob("mem0.json"):
            if live.is_file():
                raw = live.read_bytes()
                self.assertNotIn(b"omniroute-llm", raw, str(live))
                self.assertNotIn(b"hermes-qdrant", raw, str(live))
                self.fail("a live mem0.json survived the rewrite")

    def assert_no_paths_printed(self, proc: subprocess.CompletedProcess[str]) -> None:
        text = proc.stdout + proc.stderr
        for needle in (str(self.root), str(REPO_ROOT), "config.yaml", "mem0.json", "SOUL.md"):
            self.assertNotIn(needle, text)


class DefaultProfileRewriteTests(RewriteFixture):
    def test_smoke_rewrites_default_copy_and_leaves_repo_and_soul_unchanged(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=True)
        guard_before = (self.root / GUARD_REL).read_bytes()
        soul_path = self.root / "SOUL.md"
        soul_before = _sha256(soul_path)
        config_before = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        proc = self.rewrite_smoke()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout.splitlines(), [
            "hermes-move-import: rewrite role=smoke terminal.backend=local dispatch=false",
            f"{SOUL_UNCHANGED} 1",
        ])
        self.assert_no_paths_printed(proc)
        self.assert_repo_unchanged()
        self.assertEqual(_sha256(soul_path), soul_before)
        self.assertEqual((self.root / GUARD_REL).read_bytes(), guard_before)

        doc = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(doc["terminal"]["backend"], "local")
        self.assertEqual(doc["terminal"]["cwd"], "/tmp")
        self.assertIs(doc["plugins"]["entries"]["bubblewrap"]["enabled"], False)
        self.assertEqual(
            doc["plugins"]["entries"]["bubblewrap"]["settings"]["home_default_deny"], "all"
        )
        self.assertEqual(doc["memory"]["provider"], "")
        self.assertEqual(doc["model"], config_before["model"])
        self.assertNotIn("vision", doc.get("auxiliary") or {})
        self.assertNotIn("omniroute", doc.get("providers") or {})
        self.assertNotIn(
            "omniroute",
            [item.get("provider") for item in (doc.get("fallback_model") or []) if isinstance(item, dict)],
        )
        self.assertNotIn(
            "omniroute",
            [item.get("provider") for item in (doc.get("auxiliary") or {}).values() if isinstance(item, dict)],
        )
        self.assertNotIn("omniroute", (self.root / "config.yaml").read_text(encoding="utf-8"))
        bot_forge = ((doc.get("plugins") or {}).get("entries") or {}).get("bot-forge") or {}
        self.assertEqual(
            (bot_forge.get("settings") or {}).get("fallback_model"),
            {"provider": "openrouter", "default": "deepseek/deepseek-v4.1-flash-1214"},
        )
        self.assertIs(doc["kanban"]["dispatch_in_gateway"], False)
        self.assertEqual(doc["hooks"], config_before["hooks"])
        self.assertEqual(
            doc["hooks"]["pre_tool_call"][0]["command"],
            "/opt/data/hooks/central_hub_guard.sh",
        )
        self.assertTrue((self.root / "mem0.json.carried").is_file())
        self.assertFalse((self.root / "mem0.json").exists())
        self.assert_no_forbidden_text()

    def test_drill_role_also_disables_dispatch_and_sets_local_backend(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        proc = self.run_cli("--role", "drill", "--root", str(self.root))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), [
            "hermes-move-import: rewrite role=drill terminal.backend=local dispatch=false",
            f"{SOUL_UNCHANGED} 1",
        ])
        doc = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(doc["terminal"]["backend"], "local")
        self.assertIs(doc["kanban"]["dispatch_in_gateway"], False)

    def test_cutover_role_sets_dispatch_true(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        proc = self.run_cli("--role", "cutover", "--root", str(self.root))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), [
            "hermes-move-import: rewrite role=cutover terminal.backend=local dispatch=true",
            f"{SOUL_UNCHANGED} 1",
        ])
        doc = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(doc["terminal"]["backend"], "local")
        self.assertIs(doc["kanban"]["dispatch_in_gateway"], True)

    def test_second_run_changes_nothing(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=True)
        first = self.rewrite_smoke()
        self.assertEqual(first.returncode, 0, first.stderr)
        before = _snapshot(self.root)
        second = self.rewrite_smoke()
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertEqual(second.stdout, first.stdout)
        self.assertEqual(_snapshot(self.root), before)

    def test_vps_role_is_a_no_rewrite_noop(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=True)
        before = _snapshot(self.root)
        proc = self.run_cli("--role", "vps", "--root", str(self.root))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, "")
        self.assertEqual(proc.stdout, "")
        self.assertEqual(_snapshot(self.root), before)

    def test_missing_role_refuses_and_writes_nothing(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=True)
        before = _snapshot(self.root)
        proc = self.run_cli("--root", str(self.root))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail args", proc.stderr)
        self.assertEqual(proc.stdout, "")
        self.assertEqual(_snapshot(self.root), before)

    def test_mutation_bubblewrap_backend_fails_assert_cluster_safe(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        self.assertEqual(self.rewrite_smoke().returncode, 0)
        rewrite = _load_rewrite()
        rewrite.assert_cluster_safe(self.root)
        doc = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        doc["terminal"]["backend"] = "bubblewrap"
        (self.root / "config.yaml").write_text(
            yaml.safe_dump(doc, sort_keys=False), encoding="utf-8"
        )
        with self.assertRaises(Exception):
            rewrite.assert_cluster_safe(self.root)

    def test_mutations_memory_provider_and_host_string_fail_assert_cluster_safe(self) -> None:
        for label, mutate in (
            ("memory", lambda doc: doc["memory"].__setitem__("provider", "mem0")),
            ("string", lambda doc: doc.setdefault("notes", []).append("http://hermes-qdrant:6333")),
        ):
            with self.subTest(label=label):
                root = self.tmp / f"mutation-{label}"
                root.mkdir(mode=0o700)
                src = PROFILES_DIR / "default" / "config.yaml"
                _write(root / "config.yaml", src.read_bytes(), 0o600)
                original_root = self.root
                self.root = root
                try:
                    self.assertEqual(self.rewrite_smoke().returncode, 0)
                    rewrite = _load_rewrite()
                    rewrite.assert_cluster_safe(root)
                    doc = yaml.safe_load((root / "config.yaml").read_text(encoding="utf-8"))
                    mutate(doc)
                    (root / "config.yaml").write_text(
                        yaml.safe_dump(doc, sort_keys=False), encoding="utf-8"
                    )
                    with self.assertRaises(Exception):
                        rewrite.assert_cluster_safe(root)
                finally:
                    self.root = original_root

    def test_root_under_hosts_vps_apps_refuses_and_writes_nothing(self) -> None:
        target = PROFILES_DIR
        before = {path: _sha256(path) for path in target.rglob("*") if path.is_file()}
        before_names = sorted(str(path) for path in target.rglob("*"))
        proc = self.run_cli("--role", "smoke", "--root", str(target))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail root", proc.stderr)
        self.assertEqual(proc.stdout, "")
        after = {path: _sha256(path) for path in target.rglob("*") if path.is_file()}
        after_names = sorted(str(path) for path in target.rglob("*"))
        self.assertEqual(after, before)
        self.assertEqual(after_names, before_names)
        self.assertIn(b"hermes-qdrant", (target / "default" / "config.yaml").read_bytes())
        self.assertTrue((target / "default" / "mem0.json").is_file())
        self.assertFalse((target / "default" / "mem0.json.carried").exists())


class EveryProfileRewriteTests(RewriteFixture):
    def test_smoke_rewrites_every_profile_config_in_the_repo(self) -> None:
        names = _profile_names()
        self.assertIn("default", names)
        self.assertGreaterEqual(len(names), 7)
        self.build_home(profiles=names, default=True, guard=True)
        guard_before = (self.root / GUARD_REL).read_bytes()
        soul_hashes = {
            str(path.relative_to(self.root)): _sha256(path)
            for path in self.root.rglob("SOUL.md")
        }
        originals = {
            config: yaml.safe_load(config.read_text(encoding="utf-8"))
            for config in self.config_paths()
        }
        dispatch_expected = False
        proc = self.rewrite_smoke()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertEqual(proc.stdout.splitlines(), [
            "hermes-move-import: rewrite role=smoke terminal.backend=local dispatch=false",
            f"{SOUL_UNCHANGED} {len(soul_hashes)}",
        ])
        self.assert_no_paths_printed(proc)
        self.assert_repo_unchanged()
        self.assertEqual((self.root / GUARD_REL).read_bytes(), guard_before)

        configs = self.config_paths()
        self.assertEqual(len(configs), len(names))
        for config in configs:
            with self.subTest(config=str(config.relative_to(self.root))):
                before = originals[config]
                doc = yaml.safe_load(config.read_text(encoding="utf-8"))
                self.assertEqual(doc["terminal"]["backend"], "local")
                self.assertEqual(doc["terminal"]["cwd"], "/tmp")
                self.assertIs(doc["plugins"]["entries"]["bubblewrap"]["enabled"], False)
                self.assertEqual(
                    doc["plugins"]["entries"]["bubblewrap"]["settings"]["home_default_deny"], "all"
                )
                self.assertEqual(doc["memory"]["provider"], "")
                self.assertIs(doc["kanban"]["dispatch_in_gateway"], dispatch_expected)
                if before["model"].get("provider") == "omni" + "route":
                    self.assertEqual(doc["model"], _repointed(before["model"]))
                else:
                    self.assertEqual(doc["model"], before["model"])
                if "vision" in (before.get("auxiliary") or {}):
                    self.assertNotIn("vision", doc.get("auxiliary") or {})
                self.assertNotIn("omni" + "route", doc.get("providers") or {})
                self.assertFalse(_has_omniroute_provider(doc))
                self.assertNotIn("omniroute", config.read_text(encoding="utf-8"))
                for key, value in (doc.get("auxiliary") or {}).items():
                    if isinstance(value, dict):
                        self.assertNotIn(
                            value.get("provider"),
                            {"openai-codex", "xai-oauth", "nous", "minimax-oauth"},
                        )
                        original = (before.get("auxiliary") or {}).get(key)
                        if isinstance(original, dict) and original.get("provider") == "omni" + "route":
                            self.assertEqual(value, _repointed(original), key)
                self.assertEqual(doc["hooks"], before["hooks"])
                self.assertEqual(
                    doc["hooks"]["pre_tool_call"][0]["command"],
                    "/opt/data/hooks/central_hub_guard.sh",
                )
        self.assert_no_forbidden_text()
        for relative, digest in soul_hashes.items():
            self.assertEqual(_sha256(self.root / relative), digest, relative)
        for name in names:
            folder = self.root if name == "default" else self.root / "profiles" / name
            mem0 = PROFILES_DIR / name / "mem0.json"
            if mem0.is_file():
                self.assertTrue((folder / "mem0.json.carried").is_file(), name)
                self.assertFalse((folder / "mem0.json").exists(), name)


class OmniRouteRerouteTests(RewriteFixture):
    def _config(self, payload: str, name: str = "case") -> Path:
        root = self.tmp / name
        root.mkdir(mode=0o700)
        _write(root / "config.yaml", payload.encode("utf-8"), 0o600)
        return root

    def test_every_real_profile_omniroute_entry_is_repointed_or_dropped(self) -> None:
        names = _profile_names()
        self.assertGreaterEqual(len(names), 7)
        self.build_home(profiles=names, default=True, guard=True)
        originals = {
            config: yaml.safe_load(config.read_text(encoding="utf-8"))
            for config in self.config_paths()
        }
        proc = self.rewrite_smoke()
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        repointed = 0
        for config in self.config_paths():
            with self.subTest(config=str(config.relative_to(self.root))):
                before = originals[config]
                raw = config.read_text(encoding="utf-8")
                self.assertNotIn("provider: omniroute", raw)
                self.assertNotIn("omniroute", raw)
                self.assertNotIn("omni" + "route-llm", raw)
                self.assertNotIn("hermes-qdrant", raw)
                doc = yaml.safe_load(raw)
                self.assertFalse(_has_omniroute_provider(doc))
                self.assertNotIn("omniroute", doc.get("providers") or {})
                if before["model"].get("provider") == "omni" + "route":
                    self.assertEqual(
                        doc["model"],
                        {"provider": "openrouter", "default": "deepseek/deepseek-v4.1-flash-1214"},
                    )
                    repointed += 1
                else:
                    self.assertEqual(doc["model"], before["model"])
                before_fallbacks = before.get("fallback_model") or []
                after_fallbacks = doc.get("fallback_model") or []
                expected_fallbacks = [
                    _repointed(item) if isinstance(item, dict) and item.get("provider") == "omni" + "route" else item
                    for item in before_fallbacks
                ]
                self.assertEqual(after_fallbacks, expected_fallbacks)
                for key, item in (before.get("auxiliary") or {}).items():
                    if isinstance(item, dict) and item.get("provider") == "omni" + "route":
                        self.assertEqual(doc["auxiliary"][key], _repointed(item), key)
                    elif isinstance(item, dict) and item.get("provider") in {"openai-codex", "xai-oauth", "nous", "minimax-oauth"}:
                        self.assertNotIn(key, doc.get("auxiliary") or {}, key)
                    else:
                        self.assertEqual((doc.get("auxiliary") or {}).get(key), item, key)
        self.assertGreaterEqual(repointed, 4)
        self.assertFalse(any(self.root.rglob("mem0.json")))

    def test_primary_omniroute_without_openrouter_model_fails_closed(self) -> None:
        root = self._config(
            "model:\n  provider: omniroute\n  default: local-first\n"
            "providers:\n  omniroute:\n    api: http://omniroute-llm:20128/v1\n"
            "terminal: {backend: bubblewrap, cwd: /var/tmp/work}\n"
        )
        before = _snapshot(root)
        proc = self.run_cli("--role", "smoke", "--root", str(root))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail model", proc.stderr)
        self.assertEqual(proc.stdout, "")
        self.assertEqual(_snapshot(root), before)

    def test_local_first_omniroute_fallbacks_and_auxiliaries_are_dropped(self) -> None:
        root = self._config(
            "model:\n  provider: google-ai-ultra\n  default: gemini-4-neon\n"
            "fallback_model:\n"
            "  - {provider: omniroute, model: local-first}\n"
            "  - {provider: omniroute, model: openrouter/deepseek/deepseek-v4.1-flash-1214}\n"
            "  - {provider: xai-oauth, model: grok-4.7}\n"
            "auxiliary:\n"
            "  compression: {provider: omniroute, model: local-first, timeout: 120}\n"
            "  title_generation: {provider: omniroute, model: openrouter/deepseek/deepseek-v4.1-flash-1214, timeout: 30}\n"
            "  vision: {provider: openai-codex, model: gpt-6-sol}\n"
            "plugins:\n  entries:\n    strange:\n      enabled: true\n      provider: omniroute\n      model: local-first\n"
        )
        proc = self.run_cli("--role", "smoke", "--root", str(root))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        doc = yaml.safe_load((root / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(doc["fallback_model"], [
            {"provider": "openrouter", "model": "deepseek/deepseek-v4.1-flash-1214"},
            {"provider": "xai-oauth", "model": "grok-4.7"},
        ])
        self.assertNotIn("compression", doc["auxiliary"])
        self.assertEqual(doc["auxiliary"]["title_generation"], {
            "provider": "openrouter",
            "model": "deepseek/deepseek-v4.1-flash-1214",
            "timeout": 30,
        })
        self.assertNotIn("vision", doc["auxiliary"])
        self.assertNotIn("strange", doc["plugins"]["entries"])
        self.assertNotIn("omniroute", (root / "config.yaml").read_text(encoding="utf-8"))

    def test_root_path_with_dotdot_component_refuses_and_writes_nothing(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        decoy = self.tmp / "decoy"
        decoy.mkdir(mode=0o700)
        _write(decoy / "config.yaml", b"model: {provider: google-ai-ultra, default: gemini-4-neon}\n", 0o600)
        before_home = _snapshot(self.root)
        before_decoy = _snapshot(decoy)
        proc = self.run_cli("--role", "smoke", "--root", str(decoy / "sub" / ".."))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail root", proc.stderr)
        self.assertEqual(proc.stdout, "")
        self.assertEqual(_snapshot(self.root), before_home)
        self.assertEqual(_snapshot(decoy), before_decoy)
        direct = self.run_cli("--role", "smoke", "--root", str(self.root) + "/..")
        self.assertNotEqual(direct.returncode, 0)
        self.assertIn("fail root", direct.stderr)
        self.assertEqual(_snapshot(self.root), before_home)

    def test_mem0_carried_collision_refuses_before_any_write(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        collision = self.root / "mem0.json.carried"
        collision.write_bytes(b"EXISTING-CARRIED")
        before = _snapshot(self.root)
        proc = self.rewrite_smoke()
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail mem0", proc.stderr)
        self.assertEqual(proc.stdout, "")
        self.assertEqual(_snapshot(self.root), before)
        self.assertIn(b"omniroute-llm", (self.root / "config.yaml").read_bytes())
        self.assertEqual((self.root / "mem0.json").read_bytes(), (PROFILES_DIR / "default" / "mem0.json").read_bytes())

    def test_apply_fails_closed_when_forbidden_string_survives(self) -> None:
        root = self._config(
            "model: {provider: google-ai-ultra, default: gemini-4-neon}\n"
            "notes:\n  - http://hermes-qdrant:6333\n"
            "terminal: {backend: bubblewrap, cwd: /var/tmp/work}\n"
            "memory: {provider: mem0}\n"
        )
        rewrite = _load_rewrite()
        with self.assertRaises(rewrite.RewriteFail) as caught:
            rewrite.apply("smoke", root)
        self.assertEqual(caught.exception.code, "safe")
        doc = yaml.safe_load((root / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(doc["terminal"]["backend"], "local")

    def test_assert_cluster_safe_rejects_any_provider_omniroute(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        self.assertEqual(self.rewrite_smoke().returncode, 0)
        rewrite = _load_rewrite()
        rewrite.assert_cluster_safe(self.root)
        doc = yaml.safe_load((self.root / "config.yaml").read_text(encoding="utf-8"))
        doc["custom"] = {"nested": [{"provider": "omniroute", "model": "anything"}]}
        (self.root / "config.yaml").write_text(yaml.safe_dump(doc, sort_keys=False), encoding="utf-8")
        with self.assertRaises(rewrite.RewriteFail) as caught:
            rewrite.assert_cluster_safe(self.root)
        self.assertEqual(caught.exception.code, "safe")

    def test_apply_fails_when_soul_digest_changes_after_rewrite(self) -> None:
        self.build_home(profiles=["default"], default=True, guard=False)
        rewrite = _load_rewrite()
        digests = iter(({"SOUL.md": "before"}, {"SOUL.md": "after"}))
        with mock.patch.object(rewrite, "_soul_digests", side_effect=lambda _root: next(digests)):
            with self.assertRaises(rewrite.RewriteFail) as caught:
                rewrite.apply("smoke", self.root)
        self.assertEqual(caught.exception.code, "soul")


class DrillManifestEmbedTests(unittest.TestCase):
    def test_drill_configmaps_embed_rewrite_and_import_byte_identically(self) -> None:
        rewrite_bytes = REWRITE.read_bytes()
        import_bytes = IMPORT.read_bytes()
        for path in (C1_YAML, GKE_YAML):
            with self.subTest(manifest=path.name):
                docs = list(yaml.safe_load_all(path.read_text(encoding="utf-8")))
                maps = [doc for doc in docs if isinstance(doc, dict) and doc.get("kind") == "ConfigMap"]
                self.assertEqual(len(maps), 1)
                data = maps[0]["data"]
                self.assertIn("rewrite.py", data)
                self.assertIn("import_main.py", data)
                self.assertEqual(data["rewrite.py"].encode("utf-8"), rewrite_bytes)
                self.assertEqual(data["import_main.py"].encode("utf-8"), import_bytes)


if __name__ == "__main__":
    unittest.main()
