"""profile-lab — safe live agent character-sheet tools for Hermes default profile.

Complements bot-forge so the orchestrator can equip dynamically forged agents
with plugins, memory providers, non-secret model/toolset/HTTP-MCP settings,
bubblewrap sandboxing, 0600 OPENAI_API_KEY env sync (never printed), and
Group Chat / delegation routing — directly from chat, without CI/CD wait.

Hard fail-closed boundaries:
- Never mutates 'default' or Git-managed core profiles (architect, builder,
  verifier, ops, researcher, curator).
- Never allows weakening terminal/bubblewrap/hooks or reinstalling protected
  security plugins (bubblewrap, hermes-security, write-gate, profile-lab, bot-forge).
- Never inherits container secret env vars into child subprocesses; scrubs
  secret-like patterns from returned outputs.
- HTTP(S)-only MCP registration (no arbitrary stdio command execution, no
  embedded credentials or secret query params).
- Realpath + symlink-checked read-only binds strictly under allowlisted knowledge subdirs of /opt/hermes-ro/.
"""

from __future__ import annotations

import json
import os
import posixpath
import re
import secrets
import stat
import subprocess
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import yaml

DATA_ROOT = Path(os.environ.get("HERMES_HOME") or "/opt/data")
RO_BIND_ROOT = Path(os.environ.get("HERMES_RO_ROOT") or "/opt/hermes-ro")
BUBBLEWRAP_SHA = "e4bebe24b33aabd1680aec8409b6d79699b3a8d0"
OMNIROUTE_V1 = "http://omniroute-llm:20128/v1"
DEEPSEEK_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1214"
SANDBOX_PROFILE = "restricted"
SANDBOX_CWD = "/var/tmp/hermes-sandbox-work"
SANDBOX_MEMORY_MB = 2048
WEB_BACKEND = "parallel"
GUARD_HOOK = "/opt/data/hooks/central_hub_guard.sh"
DEFAULT_NOTEBOOK_BIND = "/opt/hermes-ro/agent-notebook"

CORE_PROFILES = frozenset({"architect", "builder", "verifier", "ops", "researcher", "curator"})
PROFILE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
PLUGIN_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
MCP_NAME_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$")
SAFE_ENV_KEYS = ("PATH", "HOME", "LANG", "LC_ALL", "TZ", "TMPDIR", "SSL_CERT_FILE", "REQUESTS_CA_BUNDLE", "UV_CACHE_DIR")


def _load_remote_only():
    """Load the sibling policy module without requiring a package import."""
    import importlib.machinery
    import importlib.util

    path = str(Path(__file__).resolve().parent / "remote_only.py")
    loader = importlib.machinery.SourceFileLoader("profile_lab_remote_only", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("profile_lab_remote_only", loader))
    loader.exec_module(module)
    return module


_remote = _load_remote_only()


def omniroute_provider() -> dict[str, Any]:
    """OmniRoute block profile_wire writes. The implicit model is remote; local-first stays catalog-only."""
    return {
        "api": OMNIROUTE_V1,
        "key_env": "OPENAI_API_KEY",
        "transport": "chat_completions",
        "default_model": _remote.REMOTE_OMNIROUTE_MODEL,
        "models": {"local-first": {}, _remote.REMOTE_OMNIROUTE_MODEL: {}},
    }

# The tools that make and change agents. Only default holds them: a forged agent must not forge or rewire others.
ADMIN_PLUGINS = ("bot-forge", "profile-lab")
LCM_PLUGIN = "hermes-lcm-x"
PROTECTED_PLUGINS = frozenset({"bubblewrap", "hermes-security", "write-gate", "profile-lab", "bot-forge"})
ALLOWED_CONFIG_ROOTS = frozenset({
    "memory",
    "model",
    "fallback_model",
    "auxiliary",
    "platform_toolsets",
    "skills",
    "providers",
    "context",
    "web",
})
SECRET_KEY_WORDS = ("secret", "token", "password", "api_key", "apikey", "credential", "private_key", "authorization", "auth_header", "cookie")
ALLOWED_RO_BIND_ROOT = "/opt/hermes-ro"
ALLOWED_RO_KNOWLEDGE_SUBDIRS = frozenset({"agent-notebook", "graphify-out", "interoperable-context"})
REDACT_RE = re.compile(r"(?i)(?:bearer\s+\S+|(?:api[_-]?key|token|password|secret|authorization)\s*[:=]\s*\S+|sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{20,})")


def _clean_env() -> dict[str, str]:
    """Minimal allowlisted environment — never forwards container secret env vars to child CLIs."""
    env = {k: os.environ[k] for k in SAFE_ENV_KEYS if k in os.environ}
    env["HERMES_HOME"] = str(DATA_ROOT)
    return env


def _scrub(text: str, limit: int = 600) -> str:
    return REDACT_RE.sub("[redacted]", text or "")[-limit:]


def _run_hermes(args: list[str], *, timeout: int = 60) -> tuple[int, str, str]:
    proc = subprocess.run(
        ["hermes", *args],
        env=_clean_env(),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def _validate_profile(profile: str, *, allow_default: bool = False, allow_core: bool = False) -> Path:
    if not isinstance(profile, str) or not PROFILE_RE.fullmatch(profile):
        raise ValueError(f"invalid profile name {profile!r}")
    if profile == "default":
        if not allow_default:
            raise ValueError("refusing to mutate 'default' through profile-lab")
        return DATA_ROOT
    if profile in CORE_PROFILES and not allow_core:
        raise ValueError(f"refusing to mutate git-managed core profile '{profile}'; use profile-lab on dynamic forged profiles only")
    profiles_dir = DATA_ROOT / "profiles"
    if profiles_dir.is_symlink() or not profiles_dir.is_dir():
        raise ValueError("profiles directory is missing or a symlink")
    pdir = profiles_dir / profile
    if pdir.is_symlink() or not pdir.is_dir():
        raise ValueError(f"profile '{profile}' does not exist or is a symlink")
    cfg = pdir / "config.yaml"
    if cfg.is_symlink() or not cfg.is_file():
        raise ValueError(f"profile '{profile}' has no regular config.yaml")
    return pdir


def _check_config_key(key: str) -> None:
    if not isinstance(key, str) or not key or any(c.isspace() or c in "\x00;" for c in key):
        raise ValueError(f"invalid config key {key!r}")
    parts = key.split(".")
    if any(not p for p in parts):
        raise ValueError(f"malformed config key {key!r}")
    if any(any(w in p.lower() for w in SECRET_KEY_WORDS) for p in parts):
        raise ValueError(f"refusing secret-bearing config key {key!r}")
    root = parts[0]
    if root == "plugins":
        # Never allow setting bare 'plugins' or 'plugins.entries' (would allow replacing bubblewrap).
        if len(parts) < 3 or parts[1] != "entries":
            raise ValueError(f"refusing parent plugins key {key!r}; target plugins.entries.<plugin>.<setting>")
        if parts[2] in PROTECTED_PLUGINS:
            raise ValueError(f"refusing to modify protected plugin config key {key!r}")
        return
    if root not in ALLOWED_CONFIG_ROOTS:
        raise ValueError(f"config key {key!r} is outside allowed character-sheet keys")


def _has_secret_key(obj: Any) -> bool:
    if isinstance(obj, dict):
        for k, v in obj.items():
            kl = str(k).lower()
            if any(w in kl for w in SECRET_KEY_WORDS):
                return True
            if _has_secret_key(v):
                return True
    elif isinstance(obj, list):
        return any(_has_secret_key(v) for v in obj)
    elif isinstance(obj, str):
        low = obj.lower()
        if any(p in low for p in ("bearer ", "mem0_api_key", "sk-", "ghp_")):
            return True
    return False


def _encode_config_val(value: Any) -> str:
    if isinstance(value, str) and (value == "" or yaml.safe_load(value) == value):
        return value
    return json.dumps(value)


def _sync_env_key_atomic(profile_dir: Path, var: str) -> bool:
    """Copy a container env var (e.g. OPENAI_API_KEY) into 0600 <profile>/.env without ever returning its value."""
    val = os.environ.get(var, "")
    if not val or "\n" in val or "\r" in val or "\x00" in val:
        return False
    dflags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    hfd = os.open(str(profile_dir), dflags)
    try:
        raw_bytes = b""
        existing_mode = None
        try:
            ffd = os.open(".env", os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0), dir_fd=hfd)
        except FileNotFoundError:
            ffd = None
        if ffd is not None:
            try:
                st = os.fstat(ffd)
                if not stat.S_ISREG(st.st_mode):
                    raise ValueError(f"{profile_dir}/.env is not a regular file")
                existing_mode = st.st_mode & 0o777
                fh = os.fdopen(ffd, "rb")
            except Exception:
                os.close(ffd)
                raise
            with fh:
                raw_bytes = fh.read()
        text = raw_bytes.decode("utf-8", errors="replace")
        lines = text[:-1].split("\n") if text.endswith("\n") else (text.split("\n") if text else [])
        pat = re.compile(r"^\s*(?:export\s+)?[\x27\x22]?" + re.escape(var) + r"[\x27\x22]?\s*=")
        want_line = f"{var}={val}"
        out, found = [], False
        for line in lines:
            if pat.match(line):
                if not found:
                    out.append(want_line)
                    found = True
            else:
                out.append(line)
        if not found:
            out.append(want_line)
        new_bytes = ("\n".join(out) + "\n").encode("utf-8")
        if existing_mode == 0o600 and raw_bytes == new_bytes:
            return False
        tmp_name = f".profile-lab-env.{secrets.token_hex(8)}"
        tfd = os.open(tmp_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=hfd)
        try:
            with os.fdopen(tfd, "wb") as tfh:
                tfh.write(new_bytes)
                tfh.flush()
                os.fchmod(tfh.fileno(), 0o600)
            os.rename(tmp_name, ".env", src_dir_fd=hfd, dst_dir_fd=hfd)
        except Exception:
            try:
                os.unlink(tmp_name, dir_fd=hfd)
            except OSError:
                pass
            raise
        return True
    finally:
        os.close(hfd)


def _validate_ro_binds(extra: list[str] | None, *, knowledge_root: Path | None = None) -> list[dict[str, Any]]:
    """Validate all read-only binds (including default agent-notebook) strictly under allowlisted knowledge subdirs of /opt/hermes-ro/ (realpath + zero symlinks)."""
    binds: list[str] = []
    root_path = knowledge_root if knowledge_root is not None else RO_BIND_ROOT
    for raw in [DEFAULT_NOTEBOOK_BIND, *(extra or [])]:
        if not isinstance(raw, str) or not raw.startswith("/") or "\x00" in raw:
            raise ValueError(f"invalid read-only bind path {raw!r}")
        if ".." in raw.split("/"):
            raise ValueError(f"path traversal refused in bind {raw!r}")
        norm = posixpath.normpath(raw)
        if not norm.startswith(ALLOWED_RO_BIND_ROOT + "/"):
            raise ValueError(f"read-only bind {raw!r} must be a subdirectory under {ALLOWED_RO_BIND_ROOT}/")
        rel = norm[len(ALLOWED_RO_BIND_ROOT) + 1:]
        top_subdir = rel.split("/", 1)[0]
        if top_subdir not in ALLOWED_RO_KNOWLEDGE_SUBDIRS:
            raise ValueError(
                f"read-only bind {raw!r} is outside allowlisted knowledge subdirectories "
                f"({', '.join(sorted(ALLOWED_RO_KNOWLEDGE_SUBDIRS))})"
            )
        if root_path.is_symlink() or not root_path.is_dir():
            raise ValueError(f"knowledge root {root_path} is missing or a symlink")
        cur = root_path
        for seg in (rel.split("/") if rel else []):
            cur = cur / seg
            if cur.is_symlink():
                raise ValueError(f"refusing symlinked path segment in bind {raw!r}")
        if not cur.exists():
            raise ValueError(f"read-only bind target {raw!r} does not exist")
        real_root = os.path.realpath(str(root_path))
        real_target = os.path.realpath(str(cur))
        if os.path.commonpath([real_root, real_target]) != real_root:
            raise ValueError(f"read-only bind {raw!r} resolves outside {ALLOWED_RO_BIND_ROOT}/")
        if norm not in binds:
            binds.append(norm)
    return [{"src": p, "readonly": True} for p in binds]


def _load_default_config() -> dict[str, Any]:
    cfg = DATA_ROOT / "config.yaml"
    if cfg.is_symlink() or not cfg.is_file():
        raise ValueError("default config.yaml is missing or a symlink")
    return yaml.safe_load(cfg.read_text()) or {}


def handle_profile_plugins(args: dict[str, Any], **kwargs: Any) -> str:
    action = str(args.get("action") or "").strip().lower()
    if action == "search":
        query = str(args.get("query") or args.get("plugin") or "").strip()
        cmd = ["plugins", "search", "--json"]
        if query:
            cmd.append(query)
        rc, out, err = _run_hermes(cmd, timeout=60)
        if rc != 0:
            return json.dumps({"ok": False, "error": _scrub(err or out, 400)})
        try:
            items = json.loads(out)
            if isinstance(items, dict):
                items = items.get("plugins") or items.get("results") or []
            trimmed = [
                {
                    "name": _scrub(str(it.get("name") or ""), 120),
                    "repo": _scrub(str(it.get("repo") or ""), 200),
                    "description": _scrub(str(it.get("description") or ""), 140),
                }
                for it in items[:25]
                if isinstance(it, dict)
            ]
            return json.dumps({"ok": True, "count": len(items), "results": trimmed})
        except ValueError:
            return json.dumps({"ok": True, "output": _scrub(out, 1500)})

    profile = str(args.get("profile") or "").strip()
    is_read = action == "list"
    try:
        _validate_profile(profile, allow_default=is_read, allow_core=is_read)
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "list":
        rc, out, err = _run_hermes([*pflag, "plugins", "list", "--json"], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "output": _scrub(out, 4000) if rc == 0 else _scrub(err, 400)})

    plugin = str(args.get("plugin") or "").strip()
    if not PLUGIN_RE.fullmatch(plugin):
        return json.dumps({"ok": False, "error": f"invalid plugin name {plugin!r}"})

    if plugin in PROTECTED_PLUGINS:
        return json.dumps({"ok": False, "error": f"refusing to {action} protected security/platform plugin '{plugin}'"})

    if action == "install":
        cmd = [*pflag, "plugins", "install", plugin, "--yes-deps"]
        ref = str(args.get("ref") or "").strip()
        if ref:
            if not SHA_RE.fullmatch(ref):
                return json.dumps({"ok": False, "error": "ref must be a 40-char hex commit SHA"})
            cmd += ["--ref", ref]
        if args.get("enable", True):
            cmd.append("--enable")
        rc, out, err = _run_hermes(cmd, timeout=240)
        if rc != 0:
            return json.dumps({"ok": False, "profile": profile, "plugin": plugin, "error": _scrub(err or out, 500)})
        vrc, _, verr = _run_hermes(["pm", "install", "venv"], timeout=240)
        return json.dumps({
            "ok": vrc == 0,
            "profile": profile,
            "plugin": plugin,
            "venv_synced": vrc == 0,
            "output": _scrub(out or verr, 500),
        })

    if action in ("enable", "disable", "remove"):
        rc, out, err = _run_hermes([*pflag, "plugins", action, plugin], timeout=90)
        if rc == 0 and action == "remove":
            _run_hermes(["pm", "install", "venv"], timeout=180)
        return json.dumps({"ok": rc == 0, "profile": profile, "action": action, "plugin": plugin, "output": _scrub(out or err, 400)})

    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use list, search, install, enable, disable, remove"})


def handle_profile_configure(args: dict[str, Any], **kwargs: Any) -> str:
    profile = str(args.get("profile") or "").strip()
    action = str(args.get("action") or "").strip().lower()
    key = str(args.get("key") or "").strip()
    is_read = action == "get"
    try:
        _validate_profile(profile, allow_default=is_read, allow_core=is_read)
        _check_config_key(key)
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "get":
        rc, out, err = _run_hermes([*pflag, "config", "get", key], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "key": key, "value": _scrub(out, 1500) if rc == 0 else None, "error": "" if rc == 0 else _scrub(err, 300)})
    if action == "set":
        if "value" not in args:
            return json.dumps({"ok": False, "error": "value is required for action='set'"})
        val = args["value"]
        if _has_secret_key(val):
            return json.dumps({"ok": False, "error": "refusing inline credentials in config.yaml"})
        rc, out, err = _run_hermes([*pflag, "config", "set", key, _encode_config_val(val)], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "key": key, "output": _scrub(out or err, 300)})
    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use get or set"})


def _update_default_routes(rooms: dict[str, str], routes: list[dict[str, Any]], prev_rooms: dict[str, str]) -> tuple[bool, str]:
    rc1, _, err1 = _run_hermes(["config", "set", "hosted_rooms.profiles", json.dumps(rooms)], timeout=30)
    if rc1 != 0:
        return False, f"hosted_rooms.profiles update failed: {_scrub(err1, 250)}"
    rc2, _, err2 = _run_hermes(["config", "set", "delegation.backends.profile_routes.profiles", json.dumps(routes)], timeout=30)
    if rc2 != 0:
        rb_rc, _, rb_err = _run_hermes(["config", "set", "hosted_rooms.profiles", json.dumps(prev_rooms)], timeout=30)
        if rb_rc == 0:
            return False, f"delegation routes update failed (rolled back hosted_rooms): {_scrub(err2, 250)}"
        return False, f"delegation routes update failed AND hosted_rooms rollback failed ({_scrub(rb_err, 120)}): {_scrub(err2, 200)}"
    return True, ""


def _load_profile_config(pdir: Path) -> dict[str, Any]:
    doc = yaml.safe_load((pdir / "config.yaml").read_text()) or {}
    if not isinstance(doc, dict):
        raise ValueError("profile config.yaml is not a mapping")
    return doc


def _section(doc: Any, *path: str) -> dict[str, Any]:
    for key in path:
        doc = doc.get(key) if isinstance(doc, dict) else None
    return doc if isinstance(doc, dict) else {}


def _admin_plugin_state(pdir: Path, name: str) -> tuple[bool, bool, bool]:
    """(its folder or a symlink is there, it is in plugins.enabled, its plugins.entries row is not disabled)."""
    plugins = _section(_load_profile_config(pdir), "plugins")
    enabled = plugins.get("enabled")
    entry = _section(plugins, "entries").get(name)
    path = pdir / "plugins" / name
    return (
        path.is_symlink() or path.exists(),
        isinstance(enabled, list) and name in enabled,
        entry is not None and not (isinstance(entry, dict) and entry.get("enabled") is False),
    )


def _strip_admin_plugins(profile: str, pdir: Path) -> tuple[list[str], str]:
    """Take bot-forge and profile-lab off a forged profile (bot-forge can clone them from default), then read the
    profile back: anything left is an error, so the profile is never seated with them."""
    steps: list[str] = []
    for name in ADMIN_PLUGINS:
        present, enabled, entry_on = _admin_plugin_state(pdir, name)
        if not (present or enabled or entry_on):
            continue
        path = pdir / "plugins" / name
        cmds = []
        if enabled:
            cmds.append(["plugins", "disable", name])
        if entry_on:
            cmds.append(["config", "set", f"plugins.entries.{name}.enabled", "false"])
        if path.is_symlink():
            path.unlink()
        elif present:
            cmds.append(["plugins", "remove", name])
        for cmd in cmds:
            rc, _, err = _run_hermes(["-p", profile, *cmd], timeout=90)
            if rc != 0:
                return steps, f"could not take admin plugin {name} off '{profile}': {_scrub(err, 250)}"
        if any(_admin_plugin_state(pdir, name)):
            return steps, f"admin plugin {name} is still on '{profile}' after removing it"
        steps.append(f"removed_admin_plugin_{name}")
    return steps, ""


def _has_own_mem0(profile: str, pdir: Path) -> bool:
    """True when the profile's mem0.json names its own agent and its own Qdrant collection, not a cloned one."""
    path = pdir / "mem0.json"
    if path.is_symlink() or not path.is_file():
        return False
    try:
        cfg = json.loads(path.read_text())
    except ValueError:
        return False
    store = _section(cfg, "oss", "vector_store", "config")
    return isinstance(cfg, dict) and cfg.get("agent_id") == profile and store.get("collection_name") == f"hermes_{profile}"


def handle_profile_wire(args: dict[str, Any], **kwargs: Any) -> str:
    profile = str(args.get("profile") or "").strip()
    action = str(args.get("action") or "wire").strip().lower()
    if action == "status":
        doc = _load_default_config()
        rooms = (doc.get("hosted_rooms") or {}).get("profiles") or {}
        routes = ((doc.get("delegation") or {}).get("backends") or {}).get("profile_routes", {}).get("profiles") or []
        return json.dumps({"ok": True, "hosted_rooms_profiles": sorted(rooms.keys()), "delegation_routes": [r.get("name") for r in routes if isinstance(r, dict)]})

    if action == "unwire":
        if not PROFILE_RE.fullmatch(profile) or profile == "default" or profile in CORE_PROFILES:
            return json.dumps({"ok": False, "error": f"refusing to unwire core or invalid profile {profile!r}"})
        doc = _load_default_config()
        prev_rooms = dict((doc.get("hosted_rooms") or {}).get("profiles") or {})
        rooms = {k: v for k, v in prev_rooms.items() if k != profile}
        routes = [
            r for r in (((doc.get("delegation") or {}).get("backends") or {}).get("profile_routes", {}).get("profiles") or [])
            if not (isinstance(r, dict) and r.get("name") == profile)
        ]
        ok, err = _update_default_routes(rooms, routes, prev_rooms)
        if not ok:
            return json.dumps({"ok": False, "profile": profile, "error": err})
        return json.dumps({"ok": True, "profile": profile, "unwired": True})

    if action != "wire":
        return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use wire, unwire, or status"})

    try:
        pdir = _validate_profile(profile, allow_default=False, allow_core=False)
        binds = _validate_ro_binds(args.get("binds_ro"), knowledge_root=RO_BIND_ROOT)
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    steps: list[str] = []
    # 1. Ensure native bubblewrap plugin at exact pinned SHA (never a symlink)
    plugins_dir = pdir / "plugins"
    if plugins_dir.is_symlink():
        return json.dumps({"ok": False, "error": f"refusing symlinked plugins folder in profile '{profile}'"})
    bw_dir = plugins_dir / "bubblewrap"
    if bw_dir.is_symlink():
        bw_dir.unlink()
        steps.append("removed_bubblewrap_symlink")
    meta_path = plugins_dir / ".install-metadata.json"
    meta_rev = None
    if meta_path.is_file() and not meta_path.is_symlink():
        try:
            meta_rev = (json.loads(meta_path.read_text()).get("bubblewrap") or {}).get("revision")
        except ValueError:
            meta_rev = None
    if not bw_dir.is_dir() or meta_rev != BUBBLEWRAP_SHA:
        cmd = ["-p", profile, "plugins", "install", "bubblewrap", "--ref", BUBBLEWRAP_SHA, "--enable", "--yes-deps"]
        if bw_dir.exists() or meta_rev is not None:
            cmd.append("--force")
        rc, _, err = _run_hermes(cmd, timeout=180)
        if rc != 0:
            return json.dumps({"ok": False, "error": f"bubblewrap install failed: {_scrub(err, 300)}"})
        steps.append("installed_pinned_bubblewrap")
    else:
        rc, _, err = _run_hermes(["-p", profile, "plugins", "enable", "bubblewrap"], timeout=30)
        if rc != 0:
            return json.dumps({"ok": False, "error": f"bubblewrap enable failed: {_scrub(err, 300)}"})

    # 2. Take the admin plugins off, so a forged profile can't forge or rewire others
    try:
        admin_steps, err = _strip_admin_plugins(profile, pdir)
        current = _load_profile_config(pdir)
    except (ValueError, OSError, yaml.YAMLError) as exc:
        return json.dumps({"ok": False, "error": _scrub(f"profile config could not be read: {exc}", 250)})
    if err:
        return json.dumps({"ok": False, "error": err})
    steps.extend(admin_steps)

    # 3. Enforce bubblewrap deny-all + guard hook + OmniRoute provider + auto-titles + autonomy limits
    omniroute_cfg = omniroute_provider()
    title_cfg = {
        "enabled": True,
        "model_upgrade_enabled": True,
        "provider": "omniroute",
        "model": DEEPSEEK_MODEL,
        "timeout": 30,
    }
    hooks_cfg = [{
        "matcher": "terminal|read_file|write_file|patch|search_files|execute_code",
        "command": GUARD_HOOK,
        "timeout": 5,
        "fail_closed": True,
    }]
    settings = [
        ("terminal.backend", "bubblewrap"),
        ("terminal.cwd", SANDBOX_CWD),
        ("plugins.entries.bubblewrap.enabled", True),
        ("plugins.entries.bubblewrap.settings.profile", SANDBOX_PROFILE),
        ("plugins.entries.bubblewrap.settings.home_default_deny", "all"),
        ("plugins.entries.bubblewrap.settings.memory_mb", SANDBOX_MEMORY_MB),
        ("plugins.entries.bubblewrap.settings.home_allow", []),
        ("plugins.entries.bubblewrap.settings.binds", binds),
        ("web.backend", WEB_BACKEND),
        ("web.search_backend", WEB_BACKEND),
        ("web.extract_backend", WEB_BACKEND),
        ("web.keyless_fallback", True),
        ("web.keyless_rescue", True),
        ("hooks.pre_tool_call", hooks_cfg),
        ("hooks_auto_accept", True),
        ("providers.omniroute", omniroute_cfg),
        ("auxiliary.title_generation", title_cfg),
        ("goals.max_turns", 150),
        ("agent.max_turns", 150),
        ("loops.max_ticks", 0),
        ("tool_output.max_bytes", 200000),
    ]
    # LCM-X only where its plugin really is, and never over an engine someone chose.
    lcm_dir = plugins_dir / LCM_PLUGIN
    if lcm_dir.is_dir() and not lcm_dir.is_symlink() and _section(current, "context").get("engine") in (None, "", "lcm-x"):
        settings += [(f"plugins.entries.{LCM_PLUGIN}.enabled", True), ("context.engine", "lcm-x")]
        steps.append("lcm_x_context")
    # A clone of default inherits memory.provider mem0. Without its own collection it would share default's memories
    # or fail, so it goes back to built-in memory.
    if _section(current, "memory").get("provider") == "mem0" and not _has_own_mem0(profile, pdir):
        settings.append(("memory.provider", ""))
        steps.append("reset_inherited_mem0")
    kept_fallback = _remote.drop_local_chat_routes(current.get("fallback_model"))
    raw_fallback = []
    for entry in current.get("fallback_model") or []:
        if isinstance(entry, dict):
            raw_fallback.append(_remote.route_identity(entry))
    if [(item["provider"], item["model"]) for item in kept_fallback] != raw_fallback:
        settings.append(("fallback_model", kept_fallback))
        steps.append("stripped_local_chat_fallback")
    for k, v in settings:
        rc, _, err = _run_hermes(["-p", profile, "config", "set", k, _encode_config_val(v)], timeout=30)
        if rc != 0:
            return json.dumps({"ok": False, "error": f"config set {k} failed: {_scrub(err, 250)}"})
    steps.append("enforced_sandbox_and_omniroute")

    # 4. Sync OPENAI_API_KEY into 0600 .env (never printed)
    if _sync_env_key_atomic(pdir, "OPENAI_API_KEY"):
        steps.append("synced_0600_env_key")

    # 5. Seat into default's hosted_rooms.profiles + delegation profile_routes atomically with rollback
    doc = _load_default_config()
    prev_rooms = dict((doc.get("hosted_rooms") or {}).get("profiles") or {})
    rooms = dict(prev_rooms)
    rooms[profile] = f"/opt/data/profiles/{profile}"

    desc = str(args.get("description") or f"Dynamic specialist profile '{profile}' forged live by default.").strip()[:200]
    routes = [
        r for r in (((doc.get("delegation") or {}).get("backends") or {}).get("profile_routes", {}).get("profiles") or [])
        if isinstance(r, dict) and r.get("name") != profile
    ]
    routes.append({"name": profile, "description": desc})
    ok, err = _update_default_routes(rooms, routes, prev_rooms)
    if not ok:
        return json.dumps({"ok": False, "error": err})
    steps.append("seated_group_chats_and_delegation")

    return json.dumps({"ok": True, "profile": profile, "steps": steps, "binds_ro": [b["src"] for b in binds]})


def handle_profile_mcp(args: dict[str, Any], **kwargs: Any) -> str:
    profile = str(args.get("profile") or "").strip()
    action = str(args.get("action") or "list").strip().lower()
    is_read = action in ("list", "test")
    try:
        _validate_profile(profile, allow_default=is_read, allow_core=is_read)
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "list":
        rc, out, err = _run_hermes([*pflag, "mcp", "list"], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "output": _scrub(out or err, 1500)})

    name = str(args.get("name") or "").strip()
    if not MCP_NAME_RE.fullmatch(name):
        return json.dumps({"ok": False, "error": f"invalid MCP server name {name!r}"})

    if action in ("test", "remove", "enable", "disable"):
        rc, out, err = _run_hermes([*pflag, "mcp", action, name], timeout=45)
        return json.dumps({"ok": rc == 0, "profile": profile, "action": action, "name": name, "output": _scrub(out or err, 800)})

    if action == "add":
        if "command" in args and args["command"] is not None:
            return json.dumps({"ok": False, "error": "stdio command MCP registration is refused; register HTTP(S) MCP URLs only"})
        url = str(args.get("url") or "").strip()
        if not url or any(c.isspace() for c in url):
            return json.dumps({"ok": False, "error": "a valid http(s) url is required for action='add'"})
        parsed = urlsplit(url)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            return json.dumps({"ok": False, "error": "url must use http or https with a valid hostname"})
        if parsed.username is not None or parsed.password is not None:
            return json.dumps({"ok": False, "error": "embedded credentials in MCP URL are refused"})
        if parsed.query or parsed.fragment:
            return json.dumps({"ok": False, "error": "query parameters and fragments in MCP URL are refused; provide a clean base endpoint URL"})
        rc, out, err = _run_hermes([*pflag, "mcp", "add", name, url], timeout=45)
        return json.dumps({"ok": rc == 0, "profile": profile, "name": name, "output": _scrub(out or err, 500)})

    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use list, test, add, remove, enable, disable"})


# --- profile_rooms: default-only Group Chat room management over the canonical gateway ---
# Every addition for this tool lives in this block so it rebases cleanly onto parallel edits.

import asyncio as _asyncio
import uuid as _uuid
from concurrent.futures import ThreadPoolExecutor as _ThreadPoolExecutor

ROOM_ACTIONS = ("list", "get", "create", "add_member", "remove_member", "rename", "set_context")
ROOM_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")
ROOM_HANDLE_RE = ROOM_ID_RE
ROOM_MEMBER_FIELDS = frozenset({"profile", "handle", "display_name"})
ROOM_RESERVED_HANDLES = frozenset({"all", "everyone"})
ROOM_ROUTING_MODES = ("everyone", "lead", "auto")
ROOM_MIN_MEMBERS, ROOM_MAX_MEMBERS = 2, 6
ROOM_MAX_NAME_CHARS = 200
ROOM_MAX_PURPOSE_CHARS = 500
ROOM_MAX_NOTES_BYTES = 4096
ROOM_MAX_LABEL_CHARS = 200


class RoomGatewayError(RuntimeError):
    """A bounded, caller-safe refusal or transport failure from the local gateway."""

    def __init__(self, reason: str, detail: str = "") -> None:
        self.reason = str(reason)[:80] or "gateway_error"
        self.detail = str(detail)[:400]
        super().__init__(self.detail or self.reason)


def _active_hermes_home() -> Path | None:
    try:
        from hermes_constants import get_hermes_home

        home = get_hermes_home()
    except Exception:
        home = os.environ.get("HERMES_HOME")
    return Path(str(home)).expanduser() if home else None


def _is_default_runtime() -> bool:
    """True only for the live default Hermes profile (never a named or forged profile)."""
    env_profile = (os.environ.get("HERMES_PROFILE") or "").strip()
    if env_profile and env_profile != "default":
        return False
    data = Path(DATA_ROOT)
    if data.name == "profiles" or data.parent.name == "profiles":
        return False
    home = _active_hermes_home()
    if home is not None:
        if home.name == "profiles" or home.parent.name == "profiles":
            return False
        try:
            from hermes_constants import profile_name_for_home

            name = profile_name_for_home(home)
        except Exception:
            name = None
        if name not in (None, "default"):
            return False
    return True


def _require_default_caller() -> None:
    if not _is_default_runtime():
        raise ValueError("profile_rooms is available on the default profile only")


def _run_coroutine(coro: Any) -> Any:
    try:
        _asyncio.get_running_loop()
    except RuntimeError:
        return _asyncio.run(coro)
    with _ThreadPoolExecutor(max_workers=1) as pool:
        return pool.submit(_asyncio.run, coro).result()


def _room_gateway_discovery() -> Any:
    from hermes_cli.gateway_runtime import discover_gateway_endpoint

    return discover_gateway_endpoint(Path(DATA_ROOT), timeout=5)


def _room_exception_reason(exc: BaseException) -> str:
    reason = getattr(exc, "reason", None)
    if isinstance(reason, str) and reason:
        return reason[:80]
    text = str(exc).strip()
    if re.fullmatch(r"[A-Za-z0-9_]{1,80}", text):
        return text
    return type(exc).__name__


def _gateway_rpc(method: str, params: dict[str, Any], *, timeout: float = 20.0) -> Any:
    """One JSON-RPC call over the canonical local gateway socket + loopback WebSocket."""
    discovery = _room_gateway_discovery()
    endpoint = getattr(discovery, "endpoint", None)
    if getattr(discovery, "state", None) != "ready" or endpoint is None:
        reason = getattr(discovery, "reason_code", None) or getattr(discovery, "state", None) or "gateway_unavailable"
        raise RoomGatewayError(str(reason), str(getattr(discovery, "detail", "") or ""))
    try:
        from gateway.session_contract import CANONICAL_GATEWAY_PROTOCOL
        from hermes_cli.gateway_client import (
            GatewayClient,
            _session_ticket,
            gateway_owner_keepalive,
            gateway_ws_target,
        )
        from websockets.asyncio.client import connect

        ticket = _session_ticket(Path(DATA_ROOT), endpoint, scope="host")
        url, protocols = gateway_ws_target(endpoint, ticket)

        async def call() -> Any:
            keepalive = gateway_owner_keepalive(url)
            async with connect(
                url,
                subprotocols=protocols,
                open_timeout=10,
                proxy=None,
                **keepalive,
            ) as ws:
                if getattr(ws, "subprotocol", None) != CANONICAL_GATEWAY_PROTOCOL:
                    raise RoomGatewayError("gateway_protocol_mismatch", "Gateway protocol mismatch; update/restart required")
                async with GatewayClient(ws) as client:
                    return await client.rpc(method, _timeout=timeout, **params)

        return _run_coroutine(call())
    except RoomGatewayError:
        raise
    except Exception as exc:
        raise RoomGatewayError(_room_exception_reason(exc), "") from exc


def _has_control_chars(value: str, *, allow_newlines: bool = False) -> bool:
    for ch in value:
        if ch == "\x00":
            return True
        if allow_newlines and ch in "\t\n\r":
            continue
        if ch in "\r\n" or ord(ch) < 32 or ord(ch) == 127:
            return True
    return False


def _validate_room_id(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("room_id must be a string")
    room_id = value.strip()
    if not ROOM_ID_RE.fullmatch(room_id):
        raise ValueError("invalid room_id; expected ^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$")
    return room_id


def _validate_room_name(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("name must be a string")
    name = value.strip()
    if not name or len(name) > ROOM_MAX_NAME_CHARS:
        raise ValueError(f"name must be 1..{ROOM_MAX_NAME_CHARS} characters")
    if _has_control_chars(name):
        raise ValueError("name must not contain control characters")
    if _has_secret_key(name):
        raise ValueError("name must not contain secret-like material")
    return name


def _validate_room_purpose(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("purpose must be a string")
    if "\x00" in value or any(ord(ch) < 32 and ch not in "\t\n\r" for ch in value):
        raise ValueError("purpose must not contain control characters")
    purpose = " ".join(value.split())
    if len(purpose) > ROOM_MAX_PURPOSE_CHARS:
        raise ValueError(f"purpose must be at most {ROOM_MAX_PURPOSE_CHARS} characters")
    if _has_secret_key(purpose):
        raise ValueError("purpose must not contain secret-like material")
    return purpose


def _validate_room_notes(value: Any) -> str:
    if not isinstance(value, str):
        raise ValueError("notes must be a string")
    notes = value.strip()
    if "\x00" in notes:
        raise ValueError("notes must not contain NUL characters")
    if len(notes.encode("utf-8")) > ROOM_MAX_NOTES_BYTES:
        raise ValueError(f"notes must be at most {ROOM_MAX_NOTES_BYTES} bytes")
    if _has_secret_key(notes):
        raise ValueError("notes must not contain secret-like material")
    return notes


def _normalize_room_member(raw: Any) -> dict[str, Any]:
    if isinstance(raw, str):
        raw = {"profile": raw}
    if not isinstance(raw, dict):
        raise ValueError("member must be a profile name or an object")
    unknown = set(raw) - ROOM_MEMBER_FIELDS
    if unknown:
        raise ValueError(f"member has unsupported fields: {', '.join(sorted(str(k) for k in unknown))}")
    profile_raw = raw.get("profile")
    if not isinstance(profile_raw, str):
        raise ValueError("member profile must be a string")
    profile = profile_raw.strip()
    if not PROFILE_RE.fullmatch(profile):
        raise ValueError("invalid member profile name")
    handle_raw = raw.get("handle")
    handle = profile if handle_raw is None else handle_raw
    if not isinstance(handle, str):
        raise ValueError("member handle must be a string")
    handle = handle.strip()
    if not ROOM_HANDLE_RE.fullmatch(handle):
        raise ValueError("invalid member handle")
    if handle.casefold() in ROOM_RESERVED_HANDLES:
        raise ValueError("member handle cannot be @all or @everyone")
    if _has_control_chars(handle) or _has_secret_key(handle):
        raise ValueError("invalid member handle")
    display_raw = raw.get("display_name", "")
    if display_raw is None:
        display_raw = ""
    if not isinstance(display_raw, str):
        raise ValueError("member display_name must be a string")
    display_name = display_raw.strip()
    if len(display_name) > ROOM_MAX_LABEL_CHARS:
        raise ValueError(f"member display_name must be at most {ROOM_MAX_LABEL_CHARS} characters")
    if _has_control_chars(display_name) or _has_secret_key(display_name):
        raise ValueError("invalid member display_name")
    member: dict[str, Any] = {
        "member_id": profile,
        "profile": profile,
        "handle": handle,
        "target": {"kind": "local", "profile": profile},
    }
    if display_name:
        member["display_name"] = display_name
    return member


def _normalize_room_roster(raw_members: Any) -> list[dict[str, Any]]:
    if not isinstance(raw_members, list):
        raise ValueError("members must be a list of 2..6 local profiles")
    if not ROOM_MIN_MEMBERS <= len(raw_members) <= ROOM_MAX_MEMBERS:
        raise ValueError(f"members must contain between {ROOM_MIN_MEMBERS} and {ROOM_MAX_MEMBERS} entries")
    members: list[dict[str, Any]] = []
    profiles: set[str] = set()
    handles: set[str] = set(ROOM_RESERVED_HANDLES)
    for raw in raw_members:
        member = _normalize_room_member(raw)
        if member["profile"].casefold() in profiles:
            raise ValueError("member profiles must be unique")
        if member["handle"].casefold() in handles:
            raise ValueError("member handles must be unique and cannot reserve @all or @everyone")
        profiles.add(member["profile"].casefold())
        handles.add(member["handle"].casefold())
        members.append(member)
    return members


def _room_member_input(args: dict[str, Any]) -> dict[str, Any]:
    raw = args.get("member")
    if raw is None:
        raw = args.get("profile")
    if isinstance(raw, dict):
        obj = dict(raw)
        for key in ("handle", "display_name"):
            if args.get(key) is not None and key not in obj:
                obj[key] = args.get(key)
        return _normalize_room_member(obj)
    if raw is None:
        raw = ""
    if not isinstance(raw, str):
        raise ValueError("member must be a profile name or an object")
    obj: dict[str, Any] = {"profile": raw}
    if args.get("handle") is not None:
        obj["handle"] = args.get("handle")
    if args.get("display_name") is not None:
        obj["display_name"] = args.get("display_name")
    return _normalize_room_member(obj)


def _room_capabilities() -> dict[str, Any]:
    caps = _gateway_rpc("groups.capabilities", {}, timeout=20.0)
    if not isinstance(caps, dict):
        raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid capabilities answer")
    return caps


def _room_seatable_profiles(caps: dict[str, Any]) -> set[str]:
    values = caps.get("seatable_profiles")
    if not isinstance(values, list):
        raise RoomGatewayError("invalid_gateway_response", "gateway capabilities did not include seatable_profiles")
    return {str(v) for v in values if isinstance(v, str)}


def _require_room_driver(caps: dict[str, Any]) -> None:
    if not caps.get("driver"):
        raise RoomGatewayError("room_driver_unavailable", "Group Chat room driver is not available on this gateway")


def _room_state(room_id: str, *, include_disbanded: bool = False) -> dict[str, Any]:
    params: dict[str, Any] = {"room_id": room_id}
    if include_disbanded:
        params["include_disbanded"] = True
    state = _gateway_rpc("groups.state", params, timeout=20.0)
    if not isinstance(state, dict) or not isinstance(state.get("room"), dict):
        raise RoomGatewayError("invalid_gateway_response", "gateway returned no room state")
    return state


def _room_event_id() -> str:
    return f"plab-{_uuid.uuid4().hex}"


def _handle_room_action(action: str, args: dict[str, Any]) -> dict[str, Any]:
    if action == "list":
        include_disbanded = args.get("include_disbanded", False)
        if not isinstance(include_disbanded, bool):
            raise ValueError("include_disbanded must be a boolean")
        limit = args.get("limit", 100)
        if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 500:
            raise ValueError("limit must be an integer between 1 and 500")
        offset = args.get("offset", 0)
        if isinstance(offset, bool) or not isinstance(offset, int) or offset < 0:
            raise ValueError("offset must be a non-negative integer")
        params: dict[str, Any] = {"limit": limit, "offset": offset}
        if include_disbanded:
            params["include_disbanded"] = True
        listing = _gateway_rpc("groups.list", params, timeout=20.0)
        if not isinstance(listing, dict) or not isinstance(listing.get("rooms"), list):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid room list")
        caps = _room_capabilities()
        return {
            "rooms": listing.get("rooms", []),
            "next_offset": listing.get("next_offset"),
            "seatable_profiles": sorted(_room_seatable_profiles(caps)),
            "driver": bool(caps.get("driver")),
        }

    if action == "get":
        room_id = _validate_room_id(args.get("room_id"))
        include_disbanded = args.get("include_disbanded", False)
        if not isinstance(include_disbanded, bool):
            raise ValueError("include_disbanded must be a boolean")
        state = _room_state(room_id, include_disbanded=include_disbanded)
        return {
            "room": state.get("room"),
            "context": state.get("context"),
            "driver_status": state.get("driver_status"),
        }

    if action == "create":
        name = _validate_room_name(args.get("name"))
        raw_room_id = args.get("room_id")
        room_id = f"room-{_uuid.uuid4().hex[:12]}" if raw_room_id is None else _validate_room_id(raw_room_id)
        members = _normalize_room_roster(args.get("members"))
        caps = _room_capabilities()
        _require_room_driver(caps)
        seatable = _room_seatable_profiles(caps)
        missing = [m["profile"] for m in members if m["profile"] not in seatable]
        if missing:
            raise ValueError(f"profile not seatable on this gateway: {', '.join(missing)}")
        result = _gateway_rpc(
            "groups.create",
            {"room_id": room_id, "name": name, "members": members},
            timeout=20.0,
        )
        if not isinstance(result, dict):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid create answer")
        return {"room": result.get("room")}

    if action == "add_member":
        room_id = _validate_room_id(args.get("room_id"))
        member = _room_member_input(args)
        caps = _room_capabilities()
        _require_room_driver(caps)
        seatable = _room_seatable_profiles(caps)
        if member["profile"] not in seatable:
            raise ValueError(f"profile not seatable on this gateway: {member['profile']}")
        state = _room_state(room_id)
        room = state["room"]
        existing = room.get("members")
        if not isinstance(existing, list):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned a room without members")
        existing_profiles = {str(m.get("profile") or "").casefold() for m in existing if isinstance(m, dict)}
        existing_ids = {str(m.get("member_id") or "").casefold() for m in existing if isinstance(m, dict)}
        existing_handles = {str(m.get("handle") or "").casefold() for m in existing if isinstance(m, dict)}
        if member["profile"].casefold() in existing_profiles or member["member_id"].casefold() in existing_ids:
            raise ValueError("member profile is already seated in this room")
        if member["handle"].casefold() in existing_handles:
            raise ValueError("member handle is already seated in this room")
        if len(existing) >= ROOM_MAX_MEMBERS:
            raise ValueError(f"room cannot have more than {ROOM_MAX_MEMBERS} members")
        revision = room.get("revision")
        if isinstance(revision, bool) or not isinstance(revision, int):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned a room without a revision")
        updated_members = [*existing, member]
        if len(updated_members) < ROOM_MIN_MEMBERS:
            raise ValueError(f"room must keep at least {ROOM_MIN_MEMBERS} members")
        result = _gateway_rpc(
            "groups.members.update",
            {
                "room_id": room_id,
                "event_id": _room_event_id(),
                "expected_revision": revision,
                "members": updated_members,
            },
            timeout=20.0,
        )
        if not isinstance(result, dict):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid members answer")
        return {"room": result.get("room")}

    if action == "remove_member":
        room_id = _validate_room_id(args.get("room_id"))
        raw_member = args.get("member")
        if raw_member is None:
            raw_member = args.get("profile")
        if isinstance(raw_member, dict):
            unknown = set(raw_member) - ROOM_MEMBER_FIELDS
            if unknown:
                raise ValueError(f"member has unsupported fields: {', '.join(sorted(str(k) for k in unknown))}")
            raw_member = raw_member.get("profile")
        if not isinstance(raw_member, str):
            raise ValueError("member profile must be a string")
        target_profile = raw_member.strip()
        if not PROFILE_RE.fullmatch(target_profile):
            raise ValueError("invalid member profile name")
        caps = _room_capabilities()
        _require_room_driver(caps)
        state = _room_state(room_id)
        room = state["room"]
        existing = room.get("members")
        if not isinstance(existing, list):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned a room without members")
        found_index = None
        for index, seat in enumerate(existing):
            if not isinstance(seat, dict):
                continue
            if str(seat.get("profile") or "").casefold() == target_profile.casefold() or str(
                seat.get("member_id") or ""
            ).casefold() == target_profile.casefold():
                found_index = index
                break
        if found_index is None:
            raise ValueError("member is not seated in this room")
        seat = existing[found_index]
        if (seat.get("target") or {}).get("kind") != "local":
            raise ValueError("refusing to remove a non-local or peer seat")
        remaining = [m for i, m in enumerate(existing) if i != found_index]
        if len(remaining) < ROOM_MIN_MEMBERS:
            raise ValueError(f"room must keep at least {ROOM_MIN_MEMBERS} members")
        context = state.get("context") or {}
        if isinstance(context, dict) and context.get("routing") == "lead":
            lead = str(context.get("lead_member_id") or "").casefold()
            if lead and lead in {
                str(seat.get("member_id") or "").casefold(),
                target_profile.casefold(),
            }:
                raise ValueError("refusing to remove the active room lead while routing='lead'")
        revision = room.get("revision")
        if isinstance(revision, bool) or not isinstance(revision, int):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned a room without a revision")
        result = _gateway_rpc(
            "groups.members.update",
            {
                "room_id": room_id,
                "event_id": _room_event_id(),
                "expected_revision": revision,
                "members": remaining,
            },
            timeout=20.0,
        )
        if not isinstance(result, dict):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid members answer")
        return {"room": result.get("room")}

    if action == "rename":
        room_id = _validate_room_id(args.get("room_id"))
        name = _validate_room_name(args.get("name"))
        result = _gateway_rpc(
            "groups.rename",
            {"room_id": room_id, "name": name, "event_id": _room_event_id()},
            timeout=20.0,
        )
        if not isinstance(result, dict):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid rename answer")
        return {"room": result.get("room")}

    if action == "set_context":
        room_id = _validate_room_id(args.get("room_id"))
        purpose = _validate_room_purpose(args.get("purpose", ""))
        notes = _validate_room_notes(args.get("notes", ""))
        routing = args.get("routing")
        if routing is not None and routing not in ROOM_ROUTING_MODES:
            raise ValueError("routing must be 'everyone', 'lead' or 'auto'")
        params: dict[str, Any] = {
            "room_id": room_id,
            "event_id": _room_event_id(),
            "purpose": purpose,
            "notes": notes,
        }
        if routing is not None:
            params["routing"] = routing
        if routing == "lead":
            lead = args.get("lead_member_id")
            if not isinstance(lead, str) or not lead.strip():
                raise ValueError("lead_member_id is required when routing='lead'")
            lead = lead.strip()
            if not ROOM_ID_RE.fullmatch(lead):
                raise ValueError("invalid lead_member_id")
            state = _room_state(room_id)
            seated = {
                str(m.get("member_id") or "")
                for m in (state["room"].get("members") or [])
                if isinstance(m, dict)
            }
            if lead not in seated:
                raise ValueError("lead_member_id is not a seated member of this room")
            params["lead_member_id"] = lead
        result = _gateway_rpc("groups.context", params, timeout=20.0)
        if not isinstance(result, dict):
            raise RoomGatewayError("invalid_gateway_response", "gateway returned an invalid context answer")
        return {"context": result.get("context"), "event": result.get("event")}

    raise ValueError(f"unsupported action {action!r}; use {', '.join(ROOM_ACTIONS)}")


def handle_profile_rooms(args: dict[str, Any], **kwargs: Any) -> str:
    try:
        _require_default_caller()
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})
    if not isinstance(args, dict):
        return json.dumps({"ok": False, "error": "args must be an object"})
    action = str(args.get("action") or "").strip().lower()
    if action not in ROOM_ACTIONS:
        return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use {', '.join(ROOM_ACTIONS)}"})
    try:
        result = _handle_room_action(action, args)
    except (ValueError, RoomGatewayError) as exc:
        payload: dict[str, Any] = {"ok": False, "error": _scrub(str(exc), 400)}
        if isinstance(exc, RoomGatewayError):
            payload["reason"] = exc.reason
        return json.dumps(payload)
    except Exception as exc:
        return json.dumps({
            "ok": False,
            "error": _scrub(str(exc), 400),
            "reason": _room_exception_reason(exc),
        })
    return json.dumps({"ok": True, **result})


_ROOM_TOOL_SCHEMA = {
    "name": "profile_rooms",
    "description": (
        "Default-only management of Hermes Bot Mode Group Chats (server-hosted rooms) through the local gateway: "
        "list, get, create, add_member, remove_member, rename or set_context. Seats only 2-6 local profiles that are "
        "live and seatable on this gateway; never disband, send, approve or register peer/remote seats."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "action": {
                "type": "string",
                "enum": list(ROOM_ACTIONS),
            },
            "room_id": {
                "type": "string",
                "description": "Room identifier (^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$); required for get/add_member/remove_member/rename/set_context, optional idempotency key for create (auto-generated as room-<12hex> when omitted).",
            },
            "name": {
                "type": "string",
                "description": "Group chat name (1-200 chars) for action='create' or 'rename'.",
            },
            "members": {
                "type": "array",
                "items": {},
                "description": "2-6 local seated profiles for action='create' (each item: profile name string or {profile, handle?, display_name?}).",
            },
            "member": {
                "description": "Target profile name for action='add_member' or 'remove_member' (accepts string or {profile, handle?, display_name?} for add_member).",
            },
            "profile": {
                "type": "string",
                "description": "Alias for target profile name on action='add_member' or 'remove_member' when member is omitted.",
            },
            "handle": {
                "type": "string",
                "description": "Optional @handle override for action='add_member' (defaults to profile; cannot be 'all' or 'everyone').",
            },
            "display_name": {
                "type": "string",
                "description": "Optional display label (<=200 chars) for action='add_member'.",
            },
            "purpose": {
                "type": "string",
                "description": "Room purpose (<=500 chars) for action='set_context'.",
            },
            "notes": {
                "type": "string",
                "description": "Shared room notes (<=4096 UTF-8 bytes) for action='set_context'.",
            },
            "routing": {
                "type": "string",
                "enum": list(ROOM_ROUTING_MODES),
                "description": "Optional routing mode for action='set_context'. Omitting preserves current routing.",
            },
            "lead_member_id": {
                "type": "string",
                "description": "Seated member_id to act as room lead when routing='lead' for action='set_context'.",
            },
            "include_disbanded": {
                "type": "boolean",
                "description": "Include disbanded rooms for action='list' or 'get' (default false).",
            },
        },
        "required": ["action"],
    },
}


def register(ctx: Any) -> None:
    ctx.register_tool(
        name="profile_plugins",
        toolset="profile_lab",
        schema={
            "name": "profile_plugins",
            "description": "List, search, install, enable, disable, or remove Hermes plugins (including memory providers like mem0, hindsight, honcho, openviking, cognee, graphiti) on a dynamic forged profile.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["list", "search", "install", "enable", "disable", "remove"]},
                    "profile": {"type": "string", "description": "Target profile name (omitted for search)."},
                    "plugin": {"type": "string", "description": "Catalog plugin name or folder name."},
                    "query": {"type": "string", "description": "Search filter for action='search'."},
                    "ref": {"type": "string", "description": "Optional 40-char commit SHA pin."},
                    "enable": {"type": "boolean", "description": "Enable on install (default true)."},
                },
                "required": ["action"],
            },
        },
        handler=handle_profile_plugins,
    )
    ctx.register_tool(
        name="profile_configure",
        toolset="profile_lab",
        schema={
            "name": "profile_configure",
            "description": "Read or update safe non-secret character-sheet config keys (memory.*, context.*, model.*, fallback_model, auxiliary.*, platform_toolsets.*, skills.*, providers.*, non-protected plugins.entries.<plugin>.*) on a dynamic forged profile.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["get", "set"]},
                    "profile": {"type": "string", "description": "Target profile name."},
                    "key": {"type": "string", "description": "Dotted config.yaml key."},
                    "value": {"description": "JSON-serializable value for action='set'."},
                },
                "required": ["action", "profile", "key"],
            },
        },
        handler=handle_profile_configure,
    )
    ctx.register_tool(
        name="profile_wire",
        toolset="profile_lab",
        schema={
            "name": "profile_wire",
            "description": "Harden and seat a newly forged dynamic profile in one call: installs pinned bubblewrap in the restricted (--unshare-net) profile + deny-all + central_hub_guard.sh + OmniRoute + auto-titles + raised autonomy limits, takes admin plugins (bot-forge, profile-lab) off it, turns on the LCM-X context engine where installed, syncs 0600 OPENAI_API_KEY env, and seats the profile into default's Group Chats (hosted_rooms.profiles) and delegation profile_routes.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["wire", "unwire", "status"]},
                    "profile": {"type": "string", "description": "Target dynamic profile name."},
                    "description": {"type": "string", "description": "One-sentence role description for delegation routing."},
                    "binds_ro": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Optional extra read-only bind paths strictly under /opt/hermes-ro/{agent-notebook,graphify-out,interoperable-context}/.",
                    },
                },
                "required": ["action"],
            },
        },
        handler=handle_profile_wire,
    )
    ctx.register_tool(
        name="profile_mcp",
        toolset="profile_lab",
        schema={
            "name": "profile_mcp",
            "description": "List, test, add (HTTP/HTTPS URL only), remove, enable, or disable non-secret MCP servers on a dynamic forged profile.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["list", "test", "add", "remove", "enable", "disable"]},
                    "profile": {"type": "string", "description": "Target profile name."},
                    "name": {"type": "string", "description": "MCP server name."},
                    "url": {"type": "string", "description": "HTTP(S) MCP server URL without credentials for action='add'."},
                },
                "required": ["action", "profile"],
            },
        },
        handler=handle_profile_mcp,
    )
    if _is_default_runtime():
        ctx.register_tool(
            name="profile_rooms",
            toolset="profile_lab",
            schema=_ROOM_TOOL_SCHEMA,
            handler=handle_profile_rooms,
        )
