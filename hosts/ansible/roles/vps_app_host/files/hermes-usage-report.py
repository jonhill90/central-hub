#!/usr/bin/env python3
"""Read-only Hermes usage and quota-wall report.

Per profile, per provider and model, per UTC day: model calls and input, output
and cached units from ``session_model_usage``. Those rows are Hermes-recorded
counters, not the provider's official accounting. A separate provider-reported
section parses ``hermes usage --provider`` into percentages and reset times, or
says ``no usage endpoint``. Quota walls are a count of rate-limit, 429 and
allowance lines in ``logs/agent.log`` for the last 24 hours, per provider and
hour. The line text is never printed.

Opens each ``state.db`` with a ``mode=ro`` URI. A missing, locked or malformed
database becomes one sanitized row. One profile's failure does not stop the
others. Stdlib only. No network, no credential reads, no file writes.
"""

import argparse
import datetime
import json
import os
import re
import sqlite3
import subprocess
import sys
from urllib.parse import quote

SCHEMA = "central-hub.usage-report.v1"
DEFAULT_ROOT = "/opt/data"
SOURCE_NOTE = (
    "Hermes-recorded counters are not the provider official accounting. "
    "A row is that session total, dated on the UTC day of its last update, not a per-day slice. "
    "Provider-reported rows are parsed limit readings."
)
PROFILE_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
PROVIDER_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,127}$")
MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:@/-]{0,255}$")
LABEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}$")
RESET_RE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})")
PCT_RE = re.compile(r"(\d+(?:\.\d+)?)\s*%\s*used")
WALL_RE = re.compile(r"(?i)(rate[-_ ]?limit|\b429\b|allowance)")
TS_RE = re.compile(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2}):(\d{2})")
EXPLICIT_PROVIDER_RE = re.compile(
    r"(?i)\bprovider\s*[=:]\s*([A-Za-z0-9][A-Za-z0-9._-]{0,127})"
)
PROVIDER_FIELD_RE = re.compile(
    r"provider:\s*([A-Za-z0-9][A-Za-z0-9._-]{0,127})"
)
# Columns are the Hermes session_model_usage counters only. No message text,
# no admission payload, no session id, no base URL.
USAGE_SQL = (
    "SELECT billing_provider, model, api_call_count, "
    "input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, last_seen "
    "FROM session_model_usage"
)
BUSY_S = 1.0


def _safe_profile(name):
    if PROFILE_RE.fullmatch(name or ""):
        return name
    return None


def _safe_provider(name):
    if PROVIDER_RE.fullmatch(name or ""):
        return name
    return "unknown"


def _safe_model(name):
    if MODEL_RE.fullmatch(name or ""):
        return name
    return "unknown"


def _safe_label(name):
    text = " ".join(str(name or "").split())
    if LABEL_RE.fullmatch(text):
        return text
    return "window"


def _number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value


def _as_count(value):
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        return 0


def _profile_dir(root, profile):
    if profile == "default":
        return root
    return os.path.join(root, "profiles", profile)


def _discover(root):
    found = []
    if os.path.isfile(os.path.join(root, "state.db")) or os.path.isfile(os.path.join(root, "config.yaml")):
        found.append("default")
    prof = os.path.join(root, "profiles")
    if os.path.isdir(prof) and not os.path.islink(prof):
        for name in sorted(os.listdir(prof)):
            if not PROFILE_RE.fullmatch(name):
                continue
            path = os.path.join(prof, name)
            if os.path.isdir(path) and not os.path.islink(path):
                found.append(name)
    return found


def _parse_now(text):
    if not text:
        return datetime.datetime.now(datetime.timezone.utc)
    stamp = text.strip().replace("Z", "+00:00")
    moment = datetime.datetime.fromisoformat(stamp)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=datetime.timezone.utc)
    return moment.astimezone(datetime.timezone.utc)


def _db_status(exc):
    text = str(exc).lower()
    if "locked" in text:
        return "locked"
    if "malformed" in text or "not a database" in text:
        return "malformed"
    if "no such table" in text:
        return "empty"
    return "unreadable"


def _read_usage(db_path, start, end):
    """Return (rows, problem_status). problem_status is None when the file was readable."""
    if os.path.islink(db_path):
        return [], "unreadable"
    if not os.path.exists(db_path):
        return [], "missing"
    if not os.path.isfile(db_path):
        return [], "unreadable"
    uri = "file:" + quote(db_path, safe="/") + "?mode=ro"
    try:
        con = sqlite3.connect(uri, uri=True, timeout=BUSY_S)
    except sqlite3.Error as exc:
        return [], _db_status(exc)
    try:
        try:
            fetched = list(con.execute(USAGE_SQL))
        except sqlite3.Error as exc:
            status = _db_status(exc)
            if status == "empty":
                return [], None
            return [], status
    finally:
        con.close()
    rows = []
    for provider, model, calls, n_in, n_out, n_read, n_write, seen in fetched:
        try:
            moment = float(seen)
        except (TypeError, ValueError):
            continue
        if moment < start or moment > end:
            continue
        day = datetime.datetime.fromtimestamp(moment, datetime.timezone.utc).strftime("%Y-%m-%d")
        rows.append(
            (
                _safe_provider(str(provider or "")),
                _safe_model(str(model or "")),
                day,
                _as_count(calls),
                _as_count(n_in),
                _as_count(n_out),
                _as_count(n_read) + _as_count(n_write),
            )
        )
    return rows, None


def _providers_in(line):
    return [item for item in PROVIDER_FIELD_RE.findall(line) if PROVIDER_RE.fullmatch(item)]


def _chain_providers(text):
    """Primary model provider, then fallback providers. Nested auxiliary blocks are ignored."""
    found = []
    section = None
    for raw in text.splitlines():
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        if indent == 0:
            name = stripped.split(":", 1)[0].strip()
            if name in ("model", "fallback_model"):
                section = name
                rest = stripped.split(":", 1)[1] if ":" in stripped else ""
                found.extend(_providers_in(rest))
            else:
                section = None
            continue
        if section in ("model", "fallback_model"):
            found.extend(_providers_in(stripped))
    ordered = []
    for item in found:
        if item not in ordered:
            ordered.append(item)
    return ordered


def _load_chain(path):
    if not os.path.isfile(path) or os.path.islink(path):
        return []
    with open(path, encoding="utf-8") as handle:
        return _chain_providers(handle.read(200000))


def _run(argv, timeout):
    try:
        proc = subprocess.run(
            argv,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=os.environ.copy(),
            check=False,
        )
    except FileNotFoundError:
        return 127, "", ""
    except subprocess.TimeoutExpired:
        return 124, "", ""
    except OSError:
        return 126, "", ""
    return proc.returncode, proc.stdout or "", proc.stderr or ""


def _windows_from_json(text):
    try:
        doc = json.loads(text)
    except ValueError:
        return None
    if not isinstance(doc, dict):
        return None
    reason = doc.get("unavailable_reason")
    if isinstance(reason, str) and "no usage endpoint" in reason.lower():
        return "endpoint"
    windows = doc.get("windows")
    if not isinstance(windows, list):
        return None
    parsed = []
    for window in windows:
        if not isinstance(window, dict):
            continue
        used = _number(window.get("used_percent"))
        if used is None:
            continue
        reset = window.get("resets_at")
        reset_s = reset if isinstance(reset, str) and RESET_RE.fullmatch(reset.strip()) else None
        parsed.append((_safe_label(window.get("label")), used, reset_s))
    return parsed


def _windows_from_text(blob):
    parsed = []
    for line in blob.splitlines():
        percents = list(PCT_RE.finditer(line))
        if not percents:
            continue
        reset = RESET_RE.search(line)
        reset_s = reset.group(0) if reset else None
        head = line.split(":", 1)[0].strip()
        label = head if LABEL_RE.fullmatch(head) else "window"
        for match in percents:
            used = _number(float(match.group(1)))
            if used is None:
                continue
            parsed.append((label, used, reset_s))
    return parsed


def _provider_limits(hermes, profile, providers, timeout):
    limits = []
    for provider in providers:
        rc, out, err = _run(
            [hermes, "-p", profile, "usage", "--provider", provider, "--json"],
            timeout,
        )
        blob = f"{out}\n{err}"
        if "no usage endpoint" in blob.lower():
            limits.append(
                {
                    "source": "provider-reported",
                    "profile": profile,
                    "provider": provider,
                    "status": "no usage endpoint",
                }
            )
            continue
        if rc == 127:
            limits.append(
                {
                    "source": "provider-reported",
                    "profile": profile,
                    "provider": provider,
                    "status": "usage command unavailable",
                }
            )
            continue
        if rc == 124:
            limits.append(
                {
                    "source": "provider-reported",
                    "profile": profile,
                    "provider": provider,
                    "status": "usage timed out",
                }
            )
            continue
        parsed = _windows_from_json(out)
        if parsed == "endpoint":
            limits.append(
                {
                    "source": "provider-reported",
                    "profile": profile,
                    "provider": provider,
                    "status": "no usage endpoint",
                }
            )
            continue
        if not parsed:
            parsed = _windows_from_text(out)
        if not parsed:
            limits.append(
                {
                    "source": "provider-reported",
                    "profile": profile,
                    "provider": provider,
                    "status": "usage unread",
                }
            )
            continue
        for label, used, reset_s in parsed:
            item = {
                "source": "provider-reported",
                "profile": profile,
                "provider": provider,
                "label": label,
                "used_percent": used,
            }
            if reset_s:
                item["resets_at"] = reset_s
            limits.append(item)
    return limits


def _provider_in_line(line, known):
    match = EXPLICIT_PROVIDER_RE.search(line)
    if match and PROVIDER_RE.fullmatch(match.group(1)):
        return match.group(1)
    ordered = list(known)
    for left in range(len(ordered)):
        for right in range(left + 1, len(ordered)):
            if len(ordered[right]) > len(ordered[left]):
                ordered[left], ordered[right] = ordered[right], ordered[left]
    for name in ordered:
        if re.search(rf"(?<![A-Za-z0-9._-]){re.escape(name)}(?![A-Za-z0-9._-])", line):
            return name
    return "unattributed"


def _read_walls(log_path, known, start, end):
    if os.path.islink(log_path):
        raise OSError("refused")
    if not os.path.exists(log_path):
        return {}
    if not os.path.isfile(log_path):
        raise OSError("not a file")
    counts = {}
    with open(log_path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            if not WALL_RE.search(line):
                continue
            stamp = TS_RE.search(line)
            if not stamp:
                continue
            moment = datetime.datetime(
                int(stamp.group(1)[0:4]),
                int(stamp.group(1)[5:7]),
                int(stamp.group(1)[8:10]),
                int(stamp.group(2)),
                int(stamp.group(3)),
                int(stamp.group(4)),
                tzinfo=datetime.timezone.utc,
            )
            if moment < start or moment > end:
                continue
            provider = _provider_in_line(line, known)
            hour = moment.strftime("%Y-%m-%dT%H")
            counts[(provider, hour)] = counts.get((provider, hour), 0) + 1
    return counts


def _one_profile(root, profile, hermes, timeout, usage_start, usage_end, wall_start, wall_end):
    folder = _profile_dir(root, profile)
    db_path = os.path.join(folder, "state.db")
    usage, problem = _read_usage(db_path, usage_start, usage_end)
    try:
        chain = _load_chain(os.path.join(folder, "config.yaml"))
    except OSError:
        chain = []
    limits = _provider_limits(hermes, profile, chain, timeout)
    known = []
    for item in chain + [entry[0] for entry in usage]:
        if item not in known:
            known.append(item)
    walls = _read_walls(os.path.join(folder, "logs", "agent.log"), known, wall_start, wall_end)
    return usage, problem, limits, walls


def _aggregate(profile, usage):
    totals = {}
    for provider, model, day, calls, n_in, n_out, n_cached in usage:
        slot = totals.setdefault((provider, model, day), [0, 0, 0, 0])
        slot[0] += calls
        slot[1] += n_in
        slot[2] += n_out
        slot[3] += n_cached
    rows = []
    for (provider, model, day), (calls, n_in, n_out, n_cached) in sorted(totals.items()):
        rows.append(
            {
                "source": "hermes-recorded",
                "profile": profile,
                "provider": provider,
                "model": model,
                "day": day,
                "calls": calls,
                "n_in": n_in,
                "n_out": n_out,
                "n_cached": n_cached,
            }
        )
    return rows


def build_report(root, profiles, hermes, timeout, days, now):
    usage_start = (now - datetime.timedelta(days=days)).timestamp()
    usage_end = now.timestamp()
    wall_start = now - datetime.timedelta(hours=24)
    rows = []
    problems = []
    limits = []
    wall_rows = []
    for profile in profiles:
        try:
            usage, problem, got_limits, walls = _one_profile(
                root, profile, hermes, timeout, usage_start, usage_end, wall_start, now
            )
        except Exception:
            problems.append({"profile": profile, "status": "unreadable"})
            continue
        rows.extend(_aggregate(profile, usage))
        if problem:
            problems.append({"profile": profile, "status": problem})
        limits.extend(got_limits)
        for (provider, hour), count in sorted(walls.items()):
            wall_rows.append(
                {
                    "profile": profile,
                    "provider": provider,
                    "hour": hour,
                    "count": count,
                }
            )
    ordered = sorted(
        (
            item["profile"],
            item["provider"],
            item["model"],
            item["day"],
            item,
        )
        for item in rows
    )
    rows = [item for _profile, _provider, _model, _day, item in ordered]
    return {
        "schema": SCHEMA,
        "source_note": SOURCE_NOTE,
        "window_days": days,
        "rows": rows,
        "quota_walls": wall_rows,
        "provider_limits": limits,
        "problems": problems,
    }


def _emit_default(doc):
    print(doc["source_note"])
    for row in doc["rows"]:
        print(
            "hermes-recorded"
            f" profile={row['profile']} provider={row['provider']} model={row['model']}"
            f" day={row['day']} calls={row['calls']} n_in={row['n_in']}"
            f" n_out={row['n_out']} n_cached={row['n_cached']}"
        )
    print("quota walls last 24h per provider")
    if not doc["quota_walls"]:
        print("quota-walls-24h count=0")
    for wall in doc["quota_walls"]:
        print(
            "quota-walls-24h"
            f" profile={wall['profile']} provider={wall['provider']}"
            f" hour={wall['hour']} count={wall['count']}"
        )
    for item in doc["provider_limits"]:
        if item.get("status") == "no usage endpoint":
            print(
                f"provider-reported profile={item['profile']} provider={item['provider']} no usage endpoint"
            )
            continue
        if "used_percent" not in item:
            print(
                f"provider-reported profile={item['profile']} provider={item['provider']} status={item.get('status', 'usage unread')}"
            )
            continue
        reset = item.get("resets_at") or "none"
        print(
            "provider-reported"
            f" profile={item['profile']} provider={item['provider']} label={item.get('label', 'window')}"
            f" used_percent={item['used_percent']} resets_at={reset}"
        )
    for problem in doc["problems"]:
        print(f"problem profile={problem['profile']} status={problem['status']}")


def _emit_table(doc):
    print(doc["source_note"])
    print("source profile provider model day calls n_in n_out n_cached")
    for row in doc["rows"]:
        print(
            f"{row['source']} {row['profile']} {row['provider']} {row['model']} {row['day']}"
            f" {row['calls']} {row['n_in']} {row['n_out']} {row['n_cached']}"
        )
    print("quota walls last 24h per provider")
    print("profile provider hour count")
    for wall in doc["quota_walls"]:
        print(f"{wall['profile']} {wall['provider']} {wall['hour']} {wall['count']}")
    print("provider-reported limits")
    for item in doc["provider_limits"]:
        if item.get("status") == "no usage endpoint":
            print(f"provider-reported {item['profile']} {item['provider']} no usage endpoint")
        elif "used_percent" in item:
            reset = item.get("resets_at") or "none"
            print(
                f"provider-reported {item['profile']} {item['provider']}"
                f" {item.get('label', 'window')} {item['used_percent']} {reset}"
            )
        else:
            print(f"provider-reported {item['profile']} {item['provider']} {item.get('status', 'usage unread')}")


def main(argv):
    parser = argparse.ArgumentParser(description="Read-only Hermes usage and quota-wall report")
    parser.add_argument("--root", default=DEFAULT_ROOT)
    parser.add_argument("--hermes", default="hermes")
    parser.add_argument("--timeout", type=float, default=20)
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--now", default="")
    parser.add_argument("--profile", action="append", default=[])
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--table", action="store_true")
    args = parser.parse_args(argv)
    if args.json and args.table:
        print("usage-report: choose either --json or --table", file=sys.stderr)
        return 2
    if args.days < 1 or args.days > 3660:
        print("usage-report: --days must be from 1 to 3660", file=sys.stderr)
        return 2
    if args.timeout <= 0:
        print("usage-report: --timeout must be positive", file=sys.stderr)
        return 2
    try:
        now = _parse_now(args.now)
    except ValueError:
        print("usage-report: invalid time", file=sys.stderr)
        return 2
    profiles = []
    for name in args.profile:
        safe = _safe_profile(name)
        if safe is None:
            print("usage-report: invalid profile name", file=sys.stderr)
            return 2
        profiles.append(safe)
    if not profiles:
        profiles = _discover(args.root)
    doc = build_report(args.root, profiles, args.hermes, args.timeout, args.days, now)
    if args.json:
        print(json.dumps(doc, indent=2))
    elif args.table:
        _emit_table(doc)
    else:
        _emit_default(doc)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
