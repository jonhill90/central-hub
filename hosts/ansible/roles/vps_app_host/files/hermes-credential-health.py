#!/usr/bin/env python3
"""Read-only fleet credential and quota health for Hermes profiles.

Run inside the hermes container as the hermes user, from the no-agent cron job
the role registers (or by hand):

    python3 -I /opt/data/scripts/hermes_credential_health.py --json

When that interpreter cannot import PyYAML, the script re-executes itself once
under the image's graphify venv and, when no interpreter has PyYAML, reports
`yaml parser unavailable` as an unknown row for each profile. It reads each
profile's declared model chain from config.yaml and asks Hermes's
own read-only commands (auth list/status, usage) plus `claude auth status` with
HOME pointed at the data root for the default profile and at
`profiles/<name>/home` for every other profile. For every failure it names the
exact command the owner runs to fix it. It never prints a token, a key, an env
value, or a secret file's contents.

With no output flag (the Hermes no-agent cron entry point) it prints the failure
summary only when a check fails and nothing when every check is ok or unknown,
and always exits 0 so the cron job delivers stdout only on failure. `--table`
and `--json` print the full report for a person and exit 1 on any failure.
A missing tool or an unreadable file is `unknown`, never a silent pass.
"""

import argparse
import datetime
import json
import os
import re
import subprocess
import sys

try:
    # The container's python3 and Hermes venv do not ship PyYAML; the graphify venv does.
    import yaml
except ImportError:
    yaml = None

SCHEMA = "central-hub.credential-health.v1"
REEXEC_PYTHON = "/opt/graphify-venv/bin/python3"
REEXEC_MARKER = "HERMES_CREDENTIAL_HEALTH_REEXEC"
YAML_UNAVAILABLE = "yaml parser unavailable"
DEFAULT_ROOT = "/opt/data"
DEFAULT_PROFILES = ("default", "architect", "builder", "verifier", "ops", "researcher", "curator")
PROFILE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
PROVIDER_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,127}$")
MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:@/-]{0,255}$")
ENV_RE = re.compile(r"^[A-Z][A-Z0-9_]{0,63}$")
CRON_RE = re.compile(r"^[0-9*/,\-]+( [0-9*/,\-]+){4}$")

# A verifier-role profile must not fall back onto the model family the builder runs on: that is the
# silent same-family verification this check exists to catch.
VERIFIER_PROFILES = ("verifier",)
BUILDER_PROFILES = ("builder",)
FAMILY_PREFIXES = ("openrouter/", "omniroute/")

# Providers whose sign-in is the owner's own OAuth/CLI login, never an agent's.
SIGNIN_COMMANDS = {
    "openai-codex": "hermes {sel}auth add openai-codex --type oauth",
    "xai-oauth": "hermes {sel}auth add xai-oauth --type oauth",
    "google-ai-ultra": "hermes {sel}auth add google-ai-ultra --type oauth",
    "claude-subscription-directsdk-experimental":
        "HOME={home} claude auth login --claudeai",
}

# `hermes auth list` marks a credential that stopped serving: "rate-limited ...", "auth failed ...",
# "signed out ...", "exhausted ..." (hermes_cli/auth_commands.py _EXHAUSTED_CLASSES).
EXHAUSTED = re.compile(
    r"(exhausted|rate[ _-]?limited?|usage[ _-]?limit|quota|signed out|re-auth|auth failed|unauthorized)",
    re.IGNORECASE)
LOGGED_OUT = re.compile(r"logged out|not logged in", re.IGNORECASE)
# A value this tool must never print, whatever produced it. Command failures are reported by
# exit code only (no provider output), and this is the second layer for every field that is kept.
SECRETISH = re.compile(
    r"(?i)(sk-[A-Za-z0-9_-]{8,}|eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}[A-Za-z0-9_.-]*|bearer\s+\S+|"
    r"(?:access|refresh|id)_token\"?\s*[:=]\s*\"?[A-Za-z0-9._-]{12,}|"
    r"(?:api[_-]?key|secret|token|password)\"?\s*[:=]\s*\"?\S{6,}|"
    r"\b(?:gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{20,}|xox[baprs]-[A-Za-z0-9-]{10,}|"
    r"ya29\.[A-Za-z0-9._-]{10,}|AIza[0-9A-Za-z_-]{20,})\b|"
    r"\b[0-9a-fA-F]{32,}\b|\b[A-Za-z0-9_-]{40,}\b|\b[A-Za-z0-9+/]{40,}={0,2}\b)")

GRANT_SOON_DAYS = 7
USAGE_FAIL_PERCENT = 95.0
TIMEOUT_S = 45


class HealthError(RuntimeError):
    """A check could not be answered because the input is not usable."""


def _clean(text, limit=200):
    """One line, with anything that looks like a secret replaced."""
    text = " ".join(str(text or "").split())
    text = SECRETISH.sub("<redacted>", text)
    return text[:limit]


def _now():
    return datetime.datetime.now(datetime.timezone.utc)


def _profile_home(root, profile):
    if not PROFILE_RE.fullmatch(profile or ""):
        raise HealthError(f"invalid profile name {profile!r}")
    return root if profile == "default" else os.path.join(root, "profiles", profile)


def _claude_home(root, profile):
    """Directory the claude CLI treats as HOME.

    Default keeps its login at the data root. Every other profile keeps it
    under profiles/<name>/home. Hermes itself still uses `_profile_home`.
    """
    base = _profile_home(root, profile)
    if profile == "default":
        return base
    return os.path.join(base, "home")


def _selector(profile):
    """`hermes -p <name> ` so the fix runs against the profile that failed, default included."""
    return f"-p {profile} "


def _reexec_for_yaml():
    """Run once under the fixed interpreter that has PyYAML; the marker stops any loop."""
    if os.environ.get(REEXEC_MARKER):
        return
    env = dict(os.environ)
    env[REEXEC_MARKER] = "1"
    try:
        os.execve(REEXEC_PYTHON, [REEXEC_PYTHON, "-I", os.path.abspath(__file__), *sys.argv[1:]], env)
    except OSError:
        return


def _load_yaml(path):
    if yaml is None:
        raise HealthError(YAML_UNAVAILABLE)
    try:
        with open(path, encoding="utf-8") as fh:
            doc = yaml.safe_load(fh)
    except yaml.YAMLError:
        # The parser message quotes the offending line, which may hold a key; report no content.
        raise HealthError("config.yaml is not valid YAML") from None
    if not isinstance(doc, dict):
        raise HealthError("config.yaml is not a mapping")
    return doc


def _chain(doc):
    """The declared primary, then each fallback, as (provider, model)."""
    model = doc.get("model") if isinstance(doc.get("model"), dict) else {}
    primary = (str(model.get("provider") or "").strip(), str(model.get("default") or "").strip())
    rows = [primary]
    for item in doc.get("fallback_model") or []:
        if isinstance(item, dict):
            rows.append((str(item.get("provider") or "").strip(), str(item.get("model") or "").strip()))
        elif isinstance(item, str) and item.strip():
            rows.append(("", item.strip()))
    out = []
    for provider, name in rows:
        if provider and not PROVIDER_RE.fullmatch(provider):
            raise HealthError(f"invalid provider id {provider!r}")
        if name and not MODEL_RE.fullmatch(name):
            raise HealthError(f"invalid model id {name!r}")
        if provider or name:
            out.append((provider, name))
    if not out:
        raise HealthError("config.yaml declares no model")
    return out


def _providers_config(doc):
    providers = doc.get("providers")
    return providers if isinstance(providers, dict) else {}


def _key_env(entry):
    if not isinstance(entry, dict):
        return ""
    for field in ("key_env", "api_key_env"):
        value = entry.get(field)
        if isinstance(value, str) and ENV_RE.fullmatch(value.strip()):
            return value.strip()
    return ""


def _family(model):
    """The model family a fallback is judged against: vendor prefix stripped, first segment kept."""
    name = model or ""
    changed = True
    while changed:
        changed = False
        for prefix in FAMILY_PREFIXES:
            if name.startswith(prefix):
                name = name[len(prefix):]
                changed = True
    return name.split("/", 1)[0].strip().lower()


def _run(argv, env, timeout):
    """Run a command. Never raises on a non-zero exit: the caller reads rc and text."""
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=env, check=False)
    except FileNotFoundError as exc:
        return 127, "", f"command not found: {argv[0]}" if not exc.filename else f"command not found: {exc.filename}"
    except subprocess.TimeoutExpired:
        return 124, "", f"timed out after {timeout}s"
    except OSError as exc:
        return 126, "", _clean(exc.strerror or exc)
    return proc.returncode, proc.stdout or "", proc.stderr or ""


def _hermes_env(root, profile):
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HERMES_HOME": _profile_home(root, profile),
           "HOME": os.environ.get("HOME", "/home/hermes"), "LANG": "C.UTF-8"}
    for key in ("HERMES_FAKE_DIR", "HERMES_FAKE_LOG"):
        if os.environ.get(key):
            env[key] = os.environ[key]
    return env


def _cmd_failed(label, rc, err):
    """Allow-listed command failure detail: name, exit code, and only our own launch diagnostic."""
    if rc in (124, 126, 127) and err:
        return f"{label} failed: {err}"
    return f"{label} exited {rc}"


def _auth_list(hermes, root, profile, provider, timeout):
    rc, out, err = _run([hermes, "-p", profile, "auth", "list", provider], _hermes_env(root, profile), timeout)
    if rc != 0:
        # Allow-listed diagnostic only: the command name and exit code, never its output.
        return None, _cmd_failed("`hermes auth list`", rc, err)
    return out, None


def _auth_status(hermes, root, profile, provider, timeout):
    rc, out, err = _run([hermes, "-p", profile, "auth", "status", provider], _hermes_env(root, profile), timeout)
    if rc != 0:
        return None, _cmd_failed("`hermes auth status`", rc, err)
    return out, None


def _usage(hermes, root, profile, provider, timeout):
    # `hermes usage --provider <id> --json` (hermes_cli/subcommands/usage.py): the stable window document.
    rc, out, err = _run([hermes, "-p", profile, "usage", "--provider", provider, "--json"],
                        _hermes_env(root, profile), timeout)
    if rc != 0:
        return None, _cmd_failed(f"`hermes usage --provider {provider} --json`", rc, err)
    return out, None


def _claude_status(claude, home_dir, timeout):
    """`claude auth status` with HOME at the profile's claude directory. Read-only."""
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": home_dir, "LANG": "C.UTF-8"}
    if os.environ.get("HERMES_FAKE_LOG"):
        env["HERMES_FAKE_LOG"] = os.environ["HERMES_FAKE_LOG"]
    rc, out, err = _run([claude, "auth", "status"], env, timeout)
    text = out.strip() or err.strip()
    try:
        doc = json.loads(text) if text else {}
    except ValueError:
        return None, f"`claude auth status` gave no JSON (exit {rc})"
    if not isinstance(doc, dict):
        return None, "`claude auth status` gave no JSON object"
    doc["_exit"] = rc
    return doc, None


def _parse_time(value):
    if not isinstance(value, str) or not value.strip():
        return None
    text = value.strip().replace("Z", "+00:00")
    try:
        when = datetime.datetime.fromisoformat(text)
    except ValueError:
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=datetime.timezone.utc)
    return when


def _check_key_env(profile, provider, var):
    """Present or absent only. The value is never read into the report."""
    fix = (f"vps-host.sh secrets, then confirm {var} is exported to the hermes container; "
           f"`hermes-native-build` copies it into this profile's .env")
    if not os.environ.get(var):
        return _row(profile, provider, "", "credential", "fail", f"{var} is not set in the container environment", fix)
    return _row(profile, provider, "", "credential", "ok", f"{var} is set in the container environment", "")


def _row(profile, provider, model, check, status, detail, fix):
    return {"profile": profile, "provider": provider, "model": model, "check": check,
            "status": status, "detail": _clean(detail, 300), "fix": fix}


def _credential_rows(hermes, root, profile, provider, timeout):
    rows = []
    listing, lerr = _auth_list(hermes, root, profile, provider, timeout)
    status, serr = _auth_status(hermes, root, profile, provider, timeout)
    sel = _selector(profile)
    fix = SIGNIN_COMMANDS.get(provider, "hermes {sel}auth add {provider} --type oauth").format(
        sel=sel, provider=provider, home=_claude_home(root, profile))
    if status is None and listing is None:
        return [_row(profile, provider, "", "credential", "unknown", serr or lerr, fix)]
    exhausted = EXHAUSTED.search(listing or "")
    logged_out = status is not None and LOGGED_OUT.search(status)
    if exhausted:
        rows.append(_row(profile, provider, "", "credential", "fail",
                         f"credential exhausted: {_clean(exhausted.group(0))}", fix))
    elif logged_out:
        rows.append(_row(profile, provider, "", "credential", "fail", "not logged in", fix))
    elif status is None:
        rows.append(_row(profile, provider, "", "credential", "unknown", serr, fix))
    else:
        rows.append(_row(profile, provider, "", "credential", "ok", "logged in", ""))
    when = _grant_expiry(status or "")
    if when is not None:
        stamp = when.strftime("%Y-%m-%dT%H:%M:%SZ")
        if when - _now() <= datetime.timedelta(days=GRANT_SOON_DAYS):
            rows.append(_row(profile, provider, "", "grant", "fail",
                             f"token grant expires within {GRANT_SOON_DAYS} days ({stamp})",
                             f"hermes {sel}auth add {provider} --type oauth"))
        else:
            rows.append(_row(profile, provider, "", "grant", "ok", f"token grant expires {stamp}", ""))
    return rows


def _grant_expiry(status):
    """The expiry `hermes auth status` prints (`expires_at:` or `grant expires:`), if any."""
    for line in status.splitlines():
        text = line.strip()
        for label in ("grant expires:", "expires_at:"):
            if text.startswith(label):
                return _parse_time(text[len(label):].strip().split(" ", 1)[0])
    return None


def _usage_rows(hermes, root, profile, provider, timeout):
    text, err = _usage(hermes, root, profile, provider, timeout)
    fix = (f"wait for the quota window to reset, or add another login: "
           f"hermes {_selector(profile)}auth add {provider} --type oauth")
    if text is None:
        return [_row(profile, provider, "", "quota", "unknown", err, fix)]
    try:
        doc = json.loads(text)
    except ValueError:
        return [_row(profile, provider, "", "quota", "unknown", "`hermes usage --json` gave no JSON", fix)]
    if not isinstance(doc, dict):
        return [_row(profile, provider, "", "quota", "unknown", "`hermes usage --json` gave no JSON object", fix)]
    if doc.get("unavailable_reason"):
        return [_row(profile, provider, "", "quota", "unknown",
                     f"usage unavailable: {_clean(doc.get('unavailable_reason'))}", fix)]
    windows = doc.get("windows")
    if not isinstance(windows, list) or not windows:
        return [_row(profile, provider, "", "quota", "unknown", "no usage window reported", fix)]
    rows = []
    for window in windows:
        if not isinstance(window, dict):
            rows.append(_row(profile, provider, "", "quota", "unknown", "malformed usage window", fix))
            continue
        label = _clean(window.get("label") or "usage", 32)
        percent = window.get("used_percent")
        if isinstance(percent, bool) or not isinstance(percent, (int, float)):
            rows.append(_row(profile, provider, "", "quota", "unknown", f"{label} window has no used_percent", fix))
            continue
        used = float(percent)
        detail = f"{label} window {used:g}% used"
        if window.get("resets_at"):
            detail += f", resets {_clean(window.get('resets_at'), 40)}"
        if used >= USAGE_FAIL_PERCENT:
            rows.append(_row(profile, provider, "", "quota", "fail", detail, fix))
        else:
            rows.append(_row(profile, provider, "", "quota", "ok", detail, ""))
    return rows


def _claude_rows(claude, root, profile, timeout):
    home = _claude_home(root, profile)
    fix = f"HOME={home} claude auth login --claudeai"
    if not os.path.isdir(home):
        return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "unknown",
                     "profile home directory does not exist yet", fix)]
    doc, err = _claude_status(claude, home, timeout)
    if doc is None:
        return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "unknown", err, fix)]
    if not doc.get("loggedIn"):
        return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "fail",
                     "claude reports loggedIn false", fix)]
    method = str(doc.get("authMethod") or "")
    provider = str(doc.get("apiProvider") or "")
    if method not in ("claude.ai", "") or provider not in ("firstParty", "first-party", ""):
        return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "fail",
                     f"claude is signed in with {method or 'unknown'} via {provider or 'unknown'}, not a claude.ai subscription",
                     fix)]
    when = _parse_time(doc.get("loginExpiresAt"))
    if when is not None and when <= _now():
        return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "fail",
                     f"claude login expired {doc.get('loginExpiresAt')}", fix)]
    detail = "claude.ai subscription login present"
    if when is not None:
        detail += f", expires {doc.get('loginExpiresAt')}"
    return [_row(profile, "claude-subscription-directsdk-experimental", "", "claude", "ok", detail, "")]


def _family_rows(profile, chain, builder_families):
    rows = []
    for index, (provider, model) in enumerate(chain):
        if index == 0 or profile not in VERIFIER_PROFILES:
            continue
        family = _family(model)
        if family and family in builder_families:
            rows.append(_row(profile, provider, model, "fallback-family", "fail",
                             f"fallback {index} uses model family {family!r}, which builder also runs",
                             f"edit hosts/vps-apps/hermes/profiles/{profile}/config.yaml so fallback "
                             f"{provider}/{model} is not in builder's model family, then apply"))
    return rows


def _chain_rows(hermes, claude, root, profile, doc, builder_families, timeout, want_usage):
    rows = []
    try:
        chain = _chain(doc)
    except HealthError as exc:
        return [_row(profile, "", "", "config", "unknown", str(exc),
                     f"fix hosts/vps-apps/hermes/profiles/{profile}/config.yaml")]
    providers = _providers_config(doc)
    seen = set()
    for index, (provider, model) in enumerate(chain):
        if not provider or provider in seen:
            continue
        seen.add(provider)
        entry = providers.get(provider)
        key_env = _key_env(entry)
        if key_env:
            rows.append(_check_key_env(profile, provider, key_env))
        elif provider == "claude-subscription-directsdk-experimental":
            # Its login is the profile home's `claude` CLI session, checked below, not a Hermes auth.json entry.
            pass
        elif provider in SIGNIN_COMMANDS:
            rows.extend(_credential_rows(hermes, root, profile, provider, timeout))
        else:
            rows.append(_row(profile, provider, model, "credential", "unknown",
                             "no key_env and no owner sign-in command is known for this provider",
                             f"declare providers.{provider}.key_env, or sign in with `hermes {_selector(profile)}auth add {provider}`"))
        if provider == "claude-subscription-directsdk-experimental":
            rows.extend(_claude_rows(claude, root, profile, timeout))
        if want_usage and provider == "openai-codex":
            rows.extend(_usage_rows(hermes, root, profile, provider, timeout))
    rows.extend(_family_rows(profile, chain, builder_families))
    return rows


def _builder_families(configs):
    """The model family each builder profile runs as its PRIMARY model. A shared fallback family
    (for example xai-oauth on both verifier and builder) is not the incident this guards: the
    builder model family silently taking over verification."""
    families = set()
    for profile in BUILDER_PROFILES:
        doc = configs.get(profile)
        if not isinstance(doc, dict):
            continue
        try:
            chain = _chain(doc)
        except HealthError:
            continue
        family = _family(chain[0][1])
        if family:
            families.add(family)
    return families


def _discover(root, only):
    if only:
        for name in only:
            if not PROFILE_RE.fullmatch(name):
                raise HealthError(f"invalid profile name {name!r}")
        return list(only)
    found = []
    base = os.path.join(root, "profiles")
    for name in DEFAULT_PROFILES:
        path = os.path.join(root, "config.yaml") if name == "default" else os.path.join(base, name, "config.yaml")
        if os.path.isfile(path):
            found.append(name)
    return found


def collect(root, profiles, hermes, claude, timeout, want_usage):
    configs = {}
    missing = []
    for profile in profiles:
        path = os.path.join(_profile_home(root, profile), "config.yaml")
        if not os.path.isfile(path):
            missing.append(profile)
            continue
        try:
            configs[profile] = _load_yaml(path)
        except HealthError as exc:
            configs[profile] = exc
        except Exception:
            # One unreadable or malformed profile config is that profile's unknown row, never a crash.
            configs[profile] = HealthError("config.yaml could not be read")
    families = _builder_families({k: v for k, v in configs.items() if isinstance(v, dict)})
    rows = []
    for profile in profiles:
        doc = configs.get(profile)
        if doc is None:
            rows.append(_row(profile, "", "", "config", "unknown", "config.yaml not found",
                             f"install hosts/vps-apps/hermes/profiles/{profile} with the native build"))
        elif isinstance(doc, HealthError):
            rows.append(_row(profile, "", "", "config", "unknown", str(doc),
                             f"fix hosts/vps-apps/hermes/profiles/{profile}/config.yaml"))
        else:
            rows.extend(_chain_rows(hermes, claude, root, profile, doc, families, timeout, want_usage))
    counts = {state: sum(1 for r in rows if r["status"] == state) for state in ("ok", "fail", "unknown")}
    return {"schema": SCHEMA, "checked_at": _now().strftime("%Y-%m-%dT%H:%M:%SZ"),
            "root": root, "profiles": list(profiles), "counts": counts, "rows": rows,
            "failures": [r for r in rows if r["status"] == "fail"]}


def render_table(doc):
    lines = ["profile    provider                                     check            status  detail"]
    for r in doc["rows"]:
        lines.append(f"{r['profile']:<10} {r['provider'][:44]:<44} {r['check']:<16} {r['status']:<7} {r['detail']}")
    counts = doc["counts"]
    lines.append(f"{counts['ok']} ok, {counts['fail']} fail, {counts['unknown']} unknown")
    if doc["failures"]:
        lines.append("")
        lines.append("owner fixes:")
        for r in doc["failures"]:
            who = f"{r['profile']}/{r['provider']}" if r["provider"] else r["profile"]
            lines.append(f"  {who} [{r['check']}]: {r['fix']}")
    return "\n".join(lines)


def _notify_text(doc):
    """The cron notification: failures only, one line each, no tokens."""
    lines = [f"hermes credential health: {doc['counts']['fail']} failure(s), {doc['counts']['unknown']} unknown"]
    for r in doc["failures"]:
        who = f"{r['profile']}/{r['provider']}" if r["provider"] else r["profile"]
        lines.append(f"{who} {r['check']}: {r['detail']}")
        lines.append(f"  fix: {r['fix']}")
    return "\n".join(lines)


def main(argv):
    parser = argparse.ArgumentParser(description="Read-only Hermes fleet credential and quota health")
    parser.add_argument("--root", default=os.environ.get("HERMES_CREDENTIAL_HEALTH_ROOT", DEFAULT_ROOT))
    parser.add_argument("--profile", action="append", default=[], help="Check only this profile (repeatable)")
    parser.add_argument("--hermes", default=os.environ.get("HERMES", "hermes"))
    parser.add_argument("--claude", default=os.environ.get("CLAUDE", "claude"))
    parser.add_argument("--timeout", type=int, default=TIMEOUT_S)
    parser.add_argument("--json", action="store_true", help="Print the JSON document instead of the table")
    parser.add_argument("--table", action="store_true", help="Print the full table (for a person)")
    parser.add_argument("--notify", action="store_true",
                        help="Print the failure summary only, and only when something failed (the default)")
    parser.add_argument("--no-usage", action="store_true", help="Skip the live quota probe")
    parser.add_argument("--schedule", default="", help="Print the cron schedule and exit (used by the role)")
    args = parser.parse_args(argv)
    if args.schedule:
        if not CRON_RE.fullmatch(args.schedule.strip()):
            print("hermes-credential-health: schedule must be a five-field cron expression", file=sys.stderr)
            return 2
        print(args.schedule.strip())
        return 0
    try:
        profiles = _discover(args.root, args.profile)
        doc = collect(args.root, profiles, args.hermes, args.claude, args.timeout, not args.no_usage)
    except HealthError as exc:
        print(f"hermes-credential-health: {exc}", file=sys.stderr)
        return 2
    if args.json or args.table:
        print(json.dumps(doc, indent=2) if args.json else render_table(doc))
        return 1 if doc["counts"]["fail"] else 0
    # Default and --notify: the Hermes no-agent cron contract. Hermes delivers stdout verbatim and
    # sends nothing on empty stdout, while a non-zero exit becomes a "script failed" alert. So a
    # healthy or unknown-only run prints nothing, and a failing run prints the summary and exits 0.
    if doc["counts"]["fail"]:
        print(_notify_text(doc))
    return 0


if __name__ == "__main__":
    if yaml is None:
        _reexec_for_yaml()
    sys.exit(main(sys.argv[1:]))
