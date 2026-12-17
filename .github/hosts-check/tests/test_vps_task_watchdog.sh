#!/usr/bin/env bash
# The deterministic task watchdog (runbook paperclip-control-plane-and-routing.md, step 7): the role's
# files/task-watchdog.py, run for real against a stand-in loopback Paperclip bridge. It never counts a watchdog issue
# (recursion guard), alerts once on an in_progress or todo issue unchanged past the stall time and only lists a blocked
# one, re-alerts after 30 then 60 minutes, goes terminal_failed after the 120-minute backoff and then stays quiet,
# starts over when the issue moves, keeps a 0600 state file it replaces atomically, refuses a symlinked state or lock
# file and a non-loopback bridge, skips without change while another run holds the lock, writes nothing on --dry-run,
# prints the same JSON for the same input, exits 1 when the bridge is down, and holds no model client. The role
# installs it 0750 hermes:hermes in the Hermes scripts folder and registers one no-agent cron job, all off by default.
# Usage: .github/hosts-check/tests/test_vps_task_watchdog.sh   (needs python3 with PyYAML)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host "$t" <<'P'
import fcntl, http.server, json, os, re, stat, subprocess, sys, threading
from pathlib import Path

import yaml

role, t = Path(sys.argv[1]), Path(sys.argv[2])
script = role / "files/task-watchdog.py"
fail = 0
def check(cond, msg, detail=""):
    global fail
    if cond:
        print(f"ok   {msg}")
    else:
        fail = 1
        print(f"FAIL {msg}: {detail}")

# The stand-in bridge: GET /issues returns whatever issues.json holds and records each query.
feed = t / "issues.json"
queries = []
redirect_mode = [False]
class Bridge(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        queries.append(self.path)
        if redirect_mode[0]:
            self.send_response(302)
            self.send_header("Location", "http://192.0.2.1/evil")
            self.end_headers()
            return
        if not self.path.startswith("/issues?"):
            self.send_response(404); self.end_headers(); return
        body = feed.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *a):
        pass
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Bridge)
threading.Thread(target=srv.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{srv.server_address[1]}"

def issue(n, status, title, updated):
    return {"id": f"00000000-0000-4000-8000-{n:012d}", "identifier": f"HIL-{n}", "status": status,
            "title": title, "updatedAt": updated, "assigneeAgentId": None, "parentId": None}
def put(*items):
    feed.write_text(json.dumps({"issues": list(items), "count": len(items)}))

state_dir = t / "state"
def run(now, *extra, state=state_dir, bridge=None, text=False):
    argv = [sys.executable, "-I", str(script), "--bridge-url", bridge or url, "--state-dir", str(state),
            "--now", now, *extra]
    if not text:
        argv.append("--json")
    p = subprocess.run(argv, capture_output=True, text=True, timeout=60)
    doc = None
    if not text:
        try:
            doc = json.loads(p.stdout)
        except json.JSONDecodeError:
            doc = {"unparsed": p.stdout, "stderr": p.stderr}
    return p, doc

T0 = "2026-12-17T12:00:00Z"
put(issue(1, "in_progress", "Fix the login page", "2026-12-17T08:00:00Z"),
    issue(2, "in_progress", "Task Watchdog — Stalled Subtree & Verification Sweep", "2026-12-16T00:00:00Z"),
    issue(3, "todo", "[WATCHDOG] sweep", "2026-12-16T00:00:00Z"),
    issue(4, "blocked", "Waiting on a decision", "2026-12-16T00:00:00Z"),
    issue(5, "in_progress", "Fresh work", "2026-12-17T11:30:00Z"),
    issue(6, "todo", "Stalled Subtree audit for HIL-1", "2026-12-16T00:00:00Z"),
    issue(7, "blocked", "Watchdog review for HIL-1", "2026-12-16T00:00:00Z"),
    issue(8, "in_progress", "TASK-WATCHDOG nightly sweep", "2026-12-16T00:00:00Z"),
    issue(9, "todo", "task_watchdog underscore variant", "2026-12-16T00:00:00Z"),
    {"id": "not-a-uuid", "title": "x", "status": "todo", "updatedAt": T0})

p, d = run(T0)
check(p.returncode == 0 and d.get("status") == "ok" and d.get("llm_tokens") == 0,
      "a sweep exits 0 with status ok and 0 LLM tokens", (p.returncode, p.stdout, p.stderr))
check(d.get("excluded_watchdog") == 6 and d.get("checked") == 3 and d.get("malformed") == 1,
      "the recursion guard skips every watchdog title including hyphenated and underscore variants", d)
check(d.get("alerted") == ["HIL-1"] and d.get("blocked") == ["HIL-4"] and
      [r["identifier"] for r in d.get("stalled", [])] == ["HIL-1"],
      "only the in_progress issue unchanged past 120 minutes alerts; blocked is listed, fresh work is not", d)
check(queries and queries[-1] == "/issues?status=in_progress%2Cblocked%2Ctodo&limit=100",
      "it asks the bridge for in_progress, blocked and todo issues, limit 100", queries[-1:])
sf = state_dir / "state.json"
check(sf.is_file() and stat.S_IMODE(sf.stat().st_mode) == 0o600 and stat.S_IMODE(state_dir.stat().st_mode) == 0o700,
      "the state file is 0600 in a 0700 folder", oct(sf.stat().st_mode) if sf.exists() else "missing")
check(not [x for x in state_dir.iterdir() if x.name.endswith(".tmp")], "no temporary file is left behind")

# From here on only HIL-1 (and the watchdog and blocked issues) stay open, so the clock can move.
put(issue(1, "in_progress", "Fix the login page", "2026-12-17T08:00:00Z"),
    issue(2, "in_progress", "Task Watchdog — Stalled Subtree & Verification Sweep", "2026-12-16T00:00:00Z"),
    issue(4, "blocked", "Waiting on a decision", "2026-12-16T00:00:00Z"))

p, d = run("2026-12-17T12:29:00Z")
check(d.get("alerted") == [] and d.get("suppressed") == 1, "a second run inside the 30-minute backoff stays quiet", d)
p, _ = run("2026-12-17T12:29:00Z", text=True)
check(p.returncode == 0 and p.stdout == "", "text mode prints nothing when there is nothing new", p.stdout)
p, d = run("2026-12-17T12:30:00Z")
check(d.get("alerted") == ["HIL-1"] and d["stalled"][0]["attempts"] == 2, "after 30 minutes it re-alerts (2/3)", d)
p, d = run("2026-12-17T13:29:00Z")
check(d.get("alerted") == [], "the second backoff is 60 minutes", d)
p, _ = run("2026-12-17T13:30:00Z", text=True)
check(p.returncode == 0 and "HIL-1" in p.stdout and "alert 3/3" in p.stdout and "[WATCHDOG]" in p.stdout,
      "after 60 more minutes it alerts the third and last time, in text mode for the cron job", p.stdout)
p, d = run("2026-12-17T15:29:00Z")
check(d.get("alerted") == [] and d.get("terminal_failed") == [], "the third backoff is 120 minutes", d)
p, d = run("2026-12-17T15:30:00Z")
check(d.get("terminal_failed") == ["HIL-1"] and d["stalled"][0]["state"] == "terminal_failed",
      "after max_retries=3 and the 120-minute backoff the issue goes terminal_failed, reported once", d)
p, d = run("2026-12-18T15:30:00Z")
check(d.get("alerted") == [] and d.get("terminal_failed") == [] and d["stalled"][0]["state"] == "terminal_failed",
      "a terminal_failed issue stays quiet a day later", d)
saved = json.loads(sf.read_text())
check(saved["issues"]["00000000-0000-4000-8000-000000000001"]["state"] == "terminal_failed" and
      saved.get("schema") == "task-watchdog/v1", "terminal_failed is persisted in the state JSON", saved)

# A single truncated/omitted bridge response must NOT clear terminal_failed state.
put()
p, d = run("2026-12-18T15:40:00Z")
saved_after_omit = json.loads(sf.read_text())
check("00000000-0000-4000-8000-000000000001" in saved_after_omit["issues"] and
      saved_after_omit["issues"]["00000000-0000-4000-8000-000000000001"]["state"] == "terminal_failed",
      "terminal_failed survives a single omitted/truncated bridge sweep", saved_after_omit)
put(issue(1, "in_progress", "Fix the login page", "2026-12-17T08:00:00Z"))
p, d = run("2026-12-18T15:50:00Z")
check(d.get("alerted") == [] and d.get("terminal_failed") == [],
      "re-seeing the same terminal_failed issue after a truncated sweep stays quiet", d)

put(issue(1, "in_progress", "Fix the login page", "2026-12-18T10:00:00Z"))
p, d = run("2026-12-18T16:30:00Z")
check(d.get("alerted") == ["HIL-1"] and d["stalled"][0]["attempts"] == 1,
      "when the issue moves (new updatedAt) and stalls again, it starts over at 1/3", d)
# Active retry state must survive omitted/truncated sweeps so bounded retries cannot reset.
put()
p, d = run("2026-12-18T16:40:00Z")
p, d = run("2026-12-18T16:45:00Z")
saved_mid = json.loads(sf.read_text())
check("00000000-0000-4000-8000-000000000001" in saved_mid["issues"] and
      saved_mid["issues"]["00000000-0000-4000-8000-000000000001"]["attempts"] == 1,
      "active retry budget survives repeated omitted/truncated bridge sweeps", saved_mid)
put(issue(1, "in_progress", "Fix the login page", "2026-12-18T10:00:00Z"))
p, d = run("2026-12-18T16:50:00Z")
check(d.get("alerted") == [] and d["stalled"][0]["attempts"] == 1,
      "re-seeing the same active issue inside backoff stays suppressed at attempts=1", d)
# Once omitted past the 168-hour retention window, the old entry expires cleanly.
put()
p, d = run("2026-12-25T16:50:00Z")
check(json.loads(sf.read_text())["issues"] == {}, "an omitted entry expires after the 168-hour retention window", d)

# --dry-run writes nothing; the same input prints the same bytes.
put(issue(9, "todo", "Old todo", "2026-12-01T00:00:00Z"))
before = sf.read_bytes()
p1, d1 = run("2026-12-18T16:00:00Z", "--dry-run")
p2, d2 = run("2026-12-18T16:00:00Z", "--dry-run")
check(sf.read_bytes() == before and d1.get("dry_run") is True and d1.get("alerted") == ["HIL-9"],
      "--dry-run reads the state but never writes it", d1)
check(p1.stdout == p2.stdout, "the JSON summary is deterministic for the same input")

# Lock: a held lock skips the run and changes nothing.
lock = os.open(state_dir / "task-watchdog.lock", os.O_RDWR)
fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
p, d = run("2026-12-18T16:00:00Z")
check(p.returncode == 0 and d.get("status") == "skipped_locked" and sf.read_bytes() == before,
      "a run while another holds the flock exits 0 as skipped_locked and changes nothing", d)
os.close(lock)

# Symlinks and non-regular files are refused, and their targets are left alone.
evil = t / "evil"
evil.mkdir()
target = t / "target.json"
target.write_text("keep")
(evil / "state.json").symlink_to(target)
p, d = run("2026-12-18T16:00:00Z", state=evil)
check(p.returncode == 1 and d.get("status") == "error" and target.read_text() == "keep",
      "a symlinked state file is refused (exit 1) and its target untouched", d)
evil2 = t / "evil2"
evil2.mkdir()
(evil2 / "task-watchdog.lock").symlink_to(target)
p, d = run("2026-12-18T16:00:00Z", state=evil2)
check(p.returncode == 1 and "lock" in d.get("error", "") and target.read_text() == "keep",
      "a symlinked lock file is refused", d)
fifo_dir = t / "fifo"
fifo_dir.mkdir()
os.mkfifo(fifo_dir / "state.json")
p, d = run("2026-12-18T16:00:00Z", state=fifo_dir)
check(p.returncode == 1 and "non-regular" in d.get("error", ""), "a FIFO state file is refused without blocking", d)
(t / "linkdir").symlink_to(state_dir)
p, d = run("2026-12-18T16:00:00Z", state=t / "linkdir")
check(p.returncode == 1, "a symlinked state folder is refused", d)

# Bridge checks.
redirect_mode[0] = True
p, d = run("2026-12-18T16:00:00Z")
redirect_mode[0] = False
check(p.returncode == 1 and d.get("status") == "error" and "302" in d.get("error", ""),
      "an HTTP redirect from the bridge is refused without following", d)
p, _ = run("2026-12-18T16:00:00Z", bridge="http://192.0.2.1:8649")
check(p.returncode == 2 and "loopback" in p.stderr, "a non-loopback bridge URL is refused", p.stderr)
p, d = run("2026-12-18T16:00:00Z", bridge="http://127.0.0.1:9")
check(p.returncode == 1 and d.get("status") == "error" and "unreachable" in d.get("error", ""),
      "a bridge that is down ends the sweep with exit 1", d)
srv.shutdown()

src = script.read_text()
check(not any(w in src.lower() for w in ("anthropic", "openai", "hermes chat", "api_key", "/v1/chat")),
      "the script holds no model client or credential")
for flag in ("O_NOFOLLOW", "O_NONBLOCK", "S_ISREG", "LOCK_NB", "os.replace"):
    check(flag in src, f"the script uses {flag}")

# The role: off by default, installs 0750 hermes:hermes, registers one no-agent cron job only when missing.
defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
check(defaults["vps_app_host_task_watchdog_enabled"] is False and
      defaults["vps_app_host_task_watchdog_path"] == "/home/hermes/data/scripts/task_watchdog.py" and
      defaults["vps_app_host_task_watchdog_job_name"] == "task-watchdog-deterministic" and
      defaults["vps_app_host_task_watchdog_schedule"] == "*/30 * * * *" and
      defaults["vps_app_host_task_watchdog_deliver"] == "local",
      "defaults: off, Hermes scripts folder, task-watchdog-deterministic every 30 minutes, local delivery")
specs = yaml.safe_load((role / "meta/argument_specs.yml").read_text())["argument_specs"]["main"]["options"]
check(all(k in specs for k in defaults if k.startswith("vps_app_host_task_watchdog_")),
      "every task watchdog variable has an argument spec")
tasks = yaml.safe_load((role / "tasks/ops_bridges.yml").read_text())
by = {x["name"]: x for x in tasks}
inst = by.get("Deterministic task watchdog script (zero LLM tokens)", {})
cp = inst.get("ansible.builtin.copy", {})
check(cp.get("src") == "task-watchdog.py" and cp.get("owner") == "hermes" and cp.get("group") == "hermes" and
      cp.get("mode") == "0750" and inst.get("when") == "vps_app_host_task_watchdog_enabled | bool",
      "the role installs the script 0750 hermes:hermes when enabled", inst)
reg = by.get("Register the task watchdog as a no-agent Hermes cron job", {})
argv = reg.get("ansible.builtin.command", {}).get("argv", [])
when_list = [str(c) for c in reg.get("when", [])]
cron_cond = next((c for c in when_list if "is not search" in c), "")
check("--no-agent" in argv and argv[argv.index("--script") + 1] == "{{ vps_app_host_task_watchdog_path | basename }}"
      and argv[-1] == "{{ vps_app_host_task_watchdog_schedule }}" and
      "regex_escape" in cron_cond and r"\s" not in cron_cond,
      "the role registers a no-agent cron job running the script, only when an exact single-line Name is absent", (argv, cron_cond))
# Behavioral check of the exact regex used in ops_bridges.yml (must not match across newlines or prefix collisions).
m_pat = re.search(r"is not search\('([^']+)'\s*~\s*\([^)]+\)\s*~\s*'([^']+)'\)", cron_cond)
pat = (m_pat.group(1) + re.escape("task-watchdog-deterministic") + m_pat.group(2)) if m_pat else ""
check(bool(pat)
      and bool(re.search(pat, "    Name:      task-watchdog-deterministic\n"))
      and not re.search(pat, "    Name:      task-watchdog-deterministic-v2\n")
      and not re.search(pat, "    Name:\ntask-watchdog-deterministic\n"),
      "the cron matching regex matches exact single-line Name and rejects prefix collisions and newline crossings", pat)
names = [x["name"] for x in tasks]
check(names.index("Check task watchdog settings when enabled") < names.index(inst.get("name", "")) <
      names.index("Read Hermes's scheduled jobs for the task watchdog") < names.index(reg.get("name", "")),
      "the role checks settings, installs, reads the jobs, then registers")
assert_task = by["Check task watchdog settings when enabled"]["ansible.builtin.assert"]["that"]
check("vps_app_host_paperclip_bridge_enabled | bool" in assert_task, "the watchdog requires the Paperclip bridge")

print("PASS" if not fail else "FAILED")
sys.exit(fail)
P
