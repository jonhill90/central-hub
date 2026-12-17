#!/usr/bin/env python3
"""Deterministic, zero-token Paperclip task watchdog (runbook paperclip-control-plane-and-routing.md, step 7).

Runs as a Hermes `no-agent` cron job inside the hermes container: it reads open issues from the allowlisted loopback
Paperclip bridge (GET /issues on 127.0.0.1:8649), finds work that stopped moving, and prints a short alert. It never
calls a model, never writes to Paperclip and never creates an issue, so it cannot spend tokens or make its own work.

- Recursion guard: an issue whose title names a watchdog sweep (Task Watchdog, Stalled Subtree, [WATCHDOG],
  Watchdog review) is never counted, so the watchdog cannot alert on, or breed, watchdog work.
- Stalled: status in_progress or todo, unchanged (same status and updatedAt) for --stall-minutes. A blocked issue is
  listed, not alerted: it already waits on a named owner.
- Dedupe and bounded retries: one alert per stalled issue, re-sent after 30, then 60 minutes (exponential backoff from
  --backoff-minutes), at most --max-retries times; when the last backoff (120 minutes) passes with no progress the issue
  goes to `terminal_failed`, is reported once, and stays quiet until it moves. Any change of status or updatedAt
  resets it. The state lives in a 0600 JSON file, read and written with O_NOFOLLOW | O_NONBLOCK and an S_ISREG check,
  and replaced atomically.
- Concurrency: a non-blocking fcntl.flock on a lock file beside the state; a second run while one holds it exits 0 as
  `skipped_locked` and changes nothing.

Output: plain text by default (empty when there is nothing new, so the cron job stays silent), or with --json one
sorted, deterministic JSON document for audits. Exit 0 when the sweep ran (or was skipped by the lock), 1 when the
bridge or the state file failed, 2 on bad arguments.
"""

from __future__ import annotations

import argparse
import datetime as dt
import errno
import fcntl
import ipaddress
import json
import os
import re
import stat
import sys
import urllib.error
import urllib.parse
import urllib.request

SCHEMA = "task-watchdog/v1"
DEFAULT_BRIDGE_URL = "http://127.0.0.1:8649"
DEFAULT_STATUSES = ("in_progress", "blocked", "todo")
STALL_STATUSES = frozenset({"in_progress", "todo"})
ALLOWED_STATUSES = frozenset({"backlog", "todo", "in_progress", "in_review", "blocked", "done", "cancelled"})
RECURSION_GUARD_RE = re.compile(
    r"(?:task[-_\s]+watchdog|stalled[-_\s]+subtree|\[\s*watchdog\s*\]|watchdog[-_\s]+(?:sweep|review))",
    re.I,
)
STATE_RETENTION_HOURS = 168
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)
MAX_STATE_BYTES = 1024 * 1024
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
OPEN_FLAGS = os.O_NOFOLLOW | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0)


class WatchdogError(Exception):
    """A failure that ends the sweep with exit 1 and a short, secret-free reason."""


def _utc(value: str) -> dt.datetime:
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    parsed = dt.datetime.fromisoformat(text)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _iso(value: dt.datetime) -> str:
    return value.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _loopback_url(url: str) -> str:
    parsed = urllib.parse.urlsplit(url)
    host = parsed.hostname or ""
    if parsed.scheme != "http" or parsed.username or parsed.password:
        raise argparse.ArgumentTypeError("bridge URL must be plain http on loopback")
    if host != "localhost":
        try:
            if not ipaddress.ip_address(host).is_loopback:
                raise ValueError
        except ValueError:
            raise argparse.ArgumentTypeError("bridge URL must point at a loopback address") from None
    return url.rstrip("/")


def _positive_int(text: str) -> int:
    value = int(text)
    if value < 1:
        raise argparse.ArgumentTypeError("must be a positive integer")
    return value


def _open_regular(path: str, flags: int, mode: int = 0o600) -> int:
    """Open a regular file without following a symlink or blocking on a FIFO; refuse anything else."""
    fd = os.open(path, flags | OPEN_FLAGS, mode)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise WatchdogError(f"refusing non-regular file: {os.path.basename(path)}")
    except BaseException:
        os.close(fd)
        raise
    return fd


def _ensure_state_dir(path: str) -> None:
    try:
        os.mkdir(path, 0o700)
    except FileExistsError:
        pass
    info = os.lstat(path)
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
        raise WatchdogError("refusing state directory that is a symlink or not a directory")


def _acquire_lock(path: str) -> int | None:
    try:
        fd = _open_regular(path, os.O_RDWR | os.O_CREAT)
    except OSError as err:
        if err.errno == errno.ELOOP:
            raise WatchdogError("refusing symlinked lock file") from None
        raise WatchdogError(f"lock file unavailable: {err.strerror}") from None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as err:
        os.close(fd)
        if err.errno in (errno.EWOULDBLOCK, errno.EAGAIN, errno.EACCES):
            return None
        raise WatchdogError(f"lock failed: {err.strerror}") from None
    return fd


def _load_state(path: str) -> tuple[dict, bool]:
    """Return (state, reset). A missing file is an empty state; unreadable JSON resets it (it only dedupes)."""
    try:
        fd = _open_regular(path, os.O_RDONLY)
    except FileNotFoundError:
        return {"issues": {}}, False
    except OSError as err:
        if err.errno == errno.ELOOP:
            raise WatchdogError("refusing symlinked state file") from None
        raise WatchdogError(f"state file unreadable: {err.strerror}") from None
    with os.fdopen(fd, "rb") as fh:
        raw = fh.read(MAX_STATE_BYTES + 1)
    if len(raw) > MAX_STATE_BYTES:
        return {"issues": {}}, True
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return {"issues": {}}, True
    if not isinstance(doc, dict) or doc.get("schema") != SCHEMA or not isinstance(doc.get("issues"), dict):
        return {"issues": {}}, True
    return doc, False


def _write_state(path: str, state: dict) -> None:
    directory = os.path.dirname(path) or "."
    tmp = os.path.join(directory, f".{os.path.basename(path)}.{os.getpid()}.tmp")
    data = (json.dumps(state, sort_keys=True, indent=2) + "\n").encode("utf-8")
    try:
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | OPEN_FLAGS, 0o600)
    except FileExistsError:
        os.unlink(tmp)
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | OPEN_FLAGS, 0o600)
    try:
        os.fchmod(fd, 0o600)
        os.write(fd, data)
        os.fsync(fd)
    finally:
        os.close(fd)
    try:
        info = os.lstat(path)
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
            raise WatchdogError("refusing to replace a symlinked or non-regular state file")
    except FileNotFoundError:
        pass
    except WatchdogError:
        os.unlink(tmp)
        raise
    os.replace(tmp, path)
    dfd = os.open(directory, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Refuse HTTP redirects so a loopback bridge URL can never be redirected off-host."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(req.full_url, code, "redirect refused", headers, fp)


def _fetch_issues(bridge: str, statuses: list[str], limit: int, timeout: float) -> list[dict]:
    query = urllib.parse.urlencode({"status": ",".join(statuses), "limit": str(limit)})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirectHandler())
    try:
        with opener.open(f"{bridge}/issues?{query}", timeout=timeout) as resp:
            if resp.status != 200:
                raise WatchdogError(f"bridge returned HTTP {resp.status}")
            raw = resp.read(MAX_RESPONSE_BYTES + 1)
    except urllib.error.HTTPError as err:
        raise WatchdogError(f"bridge returned HTTP {err.code}") from None
    except (urllib.error.URLError, OSError) as err:
        reason = getattr(err, "reason", err)
        raise WatchdogError(f"bridge unreachable: {str(reason)[:80]}") from None
    if len(raw) > MAX_RESPONSE_BYTES:
        raise WatchdogError("bridge response too large")
    try:
        doc = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        raise WatchdogError("bridge returned invalid JSON") from None
    if not isinstance(doc, dict) or not isinstance(doc.get("issues"), list):
        raise WatchdogError("bridge response has no issues list")
    return [item for item in doc["issues"] if isinstance(item, dict)]


def sweep(issues: list[dict], state: dict, now: dt.datetime, args: argparse.Namespace) -> tuple[dict, dict]:
    """Pure decision step: returns (report, new_state)."""
    stall_after = dt.timedelta(minutes=args.stall_minutes)
    backoff = [args.backoff_minutes * (2**i) for i in range(args.max_retries)]
    old = state.get("issues", {})
    new: dict[str, dict] = {}
    seen_ids: set[str] = set()
    report = {
        "alerted": [],
        "blocked": [],
        "checked": 0,
        "excluded_watchdog": 0,
        "malformed": 0,
        "open_by_status": {},
        "stalled": [],
        "suppressed": 0,
        "terminal_failed": [],
    }
    for item in issues:
        issue_id, title = item.get("id"), item.get("title")
        status, updated = item.get("status"), item.get("updatedAt")
        if not (isinstance(issue_id, str) and UUID_RE.match(issue_id) and isinstance(title, str)
                and isinstance(status, str) and isinstance(updated, str)):
            report["malformed"] += 1
            continue
        try:
            updated_at = _utc(updated)
        except ValueError:
            report["malformed"] += 1
            continue
        if RECURSION_GUARD_RE.search(title):
            report["excluded_watchdog"] += 1
            continue
        report["checked"] += 1
        seen_ids.add(issue_id)
        report["open_by_status"][status] = report["open_by_status"].get(status, 0) + 1
        ident = item.get("identifier") if isinstance(item.get("identifier"), str) else issue_id
        if status == "blocked":
            report["blocked"].append(ident)
            continue
        if status not in STALL_STATUSES or now - updated_at < stall_after:
            continue
        fingerprint = f"{status}|{_iso(updated_at)}"
        entry = old.get(issue_id)
        if not isinstance(entry, dict) or entry.get("fingerprint") != fingerprint:
            entry = {"attempts": 0, "first_seen": _iso(now), "next_alert_at": _iso(now), "state": "pending"}
        entry = dict(entry, fingerprint=fingerprint, identifier=ident)
        action = "suppressed"
        if entry.get("state") == "terminal_failed":
            pass
        elif now >= _utc(entry["next_alert_at"]):
            attempts = int(entry.get("attempts", 0))
            if attempts < args.max_retries:
                entry["attempts"] = attempts + 1
                entry["state"] = "alerting"
                entry["last_alert_at"] = _iso(now)
                entry["next_alert_at"] = _iso(now + dt.timedelta(minutes=backoff[attempts]))
                action = "alerted"
            else:
                entry["state"] = "terminal_failed"
                entry["terminal_at"] = _iso(now)
                action = "terminal_failed"
        new[issue_id] = dict(entry, last_seen=_iso(now))
        if action == "suppressed":
            report["suppressed"] += 1
        else:
            report[action].append(ident)
        report["stalled"].append({
            "action": action,
            "age_minutes": int((now - updated_at).total_seconds() // 60),
            "attempts": entry["attempts"],
            "identifier": ident,
            "state": entry["state"],
            "status": status,
        })
    # Retain omitted entries (both alerting and terminal_failed) for STATE_RETENTION_HOURS so
    # truncated bridge pages (bridge caps at 100 items) cannot reset active retry budgets or clear
    # terminal_failed state. Items present in the current feed as fresh/blocked are dropped (seen_ids).
    retention = dt.timedelta(hours=STATE_RETENTION_HOURS)
    for issue_id, entry in old.items():
        if issue_id in new or issue_id in seen_ids or not isinstance(entry, dict):
            continue
        stamp = entry.get("last_seen") or entry.get("terminal_at") or entry.get("first_seen")
        if not isinstance(stamp, str):
            continue
        try:
            seen_at = _utc(stamp)
        except ValueError:
            continue
        if now - seen_at < retention:
            new[issue_id] = entry
    for key in ("alerted", "blocked", "terminal_failed"):
        report[key].sort()
    report["stalled"].sort(key=lambda row: row["identifier"])
    return report, {"issues": new, "schema": SCHEMA}


def _text(report: dict) -> str:
    rows = {row["identifier"]: row for row in report["stalled"]}
    lines = []
    for ident in report["alerted"]:
        row = rows[ident]
        lines.append(f"- {ident} ({row['status']}) unchanged for {row['age_minutes']} min, "
                     f"alert {row['attempts']}/{report['max_retries']}")
    for ident in report["terminal_failed"]:
        lines.append(f"- {ident} terminal_failed: still stalled after {report['max_retries']} alerts; "
                     "quiet until it changes")
    if not lines:
        return ""
    return "**[WATCHDOG] Stalled Paperclip issues (deterministic, 0 LLM tokens):**\n" + "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    home = os.environ.get("HERMES_HOME") or os.path.expanduser("~/.hermes")
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--bridge-url", type=_loopback_url,
                        default=os.environ.get("TASK_WATCHDOG_BRIDGE_URL", DEFAULT_BRIDGE_URL))
    parser.add_argument("--state-dir", default=os.environ.get("TASK_WATCHDOG_STATE_DIR",
                                                              os.path.join(home, "task-watchdog")))
    parser.add_argument("--statuses", default=",".join(DEFAULT_STATUSES))
    parser.add_argument("--limit", type=_positive_int, default=100)
    parser.add_argument("--stall-minutes", type=_positive_int, default=120)
    parser.add_argument("--max-retries", type=_positive_int, default=3)
    parser.add_argument("--backoff-minutes", type=_positive_int, default=30)
    parser.add_argument("--timeout", type=float, default=15.0)
    parser.add_argument("--now", help="ISO-8601 time to judge against (tests); default: the clock")
    parser.add_argument("--json", action="store_true", help="print one deterministic JSON summary")
    parser.add_argument("--dry-run", action="store_true", help="read the state but never write it")
    args = parser.parse_args(argv)

    statuses = [s.strip() for s in args.statuses.split(",") if s.strip()]
    if not statuses or any(s not in ALLOWED_STATUSES for s in statuses) or args.limit > 100:
        parser.error("statuses must be Paperclip issue statuses and limit 1..100")
    now = _utc(args.now) if args.now else dt.datetime.now(dt.timezone.utc)

    base = {"backoff_minutes": [args.backoff_minutes * (2**i) for i in range(args.max_retries)],
            "llm_tokens": 0, "max_retries": args.max_retries, "now": _iso(now), "schema": SCHEMA,
            "stall_minutes": args.stall_minutes}
    lock_fd = None
    try:
        _ensure_state_dir(args.state_dir)
        lock_fd = _acquire_lock(os.path.join(args.state_dir, "task-watchdog.lock"))
        if lock_fd is None:
            result = dict(base, status="skipped_locked")
            print(json.dumps(result, sort_keys=True) if args.json else "", end="\n" if args.json else "")
            return 0
        state_path = os.path.join(args.state_dir, "state.json")
        state, reset = _load_state(state_path)
        issues = _fetch_issues(args.bridge_url, statuses, args.limit, args.timeout)
        report, new_state = sweep(issues, state, now, args)
        if not args.dry_run:
            _write_state(state_path, new_state)
        result = dict(base, **report, dry_run=args.dry_run, state_reset=reset, status="ok")
    except WatchdogError as err:
        result = dict(base, error=str(err), status="error")
        if args.json:
            print(json.dumps(result, sort_keys=True))
        else:
            print(f"**[WATCHDOG] task watchdog failed:** {err}")
        return 1
    finally:
        if lock_fd is not None:
            os.close(lock_fd)
    if args.json:
        print(json.dumps(result, sort_keys=True))
    else:
        text = _text(result)
        if text:
            print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
