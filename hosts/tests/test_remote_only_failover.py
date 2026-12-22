"""Automatic Hermes chat routes stay on remote models.

Local chat ids (local-first and the same family) may stay in the OmniRoute
catalog for an explicit manual selection. They must not be an automatic
primary, fallback, or implicit OmniRoute default. Injected failures walk the
next remote route. walk_remote_routes then raises RemoteRoutesExhausted, a
policy result that names those routes and does not say to send the turn
again. That exception is not wired into Hermes's turn and is not
agent.turn_failure_copy.exhausted_copy, which says to send /retry. No
network, no local traffic, and no tool replay.
"""

from __future__ import annotations

import ast
import importlib.machinery
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
HERMES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes"
PROFILES_DIR = HERMES_DIR / "profiles"
POLICY_PATH = HERMES_DIR / "plugins" / "profile-lab" / "remote_only.py"
PROFILE_LAB_PATH = HERMES_DIR / "plugins" / "profile-lab" / "__init__.py"
CORE = Path(os.environ.get("HERMES_CORE_PATH", "/opt/hermes"))
PROFILES = ("default", "architect", "builder", "verifier", "ops", "researcher", "curator")
REMOTE_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1214"


def _load(name: str, path: Path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(module)
    return module


def _profiles():
    docs = {}
    for name in PROFILES:
        docs[name] = yaml.safe_load((PROFILES_DIR / name / "config.yaml").read_text(encoding="utf-8"))
    return docs


class RemoteOnlyPolicyTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.policy = _load("profile_lab_remote_only_test", POLICY_PATH)

    def test_classifies_local_chat_targets_and_leaves_remote_routes(self):
        policy = self.policy
        local = (
            ("omniroute", "local-first"),
            ("omniroute", "local-fast"),
            ("omniroute", "local-uncensored"),
            ("omniroute", "local/qwen4-35b-a3b"),
            ("ollama", "qwen3.5"),
            ("llamacpp", "qwen"),
        )
        remote = (
            ("omniroute", REMOTE_MODEL),
            ("xai-oauth", "grok-4.7"),
            ("claude-subscription-directsdk-experimental", "sonnet"),
            ("openai-codex", "gpt-6-sol"),
            ("google-ai-ultra", "gemini-4-neon"),
        )
        for provider, model in local:
            self.assertTrue(policy.is_local_chat_route(provider, model), (provider, model))
        for provider, model in remote:
            self.assertFalse(policy.is_local_chat_route(provider, model), (provider, model))

    def test_first_remote_failure_selects_the_next_remote_and_skips_local(self):
        chain = [
            {"provider": "omniroute", "model": REMOTE_MODEL},
            {"provider": "omniroute", "model": "local-first"},
            {"provider": "xai-oauth", "model": "grok-4.7"},
        ]
        requested = []

        def fail(provider, model):
            requested.append((provider, model))
            return provider == "omniroute" and model == REMOTE_MODEL

        chosen = self.policy.walk_remote_routes(chain, fail)
        self.assertEqual(chosen["provider"], "xai-oauth")
        self.assertEqual(chosen["model"], "grok-4.7")
        self.assertEqual(requested, [("omniroute", REMOTE_MODEL), ("xai-oauth", "grok-4.7")])
        self.assertNotIn(("omniroute", "local-first"), requested)

    def test_all_remote_failures_name_the_routes_and_do_not_say_send_again(self):
        chain = [
            {"provider": "claude-subscription-directsdk-experimental", "model": "sonnet"},
            {"provider": "omniroute", "model": REMOTE_MODEL},
            {"provider": "xai-oauth", "model": "grok-4.7"},
            {"provider": "omniroute", "model": "local-first"},
        ]
        requested = []

        def fail(provider, model):
            requested.append((provider, model))
            return True

        with self.assertRaises(self.policy.RemoteRoutesExhausted) as caught:
            self.policy.walk_remote_routes(chain, fail)
        text = str(caught.exception)
        self.assertNotIn("send again", text.lower())
        self.assertIn("No local model was contacted", text)
        for provider, model in requested:
            self.assertIn(f"{provider}/{model}", text)
        self.assertEqual(
            requested,
            [
                ("claude-subscription-directsdk-experimental", "sonnet"),
                ("omniroute", REMOTE_MODEL),
                ("xai-oauth", "grok-4.7"),
            ],
        )
        self.assertEqual(caught.exception.requested, tuple(requested))

    def test_remote_looking_mapping_that_selects_local_is_rejected(self):
        policy = self.policy
        manual = {"local-first": {}, REMOTE_MODEL: {}}
        self.assertEqual(policy.remote_alias_selects_local(manual), [])
        aliased = {REMOTE_MODEL: {"backend": "local-first"}}
        self.assertEqual(policy.remote_alias_selects_local(aliased), [REMOTE_MODEL])
        self.assertTrue(policy.is_local_chat_route("omniroute", policy.implicit_omniroute_model(
            {"default_model": "local-first"}, "")))
        self.assertEqual(
            policy.implicit_omniroute_model({"default_model": REMOTE_MODEL}, ""),
            REMOTE_MODEL,
        )
        self.assertEqual(
            policy.implicit_omniroute_model({"default_model": "local-first"}, REMOTE_MODEL),
            REMOTE_MODEL,
        )


class GitProfileRouteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.policy = _load("profile_lab_remote_only_profiles", POLICY_PATH)
        cls.docs = _profiles()

    def test_automatic_routes_are_remote_and_local_stays_manual_only(self):
        policy = self.policy
        for name, doc in self.docs.items():
            primary = doc["model"]
            provider, model = policy.route_identity(primary)
            self.assertFalse(
                policy.is_local_chat_route(provider, model),
                f"{name} primary is a local chat route",
            )
            for entry in doc.get("fallback_model") or []:
                fb_provider, fb_model = policy.route_identity(entry)
                self.assertFalse(
                    policy.is_local_chat_route(fb_provider, fb_model),
                    f"{name} fallback includes {fb_provider}/{fb_model}",
                )
            omni = doc["providers"]["omniroute"]
            implicit = policy.implicit_omniroute_model(omni, "")
            self.assertEqual(implicit, REMOTE_MODEL, name)
            self.assertFalse(policy.is_local_chat_route("omniroute", implicit), name)
            self.assertIn("local-first", omni["models"])
            self.assertEqual(omni["models"]["local-first"], {})
            self.assertEqual(policy.remote_alias_selects_local(omni["models"]), [], name)

    def test_verifier_chain_stays_codex_then_grok_without_builder_family_or_local(self):
        doc = self.docs["verifier"]
        self.assertEqual(
            doc["fallback_model"],
            [
                {"provider": "openai-codex", "model": "gpt-6-sol"},
                {"provider": "xai-oauth", "model": "grok-4.7"},
            ],
        )
        self.assertNotIn(REMOTE_MODEL, json.dumps(doc["fallback_model"]))

    def test_existing_remote_order_is_kept_after_local_is_removed(self):
        docs = self.docs
        codex = {"provider": "openai-codex", "model": "gpt-6-sol"}
        deepseek = {"provider": "omniroute", "model": REMOTE_MODEL}
        grok = {"provider": "xai-oauth", "model": "grok-4.7"}
        for name in ("default", "architect"):
            self.assertEqual(docs[name]["fallback_model"], [codex, deepseek, grok])
        for name in ("builder", "ops", "researcher", "curator"):
            self.assertEqual(docs[name]["fallback_model"], [grok])
            self.assertEqual(docs[name]["model"], {"provider": "omniroute", "default": REMOTE_MODEL})

    def test_profile_lab_generates_a_remote_omniroute_default(self):
        lab = _load("profile_lab_remote_only_lab", PROFILE_LAB_PATH)
        provider = lab.omniroute_provider()
        self.assertEqual(provider["default_model"], REMOTE_MODEL)
        self.assertIn("local-first", provider["models"])
        self.assertEqual(provider["api"], "http://omniroute-llm:20128/v1")
        self.assertEqual(provider["key_env"], "OPENAI_API_KEY")


class ProfileWireGenerationTests(unittest.TestCase):
    def test_wire_drops_local_fallback_and_sets_remote_default_without_a_provider_call(self):
        policy = _load("profile_lab_remote_only_wire_policy", POLICY_PATH)
        lab = _load("profile_lab_remote_only_wire", PROFILE_LAB_PATH)
        root = Path(tempfile.mkdtemp(prefix="ch-remote-only-", dir=os.environ.get("TMPDIR") or None))
        self.addCleanup(shutil.rmtree, root, True)
        ro_root = root / "hermes-ro"
        (ro_root / "agent-notebook").mkdir(parents=True)
        (root / "config.yaml").write_text(yaml.safe_dump({
            "hosted_rooms": {"profiles": {}},
            "delegation": {"backends": {"profile_routes": {"profiles": []}}},
        }), encoding="utf-8")
        profile = root / "profiles" / "forged-bot"
        (profile / "plugins" / "bubblewrap").mkdir(parents=True)
        (profile / "plugins" / ".install-metadata.json").write_text(
            json.dumps({"bubblewrap": {"revision": lab.BUBBLEWRAP_SHA}}), encoding="utf-8")
        (profile / "config.yaml").write_text(yaml.safe_dump({
            "model": {"provider": "omniroute", "default": REMOTE_MODEL},
            "fallback_model": [
                {"provider": "xai-oauth", "model": "grok-4.7"},
                {"provider": "omniroute", "model": "local-first"},
            ],
            "providers": {"omniroute": {"default_model": "local-first", "models": {"local-first": {}}}},
            "plugins": {"entries": {"bubblewrap": {"settings": {"profile": "restricted"}}}},
            "context": {"engine": ""},
            "memory": {"provider": ""},
        }), encoding="utf-8")
        calls = []

        def fake_hermes(args, timeout=60):
            calls.append(list(args))
            name, rest = (args[1], args[2:]) if args and args[0] == "-p" else ("default", args)
            home = root if name == "default" else root / "profiles" / name
            doc = yaml.safe_load((home / "config.yaml").read_text(encoding="utf-8")) or {}
            if rest[:2] == ["config", "set"]:
                node = doc
                *path, last = rest[2].split(".")
                for key in path:
                    node = node.setdefault(key, {})
                raw = rest[3]
                node[last] = raw if raw == "" else yaml.safe_load(raw)
                (home / "config.yaml").write_text(yaml.safe_dump(doc), encoding="utf-8")
            elif rest[:2] == ["plugins", "enable"]:
                return 0, "", ""
            return 0, "", ""

        lab.DATA_ROOT = root
        lab.RO_BIND_ROOT = ro_root
        lab._run_hermes = fake_hermes
        result = json.loads(lab.handle_profile_wire({"action": "wire", "profile": "forged-bot"}))
        self.assertTrue(result["ok"], result)
        self.assertIn("stripped_local_chat_fallback", result["steps"])
        got = yaml.safe_load((profile / "config.yaml").read_text(encoding="utf-8"))
        self.assertEqual(got["fallback_model"], [{"provider": "xai-oauth", "model": "grok-4.7"}])
        self.assertEqual(got["providers"]["omniroute"]["default_model"], REMOTE_MODEL)
        self.assertIn("local-first", got["providers"]["omniroute"]["models"])
        self.assertFalse(any(
            policy.is_local_chat_route("omniroute", item.get("model", ""))
            for item in got["fallback_model"]
        ))
        joined = [" ".join(call) for call in calls]
        fallback_calls = [line for line in joined if " fallback_model " in f" {line} "]
        self.assertEqual(len(fallback_calls), 1, joined)
        self.assertNotIn("local-first", fallback_calls[0])
        omni_calls = [line for line in joined if "providers.omniroute" in line]
        self.assertEqual(len(omni_calls), 1, joined)
        self.assertIn(REMOTE_MODEL, omni_calls[0])
        self.assertIn("local-first", omni_calls[0])


def _core_unavailable(detail: str):
    message = (
        f"requires installed Hermes core at {CORE}; "
        "set HERMES_CORE_PATH, and HERMES_REQUIRE_CORE=1 to make absence a failure"
        f" ({detail})"
    )
    if os.environ.get("HERMES_REQUIRE_CORE") == "1":
        raise AssertionError(message)
    raise unittest.SkipTest(message)


class CoreFailoverTests(unittest.TestCase):
    """Hermes core walks whatever chain it is given. The route layer under test is the chain this repo builds.

    try_activate_fallback returns false when that filtered chain is exhausted.
    It does not raise RemoteRoutesExhausted. exhausted_copy is Hermes's chat
    sentence; this test calls it directly because no hook can replace it.
    """

    @classmethod
    def setUpClass(cls):
        marker = CORE / "agent" / "chat_completion_helpers.py"
        if not marker.is_file():
            _core_unavailable(f"{marker} is missing")
        cls.home = tempfile.mkdtemp(prefix="ch-remote-only-core-")
        os.environ["HERMES_HOME"] = cls.home
        os.environ.pop("HERMES_PROFILE", None)
        if str(CORE) not in sys.path:
            sys.path.insert(0, str(CORE))
        try:
            import ruamel.yaml  # noqa: F401
        except ModuleNotFoundError:
            site = CORE / ".venv" / "lib" / f"python{sys.version_info.major}.{sys.version_info.minor}" / "site-packages"
            if site.is_dir():
                sys.path.append(str(site))
        try:
            import agent.chat_completion_helpers  # noqa: F401
            import agent.turn_failure_copy  # noqa: F401
            from hermes_cli.plugins import VALID_HOOKS  # noqa: F401
        except Exception as exc:  # noqa: BLE001 - surface a missing core, do not hide it
            _core_unavailable(f"core modules failed to import from {CORE}: {exc!r}")

    @classmethod
    def tearDownClass(cls):
        home = getattr(cls, "home", None)
        if home:
            shutil.rmtree(home, True)

    def test_filtered_chain_binds_the_next_remote_and_exhausts_without_local(self):
        import logging
        import types
        from unittest import mock

        logging.getLogger("agent.chat_completion_helpers").setLevel(logging.CRITICAL)

        from agent.chat_completion_helpers import try_activate_fallback
        from agent.error_classifier import FailoverReason

        policy = _load("profile_lab_remote_only_core", POLICY_PATH)
        raw = [
            {"provider": "claude-subscription-directsdk-experimental", "model": "sonnet"},
            {"provider": "omniroute", "model": "local-first"},
            {"provider": "xai-oauth", "model": "grok-4.7"},
        ]
        chain = policy.drop_local_chat_routes(raw)
        self.assertEqual(
            [(item["provider"], item["model"]) for item in chain],
            [
                ("claude-subscription-directsdk-experimental", "sonnet"),
                ("xai-oauth", "grok-4.7"),
            ],
        )
        requested = []

        def agent():
            return types.SimpleNamespace(
                provider="omniroute", model=REMOTE_MODEL, base_url="",
                _fallback_chain=list(chain), _fallback_index=0,
                _unavailable_fallback_keys=set(), _rate_limit_backoff_count=0,
                _rate_limited_until=0, _fallback_activated=False,
                _consecutive_stale_streams=0, _primary_runtime=None,
            )

        def bind(agent, entry, provider, model, *, commit_pool_choice=True):
            requested.append((provider, model))
            if provider == "claude-subscription-directsdk-experimental":
                raise RuntimeError("injected remote failure")
            old = (agent.model, agent.provider)
            agent.model, agent.provider = model, provider
            agent._fallback_activated = True
            return old

        import agent.chat_completion_helpers as cch
        import agent.fallback_cooldown as fc
        import agent.fallback_notice as fn
        import agent.native_compaction as nc
        import agent.route_binding as rb
        import hermes_cli.observability.shared_metrics_events as sme

        patches = [
            mock.patch.object(fc, "switch_deferred_by_reset", lambda *a, **k: False),
            mock.patch.object(cch, "_should_skip_fallback_candidate", lambda *a, **k: False),
            mock.patch.object(cch, "rewrite_prompt_model_identity", lambda *a, **k: None),
            mock.patch.object(cch, "_log_fallback_activated", lambda *a, **k: None),
            mock.patch.object(cch, "_reset_stale_streak", lambda *a, **k: None),
            mock.patch.object(fn, "announce_fallback_switch", lambda *a, **k: None),
            mock.patch.object(fn, "fallback_trigger_text", lambda *a, **k: "trigger"),
            mock.patch.object(nc, "resolve_native_compaction_capabilities", lambda **k: {}),
            mock.patch.object(rb, "bind_route_entry", bind),
            mock.patch.object(sme, "record_fallback", lambda **k: None),
        ]
        for patch in patches:
            patch.start()
        try:
            first = agent()
            self.assertIs(try_activate_fallback(first, reason=FailoverReason.rate_limit), True)
            self.assertEqual(first.provider, "xai-oauth")
            self.assertEqual(first.model, "grok-4.7")
            self.assertNotIn(("omniroute", "local-first"), requested)

            requested.clear()

            def fail_all(agent, entry, provider, model, *, commit_pool_choice=True):
                requested.append((provider, model))
                raise RuntimeError("injected remote failure")

            rb.bind_route_entry = fail_all
            second = agent()
            self.assertIs(try_activate_fallback(second, reason=FailoverReason.rate_limit), False)
            self.assertEqual(
                requested,
                [
                    ("claude-subscription-directsdk-experimental", "sonnet"),
                    ("xai-oauth", "grok-4.7"),
                ],
            )
        finally:
            for patch in patches:
                patch.stop()

    def test_exhausted_copy_names_the_provider_and_has_no_send_again_hook(self):
        from agent.turn_failure_copy import exhausted_copy
        from hermes_cli.plugins import VALID_HOOKS

        text = exhausted_copy("rate_limit", label="xAI", attempts=3, summary="429 monthly window")
        self.assertNotIn("send again", text.lower())
        self.assertIn("send /retry", text)
        self.assertIn("xAI", text)
        self.assertIn("rate-limited", text)
        self.assertIn("3", text)
        policy = _load("profile_lab_remote_only_copy", POLICY_PATH)
        with self.assertRaises(policy.RemoteRoutesExhausted) as caught:
            policy.walk_remote_routes(
                [{"provider": "xai-oauth", "model": "grok-4.7"}],
                lambda provider, model: True,
            )
        synthetic = str(caught.exception)
        self.assertNotEqual(synthetic, text)
        self.assertNotIn("send /retry", synthetic)
        self.assertNotIn(synthetic, text)
        self.assertIn("Remote routes exhausted", synthetic)
        # Gap: no hook can replace this sentence. pre_api_request can see a call,
        # but blocking every local model would also block an explicit manual selection.
        self.assertNotIn("fallback_exhausted", set(VALID_HOOKS))
        self.assertIn("pre_api_request", set(VALID_HOOKS))
        tree = ast.parse((CORE / "agent" / "turn_failure_copy.py").read_text(encoding="utf-8"))
        assigned = []
        for node in ast.walk(tree):
            if isinstance(node, ast.FunctionDef) and node.name == "exhausted_copy":
                assigned.append(node.name)
        self.assertEqual(assigned, ["exhausted_copy"])


if __name__ == "__main__":
    unittest.main()
