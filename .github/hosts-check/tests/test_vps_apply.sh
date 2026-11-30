#!/usr/bin/env bash
# vps-apply (hosts/ansible/roles/vps_app_host/files/vps-apply.py), imported and run in a temp folder with its paths, users,
# subprocess and OmniRoute's address swapped for stand-ins: `secrets` makes Valkey's password and the six names OmniRoute
# 3.8.53 reads, keeps them on a second run, carries an older file's bridge secret over and drops its VPS_* names, makes all
# again on `rotate` except INITIAL_PASSWORD (OmniRoute keeps its first one), and never prints a value; OmniRoute's proof passes on health 200 and unauthenticated /v1/models 401 only.
# OpenClaw and Hermes Agent: skipped while OmniRoute is not running, then one OmniRoute key each, minted from a stand-in
# OmniRoute's login and /api/keys, kept on a second run, first-start config written once and never overwritten, and
# OpenClaw's proof passes on /healthz 200 only.
# Usage: .github/hosts-check/tests/test_vps_apply.sh   (needs python3)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host/files/vps-apply.py "$t" <<'P'
import contextlib, http.server, importlib.machinery, importlib.util, io, json, os, re, socket, stat, subprocess, sys, threading, types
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
homes = {"omniroute": home, "openclaw": t / "home-openclaw", "hermes": t / "home-hermes"}
for h in homes.values():
    h.mkdir()
m.WORK, m.LOGS, m.SUMMARY = t, t / "logs", t / "logs/summary.jsonl"
m.VALKEY_SECRET = t / "valkey/vps-secret.conf"
m.OMNIROUTE_WAIT = 0
m.pwd = types.SimpleNamespace(getpwnam=lambda name: types.SimpleNamespace(pw_uid=os.getuid(), pw_dir=str(homes.get(name, home))))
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
app_env = {a: homes[a] / ".config/vps-apps/secrets.env" for a in ("openclaw", "hermes")}
app_conf = {"openclaw": homes["openclaw"] / "data/openclaw.json", "hermes": homes["hermes"] / "data/config.yaml"}

# A stand-in OmniRoute: health and /v1/models for the proof, and the management login and key API. Like OmniRoute, it
# keeps the password it first signed in with (omni["pw"]); /api/keys needs the session cookie from the login.
codes, omni = {}, {"pw": None, "minted": [], "keys_status": 201}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(codes.get(self.path, 404))
        self.end_headers()
        self.wfile.write(b"body-not-printed")
    def answer(self, code, body, cookie=None):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/api/auth/login":
            if body.get("password") == omni["pw"]:
                return self.answer(200, {"success": True}, "auth_token=session-not-printed; Path=/; HttpOnly")
            return self.answer(401, {"error": "Invalid password"})
        if self.path == "/api/keys":
            if "auth_token=session-not-printed" not in (self.headers.get("Cookie") or ""):
                return self.answer(401, {"error": "Authentication required"})
            omni["minted"].append(body["name"])
            return self.answer(omni["keys_status"], {"key": f"sk-{body['name']}-{len(omni['minted'])}-{os.urandom(8).hex()}", "name": body["name"]})
        self.answer(404, {})
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{srv.server_port}"
m.OMNIROUTE_URL = m.OPENCLAW_URL = base
codes.update({"/api/health": 200, "/v1/models": 401, "/healthz": 200})

def secrets(rotate):
    calls.clear()
    out, errs = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(errs):
        m.make_secrets(rotate=rotate)
    pw = re.search(r"^requirepass (\S+)$", m.VALKEY_SECRET.read_text(), re.M).group(1)
    return out.getvalue() + errs.getvalue(), pw, m.read_env(env_file)

def apps():
    return {a: m.read_env(p) for a, p in app_env.items()}

def no_values(out, pw, env):
    values = list(env.values()) + [v for e in apps().values() for k, v in e.items() if k != "OPENAI_BASE_URL"]
    leaked = [v for v in values if v in out] + (["valkey password"] if pw in out else [])
    return not leaked and "session-not-printed" not in out

out, pw, env = secrets(False)
if set(env) == names and env["REDIS_URL"] == f"redis://:{pw}@127.0.0.1:6379" and \
        all(len(env[k]) >= 40 and env[k] != "CHANGEME" for k in names - {"REDIS_URL"}) and "made 7, kept 0" in m.SUMMARY.read_text():
    ok("secrets makes the valkey password and exactly the six OmniRoute names, REDIS_URL with that password")
else: bad(f"first secrets: names {sorted(env)}, summary {m.SUMMARY.read_text()!r}")
if no_values(out, pw, env) and "kept none" in out: ok("secrets prints names and counts only, no value")
else: bad(f"secrets printed a value or wrong counts: {out!r}")
if not any("restart" in c for c in calls if "omniroute.service" in c): ok("a changed file does not restart an OmniRoute that is not running")
else: bad(f"restarted a stopped OmniRoute: {calls}")
if "vps-apply: secrets: skipped openclaw, hermes (omniroute not active yet)" in out and not any(p.exists() for p in app_env.values()) and \
        not any(p.exists() for p in app_conf.values()) and not omni["minted"]:
    ok("with OmniRoute not running, OpenClaw's and Hermes's secrets are skipped cleanly and secrets still succeeds")
else: bad(f"skip with OmniRoute inactive: {out!r} {omni}")

first = (pw, env)
state["omniroute"] = "active"
omni["pw"] = env["INITIAL_PASSWORD"]
out, pw, env = secrets(False)
if (pw, env) == first and "made none" in out and m.SUMMARY.read_text().splitlines()[-1].count("made 0, kept 7") and \
        not any("restart" in c for c in calls):
    ok("a second secrets keeps every value, and with no change restarts nothing")
else: bad(f"second secrets changed something: {out!r} {calls}")
a = apps()
oc, he = a["openclaw"], a["hermes"]
if sorted(omni["minted"]) == ["hermes-vps", "openclaw-vps"] and \
        set(oc) == {"OPENCLAW_GATEWAY_TOKEN", "OMNIROUTE_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL"} and set(he) == {"OPENAI_API_KEY", "OPENAI_BASE_URL"} and \
        oc["OMNIROUTE_API_KEY"] == oc["OPENAI_API_KEY"] and oc["OMNIROUTE_API_KEY"].startswith("sk-openclaw-vps") and \
        he["OPENAI_API_KEY"].startswith("sk-hermes-vps") and oc["OPENAI_BASE_URL"] == he["OPENAI_BASE_URL"] == "http://127.0.0.1:20128/v1" and \
        len(oc["OPENCLAW_GATEWAY_TOKEN"]) >= 40:
    ok("with OmniRoute running, OpenClaw and Hermes each get their own minted OmniRoute key and OmniRoute's /v1 URL")
else: bad(f"minted app secrets: minted {omni['minted']}, names {sorted(oc)} {sorted(he)}")
modes = {p: stat.S_IMODE(p.stat().st_mode) for p in [*app_env.values(), *app_conf.values()] if p.exists()}
if len(modes) == 4 and set(modes.values()) == {0o600}: ok("both secrets files and both first-start configs are written 0600")
else: bad(f"modes: {modes}")
oc_conf = json.loads(app_conf["openclaw"].read_text()) if app_conf["openclaw"].exists() else {}
he_conf = app_conf["hermes"].read_text() if app_conf["hermes"].exists() else ""
secret_values = [v for e in (oc, he) for k, v in e.items() if k != "OPENAI_BASE_URL"]
if oc_conf.get("gateway", {}).get("auth") == {"mode": "token"} and \
        oc_conf["models"]["providers"]["omniroute"]["apiKey"] == "${OMNIROUTE_API_KEY}" and \
        oc_conf["tools"]["deny"] == ["*"] and oc_conf["agents"]["defaults"]["sandbox"]["mode"] == "off" and \
        "provider: custom" in he_conf and "key_env: OPENAI_API_KEY" in he_conf and "browser" in he_conf and \
        not any(v in app_conf["openclaw"].read_text() + he_conf for v in secret_values):
    ok("first-start configs point at OmniRoute, keep tools off and hold no secret value (env references only)")
else: bad(f"configs: {oc_conf} {he_conf!r}")
if no_values(out, pw, env) and "openclaw secrets: made OMNIROUTE_API_KEY" in out and "openclaw.json: written" in out:
    ok("minting prints names only, never a key, the gateway token or the session cookie")
else: bad(f"mint output: {out!r}")

minted = len(omni["minted"])
app_conf["openclaw"].write_text('{"owner": "edited"}\n')
app_conf["hermes"].write_text("# owner edited\n")
before_apps = apps()
out, pw, env = secrets(False)
if apps() == before_apps and len(omni["minted"]) == minted and app_conf["openclaw"].read_text() == '{"owner": "edited"}\n' and \
        app_conf["hermes"].read_text() == "# owner edited\n" and "openclaw.json: kept" in out and "config.yaml: kept" in out:
    ok("a re-run keeps both apps' keys, mints nothing and never overwrites an existing openclaw.json or config.yaml")
else: bad(f"app re-run: {out!r} minted {omni['minted']}")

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

# OmniRoute hashed this password at first boot and never reads INITIAL_PASSWORD again; the stand-in keeps it fixed
# across both rotations, so a rotate that changed INITIAL_PASSWORD would be refused on its key requests.
omni["pw"] = env["INITIAL_PASSWORD"]
for n in (1, 2):
    before = (pw, env)
    before_apps = apps()
    minted = len(omni["minted"])
    state["openclaw"] = "active"
    out, pw, env = secrets(True)
    state["openclaw"] = "inactive"
    rotated = names - {"INITIAL_PASSWORD"}
    if pw != before[0] and all(env[k] != before[1][k] for k in rotated) and env["REDIS_URL"] == f"redis://:{pw}@127.0.0.1:6379" and \
            env["INITIAL_PASSWORD"] == before[1]["INITIAL_PASSWORD"] == omni["pw"] and "kept INITIAL_PASSWORD" in out and \
            no_values(out, pw, env):
        ok(f"rotate {n} makes every value again but INITIAL_PASSWORD, which stays OmniRoute's stored password")
    else: bad(f"rotate {n}: {out!r}")
    a = apps()
    if sorted(omni["minted"][minted:]) == ["hermes-vps", "openclaw-vps"] and \
            all(a[x]["OPENAI_API_KEY"] != before_apps[x]["OPENAI_API_KEY"] for x in a) and \
            a["openclaw"]["OMNIROUTE_API_KEY"] == a["openclaw"]["OPENAI_API_KEY"] and \
            a["openclaw"]["OPENCLAW_GATEWAY_TOKEN"] != before_apps["openclaw"]["OPENCLAW_GATEWAY_TOKEN"] and \
            any(c[2] == "openclaw" and "restart" in c for c in calls) and not any(c[2] == "hermes" and "restart" in c for c in calls) and \
            no_values(out, *before) and m.SUMMARY.read_text().splitlines()[-1].count("FAIL") == 0:
        ok(f"rotate {n} signs in, mints fresh OpenClaw and Hermes keys and a new gateway token, and restarts a running app")
    else: bad(f"rotate {n} apps: {out!r} minted {omni['minted'][minted:]} {calls}")

hermes_env = app_env["hermes"].read_text()
app_env["hermes"].unlink()
omni["pw"] = "not-the-password"
out, errs, code = io.StringIO(), io.StringIO(), None
with contextlib.redirect_stdout(out), contextlib.redirect_stderr(errs):
    try:
        m.make_secrets(rotate=False)
    except SystemExit as e:
        code = e.code
if code == 1 and "hermes key failed" in errs.getvalue() and "auth/login HTTP 401" in errs.getvalue() and \
        m.SUMMARY.read_text().splitlines()[-1].count("FAIL: hermes key") and not app_env["hermes"].exists() and \
        no_values(out.getvalue() + errs.getvalue(), pw, env) and "not-the-password" not in out.getvalue() + errs.getvalue():
    ok("a refused OmniRoute login records FAIL and exits 1, writes no half secrets file and prints no value")
else: bad(f"login refused: exit {code}, {out.getvalue()!r} {errs.getvalue()!r}")
app_env["hermes"].write_text(hermes_env)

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

r = m.omniroute_proof(base)
if r == "pass (health 200, unauth /v1/models 401)": ok("omniroute proof passes on health 200 and unauthenticated /v1/models 401")
else: bad(f"proof on 200/401: {r}")
codes["/v1/models"] = 200
r = m.omniroute_proof(base)
if r.startswith("FAIL") and "body-not-printed" not in r: ok("omniroute proof fails when /v1/models answers with no API key")
else: bad(f"proof on 200/200: {r}")
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    dead = f"http://127.0.0.1:{s.getsockname()[1]}"
r = m.omniroute_proof(dead)
if r.startswith("FAIL"): ok("omniroute proof fails when nothing listens")
else: bad(f"proof with no server: {r}")

r = m.openclaw_proof(base)
if r == "pass (healthz 200)": ok("openclaw proof passes on /healthz 200")
else: bad(f"openclaw proof on 200: {r}")
codes["/healthz"] = 503
r = m.openclaw_proof(base)
if r == "FAIL (healthz 503; want 200)" and "body-not-printed" not in r: ok("openclaw proof fails on a /healthz that is not 200")
else: bad(f"openclaw proof on 503: {r}")
r = m.openclaw_proof(dead)
if r.startswith("FAIL: "): ok("openclaw proof fails when nothing listens")
else: bad(f"openclaw proof with no server: {r}")

codes.update({"/v1/models": 401, "/healthz": 200})
state.update({"omniroute": "active", "openclaw": "active", "hermes": "inactive"})
out = io.StringIO()
with contextlib.redirect_stdout(out):
    m.status()
lines = out.getvalue()
if all(f"vps-apply: {a}: " in lines for a in m.APPS) and "vps-apply: omniroute: active" in lines and "omniroute proof: pass" in lines and \
        "vps-apply: openclaw secrets: OMNIROUTE_API_KEY, OPENAI_API_KEY, OPENAI_BASE_URL, OPENCLAW_GATEWAY_TOKEN" in lines and \
        "vps-apply: hermes secrets: OPENAI_API_KEY, OPENAI_BASE_URL" in lines and "openclaw proof: pass (healthz 200)" in lines and \
        no_values(lines, pw, env):
    ok("status names each app's secrets and service state and runs OmniRoute's and OpenClaw's proofs when they run")
else: bad(f"status: {lines!r}")
srv.shutdown()
srv.server_close()
sys.exit(fail)
P
