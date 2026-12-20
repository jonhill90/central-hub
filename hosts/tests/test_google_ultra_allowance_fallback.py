"""T1-T9 tests for zz-google-ultra-allowance-fallback and plugin-audiences.yaml.

The vendor error_policy.py files under hosts/tests/fixtures/ are byte-exact copies
checked against their PIN sidecars (sha256 and git blob SHA-1). No test uses the
network.

Core-dependent tests follow a three-state rule. The core path is
``Path(os.environ.get("HERMES_CORE_PATH", "/opt/hermes"))`` and the core is
available when ``<core>/agent/error_classifier.py`` exists and the needed modules
import:

* core available: the test runs for real;
* core missing and ``HERMES_REQUIRE_CORE`` is not ``"1"``: the test is skipped with
  a visible reason naming the core path and both environment variables;
* core missing and ``HERMES_REQUIRE_CORE`` is ``"1"``: the test fails hard.

T3a and T5a need no core so CI still proves the overlay wrapper and the cooldown
contract on a runner without /opt/hermes. T3b, T5b, T6 and T7 need the real
registry or core imports and are gated by the rule above.
"""

from __future__ import annotations

import ast
import atexit
import copy
import hashlib
import importlib
import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from pathlib import Path
from unittest import mock

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURES = REPO_ROOT / "hosts" / "tests" / "fixtures"
PLUGIN_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes" / "plugins" / "zz-google-ultra-allowance-fallback"
HERMES_DIR = REPO_ROOT / "hosts" / "vps-apps" / "hermes"
BUILD_SCRIPT = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host" / "files" / "hermes-native-build.py"
CORE = Path(os.environ.get("HERMES_CORE_PATH", "/opt/hermes"))
ALLOWANCE_MSG = "You have reached your monthly Gemini allowance"

FIXTURES_BY_PKG = {
    "google_006253fa": {
        "commit": "006253fa6fd766b05461b44b28aa613111be701b",
        "blob": "c605ad43376373b03ca10754bb8a2e9363561281",
        "sha256": "9c666572c0684b299ac528acb4089b71531cfe9215b196978877e34458f7f0d4",
        "bytes": 30542,
    },
    "google_035163eb": {
        "commit": "035163ebd1e1163f5ae3bb9a4510781372ace7ca",
        "blob": "c7650a9f36bff4ae5d0c0a7a413d4a344d6b3a1f",
        "sha256": "ad93fd54461caa179afc360c41ef63cc64740ad2da582b574bbec1999f6f4efa",
        "bytes": 39835,
    },
}

_PLUGIN_COUNTER = 0
_CORE_HOME: str | None = None


def _load_fixture(pkg: str):
    """Import a vendored error_policy.py package with stubs for its non-vendor imports."""
    full = pkg + ".error_policy"
    if full in sys.modules:
        return sys.modules[full]
    path = FIXTURES / pkg
    saved = {k: sys.modules.pop(k) for k in ("agent", "agent.reasoning_effort", "agent.retry_utils")
             if k in sys.modules}
    agent_pkg = types.ModuleType("agent")
    agent_pkg.__path__ = []
    re_mod = types.ModuleType("agent.reasoning_effort")

    def bare_gemini_model_id(model):
        if not isinstance(model, str):
            raise AssertionError("bare_gemini_model_id stub only accepts a string")
        return model

    re_mod.bare_gemini_model_id = bare_gemini_model_id
    ru_mod = types.ModuleType("agent.retry_utils")

    def parse_retry_after_seconds(text):
        raise AssertionError("parse_retry_after_seconds stub is not needed by these tests")

    ru_mod.parse_retry_after_seconds = parse_retry_after_seconds
    sys.modules["agent"] = agent_pkg
    sys.modules["agent.reasoning_effort"] = re_mod
    sys.modules["agent.retry_utils"] = ru_mod
    try:
        spec = importlib.util.spec_from_file_location(
            pkg, path / "__init__.py", submodule_search_locations=[str(path)])
        if spec is None or spec.loader is None:
            raise AssertionError(f"cannot load fixture package {pkg}")
        module = importlib.util.module_from_spec(spec)
        sys.modules[pkg] = module
        spec.loader.exec_module(module)
        return importlib.import_module(full)
    finally:
        for k in ("agent", "agent.reasoning_effort", "agent.retry_utils"):
            sys.modules.pop(k, None)
        sys.modules.update(saved)


def _load_plugin_module():
    global _PLUGIN_COUNTER
    if not (PLUGIN_DIR / "__init__.py").is_file() or not (PLUGIN_DIR / "overlay.py").is_file():
        raise AssertionError(f"plugin files missing under {PLUGIN_DIR}")
    _PLUGIN_COUNTER += 1
    name = f"zz_google_ultra_allowance_fallback_test_{_PLUGIN_COUNTER}"
    spec = importlib.util.spec_from_file_location(
        name, PLUGIN_DIR / "__init__.py", submodule_search_locations=[str(PLUGIN_DIR)])
    if spec is None or spec.loader is None:
        raise AssertionError("cannot load overlay plugin")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def _load_build_module():
    spec = importlib.util.spec_from_file_location("hermes_native_build_allowance_test", BUILD_SCRIPT)
    if spec is None or spec.loader is None:
        raise AssertionError(f"cannot load {BUILD_SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _core_unavailable(detail: str) -> None:
    """Apply the fail-closed three-state rule when the Hermes core is unusable."""
    message = (
        f"requires installed Hermes core at {CORE}; "
        "set HERMES_CORE_PATH, and HERMES_REQUIRE_CORE=1 to make absence a failure"
    )
    if detail:
        message = f"{message} ({detail})"
    if os.environ.get("HERMES_REQUIRE_CORE") == "1":
        raise AssertionError(message)
    raise unittest.SkipTest(message)


def _ensure_core():
    global _CORE_HOME
    marker = CORE / "agent" / "error_classifier.py"
    if not marker.is_file():
        _core_unavailable(f"{marker} is missing")
    if _CORE_HOME is None:
        _CORE_HOME = tempfile.mkdtemp(prefix="ch-google-allowance-core-")
        os.environ["HERMES_HOME"] = _CORE_HOME
        os.environ.pop("HERMES_PROFILE", None)
        atexit.register(shutil.rmtree, _CORE_HOME, True)
    if str(CORE) not in sys.path:
        sys.path.insert(0, str(CORE))
    try:
        import agent.error_classifier  # noqa: F401
        import agent.turn_recovery  # noqa: F401
        import agent.chat_completion_helpers  # noqa: F401
        import providers  # noqa: F401
        from providers.base import ProviderProfile  # noqa: F401
        from hermes_cli.turn_exit import turn_exit_code  # noqa: F401
    except Exception as exc:  # noqa: BLE001 - report as unavailable core, never swallow
        _core_unavailable(f"core modules failed to import from {CORE}: {exc!r}")


class CoreGateHelperTests(unittest.TestCase):
    """Pure unit tests for the three-state core gate, independent of any installed core."""

    def setUp(self):
        tmp = Path(tempfile.mkdtemp(prefix="ch-allowance-gate-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        self.missing_core = tmp / "missing-core"
        self.assertFalse(self.missing_core.exists(), "missing core path must not exist")

    def _call_gate(self, require_value):
        """Call _core_unavailable against the missing core path and return its exception."""
        this_module = sys.modules[__name__]
        with mock.patch.object(this_module, "CORE", self.missing_core):
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop("HERMES_REQUIRE_CORE", None)
                if require_value is not None:
                    os.environ["HERMES_REQUIRE_CORE"] = require_value
                try:
                    _core_unavailable("gate-detail-probe")
                except BaseException as exc:  # noqa: BLE001 - the test inspects every outcome
                    return exc
                return None

    def _assert_gate_message(self, text):
        self.assertIn(str(self.missing_core), text)
        self.assertIn("HERMES_CORE_PATH", text)
        self.assertIn("HERMES_REQUIRE_CORE", text)
        self.assertIn("gate-detail-probe", text)

    def test_gate_fails_hard_when_core_required(self):
        exc = self._call_gate("1")
        self.assertIsInstance(exc, AssertionError, f"expected AssertionError, got {exc!r}")
        self.assertNotIsInstance(exc, unittest.SkipTest)
        self._assert_gate_message(str(exc))

    def test_gate_skips_when_core_not_required(self):
        for value in (None, "", "0", "true", "yes", "11", " 1", "1 "):
            with self.subTest(HERMES_REQUIRE_CORE=value):
                exc = self._call_gate(value)
                self.assertIsInstance(exc, unittest.SkipTest, f"expected SkipTest, got {exc!r}")
                self.assertNotIsInstance(exc, AssertionError)
                self._assert_gate_message(str(exc))

    def test_gate_not_raised_when_core_marker_and_imports_exist(self):
        core = self.missing_core.parent / "fake-core"
        (core / "agent").mkdir(parents=True)
        (core / "providers").mkdir()
        (core / "hermes_cli").mkdir()
        (core / "agent" / "__init__.py").write_text("")
        (core / "agent" / "error_classifier.py").write_text("")
        (core / "agent" / "turn_recovery.py").write_text("")
        (core / "agent" / "chat_completion_helpers.py").write_text("")
        (core / "providers" / "__init__.py").write_text("")
        (core / "providers" / "base.py").write_text("class ProviderProfile:\n    pass\n")
        (core / "hermes_cli" / "__init__.py").write_text("")
        (core / "hermes_cli" / "turn_exit.py").write_text(
            "def turn_exit_code(*args, **kwargs):\n    return 0\n")
        script = (
            "import importlib.util, sys\n"
            "extra = sys.argv[2]\n"
            "if extra and extra not in sys.path:\n"
            "    sys.path.insert(0, extra)\n"
            "spec = importlib.util.spec_from_file_location('gate_probe', sys.argv[1])\n"
            "mod = importlib.util.module_from_spec(spec)\n"
            "sys.modules[spec.name] = mod\n"
            "spec.loader.exec_module(mod)\n"
            "mod._ensure_core()\n"
            "print('CORE_GATE_NOT_RAISED')\n"
        )
        env = dict(os.environ)
        env["HERMES_CORE_PATH"] = str(core)
        env["HERMES_REQUIRE_CORE"] = "1"
        yaml_parent = str(Path(yaml.__file__).resolve().parent.parent)
        proc = subprocess.run(
            [sys.executable, "-I", "-c", script, str(Path(__file__).resolve()), yaml_parent],
            capture_output=True, text=True, timeout=60, env=env)
        self.assertEqual(proc.returncode, 0,
                         f"core gate raised on an available core:\n{proc.stdout}\n{proc.stderr}")
        self.assertIn("CORE_GATE_NOT_RAISED", proc.stdout)


class _FreshError:
    """Small error object carrying only what classify_profile_api_error reads."""

    def __init__(self, status_code, retry_after=None):
        self.status_code = status_code
        self.retry_after = retry_after
        self.details = None

    def __str__(self):
        return ALLOWANCE_MSG


class _FakeCtx:
    def __init__(self):
        self.hooks = []

    def register_hook(self, hook_name, callback, **kwargs):
        self.hooks.append((hook_name, callback))


def _allowance_fresh(mod, wait_s):
    err = _FreshError(429, wait_s)
    return mod.classify_profile_api_error(
        err, status_code=429, message=ALLOWANCE_MSG,
        body={"error": {"message": ALLOWANCE_MSG}}, model="gemini-4-neon")


def _allowance_cooldown(mod, wait_s=3600):
    decision = mod.classify_google_error(
        429, {"error": {"message": ALLOWANCE_MSG}}, wait_s, model="gemini-4-neon")
    return decision, mod.error_from_decision(decision, from_cooldown=True)


class VendorFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mods = {pkg: _load_fixture(pkg) for pkg in FIXTURES_BY_PKG}

    def test_T1_fresh_vendor_allowance_should_fallback_false(self):
        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                long = _allowance_fresh(mod, 3600)
                self.assertIsNotNone(long)
                self.assertIs(long["should_fallback"], False)
                self.assertEqual(long["reason"], "rate_limit")
                self.assertIs(long["retryable"], False)
                self.assertIs(long["should_rotate_credential"], False)
                ctx = long["error_context"]
                self.assertEqual(ctx["google_error_kind"], "allowance_limit")
                self.assertEqual(ctx["pool"], "google-ai-ultra-monthly")
                short = _allowance_fresh(mod, 10)
                self.assertIs(short["should_fallback"], False)
                sctx = short["error_context"]
                self.assertEqual(sctx["google_error_kind"], "allowance_limit")
                if pkg == "google_035163eb":
                    self.assertIs(ctx["quota_exhausted"], True)
                    self.assertIsInstance(ctx["reset_at"], float)
                    self.assertGreaterEqual(ctx["reset_at"], time.time() + 3600 - 5)
                    self.assertIs(sctx["quota_exhausted"], True)
                    self.assertIsNone(sctx["reset_at"])
                else:
                    self.assertNotIn("quota_exhausted", ctx)
                    self.assertNotIn("reset_at", ctx)
                    self.assertNotIn("quota_exhausted", sctx)
                    self.assertNotIn("reset_at", sctx)

    def test_T2_from_cooldown_vendor_path_should_fallback_false(self):
        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                decision, err = _allowance_cooldown(mod, 3600)
                self.assertEqual(decision.kind, "allowance_limit")
                self.assertIs(decision.should_fallback, False)
                self.assertTrue(getattr(err, "details", {}).get("kind") == "allowance_limit")
                result = mod.classify_profile_api_error(err)
                self.assertIsNotNone(result)
                self.assertIs(result["should_fallback"], False)
                self.assertEqual(result["reason"], "rate_limit")
                ctx = result["error_context"]
                self.assertIs(ctx.get("from_cooldown"), True)
                self.assertEqual(ctx["google_error_kind"], "allowance_limit")
                self.assertEqual(ctx["pool"], "google-ai-ultra-monthly")
                if pkg == "google_035163eb":
                    self.assertIs(ctx["quota_exhausted"], True)
                    self.assertIsInstance(ctx["reset_at"], float)
                else:
                    self.assertNotIn("quota_exhausted", ctx)
                    self.assertNotIn("reset_at", ctx)

    def test_T3a_overlay_wrap_classify_flips_only_allowance_and_preserves_fields(self):
        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                original = mod.classify_profile_api_error
                plugin = _load_plugin_module()
                overlay = sys.modules[plugin.__name__ + ".overlay"]
                wrapped = overlay.wrap_classify(original)
                self.assertIsNot(wrapped, original)
                self.assertIs(getattr(wrapped, "_ch_allowance_overlay", False), True)

                long_raw = _allowance_fresh(mod, 3600)
                long_wrapped = wrapped(
                    _FreshError(429, 3600), status_code=429, message=ALLOWANCE_MSG,
                    body={"error": {"message": ALLOWANCE_MSG}}, model="gemini-4-neon")
                self.assertIs(long_wrapped["should_fallback"], True)
                self.assertIsNot(long_wrapped, long_raw)
                for key in ("reason", "retryable", "should_rotate_credential"):
                    self.assertEqual(long_wrapped[key], long_raw[key], key)
                wctx, rctx = long_wrapped["error_context"], long_raw["error_context"]
                for key in ("google_error_kind", "pool", "reset_after_s", "from_cooldown"):
                    self.assertEqual(wctx.get(key), rctx.get(key), key)
                if pkg == "google_035163eb":
                    self.assertIs(wctx["quota_exhausted"], True)
                    self.assertIsInstance(wctx["reset_at"], float)
                    self.assertAlmostEqual(wctx["reset_at"], rctx["reset_at"], delta=2)
                else:
                    self.assertNotIn("quota_exhausted", wctx)
                    self.assertNotIn("reset_at", wctx)

                short_raw = _allowance_fresh(mod, 10)
                short_wrapped = wrapped(
                    _FreshError(429, 10), status_code=429, message=ALLOWANCE_MSG,
                    body={"error": {"message": ALLOWANCE_MSG}}, model="gemini-4-neon")
                self.assertIs(short_wrapped["should_fallback"], True)
                self.assertIsNot(short_wrapped, short_raw)
                for key in ("reason", "retryable", "should_rotate_credential"):
                    self.assertEqual(short_wrapped[key], short_raw[key], f"short {key}")
                swctx, srctx = short_wrapped["error_context"], short_raw["error_context"]
                for key in ("google_error_kind", "pool", "reset_after_s", "from_cooldown"):
                    self.assertEqual(swctx.get(key), srctx.get(key), f"short {key}")
                if pkg == "google_035163eb":
                    self.assertIsNone(swctx["reset_at"])
                    self.assertEqual(swctx.get("quota_exhausted"), srctx.get("quota_exhausted"))
                else:
                    self.assertNotIn("quota_exhausted", swctx)
                    self.assertNotIn("reset_at", swctx)

                decision, err = _allowance_cooldown(mod, 3600)
                cooldown_raw = mod.classify_profile_api_error(err)
                wrapped_cooldown = wrapped(err)
                self.assertIs(wrapped_cooldown["should_fallback"], True)
                self.assertIsNot(wrapped_cooldown, cooldown_raw)
                self.assertIs(wrapped_cooldown["error_context"].get("from_cooldown"), True)
                self.assertEqual(wrapped_cooldown["reason"], "rate_limit")
                for key in ("reason", "retryable", "should_rotate_credential"):
                    self.assertEqual(wrapped_cooldown[key], cooldown_raw[key], f"cooldown {key}")
                cwctx, crctx = wrapped_cooldown["error_context"], cooldown_raw["error_context"]
                for key in ("google_error_kind", "pool", "reset_after_s", "from_cooldown"):
                    self.assertEqual(cwctx.get(key), crctx.get(key), f"cooldown {key}")
                if pkg == "google_035163eb":
                    self.assertIs(cwctx["quota_exhausted"], True)
                    self.assertIsInstance(cwctx["reset_at"], float)
                else:
                    self.assertNotIn("quota_exhausted", cwctx)
                    self.assertNotIn("reset_at", cwctx)

                self._check_wrapper_copy_contract(overlay.wrap_classify)

    def test_T3b_overlay_registers_on_real_provider_profile(self):
        _ensure_core()
        from providers import get_provider_profile, register_provider
        from providers.base import ProviderProfile

        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                original = mod.classify_profile_api_error
                prof = ProviderProfile(name="google-ai-ultra")
                prof.classify_api_error = original
                register_provider(prof)
                sentinel = lambda *a, **k: {"reason": "auth", "should_fallback": False}  # noqa: E731
                gem = ProviderProfile(name="gemini")
                gem.classify_api_error = sentinel
                register_provider(gem)
                plugin = _load_plugin_module()
                ctx = _FakeCtx()
                plugin.register(ctx)
                self.assertEqual(ctx.hooks, [], "attribute mutation must stick, so no hook is registered")
                self.assertIs(get_provider_profile("google-ai-ultra"), prof)
                wrapped = prof.classify_api_error
                self.assertIsNot(wrapped, original)
                self.assertIs(getattr(wrapped, "_ch_allowance_overlay", False), True)

                long_wrapped = prof.classify_api_error(
                    _FreshError(429, 3600), status_code=429, message=ALLOWANCE_MSG,
                    body={"error": {"message": ALLOWANCE_MSG}}, model="gemini-4-neon")
                self.assertIs(long_wrapped["should_fallback"], True)

                plugin.register(ctx)
                self.assertIs(prof.classify_api_error, wrapped, "second register must not double-wrap")
                self.assertIs(get_provider_profile("gemini").classify_api_error, sentinel)
                plugin.register(ctx)

    def _check_wrapper_copy_contract(self, wrap_classify):
        allowance = {"reason": "rate_limit", "retryable": False, "should_fallback": False,
                     "error_context": {"google_error_kind": "allowance_limit", "reset_at": None}}
        snapshot = copy.deepcopy(allowance)
        wrapped = wrap_classify(lambda *a, **k: allowance)
        out = wrapped()
        self.assertIs(out["should_fallback"], True)
        self.assertIsNot(out, allowance, "must return a copy, not mutate the vendor dict")
        self.assertEqual(allowance, snapshot, "vendor dict must not be mutated")

        already = {"reason": "rate_limit", "should_fallback": True,
                   "error_context": {"google_error_kind": "allowance_limit"}}
        self.assertIs(wrap_classify(lambda *a, **k: already)(), already)

        other = {"reason": "auth", "should_fallback": False,
                 "error_context": {"google_error_kind": "unauthorized"}}
        self.assertIs(wrap_classify(lambda *a, **k: other)(), other)

        self.assertIsNone(wrap_classify(lambda *a, **k: None)())
        non_dict = object()
        self.assertIs(wrap_classify(lambda *a, **k: non_dict)(), non_dict)
        self.assertIs(wrap_classify(lambda *a, **k: "text")(), "text")

    def test_T4_non_allowance_classes_unchanged(self):
        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                plugin = _load_plugin_module()
                wrap_classify = sys.modules[plugin.__name__ + ".overlay"].wrap_classify
                wrapped = wrap_classify(mod.classify_profile_api_error)
                cases = [
                    ("model_unavailable",
                     dict(error=_FreshError(429), status_code=429, message="Please upgrade your tier",
                          model="gemini-4-neon"),
                     "model_unavailable", "model_not_found", False),
                    ("rate_limited",
                     dict(error=_FreshError(429, 15), status_code=429, message="slow down",
                          model="gemini-4-neon"),
                     "rate_limited", "rate_limit", False),
                    ("unauthorized",
                     dict(error=_FreshError(401), status_code=401, message="token expired",
                          model="gemini-4-neon"),
                     "unauthorized", "auth", False),
                    ("not_entitled",
                     dict(error=_FreshError(402), status_code=402, message="no plan",
                          model="gemini-4-neon"),
                     "not_entitled", "billing", False),
                    ("scope_missing",
                     dict(error=None, status_code=403, model="gemini-4-neon",
                          body={"error": {"message": "missing scope", "details": [
                              {"@type": "type.googleapis.com/google.rpc.ErrorInfo",
                               "reason": "ACCESS_TOKEN_SCOPE_INSUFFICIENT"}]}}),
                     "scope_missing", "auth_permanent", False),
                    ("client_or_api_disabled",
                     dict(error=None, status_code=403, model="gemini-4-neon",
                          body={"error": {"message": "api off", "details": [
                              {"@type": "type.googleapis.com/google.rpc.ErrorInfo",
                               "reason": "SERVICE_DISABLED"}]}}),
                     "client_or_api_disabled", "auth_permanent", False),
                    ("unsupported_location",
                     dict(error=None, status_code=400, message="location is not supported",
                          model="gemini-4-neon"),
                     "unsupported_location", "region_blocked" if pkg == "google_035163eb" else "format_error", False),
                    ("stateless_required",
                     dict(error=None, status_code=400, message="stored interactions are not allowed",
                          model="gemini-4-neon"),
                     "stateless_required", "format_error", False),
                ]
                for label, kwargs, kind, reason, fallback in cases:
                    raw = mod.classify_profile_api_error(**kwargs)
                    got = wrapped(**kwargs)
                    self.assertIsNotNone(raw, label)
                    self.assertIsNotNone(got, label)
                    self.assertEqual(raw["reason"], reason, label)
                    self.assertEqual(got["reason"], reason, label)
                    self.assertEqual(raw["error_context"]["google_error_kind"], kind, label)
                    self.assertEqual(got["error_context"]["google_error_kind"], kind, label)
                    self.assertIs(raw["should_fallback"], fallback, label)
                    self.assertIs(got["should_fallback"], fallback, label)
                    self.assertEqual(raw, got, label)
                    if label == "rate_limited":
                        self.assertIs(raw["retryable"], True)
                        self.assertEqual(raw["error_context"]["retry_after_s"], 15)
                    if label == "unauthorized":
                        self.assertIs(raw["should_rotate_credential"], True)
                    self.assertIs(wrap_classify(lambda *a, _r=raw, **k: _r)(), raw,
                                  f"{label}: non-allowance wrapper must return the same object")
                none_raw = mod.classify_profile_api_error(
                    None, status_code=500, message="server error", model="gemini-4-neon")
                self.assertIsNone(none_raw)
                self.assertIsNone(wrapped(None, status_code=500, message="server error",
                                          model="gemini-4-neon"))

    def test_T5a_cooldown_contract_tracker_identity_and_no_account_store(self):
        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                text = (FIXTURES / pkg / "error_policy.py").read_text()
                self.assertIn("QuotaCooldownTracker", text)
                if pkg == "google_035163eb":
                    self.assertIn("os.O_CREAT | os.O_RDWR, 0o600", text)
                    self.assertIn("os.fchmod(fd, 0o600)", text)
                    account_store = importlib.import_module("google_035163eb.account_store")
                    calls_before = list(account_store.CALLS)
                    self.assertEqual(calls_before, [])
                class_method = mod.QuotaCooldownTracker.record_allowance_limit
                tracker_method = mod.DEFAULT_COOLDOWN_TRACKER.record_allowance_limit.__func__
                active_before = mod.QuotaCooldownTracker.active_decision
                plugin = _load_plugin_module()
                plugin.register(_FakeCtx())
                self.assertIs(mod.QuotaCooldownTracker.record_allowance_limit, class_method)
                self.assertIs(mod.DEFAULT_COOLDOWN_TRACKER.record_allowance_limit.__func__, tracker_method)
                self.assertIs(mod.QuotaCooldownTracker.active_decision, active_before)
                if pkg == "google_035163eb":
                    self.assertEqual(account_store.CALLS, calls_before,
                                     "overlay import/register must not touch account_store")

    def test_T5b_cooldown_contract_with_real_registry(self):
        _ensure_core()
        from providers import register_provider
        from providers.base import ProviderProfile

        for pkg, mod in self.mods.items():
            with self.subTest(fixture=pkg):
                if pkg == "google_035163eb":
                    account_store = importlib.import_module("google_035163eb.account_store")
                    calls_before = list(account_store.CALLS)
                    self.assertEqual(calls_before, [])
                prof = ProviderProfile(name="google-ai-ultra")
                prof.classify_api_error = mod.classify_profile_api_error
                register_provider(prof)
                class_method = mod.QuotaCooldownTracker.record_allowance_limit
                tracker_method = mod.DEFAULT_COOLDOWN_TRACKER.record_allowance_limit.__func__
                active_before = mod.QuotaCooldownTracker.active_decision
                plugin = _load_plugin_module()
                plugin.register(_FakeCtx())
                self.assertIs(mod.QuotaCooldownTracker.record_allowance_limit, class_method)
                self.assertIs(mod.DEFAULT_COOLDOWN_TRACKER.record_allowance_limit.__func__, tracker_method)
                self.assertIs(mod.QuotaCooldownTracker.active_decision, active_before)
                if pkg == "google_035163eb":
                    self.assertEqual(account_store.CALLS, calls_before,
                                     "overlay import/register must not touch account_store")

    def test_T9_fixture_provenance_and_pack_untouched(self):
        for pkg, expected in FIXTURES_BY_PKG.items():
            with self.subTest(fixture=pkg):
                data = (FIXTURES / pkg / "error_policy.py").read_bytes()
                self.assertEqual(len(data), expected["bytes"])
                self.assertEqual(hashlib.sha256(data).hexdigest(), expected["sha256"])
                blob = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
                self.assertEqual(blob, expected["blob"])
                pin_text = (FIXTURES / pkg / "PIN").read_text()
                for token in (expected["commit"], expected["blob"], expected["sha256"],
                              str(expected["bytes"]), "MIT"):
                    self.assertIn(token, pin_text)
                self.assertEqual(hashlib.sha256((FIXTURES / pkg / "LICENSE").read_bytes()).hexdigest(),
                                 "15557f5853f3906298ffc1da1b977def39b65bd7f7c63d6cc3d5161ea5c505e3")
        pack_text = (HERMES_DIR / "hermes-pack.yaml").read_text()
        pack = yaml.safe_load(pack_text)
        self.assertEqual(pack["version"], "1.5.0")
        commit = FIXTURES_BY_PKG["google_035163eb"]["commit"]
        self.assertNotIn(commit, pack_text)
        google_rows = [p for p in pack.get("plugins", []) if p.get("dir") == "google"]
        for row in google_rows:
            self.assertEqual(row.get("dir"), "google")
            self.assertEqual(row.get("ref"), commit)
            self.assertEqual(FIXTURES_BY_PKG["google_035163eb"]["sha256"],
                             hashlib.sha256((FIXTURES / "google_035163eb" / "error_policy.py").read_bytes()).hexdigest())


class CoreIntegrationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_fixture("google_035163eb")

    def setUp(self):
        _ensure_core()

    def _install_wrapped_profile(self, plugin=True):
        from providers import register_provider
        from providers.base import ProviderProfile
        mod = self.mod
        prof = ProviderProfile(name="google-ai-ultra")
        prof.classify_api_error = mod.classify_profile_api_error
        register_provider(prof)
        ctx = _FakeCtx()
        if plugin:
            _load_plugin_module().register(ctx)
        return prof, ctx

    def _allowance_error(self):
        decision = self.mod.classify_google_error(
            429, {"error": {"message": ALLOWANCE_MSG}}, 3600, model="gemini-4-neon")
        return self.mod.error_from_decision(decision, from_cooldown=False)

    def _turn_recovery_predicate(self, classified):
        import agent.turn_recovery as tr
        src = (CORE / "agent" / "turn_recovery.py").read_text()
        tree = ast.parse(src)
        found = None
        for node in ast.walk(tree):
            if not isinstance(node, ast.Assign):
                continue
            if not any(isinstance(t, ast.Name) and t.id == "_should_fallback" for t in node.targets):
                continue
            seg = ast.get_source_segment(src, node) or ""
            if "hook_declines_fallback" in seg and "usage_window" in seg:
                found = seg
                break
        self.assertIsNotNone(found, "turn_recovery _should_fallback predicate not found")
        self.assertIn("usage_window", found)
        self.assertIn("hook_declines_fallback", found)
        ns = {
            "is_rate_limited": classified.reason in tr._RATE_LIMIT_REASONS,
            "_wrapped_output_cap_budget": None,
            "_is_transport_failure": classified.reason in tr._TRANSPORT_FAILURE_REASONS,
            "retry_count": 0,
            "_err_ctx": dict(classified.error_context),
        }
        exec(compile(found, str(CORE / "agent" / "turn_recovery.py"), "exec"), ns)
        return ns["_should_fallback"]

    def _fake_agent(self, chain):
        return types.SimpleNamespace(
            provider="google-ai-ultra", model="gemini-4-neon", base_url="",
            _fallback_chain=list(chain), _fallback_index=0,
            _unavailable_fallback_keys=set(), _rate_limit_backoff_count=0,
            _rate_limited_until=0, _fallback_activated=False,
            _consecutive_stale_streams=0, _primary_runtime=None,
        )

    def _patch_fallback_modules(self, bind_fn):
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
            mock.patch.object(rb, "bind_route_entry", bind_fn),
            mock.patch.object(sme, "record_fallback", lambda **k: None),
        ]
        return patches

    def test_T6_core_walks_fallback_without_tool_replay(self):
        from agent.error_classifier import classify_api_error
        from agent.chat_completion_helpers import try_activate_fallback
        import agent.conversation_loop as conv
        import hermes_time

        prof, ctx = self._install_wrapped_profile(plugin=True)
        err = self._allowance_error()
        classified = classify_api_error(err, provider="google-ai-ultra", model="gemini-4-neon")
        self.assertEqual(classified.reason.value, "rate_limit")
        self.assertIs(classified.should_fallback, True)
        ectx = classified.error_context
        self.assertNotIn("hook_declines_fallback", ectx)
        self.assertNotIn("usage_window", ectx)
        self.assertEqual(ectx.get("google_error_kind"), "allowance_limit")
        self.assertIsInstance(ectx.get("reset_at"), float)
        self.assertIs(self._turn_recovery_predicate(classified), True)

        # Without the overlay the same vendor hook sets hook_declines_fallback and the predicate is False.
        prof.classify_api_error = self.mod.classify_profile_api_error
        raw = classify_api_error(err, provider="google-ai-ultra", model="gemini-4-neon")
        self.assertIs(raw.should_fallback, False)
        self.assertIs(raw.error_context.get("hook_declines_fallback"), True)
        self.assertNotIn("usage_window", raw.error_context)
        self.assertIs(self._turn_recovery_predicate(raw), False)
        self._install_wrapped_profile(plugin=True)

        tool_calls = []
        messages = [
            {"role": "user", "content": "check the board"},
            {"role": "assistant", "content": "", "tool_calls": [
                {"id": "call_1", "type": "function", "function": {"name": "kanban_show", "arguments": "{}"}}]},
            {"role": "tool", "tool_call_id": "call_1", "content": "{\"id\": \"t_1\"}"},
        ]
        snapshot = copy.deepcopy(messages)
        chain = [{"provider": "claude-subscription-directsdk-experimental", "model": "sonnet"}]
        agent = self._fake_agent(chain)

        def bind(agent, entry, provider, model, *, commit_pool_choice=True):
            old = (agent.model, agent.provider)
            agent.model, agent.provider = model, provider
            agent._fallback_activated = True
            return old

        patches = self._patch_fallback_modules(bind)
        for p in patches:
            p.start()
        try:
            activated = try_activate_fallback(agent, reason=classified.reason,
                                              reset_at=ectx["reset_at"])
            self.assertIs(activated, True)
            self.assertEqual(agent.provider, "claude-subscription-directsdk-experimental")
            self.assertEqual(agent._fallback_index, 1)
            self.assertEqual(tool_calls, [])
            self.assertEqual(messages, snapshot)
            remaining = agent._rate_limited_until - hermes_time.deadline_clock()
            self.assertAlmostEqual(remaining, 3600, delta=5)
            retry_state = types.SimpleNamespace(primary_recovery_attempted=True,
                                                restart_with_rebuilt_messages=False)
            active_prompt = conv._arm_fallback_restart(agent, messages, None, retry_state)
            self.assertIsNone(active_prompt)
            self.assertIs(retry_state.restart_with_rebuilt_messages, True)
            self.assertIs(retry_state.primary_recovery_attempted, False)
            self.assertEqual(messages, snapshot)
        finally:
            for p in patches:
                p.stop()

    def test_T7_chain_exhaustion_bounded_and_exit_75(self):
        from agent.chat_completion_helpers import try_activate_fallback
        from hermes_cli.turn_exit import turn_exit_code
        from agent.error_classifier import FailoverReason

        prof, ctx = self._install_wrapped_profile(plugin=True)
        err = self._allowance_error()
        classified = __import__("agent.error_classifier", fromlist=["classify_api_error"]).classify_api_error(
            err, provider="google-ai-ultra", model="gemini-4-neon")
        chain = [
            {"provider": "claude-subscription-directsdk-experimental", "model": "sonnet"},
            {"provider": "omniroute", "model": "openrouter/deepseek/deepseek-v4.1-flash-1214"},
        ]
        agent = self._fake_agent(chain)
        attempts = {"binds": 0}

        def fail_bind(agent, entry, provider, model, *, commit_pool_choice=True):
            attempts["binds"] += 1
            raise RuntimeError("route down")

        patches = self._patch_fallback_modules(fail_bind)
        for p in patches:
            p.start()
        try:
            self.assertIs(try_activate_fallback(agent, reason=classified.reason,
                                                reset_at=classified.error_context.get("reset_at")), False)
            self.assertEqual(attempts["binds"], len(chain))
            self.assertLessEqual(attempts["binds"], 1 + len(chain))
            self.assertEqual(agent._fallback_index, len(chain))
            self.assertIs(try_activate_fallback(agent, reason=FailoverReason.rate_limit), False)
            self.assertEqual(attempts["binds"], len(chain), "exhausted chain must not retry candidates")
        finally:
            for p in patches:
                p.stop()
        self.assertEqual(turn_exit_code({"failed": True, "failure_reason": "rate_limit"},
                                        kanban_worker=True), 75)


class T8FallbackChainTests(unittest.TestCase):
    def test_T8_no_gemini_or_api_key_route_in_google_primary_chains(self):
        for profile in ("default", "architect"):
            with self.subTest(profile=profile):
                cfg = yaml.safe_load((HERMES_DIR / "profiles" / profile / "config.yaml").read_text())
                model = cfg.get("model") or {}
                self.assertEqual(model.get("provider"), "google-ai-ultra")
                self.assertEqual(model.get("default"), "gemini-4-neon")
                chain = cfg.get("fallback_model") or []
                self.assertIsInstance(chain, list)
                self.assertTrue(chain, "fallback chain must not be empty")
                for entry in chain:
                    provider = str(entry.get("provider") or "").strip().lower()
                    model_name = str(entry.get("model") or "").strip().lower()
                    blob = f"{provider} {model_name}"
                    self.assertFalse(provider.startswith("gemini"), f"gemini provider route: {entry}")
                    self.assertNotEqual(provider, "google-ai-ultra", f"self fallback: {entry}")
                    self.assertNotIn("api-key", blob, f"api-key route: {entry}")
                    self.assertNotIn("api_key", blob, f"api_key route: {entry}")
                    self.assertFalse(model_name.startswith("gemini"), f"gemini model route: {entry}")


class PluginAudienceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = _load_build_module()
        cls.profiles = ["default", "architect", "builder"]

    def _root(self, yaml_text):
        tmp = Path(tempfile.mkdtemp(prefix="ch-allowance-aud-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        for name in ("alpha", "beta"):
            (tmp / "plugins" / name).mkdir(parents=True)
            (tmp / "plugins" / name / "plugin.yaml").write_text(f"name: {name}\n")
        if yaml_text is not None:
            (tmp / "plugin-audiences.yaml").write_text(yaml_text)
        return tmp

    def test_repo_plugin_audiences_covers_every_local_plugin(self):
        local = [p.name for p in sorted((HERMES_DIR / "plugins").iterdir())
                 if p.is_dir() and (p / "plugin.yaml").is_file()]
        names, audience = self.build.Build(HERMES_DIR, []).plugin_audiences(
            ["default", "architect", "builder", "verifier", "ops", "researcher", "curator"])
        self.assertEqual(names, local)
        self.assertEqual(set(audience), set(local))
        self.assertEqual(audience["profile-lab"], ["default"])
        self.assertEqual(audience["zz-google-ultra-allowance-fallback"], ["default", "architect"])

    def test_absent_file_keeps_default_only_behavior(self):
        root = self._root(None)
        names, audience = self.build.Build(root, []).plugin_audiences(self.profiles)
        self.assertEqual(names, ["alpha", "beta"])
        self.assertEqual(audience, {"alpha": ["default"], "beta": ["default"]})

    def test_valid_file_and_each_refusal_with_mutation_check(self):
        good = "alpha: [default]\nbeta: [default, architect]\n"
        valid_root = self._root(good)
        names, audience = self.build.Build(valid_root, []).plugin_audiences(self.profiles)
        self.assertEqual(names, ["alpha", "beta"])
        self.assertEqual(audience, {"alpha": ["default"], "beta": ["default", "architect"]})

        mutations = [
            ("unknown plugin", "alpha: [default]\nbeta: [default]\ngamma: [default]\n", "unknown plugin"),
            ("unknown profile", "alpha: [default]\nbeta: [default, ghost]\n", "unknown profile"),
            ("empty list", "alpha: []\nbeta: [default]\n", "non-empty list"),
            ("missing local plugin", "alpha: [default]\n", "does not list"),
            ("empty mapping", "{}\n", "non-empty mapping"),
            ("duplicate key", "alpha: [default]\nalpha: [architect]\nbeta: [default]\n", "duplicate key"),
        ]
        for label, yaml_text, needle in mutations:
            with self.subTest(case=label):
                root = self._root(yaml_text)
                with self.assertRaises(SystemExit) as caught:
                    self.build.Build(root, []).plugin_audiences(self.profiles)
                self.assertIn(needle, str(caught.exception), label)
                # Mutation check: the valid file passes on the same root.
                (root / "plugin-audiences.yaml").write_text(good)
                _, fixed = self.build.Build(root, []).plugin_audiences(self.profiles)
                self.assertEqual(fixed, {"alpha": ["default"], "beta": ["default", "architect"]})

    def test_symlinked_file_and_plugin_dir_refused(self):
        root = self._root(None)
        target = root / "real-audiences.yaml"
        target.write_text("alpha: [default]\nbeta: [default]\n")
        (root / "plugin-audiences.yaml").symlink_to(target)
        with self.assertRaises(SystemExit) as caught:
            self.build.Build(root, []).plugin_audiences(self.profiles)
        self.assertIn("symlink", str(caught.exception))
        (root / "plugin-audiences.yaml").unlink()
        (root / "plugin-audiences.yaml").write_text("alpha: [default]\nbeta: [default]\n")
        _, ok = self.build.Build(root, []).plugin_audiences(self.profiles)
        self.assertEqual(ok["alpha"], ["default"])
        # A symlinked local plugin directory is refused by the audience scan.
        root2 = self._root("alpha: [default]\n")
        shutil.rmtree(root2 / "plugins" / "beta")
        outside = root2.parent / (root2.name + "-outside")
        outside.mkdir()
        self.addCleanup(shutil.rmtree, outside, True)
        (root2 / "plugins" / "beta").symlink_to(outside)
        with self.assertRaises(SystemExit) as caught2:
            self.build.Build(root2, []).plugin_audiences(self.profiles)
        self.assertIn("symlink", str(caught2.exception))


if __name__ == "__main__":
    unittest.main()
