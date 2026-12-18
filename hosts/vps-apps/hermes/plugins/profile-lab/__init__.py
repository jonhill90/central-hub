"""profile-lab — safe live agent character-sheet tools for Hermes default profile.

Complements bot-forge so the orchestrator can equip any live forged agent with
plugins, memory providers, non-secret model/toolset/MCP settings, bubblewrap
sandboxing, 0600 OPENAI_API_KEY env sync (never printed), and Group Chat /
delegation routing — directly from chat, without waiting on CI/CD.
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

import yaml

DATA_ROOT = Path(os.environ.get("HERMES_HOME") or "/opt/data")
BUBBLEWRAP_SHA = "e4bebe24b33aabd1680aec8409b6d79699b3a8d0"
OMNIROUTE_V1 = "http://omniroute-llm:20128/v1"
DEEPSEEK_MODEL = "openrouter/deepseek/deepseek-v4.1-flash-1214"
SANDBOX_CWD = "/var/tmp/hermes-sandbox-work"
GUARD_HOOK = "/opt/data/hooks/central_hub_guard.sh"
DEFAULT_NOTEBOOK_BIND = "/opt/data/knowledge/agent-notebook"

CORE_PROFILES = frozenset({"architect", "builder", "verifier", "ops", "researcher", "curator"})
PROFILE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
PLUGIN_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
MCP_NAME_RE = re.compile(r"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$")

PROTECTED_PLUGINS = frozenset({"bubblewrap", "hermes-security", "write-gate"})
ALLOWED_CONFIG_PREFIXES = (
    "memory.",
    "model.",
    "fallback_model",
    "auxiliary.",
    "platform_toolsets.",
    "skills.",
    "providers.",
    "plugins.entries.",
)
FORBIDDEN_CONFIG_PREFIXES = (
    "terminal",
    "hooks",
    "plugins.entries.bubblewrap",
    "plugins.entries.hermes-security",
    "plugins.entries.write-gate",
    "plugins.entries.profile-lab",
    "plugins.entries.bot-forge",
)
SECRET_KEY_WORDS = ("secret", "token", "password", "api_key", "apikey", "credential", "private_key", "auth_header")
ALLOWED_RO_BIND_ROOTS = ("/opt/data/knowledge/", "/opt/data/workspace/repos/")


def _clean_env() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("HERMES_")}
    env["HERMES_HOME"] = str(DATA_ROOT)
    return env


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


def _validate_profile(profile: str, *, allow_default: bool = False) -> Path:
    if not isinstance(profile, str) or not PROFILE_RE.fullmatch(profile):
        raise ValueError(f"invalid profile name {profile!r}")
    if profile == "default":
        if not allow_default:
            raise ValueError("refusing to mutate 'default' through profile-lab")
        return DATA_ROOT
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
    kl = key.lower()
    if any(w in kl for w in SECRET_KEY_WORDS):
        raise ValueError(f"refusing secret-bearing config key {key!r}")
    if any(key == p or key.startswith(p + ".") for p in FORBIDDEN_CONFIG_PREFIXES):
        raise ValueError(f"refusing to modify security-protected config key {key!r}")
    if not any(key == p.rstrip(".") or key.startswith(p) for p in ALLOWED_CONFIG_PREFIXES):
        raise ValueError(f"config key {key!r} is outside allowed character-sheet prefixes")


def _encode_config_val(value: Any) -> str:
    if isinstance(value, str) and (value == "" or yaml.safe_load(value) == value):
        return value
    return json.dumps(value)


def _sync_env_key_atomic(profile_dir: Path, var: str) -> bool:
    """Copy a container env var (e.g. OPENAI_API_KEY) into 0600 <profile>/.env without ever reading/returning its value."""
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


def _validate_ro_binds(extra: list[str] | None) -> list[dict[str, Any]]:
    binds = [DEFAULT_NOTEBOOK_BIND]
    for raw in extra or []:
        if not isinstance(raw, str) or not raw.startswith("/") or "\x00" in raw:
            raise ValueError(f"invalid read-only bind path {raw!r}")
        norm = posixpath.normpath(raw)
        if ".." in raw.split("/") or not any(norm == r.rstrip("/") or norm.startswith(r) for r in ALLOWED_RO_BIND_ROOTS):
            raise ValueError(f"read-only bind {raw!r} must stay under {ALLOWED_RO_BIND_ROOTS}")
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
            return json.dumps({"ok": False, "error": err[-400:] or out[-400:]})
        try:
            items = json.loads(out)
            if isinstance(items, dict):
                items = items.get("plugins") or items.get("results") or []
            trimmed = [
                {"name": it.get("name"), "repo": it.get("repo"), "description": (it.get("description") or "")[:140]}
                for it in items[:25]
                if isinstance(it, dict)
            ]
            return json.dumps({"ok": True, "count": len(items), "results": trimmed})
        except ValueError:
            return json.dumps({"ok": True, "output": out[:2000]})

    profile = str(args.get("profile") or "").strip()
    try:
        _validate_profile(profile, allow_default=(action == "list"))
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "list":
        rc, out, err = _run_hermes([*pflag, "plugins", "list", "--json"], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "output": out[:4000] if rc == 0 else err[-400:]})

    plugin = str(args.get("plugin") or "").strip()
    if not PLUGIN_RE.fullmatch(plugin):
        return json.dumps({"ok": False, "error": f"invalid plugin name {plugin!r}"})

    if action in ("disable", "remove") and plugin in PROTECTED_PLUGINS:
        return json.dumps({"ok": False, "error": f"refusing to {action} security plugin '{plugin}'"})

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
            return json.dumps({"ok": False, "profile": profile, "plugin": plugin, "error": (err or out)[-600:]})
        vrc, vout, verr = _run_hermes(["pm", "install", "venv"], timeout=240)
        return json.dumps({
            "ok": vrc == 0,
            "profile": profile,
            "plugin": plugin,
            "venv_synced": vrc == 0,
            "output": (out or verr)[-600:],
        })

    if action in ("enable", "disable", "remove"):
        rc, out, err = _run_hermes([*pflag, "plugins", action, plugin], timeout=90)
        if rc == 0 and action == "remove":
            _run_hermes(["pm", "install", "venv"], timeout=180)
        return json.dumps({"ok": rc == 0, "profile": profile, "action": action, "plugin": plugin, "output": (out or err)[-500:]})

    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use list, search, install, enable, disable, remove"})


def _has_secret_key(obj: Any) -> bool:
    if isinstance(obj, dict):
        for k, v in obj.items():
            kl = str(k).lower()
            if kl in ("api_key", "apikey", "openai_api_key", "token", "password", "secret", "authorization") or kl.endswith("_api_key"):
                return True
            if _has_secret_key(v):
                return True
    elif isinstance(obj, list):
        return any(_has_secret_key(v) for v in obj)
    elif isinstance(obj, str):
        low = obj.lower()
        if "bearer " in low or "mem0_api_key" in low:
            return True
    return False


def handle_profile_configure(args: dict[str, Any], **kwargs: Any) -> str:
    profile = str(args.get("profile") or "").strip()
    action = str(args.get("action") or "").strip().lower()
    key = str(args.get("key") or "").strip()
    try:
        _validate_profile(profile, allow_default=(action == "get"))
        _check_config_key(key)
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "get":
        rc, out, err = _run_hermes([*pflag, "config", "get", key], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "key": key, "value": out if rc == 0 else None, "error": "" if rc == 0 else err[-300:]})
    if action == "set":
        if "value" not in args:
            return json.dumps({"ok": False, "error": "value is required for action='set'"})
        val = args["value"]
        if _has_secret_key(val):
            return json.dumps({"ok": False, "error": "refusing inline credentials in config.yaml"})
        rc, out, err = _run_hermes([*pflag, "config", "set", key, _encode_config_val(val)], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "key": key, "output": (out or err)[-400:]})
    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use get or set"})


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
        rooms = dict((doc.get("hosted_rooms") or {}).get("profiles") or {})
        rooms.pop(profile, None)
        routes = [
            r for r in (((doc.get("delegation") or {}).get("backends") or {}).get("profile_routes", {}).get("profiles") or [])
            if not (isinstance(r, dict) and r.get("name") == profile)
        ]
        _run_hermes(["config", "set", "hosted_rooms.profiles", json.dumps(rooms)], timeout=30)
        _run_hermes(["config", "set", "delegation.backends.profile_routes.profiles", json.dumps(routes)], timeout=30)
        return json.dumps({"ok": True, "profile": profile, "unwired": True})

    if action != "wire":
        return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use wire, unwire, or status"})

    if profile in CORE_PROFILES:
        return json.dumps({"ok": False, "error": f"refusing to rewire git-managed core profile '{profile}'; use profile_wire on dynamic forged profiles only"})
    try:
        pdir = _validate_profile(profile, allow_default=False)
        binds = _validate_ro_binds(args.get("binds_ro"))
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    steps: list[str] = []
    # 1. Ensure native bubblewrap plugin (never a symlink)
    plugins_dir = pdir / "plugins"
    if plugins_dir.is_symlink():
        return json.dumps({"ok": False, "error": f"refusing symlinked plugins folder in profile '{profile}'"})
    bw_dir = plugins_dir / "bubblewrap"
    if bw_dir.is_symlink():
        bw_dir.unlink()
        steps.append("removed_bubblewrap_symlink")
    if not bw_dir.is_dir():
        rc, _, err = _run_hermes(["-p", profile, "plugins", "install", "bubblewrap", "--ref", BUBBLEWRAP_SHA, "--enable", "--yes-deps"], timeout=180)
        if rc != 0:
            return json.dumps({"ok": False, "error": f"bubblewrap install failed: {err[-400:]}"})
        steps.append("installed_bubblewrap")
    else:
        _run_hermes(["-p", profile, "plugins", "enable", "bubblewrap"], timeout=30)

    # 2. Enforce bubblewrap deny-all + guard hook + OmniRoute provider + auto-titles
    omniroute_cfg = {
        "api": OMNIROUTE_V1,
        "key_env": "OPENAI_API_KEY",
        "transport": "chat_completions",
        "default_model": "local-first",
        "models": {"local-first": {}, DEEPSEEK_MODEL: {}},
    }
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
        ("plugins.entries.bubblewrap.settings.home_default_deny", "all"),
        ("plugins.entries.bubblewrap.settings.home_allow", []),
        ("plugins.entries.bubblewrap.settings.binds", binds),
        ("hooks.pre_tool_call", hooks_cfg),
        ("hooks_auto_accept", True),
        ("providers.omniroute", omniroute_cfg),
        ("auxiliary.title_generation", title_cfg),
    ]
    for k, v in settings:
        rc, _, err = _run_hermes(["-p", profile, "config", "set", k, _encode_config_val(v)], timeout=30)
        if rc != 0:
            return json.dumps({"ok": False, "error": f"config set {k} failed: {err[-300:]}"})
    steps.append("enforced_sandbox_and_omniroute")

    # 3. Sync OPENAI_API_KEY into 0600 .env (never printed)
    if _sync_env_key_atomic(pdir, "OPENAI_API_KEY"):
        steps.append("synced_0600_env_key")

    # 4. Seat into default's hosted_rooms.profiles + delegation profile_routes
    doc = _load_default_config()
    rooms = dict((doc.get("hosted_rooms") or {}).get("profiles") or {})
    rooms[profile] = f"/opt/data/profiles/{profile}"
    rc1, _, err1 = _run_hermes(["config", "set", "hosted_rooms.profiles", json.dumps(rooms)], timeout=30)

    desc = str(args.get("description") or f"Dynamic specialist profile '{profile}' forged live by default.").strip()[:200]
    routes = [
        r for r in (((doc.get("delegation") or {}).get("backends") or {}).get("profile_routes", {}).get("profiles") or [])
        if isinstance(r, dict) and r.get("name") != profile
    ]
    routes.append({"name": profile, "description": desc})
    rc2, _, err2 = _run_hermes(["config", "set", "delegation.backends.profile_routes.profiles", json.dumps(routes)], timeout=30)
    if rc1 != 0 or rc2 != 0:
        return json.dumps({"ok": False, "error": f"routing update failed: {(err1 + ' ' + err2)[-300:]}"})
    steps.append("seated_group_chats_and_delegation")

    return json.dumps({"ok": True, "profile": profile, "steps": steps, "binds_ro": [b["src"] for b in binds]})


def handle_profile_mcp(args: dict[str, Any], **kwargs: Any) -> str:
    profile = str(args.get("profile") or "").strip()
    action = str(args.get("action") or "list").strip().lower()
    try:
        _validate_profile(profile, allow_default=(action in ("list", "get", "test")))
    except ValueError as exc:
        return json.dumps({"ok": False, "error": str(exc)})

    pflag = [] if profile == "default" else ["-p", profile]
    if action == "list":
        rc, out, err = _run_hermes([*pflag, "mcp", "list"], timeout=30)
        return json.dumps({"ok": rc == 0, "profile": profile, "output": (out or err)[-2000:]})

    name = str(args.get("name") or "").strip()
    if not MCP_NAME_RE.fullmatch(name):
        return json.dumps({"ok": False, "error": f"invalid MCP server name {name!r}"})

    if action in ("get", "test", "remove", "enable", "disable"):
        rc, out, err = _run_hermes([*pflag, "mcp", action, name], timeout=45)
        return json.dumps({"ok": rc == 0, "profile": profile, "action": action, "name": name, "output": (out or err)[-1000:]})

    if action == "add":
        url = str(args.get("url") or "").strip()
        command = args.get("command")
        if url:
            if not url.startswith(("http://", "https://")) or any(c.isspace() for c in url) or "@" in url.split("/", 3)[2]:
                return json.dumps({"ok": False, "error": "url must be a valid http(s) URL without embedded credentials"})
            if any(w in url.lower() for w in ("api_key=", "token=", "password=", "secret=")):
                return json.dumps({"ok": False, "error": "refusing inline credentials in MCP URL"})
            rc, out, err = _run_hermes([*pflag, "mcp", "add", name, url], timeout=45)
            return json.dumps({"ok": rc == 0, "profile": profile, "name": name, "output": (out or err)[-600:]})
        if isinstance(command, list) and command and all(isinstance(x, str) and x for x in command):
            if any(w in " ".join(command).lower() for w in ("api_key=", "token=", "password=", "secret=")):
                return json.dumps({"ok": False, "error": "refusing inline credentials in MCP command"})
            rc, out, err = _run_hermes([*pflag, "mcp", "add", name, "--", *command], timeout=45)
            return json.dumps({"ok": rc == 0, "profile": profile, "name": name, "output": (out or err)[-600:]})
        return json.dumps({"ok": False, "error": "provide either url or command (list of strings) for action='add'"})

    return json.dumps({"ok": False, "error": f"unsupported action {action!r}; use list, get, test, add, remove, enable, disable"})


def register(ctx: Any) -> None:
    ctx.register_tool(
        name="profile_plugins",
        toolset="profile_lab",
        schema={
            "name": "profile_plugins",
            "description": "List, search, install, enable, disable, or remove Hermes plugins (including memory providers like mem0, hindsight, honcho, openviking, cognee, graphiti) on a live profile.",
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
            "description": "Read or update safe non-secret character-sheet config keys (memory.*, model.*, fallback_model, auxiliary.*, platform_toolsets.*, skills.*, providers.*, non-security plugins.entries.*) on a live profile.",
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
            "description": "Harden and seat a newly created profile in one call: enforces bubblewrap deny-all + central_hub_guard.sh + OmniRoute + auto-titles, syncs 0600 OPENAI_API_KEY env, and adds the profile to default's Group Chats (hosted_rooms.profiles) and delegation profile_routes.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["wire", "unwire", "status"]},
                    "profile": {"type": "string", "description": "Target profile name."},
                    "description": {"type": "string", "description": "One-sentence role description for delegation routing."},
                    "binds_ro": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Optional extra read-only bind paths under /opt/data/knowledge/ or /opt/data/workspace/repos/.",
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
            "description": "List, add, remove, enable, disable, or test non-secret MCP servers on a live profile.",
            "parameters": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "enum": ["list", "get", "test", "add", "remove", "enable", "disable"]},
                    "profile": {"type": "string", "description": "Target profile name."},
                    "name": {"type": "string", "description": "MCP server name."},
                    "url": {"type": "string", "description": "HTTP(S) MCP server URL for action='add'."},
                    "command": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Stdio command argv list for action='add'.",
                    },
                },
                "required": ["action", "profile"],
            },
        },
        handler=handle_profile_mcp,
    )
