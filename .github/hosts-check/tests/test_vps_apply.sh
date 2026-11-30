#!/usr/bin/env bash
# vps-apply (hosts/ansible/roles/vps_app_host/files/vps-apply.py), imported and run in a temp folder with its paths, users,
# subprocess and OmniRoute's address swapped for stand-ins: `secrets` makes Valkey's password and the six names OmniRoute
# 3.8.53 reads, keeps them on a second run, carries an older file's bridge secret over and drops its VPS_* names, makes all
# again on `rotate`, and never prints a value; OmniRoute's proof passes on health 200 and unauthenticated /v1/models 401 only.
# Usage: .github/hosts-check/tests/test_vps_apply.sh   (needs python3)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host/files/vps-apply.py "$t" <<'P'
import contextlib, http.server, importlib.machinery, importlib.util, io, os, re, subprocess, sys, threading, types
from pathlib import Path

src, t = sys.argv[1], Path(sys.argv[2])
loader = importlib.machinery.SourceFileLoader("vps_apply", src)
spec = importlib.util.spec_from_loader("vps_apply", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)

fail = 0
def ok(msg): print(f"ok   {msg}")
def bad(msg):
    global fail
    print(f"FAIL {msg}")
    fail = 1

home = t / "home"
home.mkdir()
m.WORK, m.LOGS, m.SUMMARY = t, t / "logs", t / "logs/summary.jsonl"
m.VALKEY_SECRET = t / "valkey/vps-secret.conf"
user = types.SimpleNamespace(pw_uid=os.getuid(), pw_dir=str(home))
m.pwd = types.SimpleNamespace(getpwnam=lambda name: user)
m.grp = types.SimpleNamespace(getgrnam=lambda name: types.SimpleNamespace(gr_gid=os.getgid()))
calls, state = [], {"omniroute": "inactive"}
def run(argv, **kw):
    calls.append(argv)
    if "is-active" not in argv:
        return subprocess.CompletedProcess(argv, 0, "", "")
    out = state.get(argv[2], "inactive") + "\n"
    return subprocess.CompletedProcess(argv, 0 if out == "active\n" else 3, out, "")
m.subprocess = types.SimpleNamespace(run=run, SubprocessError=subprocess.SubprocessError)
os.environ["SUDO_USER"] = m.DEPLOY_USER
env_file = home / ".config/vps-apps/secrets.env"
names = {"JWT_SECRET", "API_KEY_SECRET", "STORAGE_ENCRYPTION_KEY", "INITIAL_PASSWORD", "OMNIROUTE_WS_BRIDGE_SECRET", "REDIS_URL"}

def secrets(rotate):
    calls.clear()
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        m.make_secrets(rotate=rotate)
    pw = re.search(r"^requirepass (\S+)$", m.VALKEY_SECRET.read_text(), re.M).group(1)
    return out.getvalue(), pw, m.read_env(env_file)

def no_values(out, pw, env):
    leaked = [k for k, v in env.items() if v in out] + (["valkey password"] if pw in out else [])
    return not leaked

out, pw, env = secrets(False)
if set(env) == names and env["REDIS_URL"] == f"redis://:{pw}@127.0.0.1:6379" and \
        all(len(env[k]) >= 40 and env[k] != "CHANGEME" for k in names - {"REDIS_URL"}) and "made 7, kept 0" in m.SUMMARY.read_text():
    ok("secrets makes the valkey password and exactly the six OmniRoute names, REDIS_URL with that password")
else: bad(f"first secrets: names {sorted(env)}, summary {m.SUMMARY.read_text()!r}")
if no_values(out, pw, env) and "kept none" in out: ok("secrets prints names and counts only, no value")
else: bad(f"secrets printed a value or wrong counts: {out!r}")
if not any("restart" in c for c in calls if "omniroute.service" in c): ok("a changed file does not restart an OmniRoute that is not running")
else: bad(f"restarted a stopped OmniRoute: {calls}")

first = (pw, env)
state["omniroute"] = "active"
out, pw, env = secrets(False)
if (pw, env) == first and "made none" in out and m.SUMMARY.read_text().splitlines()[-1].count("made 0, kept 7") and \
        not any("restart" in c for c in calls):
    ok("a second secrets keeps every value, and with no change restarts nothing")
else: bad(f"second secrets changed something: {out!r} {calls}")

env_file.write_text("VPS_VALKEY_PASSWORD=old\nVPS_OMNIROUTE_API_KEY=old-key\nVPS_OMNIROUTE_WS_BRIDGE_SECRET=bridge-legacy-value\n")
out, pw, env = secrets(False)
if set(env) == names and env["OMNIROUTE_WS_BRIDGE_SECRET"] == "bridge-legacy-value" and not any(k.startswith("VPS_") for k in env) and \
        "bridge-legacy-value" not in out and no_values(out, pw, env):
    ok("an older file's bridge secret is kept under OMNIROUTE_WS_BRIDGE_SECRET and its VPS_* names are dropped")
else: bad(f"migration: {sorted(env)} {out!r}")
restarts = [c for c in calls if "restart" in c and "omniroute.service" in c]
if restarts and restarts[0][:6] == ["runuser", "-u", "omniroute", "--", "env", f"XDG_RUNTIME_DIR=/run/user/{os.getuid()}"] and \
        "vps-apply: omniroute: restarted" in out:
    ok("a changed file restarts a running OmniRoute, as its user")
else: bad(f"no restart of the running OmniRoute: {calls} {out!r}")

before = (pw, env)
out, pw, env = secrets(True)
if pw != before[0] and all(env[k] != before[1][k] for k in names) and env["REDIS_URL"] == f"redis://:{pw}@127.0.0.1:6379" and \
        "kept none" in out and no_values(out, pw, env):
    ok("rotate makes every value again and REDIS_URL carries the new valkey password")
else: bad(f"rotate: {out!r}")

before = (pw, env)
real_run = m.subprocess.run
m.subprocess.run = lambda argv, **kw: subprocess.CompletedProcess(argv, 1, "", "") if "restart" in argv else real_run(argv, **kw)
out, errs, code = io.StringIO(), io.StringIO(), None
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(errs):
    try:
        m.make_secrets(rotate=True)
    except SystemExit as e:
        code = e.code
m.subprocess.run = real_run
pw = re.search(r"^requirepass (\S+)$", m.VALKEY_SECRET.read_text(), re.M).group(1)
env = m.read_env(env_file)
if code == 1 and "omniroute restart failed" in errs.getvalue() and \
        m.SUMMARY.read_text().splitlines()[-1].count("FAIL: omniroute restart") and \
        no_values(out.getvalue() + errs.getvalue(), pw, env) and no_values(out.getvalue() + errs.getvalue(), *before):
    ok("a failed restart of a running OmniRoute records FAIL and exits 1, printing no value")
else: bad(f"failed restart: exit {code}, {out.getvalue()!r} {errs.getvalue()!r}")

codes = {}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(codes.get(self.path, 404))
        self.end_headers()
        self.wfile.write(b"body-not-printed")
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv.server_port}"
codes.update({"/api/health": 200, "/v1/models": 401})
r = m.omniroute_proof(base)
if r == "pass (health 200, unauth /v1/models 401)": ok("omniroute proof passes on health 200 and unauthenticated /v1/models 401")
else: bad(f"proof on 200/401: {r}")
codes["/v1/models"] = 200
r = m.omniroute_proof(base)
if r.startswith("FAIL") and "body-not-printed" not in r: ok("omniroute proof fails when /v1/models answers with no API key")
else: bad(f"proof on 200/200: {r}")
srv.shutdown()
srv.server_close()
r = m.omniroute_proof(base)
if r.startswith("FAIL"): ok("omniroute proof fails when nothing listens")
else: bad(f"proof with no server: {r}")

m.OMNIROUTE_URL = base
codes["/v1/models"] = 401
state.update({"omniroute": "active", "openclaw": "inactive"})
out = io.StringIO()
with contextlib.redirect_stdout(out):
    m.status()
lines = out.getvalue()
if all(f"vps-apply: {a}: " in lines for a in m.APPS) and "vps-apply: omniroute: active" in lines and "omniroute proof: " in lines:
    ok("status names each app's service state and runs the proof when OmniRoute is active")
else: bad(f"status: {lines!r}")
sys.exit(fail)
P
