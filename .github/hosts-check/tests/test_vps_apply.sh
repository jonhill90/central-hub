#!/usr/bin/env bash
# vps-apply (hosts/ansible/roles/vps_app_host/files/vps-apply.py), imported and run in a temp folder with its paths, users,
# subprocess and OmniRoute's address swapped for stand-ins: `secrets` makes Valkey's password and the six names OmniRoute
# 3.8.53 reads, keeps them on a second run, carries an older file's bridge secret over and drops its VPS_* names, makes all
# again on `rotate` except INITIAL_PASSWORD (OmniRoute keeps its first one), and never prints a value; OmniRoute's proof passes on health 200 and unauthenticated /v1/models 401 only.
# OpenClaw and Hermes Agent: skipped while OmniRoute is not running, then one OmniRoute key each, minted from a stand-in
# OmniRoute's login and /api/keys, kept on a second run, first-start config written once and never overwritten, and
# OpenClaw's proof passes on /healthz 200 only.
# Paperclip (D-0046 rules 14 to 21): its four names made, kept on a second run, and on two rotations in a row POSTGRES_PASSWORD and
# DATABASE_URL kept (PostgreSQL stores its first password) while its two signing secrets are made again; a running
# Paperclip restarted and waited for, a failed restart or health recorded as FAIL with exit 1; its database proof passes
# only on a PostgreSQL reply and its own only on health 200 naming authenticated mode.
# systemctl --user and Hermes Agent's `podman inspect` run as the app's user under env -i, with only PATH and its own
# HOME, USER, LOGNAME and runtime folder, from /. A failed `host` run prints its failed TASK title only if it is a
# static task name in the repo's hosts/ansible, and vps-backup's FAIL label only if it is a fixed one; never other log text.
# Docker mode (docs/specs/0011-vps-docker-compose-caddy.md), once the runtime file says `docker`: state read from the
# containers, the container-name addresses written, a running container whose secrets changed made again by Compose and
# no Podman unit touched; Hermes Agent's proof (its gateway state, written since its container started; a FAIL adds
# only the restart count and the seconds from start to the state's write) and Caddy's
# (healthy, TLS of at least 1.2 on the tailnet address, neither address nor domain printed); status runs both.
# The cutover and the rollback (`vps-backup switch`, which `vps-apply host` runs through the role), against the stand-in
# host in vps_backup_stub.py: no change at all without a recent owner backup; the writers stop before the final backup;
# Valkey's RDB from that backup is restored, sha256-checked, before Valkey or any writer starts, in both directions, and
# then PostgreSQL and Paperclip's data; a tampered RDB stops the rollback with no Valkey and no writer started.
# Usage: .github/hosts-check/tests/test_vps_apply.sh   (needs python3, openssl, tar)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host/files/vps-apply.py "$t" <<'P'
import contextlib, http.server, importlib.machinery, importlib.util, io, json, os, re, socket, socketserver, ssl, stat, subprocess, sys, threading, types
from pathlib import Path

src, t = sys.argv[1], Path(os.path.realpath(sys.argv[2]))
loader = importlib.machinery.SourceFileLoader("vps_apply", src)
spec = importlib.util.spec_from_loader("vps_apply", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
system_run = subprocess.run  # the real one, before any stand-in

fail = 0
def ok(msg): print(f"ok   {msg}")
def bad(msg):
    global fail
    print(f"FAIL {msg}")
    fail = 1

home = t / "home"
homes = {"omniroute": home, "openclaw": t / "home-openclaw", "hermes": t / "home-hermes",
         "paperclip": t / "home-paperclip", "manifest": t / "home-manifest"}
for h in homes.values():
    h.mkdir()
m.WORK, m.LOGS, m.SUMMARY = t, t / "logs", t / "logs/summary.jsonl"
m.VALKEY_SECRET = t / "valkey/vps-secret.conf"
m.VALKEY_SECRET.parent.mkdir(parents=True)
m.OMNIROUTE_WAIT = m.PAPERCLIP_WAIT = m.MANIFEST_WAIT = m.HERMES_QDRANT_WAIT = 0
m.pwd = types.SimpleNamespace(getpwnam=lambda name: types.SimpleNamespace(pw_uid=os.getuid(), pw_dir=str(homes.get(name, home))))
m.grp = types.SimpleNamespace(getgrnam=lambda name: types.SimpleNamespace(gr_gid=os.getgid()))

# Root must not follow an app-created temp symlink or a symlinked parent when replacing secret files.
write_dir = t / "write-secret-dir"
write_dir.mkdir()
victim = t / "write-secret-victim"
victim.write_text("unchanged")
(write_dir / "secret.env.new").symlink_to(victim)
hard_victim = t / "write-secret-hard-victim"
hard_victim.write_text("unchanged")
os.link(hard_victim, write_dir / "secret-hard.env.new")
try:
    m.write_secret_file(write_dir / "secret.env", "API_SERVER_KEY=dummy-value" + chr(10), "hermes", "hermes", 0o600)
    safe_temp = victim.read_text() == "unchanged" and (write_dir / "secret.env").read_text() == "API_SERVER_KEY=dummy-value" + chr(10)
    m.write_secret_file(write_dir / "secret-hard.env", "API_SERVER_KEY=dummy-value" + chr(10), "hermes", "hermes", 0o600)
    safe_temp = safe_temp and hard_victim.read_text() == "unchanged" and (write_dir / "secret-hard.env").read_text() == "API_SERVER_KEY=dummy-value" + chr(10)
except OSError:
    safe_temp = False
linked_parent_target = t / "linked-parent-target"
linked_parent_target.mkdir()
linked_parent = t / "linked-parent"
linked_parent.symlink_to(linked_parent_target, target_is_directory=True)
try:
    m.write_secret_file(linked_parent / "secrets.env", "API_SERVER_KEY=dummy-value" + chr(10), "hermes", "hermes", 0o600)
    safe_parent = False
except OSError:
    safe_parent = not (linked_parent_target / "secrets.env").exists()
try:
    m.ensure_owned_directory(linked_parent / "created", "hermes", "hermes")
    safe_dirs = False
except OSError:
    safe_dirs = not (linked_parent_target / "created").exists()
try:
    m.read_env(write_dir / "secret.env.new")
    safe_read = False
except OSError:
    safe_read = True
if safe_temp and safe_parent and safe_dirs and safe_read:
    ok("secret reads, directory creation and atomic writes reject app-controlled symlinks")
else: bad("root secret operations followed an app-controlled symlink")

calls, state = [], {"omniroute": "inactive"}
def run(argv, **kw):
    calls.append(argv)
    if "is-active" not in argv:
        return subprocess.CompletedProcess(argv, 0, "", "")
    out = state.get(argv[-1].removesuffix(".service"), "inactive") + "\n"
    return subprocess.CompletedProcess(argv, 0 if out == "active\n" else 3, out, "")
m.subprocess = types.SimpleNamespace(run=run, SubprocessError=subprocess.SubprocessError)
os.environ["SUDO_USER"] = m.DEPLOY_USER
env_file = home / ".config/vps-apps/secrets.env"
names = {"JWT_SECRET", "API_KEY_SECRET", "STORAGE_ENCRYPTION_KEY", "INITIAL_PASSWORD", "OMNIROUTE_WS_BRIDGE_SECRET", "REDIS_URL"}
app_env = {a: homes[a] / ".config/vps-apps/secrets.env" for a in ("openclaw", "hermes")}
app_conf = {"openclaw": homes["openclaw"] / "data/openclaw.json", "hermes": homes["hermes"] / "data/config.yaml"}
pc_file = homes["paperclip"] / ".config/vps-apps/secrets.env"
pc_names = {"POSTGRES_PASSWORD", "DATABASE_URL", "BETTER_AUTH_SECRET", "PAPERCLIP_AGENT_JWT_SECRET"}
mf_file = homes["manifest"] / ".config/vps-apps/secrets.env"
mf_names = {"POSTGRES_PASSWORD", "DATABASE_URL", "BETTER_AUTH_SECRET", "MANIFEST_ENCRYPTION_KEY"}
qdrant_file = homes["hermes"] / ".config/vps-apps/qdrant.env"
qdrant_names = {"QDRANT__SERVICE__API_KEY"}

# A stand-in OmniRoute: health and /v1/models for the proof, and the management login and key API. Like OmniRoute, it
# keeps the password it first signed in with (omni["pw"]); /api/keys needs the session cookie from the login.
codes, omni = {}, {"pw": None, "minted": [], "keys_status": 201}
# A stand-in Paperclip's health body, as the 2026-11-30 run read it: its mode and exposure.
bodies = {"/api/health": json.dumps({"status": "ok", "deploymentMode": "authenticated", "deploymentExposure": "private"}).encode(),
          "/api/v1/health": json.dumps({"status": "healthy", "uptime_seconds": 42}).encode()}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(codes.get(self.path, 404))
        self.end_headers()
        self.wfile.write(bodies.get(self.path, b"body-not-printed"))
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
m.OMNIROUTE_URL = m.OPENCLAW_URL = m.PAPERCLIP_URL = m.MANIFEST_URL = base
codes.update({"/api/health": 200, "/api/v1/health": 200, "/v1/models": 401, "/healthz": 200})

def secrets(rotate):
    calls.clear()
    out, errs = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(errs):
        m.make_secrets(rotate=rotate)
    pw = re.search(r"^requirepass (\S+)$", m.VALKEY_SECRET.read_text(), re.M).group(1)
    return out.getvalue() + errs.getvalue(), pw, m.read_env(env_file)

def apps():
    return {a: m.read_env(p) for a, p in app_env.items()}

def secrets_values():
    return re.search(r"^requirepass (\S+)$", m.VALKEY_SECRET.read_text(), re.M).group(1), m.read_env(env_file)

def no_values(out, pw, env):
    values = list(env.values()) + [v for e in apps().values() for k, v in e.items() if k != "OPENAI_BASE_URL"] + \
        list(m.read_env(pc_file).values()) + list(m.read_env(mf_file).values()) + list(m.read_env(qdrant_file).values())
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

pc = m.read_env(pc_file)
if set(pc) == pc_names and all(re.fullmatch(r"[0-9a-f]{64}", pc[k]) for k in pc_names - {"DATABASE_URL"}) and \
        pc["DATABASE_URL"] == f"postgres://paperclip:{pc['POSTGRES_PASSWORD']}@127.0.0.1:5432/paperclip" and \
        stat.S_IMODE(pc_file.stat().st_mode) == 0o600 and \
        "paperclip secrets: made POSTGRES_PASSWORD, DATABASE_URL, BETTER_AUTH_SECRET, PAPERCLIP_AGENT_JWT_SECRET; kept none" in out and \
        not any("paperclip.service" in c and "restart" in c for c in calls):
    ok("secrets makes Paperclip's four names in a 0600 file, DATABASE_URL with its hex database password, and restarts no stopped Paperclip")
else: bad(f"paperclip first secrets: {sorted(pc)} {out!r}")

first = (pw, env)
state["omniroute"] = "active"
omni["pw"] = env["INITIAL_PASSWORD"]
out, pw, env = secrets(False)
if (pw, env) == first and "made none" in out and m.SUMMARY.read_text().splitlines()[-1].count("made 0, kept 7") and \
        not any("restart" in c for c in calls) and m.read_env(pc_file) == pc and \
        "paperclip secrets: made none; kept POSTGRES_PASSWORD, DATABASE_URL, BETTER_AUTH_SECRET, PAPERCLIP_AGENT_JWT_SECRET" in out:
    ok("a second secrets keeps every value, Paperclip's too, and with no change restarts nothing")
else: bad(f"second secrets changed something: {out!r} {calls}")
a = apps()
oc, he = a["openclaw"], a["hermes"]
if sorted(omni["minted"]) == ["hermes-vps", "openclaw-vps"] and \
        set(oc) == {"OPENCLAW_GATEWAY_TOKEN", "OMNIROUTE_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL"} and set(he) == {"HERMES_DASHBOARD_BASIC_AUTH_PASSWORD", "HERMES_DASHBOARD_BASIC_AUTH_SECRET", "OPENAI_API_KEY"} and \
        oc["OMNIROUTE_API_KEY"] == oc["OPENAI_API_KEY"] and oc["OMNIROUTE_API_KEY"].startswith("sk-openclaw-vps") and \
        he["OPENAI_API_KEY"].startswith("sk-hermes-vps") and oc["OPENAI_BASE_URL"] == "http://127.0.0.1:20128/v1" and \
        len(oc["OPENCLAW_GATEWAY_TOKEN"]) >= 40 and len(he["HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"]) >= 24 and len(he["HERMES_DASHBOARD_BASIC_AUTH_SECRET"]) >= 40:
    ok("with OmniRoute running, OpenClaw and Hermes each get their own minted OmniRoute key; only OpenClaw gets OPENAI_BASE_URL")
else: bad(f"minted app secrets: minted {omni['minted']}, names {sorted(oc)} {sorted(he)}")
# A Hermes secrets file from before (with OPENAI_BASE_URL, which hung Hermes's compaction) loses that line on the
# next secrets run, keeps every other value, and only the name is printed.
he_before = m.read_env(app_env["hermes"])
app_env["hermes"].write_text(app_env["hermes"].read_text() + "OPENAI_BASE_URL=http://127.0.0.1:20128/v1\n")
out_drop, _, _ = secrets(False)
he_after = m.read_env(app_env["hermes"])
if "OPENAI_BASE_URL" not in he_after and he_after == he_before and "hermes secrets: made none; removed OPENAI_BASE_URL;" in out_drop \
        and "OPENAI_BASE_URL" in m.read_env(app_env["openclaw"]) and "127.0.0.1:20128" not in out_drop:
    ok("a stale OPENAI_BASE_URL is removed from Hermes's secrets file (OpenClaw keeps its own), printing the name only")
else: bad(f"stale Hermes OPENAI_BASE_URL: {sorted(he_after)} {out_drop!r}")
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
if restarts and restarts[0][:6] == ["runuser", "-u", "omniroute", "--", "env", "-i"] and \
        "vps-apply: omniroute: restarted" in out:
    ok("a changed file restarts a running OmniRoute, as its user")
else: bad(f"no restart of the running OmniRoute: {calls} {out!r}")

# `vps-apply host` runs ansible-playbook with HOME and cwd inside root-only /var/lib/vps-apply; anything run as an app
# user gets an emptied environment (`env -i`) with only PATH and that user's own HOME, USER, LOGNAME and runtime
# folder, and runs from /: no variable of the caller's reaches it, and rootless Podman finds its own HOME.
def as_env(user, h):
    return ["env", "-i", "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin",
            f"HOME={h}", f"USER={user}", f"LOGNAME={user}", f"XDG_RUNTIME_DIR=/run/user/{os.getuid()}"]
seen = []
m.subprocess.run = lambda argv, **kw: seen.append((argv, kw)) or subprocess.CompletedProcess(argv, 0, "", "")
os.environ["VPS_APPLY_TEST_LEAK"] = "leak-not-passed"
m.user_systemctl("omniroute", "is-active", "omniroute.service")
del os.environ["VPS_APPLY_TEST_LEAK"]
m.subprocess.run = run
if seen and seen[0][0][:4] == ["runuser", "-u", "omniroute", "--"] and seen[0][0][4:11] == as_env("omniroute", home) and \
        seen[0][0][11:] == ["systemctl", "--user", "is-active", "omniroute.service"] and seen[0][1].get("cwd") == "/" and \
        "leak-not-passed" not in str(seen) and seen[0][1].get("env") is None:
    ok("systemctl --user runs as the app's user under env -i with only PATH, HOME, USER, LOGNAME and its runtime "
       "folder, from /")
else: bad(f"user_systemctl argv or cwd: {seen}")

# OmniRoute hashed this password at first boot and never reads INITIAL_PASSWORD again; the stand-in keeps it fixed
# across both rotations, so a rotate that changed INITIAL_PASSWORD would be refused on its key requests.
omni["pw"] = env["INITIAL_PASSWORD"]
first_pc = m.read_env(pc_file)
for n in (1, 2):
    before = (pw, env)
    before_apps = apps()
    minted = len(omni["minted"])
    before_pc = m.read_env(pc_file)
    state.update({"openclaw": "active", "paperclip": "active", "paperclip-db": "active"})
    out, pw, env = secrets(True)
    state.update({"openclaw": "inactive", "paperclip": "inactive", "paperclip-db": "inactive"})
    pc = m.read_env(pc_file)
    if pc["POSTGRES_PASSWORD"] == before_pc["POSTGRES_PASSWORD"] == first_pc["POSTGRES_PASSWORD"] and \
            pc["DATABASE_URL"] == before_pc["DATABASE_URL"] and \
            all(pc[k] != before_pc[k] for k in ("BETTER_AUTH_SECRET", "PAPERCLIP_AGENT_JWT_SECRET")) and \
            "paperclip secrets: made BETTER_AUTH_SECRET, PAPERCLIP_AGENT_JWT_SECRET; kept POSTGRES_PASSWORD, DATABASE_URL" in out and \
            any(c[2] == "paperclip" and c[-2:] == ["restart", "paperclip.service"] for c in calls) and \
            not any("paperclip-db.service" in c and "restart" in c for c in calls) and \
            "vps-apply: paperclip: restarted" in out and "paperclip proof: pass (health 200, authenticated mode)" in out and \
            no_values(out, pw, env) and not any(v in out for v in before_pc.values()):
        ok(f"rotate {n} keeps Paperclip's database password and URL, makes its two signing secrets again, restarts only paperclip.service and proves its health")
    else: bad(f"rotate {n} paperclip: {out!r} {calls}")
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

def secrets_exit(rotate):
    out, errs, code = io.StringIO(), io.StringIO(), None
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(errs):
        try:
            m.make_secrets(rotate=rotate)
        except SystemExit as e:
            code = e.code
    return code, out.getvalue() + errs.getvalue()

real_run = m.subprocess.run
before_pc = m.read_env(pc_file)
omni["pw"] = secrets_values()[1]["INITIAL_PASSWORD"]
state.update({"paperclip": "active", "paperclip-db": "active"})
m.subprocess.run = lambda argv, **kw: subprocess.CompletedProcess(argv, 1, "", "") if "paperclip.service" in argv and "restart" in argv else real_run(argv, **kw)
code, text = secrets_exit(True)
m.subprocess.run = real_run
if code == 1 and "paperclip restart failed" in text and m.SUMMARY.read_text().splitlines()[-1].count("FAIL: paperclip restart") and \
        "paperclip proof" not in text and no_values(text, *secrets_values()) and not any(v in text for v in before_pc.values()):
    ok("a failed restart of a running Paperclip records FAIL and exits 1, printing no value")
else: bad(f"paperclip failed restart: exit {code}, {text!r}")
codes["/api/health"] = 503
code, text = secrets_exit(True)
codes["/api/health"] = 200
state.update({"paperclip": "inactive", "paperclip-db": "inactive"})
if code == 1 and "paperclip health failed" in text and m.SUMMARY.read_text().splitlines()[-1].count("FAIL: paperclip health") and \
        "paperclip proof: FAIL (health 503" in text and no_values(text, *secrets_values()):
    ok("a restarted Paperclip whose health does not answer 200 records FAIL and exits 1, printing no value")
else: bad(f"paperclip health after restart: exit {code}, {text!r}")
pw, env = secrets_values()

before = (pw, env)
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

r = m.paperclip_proof(base)
if r == "pass (health 200, authenticated mode)": ok("paperclip proof passes on health 200 naming authenticated mode")
else: bad(f"paperclip proof on 200: {r}")
bodies["/api/health"] = json.dumps({"status": "ok", "deploymentMode": "local_trusted"}).encode()
r = m.paperclip_proof(base)
if r.startswith("FAIL") and "local_trusted" not in r: ok("paperclip proof fails when health names another mode, without printing it")
else: bad(f"paperclip proof on local_trusted: {r}")
bodies["/api/health"] = json.dumps({"status": "ok", "deploymentMode": "authenticated"}).encode()
r = m.paperclip_proof(dead)
if r.startswith("FAIL: "): ok("paperclip proof fails when nothing listens")
else: bad(f"paperclip proof with no server: {r}")

class PG(socketserver.BaseRequestHandler):
    def handle(self):
        if self.request.recv(8) == (8).to_bytes(4, "big") + (80877103).to_bytes(4, "big"):
            self.request.sendall(b"N")
pg = socketserver.TCPServer(("127.0.0.1", 0), PG)
threading.Thread(target=pg.serve_forever, daemon=True).start()
m.PAPERCLIP_DB_PORT = pg.server_address[1]
r = m.paperclip_db_proof()
if r.startswith("pass (127.0.0.1:"): ok("paperclip-db proof passes when the port answers PostgreSQL's SSLRequest")
else: bad(f"paperclip-db proof on a PostgreSQL stand-in: {r}")
r = m.paperclip_db_proof(srv.server_port)
if r.startswith("FAIL"): ok("paperclip-db proof fails when the port answers but is not PostgreSQL")
else: bad(f"paperclip-db proof on HTTP: {r}")
r = m.paperclip_db_proof(int(dead.rsplit(":", 1)[1]))
if r.startswith("FAIL: "): ok("paperclip-db proof fails when nothing listens")
else: bad(f"paperclip-db proof with no server: {r}")

codes.update({"/v1/models": 401, "/healthz": 200})
state.update({"omniroute": "active", "openclaw": "active", "hermes": "inactive", "paperclip-db": "active", "paperclip": "active"})
out = io.StringIO()
with contextlib.redirect_stdout(out):
    m.status()
lines = out.getvalue()
if all(f"vps-apply: {a}: " in lines for a in m.APPS) and "vps-apply: omniroute: active" in lines and "omniroute proof: pass" in lines and \
        "vps-apply: openclaw secrets: OMNIROUTE_API_KEY, OPENAI_API_KEY, OPENAI_BASE_URL, OPENCLAW_GATEWAY_TOKEN" in lines and \
        "vps-apply: hermes secrets: HERMES_DASHBOARD_BASIC_AUTH_PASSWORD, HERMES_DASHBOARD_BASIC_AUTH_SECRET, OPENAI_API_KEY" in lines and "openclaw proof: pass (healthz 200)" in lines and \
        "vps-apply: paperclip secrets: BETTER_AUTH_SECRET, DATABASE_URL, PAPERCLIP_AGENT_JWT_SECRET, POSTGRES_PASSWORD" in lines and \
        "vps-apply: paperclip-db: active" in lines and "paperclip-db proof: pass" in lines and \
        "vps-apply: paperclip: active" in lines and "paperclip proof: pass (health 200, authenticated mode)" in lines and \
        lines.index("vps-apply: paperclip-db: ") < lines.index("vps-apply: paperclip: ") and no_values(lines, pw, env):
    ok("status names each app's secrets and service state and runs OmniRoute's, OpenClaw's and Paperclip's proofs when they run")
else: bad(f"status: {lines!r}")

seen = []
m.subprocess.run = lambda argv, **kw: seen.append((argv, kw)) or \
    subprocess.CompletedProcess(argv, 0, "2026-12-01 08:00:00.123456789 +0000 UTC\n", "")
started = m.container_started()
m.subprocess.run = run
if str(started) == "2026-12-01 08:00:00.123456+00:00" and seen and \
        seen[0][0][:11] == ["runuser", "-u", "hermes", "--", *as_env("hermes", homes["hermes"])] and \
        seen[0][0][11:13] == ["podman", "inspect"] and seen[0][1].get("cwd") == "/":
    ok("under Podman Hermes Agent's start time comes from `podman inspect` as hermes, under env -i with its own HOME, "
       "from /")
else: bad(f"podman inspect hermes: {started} {seen}")

# A failed `vps-apply host` names the task it stopped at, only if that is a static task name in the checked-out
# repo's hosts/ansible (here this repo's own), and vps-backup's failure label, only if it is one of its fixed labels;
# nothing else from that log: no command output, no secret value, no spoofed TASK or FAIL line.
m.REPO = t / "central-hub"
(m.REPO / ".git").mkdir(parents=True)
(m.REPO / "hosts").mkdir()
(m.REPO / "hosts/ansible").symlink_to(Path("hosts/ansible").resolve())
real_task = "vps_app_host : Back up the Podman runtime before the cutover changes anything, and stop if the backup fails"
play = {"rc": 2, "log": ""}
def hrun(argv, **kw):
    if argv[:1] == ["ansible-playbook"]:
        kw["stdout"].write(play["log"])
        return subprocess.CompletedProcess(argv, play["rc"])
    return subprocess.CompletedProcess(argv, 0)
def host_run():
    out, code = io.StringIO(), None
    m.subprocess.run = hrun
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        try:
            m.host("a" * 40)
        except SystemExit as e:
            code = e.code
    m.subprocess.run = run
    return code, out.getvalue(), m.SUMMARY.read_text().splitlines()[-1]
play["log"] = ("PLAY [vps_app_host] " + "*" * 60 + "\n"
               "TASK [vps_app_host : Docker's signing key] " + "*" * 37 + "\nok: [localhost]\n"
               f"TASK [{real_task}] ***\n"
               'fatal: [localhost]: FAILED! => {"changed": true, "cmd": ["/usr/local/sbin/vps-backup", "backup"], '
               '"stderr": "vps-backup: FAIL: podman volume", "stdout": "token=sk-host-not-printed /home/x/secret"}\n'
               "Error: stat /var/lib/vps-apply: permission denied pw=host-pw-not-printed\n"
               "vps-backup: FAIL: secret-token-123\n"
               "PLAY RECAP " + "*" * 69 + "\nlocalhost : ok=1 changed=0 unreachable=0 failed=1\n")
code, text, summary = host_run()
want = f"; at TASK [{real_task}]; vps-backup: FAIL: podman volume"
if code == 1 and f"FAIL: ansible-playbook exit 2{want} (log run-" in text and want in summary and \
        not any(x in text + summary for x in ("not-printed", "permission denied", "signing key", "/home/x", "secret-token")):
    ok("a failed host run prints and records the repo's own TASK title and vps-backup's fixed label, and no other log text")
else: bad(f"host failure label: exit {code}, {text!r} {summary!r}")
play["log"] = ("TASK [vps_app_host : Docker's signing key] " + "*" * 37 + "\n"
               "TASK [secret-token-123] " + "*" * 56 + "\n"
               "TASK [vps_app_host : secret-token-123] " + "*" * 41 + "\n"
               'fatal: [localhost]: FAILED! => {"stderr": "vps-backup: FAIL: secret-token-123"}\n'
               "vps-backup: FAIL: podman volume secret-token-123\nvps-backup: FAIL: proofs: no pass for secret-token-123\n")
code, text, summary = host_run()
if code == 1 and "FAIL: ansible-playbook exit 2 (log run-" in text and "secret-token" not in text + summary and \
        "TASK" not in text + summary and "vps-backup" not in text + summary:
    ok("a spoofed TASK title or vps-backup FAIL label not in the repo or the fixed list is never printed")
else: bad(f"spoofed failure label: exit {code}, {text!r} {summary!r}")
play["log"] = (f"TASK [secret-token-123 : {real_task.partition(' : ')[2]}] ***\n"
               "vps-backup: FAIL: proofs: no pass for hermes, caddy\n")
code, text, summary = host_run()
if code == 1 and "secret-token" not in text + summary and "TASK" not in text + summary and \
        "; vps-backup: FAIL: proofs: no pass for hermes, caddy (log run-" in text:
    ok("a real task name under a role name not in the repo is not printed; a proofs label of fixed names is")
else: bad(f"spoofed role / proofs label: exit {code}, {text!r} {summary!r}")
for label in sorted(set(re.findall(r'raise Fail\("([^"{]+)"\)', Path("hosts/ansible/roles/vps_app_host/files/vps-backup.py").read_text()))):
    if label not in m.BACKUP_FAIL_LABELS:
        bad(f"vps-backup's fixed label {label!r} is missing from vps-apply's BACKUP_FAIL_LABELS")
play["log"] = "ERROR! the playbook could not be read: secret-path-not-printed\n"
code, text, summary = host_run()
if code == 1 and "FAIL: ansible-playbook exit 2 (log run-" in text and "not-printed" not in text + summary:
    ok("a host run that failed before any task prints only its exit code")
else: bad(f"host failure with no task: exit {code}, {text!r}")
play.update(rc=0, log=play["log"] + f"TASK [{real_task}] ***\n")
code, text, summary = host_run()
if code == 0 and f"host {'a' * 12}: ok (log run-" in text and "TASK" not in text + summary:
    ok("a host run that passed prints ok and no task")
else: bad(f"host ok: exit {code}, {text!r}")

# Docker mode (docs/specs/0011-vps-docker-compose-caddy.md): the same host once vps-backup's cutover wrote `docker`
# into the runtime file. A stand-in `docker inspect` answers each container's state, start time and health.
(t / "runtime").write_text("docker\n")
running = {c: "true" for c in m.CONTAINERS if not c.startswith("manifest-")}
health = {"caddy": "healthy", "manifest-db": "healthy", "hermes-qdrant": "healthy"}
started = "2026-12-01T08:00:00.123456789Z"
qdrant = {"unauth": "401", "authed_override": None, "collection": "created"}
def drun(argv, **kw):
    calls.append(argv)
    if argv[:2] == ["docker", "inspect"]:
        if state.get("docker_inspect_timeout"):
            raise subprocess.TimeoutExpired(argv, 30)
        if state.get("docker_inspect_oserror"):
            raise OSError("docker binary unavailable")
        if state.get("docker_inspect_error"):
            return subprocess.CompletedProcess(argv, 1, "", "Cannot connect to the Docker daemon\n")
        value = {"{{.State.Running}}": running.get(argv[-1]), "{{.State.Health.Status}}": health.get(argv[-1]),
                 "{{.State.StartedAt}}": started if argv[-1] in running else None,
                 "{{.RestartCount}}": "3" if argv[-1] in running else None}.get(argv[3])
        if value is None:
            return subprocess.CompletedProcess(argv, 1, "", f"Error: No such object: {argv[-1]}\n")
        return subprocess.CompletedProcess(argv, 0, f"{value}" + chr(10), "")
    if argv[:4] == ["docker", "exec", "-i", "hermes-qdrant"] and argv[6] == m.HERMES_QDRANT_COLLECTION_SCRIPT:
        return subprocess.CompletedProcess(argv, 0, qdrant["collection"] + "\n", "")
    if argv[:5] == ["docker", "exec", "-i", "hermes-qdrant", "bash"]:
        key_in = (kw.get("input") or "").strip()
        actual = m.read_env(qdrant_file).get("QDRANT__SERVICE__API_KEY", "")
        unauth = qdrant["unauth"]
        authed = qdrant["authed_override"] if qdrant["authed_override"] is not None else (
            "200" if key_in == actual and re.fullmatch(r"[0-9a-f]{64}", actual or "") else "401")
        return subprocess.CompletedProcess(argv, 0, f"{unauth} {authed}\n", "")
    if "--force-recreate" in argv and "hermes" in argv:
        if state.get("fail_hermes_restart_once"):
            state["fail_hermes_restart_once"] = False
            running.pop("hermes", None)
            return subprocess.CompletedProcess(argv, 1, "", "simulated restart failure")
        if argv[-1] == "hermes":
            running["hermes"] = "true"
        return subprocess.CompletedProcess(argv, 0, "", "")
    return subprocess.CompletedProcess(argv, 0, "", "")
m.subprocess.run = drun
recreate = lambda app: [*m.COMPOSE, "up", "-d", "--no-deps", "--force-recreate", app]

calls.clear()
running["hermes"] = "false"
st = {a: m.app_state(a) for a in ("omniroute", "hermes", "no-such-container")}
running["hermes"] = "true"
if st == {"omniroute": "active", "hermes": "inactive", "no-such-container": "unknown"} and \
        calls and all(c[:2] == ["docker", "inspect"] for c in calls):
    ok("under Docker an app's state is its container's (`docker inspect`), not a user unit's")
else: bad(f"docker app_state: {st} {calls}")

app_conf["hermes"].unlink()
calls.clear()
out, pw, env = secrets(False)
a, pc = apps(), m.read_env(pc_file)
mobile_key = a["hermes"].get("API_SERVER_KEY", "")
if len(mobile_key) >= 43 and mobile_key not in (a["hermes"]["OPENAI_API_KEY"],
                                                a["hermes"]["HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"]) and \
        "API_SERVER_KEY" not in a["openclaw"] and mobile_key not in out and \
        app_env["hermes"].stat().st_mode & 0o777 == 0o600:
    ok("Docker adds a dedicated Hermes API key to the mode-0600 env file and prints only its name")
else: bad("Docker Hermes API key generation or file protection")
qdrant_env = m.read_env(qdrant_file)
if set(qdrant_env) == qdrant_names and re.fullmatch(r"[0-9a-f]{64}", qdrant_env["QDRANT__SERVICE__API_KEY"]) and \
        stat.S_IMODE(qdrant_file.stat().st_mode) == 0o600 and \
        "hermes-qdrant secrets: made QDRANT__SERVICE__API_KEY; kept none" in out and \
        "hermes-qdrant proof: pass (healthy, unauth /collections 401, authed /collections 200)" in out and \
        qdrant_env["QDRANT__SERVICE__API_KEY"] not in out and no_values(out, pw, env) and \
        recreate("hermes-qdrant") in calls:
    ok("under Docker secrets mints a 64-hex QDRANT__SERVICE__API_KEY into 0600 qdrant.env, recreates hermes-qdrant and proves 401/200")
else: bad(f"hermes-qdrant mint: {sorted(qdrant_env)} {out!r}")
recreated = [c[-1] for c in calls if c[:len(m.COMPOSE)] == m.COMPOSE and "--force-recreate" in c]
mf = m.read_env(mf_file)
if env["REDIS_URL"] == f"redis://:{pw}@valkey:6379" and pc["DATABASE_URL"].endswith(f"@paperclip-db-internal:{m.PAPERCLIP_DB_PORT}/paperclip") and \
        set(mf) == mf_names and mf["DATABASE_URL"] == f"postgresql://manifest:{mf['POSTGRES_PASSWORD']}@manifest-db-internal:{m.MANIFEST_DB_PORT}/manifest" and \
        stat.S_IMODE(mf_file.stat().st_mode) == 0o600 and \
        a["openclaw"]["OPENAI_BASE_URL"] == "http://omniroute-llm:20128/v1" and "OPENAI_BASE_URL" not in a["hermes"] and \
        "base_url: http://omniroute-llm:20128/v1" in app_conf["hermes"].read_text() and "127.0.0.1" not in app_conf["hermes"].read_text() and \
        no_values(out, pw, env):
    ok("under Docker secrets writes the Docker addresses and Manifest 0600 secrets (manifest-db-internal)")
else: bad(f"docker addresses: {out!r}")
if sorted(recreated) == ["hermes", "hermes-qdrant", "omniroute", "openclaw", "paperclip"] and recreate("omniroute") in calls and \
        not any(c[:1] == ["runuser"] or "systemctl" in c for c in calls):
    ok("each running container whose secrets changed (including hermes-qdrant) is made again by Compose, and no Podman unit or host Valkey is touched")
else: bad(f"docker recreate: {recreated} {calls}")
running["manifest-db"] = running["manifest-gateway"] = "true"
calls.clear()
out, pw, env = secrets(False)
if not any("--force-recreate" in c for c in calls) and "made none" in out and \
        "hermes-qdrant secrets: made none; kept QDRANT__SERVICE__API_KEY" in out and \
        apps()["hermes"].get("API_SERVER_KEY") == mobile_key and no_values(out, pw, env):
    ok("a second run under Docker changes nothing, keeps the Qdrant key and recreates no container")
else: bad(f"docker second run: {calls} {out!r}")
# Stale QDRANT* names in Hermes's own secrets.env are dropped on the next secrets run, printing names only.
app_env["hermes"].write_text(app_env["hermes"].read_text() +
                             "QDRANT_API_KEY=stale-qdrant-plain\nQDRANT__SERVICE__API_KEY=stale-qdrant-double\n")
qdrant_before_drop = qdrant_file.read_text()
calls.clear()
out, pw, env = secrets(False)
hermes_after_drop = m.read_env(app_env["hermes"])
if "QDRANT_API_KEY" not in hermes_after_drop and "QDRANT__SERVICE__API_KEY" not in hermes_after_drop and \
        "hermes secrets: made none; removed QDRANT_API_KEY, QDRANT__SERVICE__API_KEY;" in out and \
        "stale-qdrant-plain" not in out and "stale-qdrant-double" not in out and \
        qdrant_file.read_text() == qdrant_before_drop and \
        recreate("hermes") in calls and recreate("hermes-qdrant") not in calls:
    ok("stale QDRANT_API_KEY and QDRANT__SERVICE__API_KEY are dropped from hermes secrets.env, printing names only")
else: bad(f"stale QDRANT drop: {sorted(hermes_after_drop)} {out!r} {calls}")

# The existing sudo-approved `secrets` action accepts a client-generated key only from stdin; no new sudo verb or argv secret.
client_mobile_key = "b" * 64
before_mobile = apps()["hermes"].copy()
calls.clear()
prior_stdin = sys.stdin
key_read_fd, key_write_fd = os.pipe()
try:
    sys.stdin = os.fdopen(key_read_fd, "rb")
    os.write(key_write_fd, (client_mobile_key + chr(10)).encode())
    os.close(key_write_fd)
    out, pw, env = secrets(False)
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    sys.stdin = prior_stdin
after_mobile = apps()["hermes"]
if (after_mobile.get("API_SERVER_KEY") == client_mobile_key and
        {k: v for k, v in after_mobile.items() if k != "API_SERVER_KEY"} ==
        {k: v for k, v in before_mobile.items() if k != "API_SERVER_KEY"} and
        client_mobile_key not in out and app_env["hermes"].stat().st_mode & 0o777 == 0o600 and
        recreate("hermes") in calls and len([c for c in calls if "--force-recreate" in c]) == 1):
    ok("secrets accepts the client key on stdin, preserves other values, writes 0600 and runs Compose up once")
else: bad("secrets did not safely apply the client mobile API key")
wrapper = Path("hosts/ansible/roles/agent_box/files/vps-host.sh").read_text()
if "as_deploy() { ssh -n " in wrapper and "ssh_opts=(-n " not in wrapper and 'ANSIBLE_SSH_ARGS="${ssh_opts[*]}"' in wrapper:
    ok("normal VPS deploy actions close runner stdin without changing Ansible bootstrap SSH")
else: bad("VPS stdin isolation is missing or applied globally to Ansible SSH")
before_invalid = app_env["hermes"].read_text()
prior_stdin, captured_out, captured_err = sys.stdin, io.StringIO(), io.StringIO()
invalid_exit = 0
key_read_fd, key_write_fd = os.pipe()
try:
    sys.stdin = os.fdopen(key_read_fd, "rb")
    os.write(key_write_fd, ("not-a-key" + chr(10)).encode())
    os.close(key_write_fd)
    try:
        with contextlib.redirect_stdout(captured_out), contextlib.redirect_stderr(captured_err):
            m.make_secrets(rotate=False)
    except SystemExit as e:
        invalid_exit = e.code
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    sys.stdin = prior_stdin
if (invalid_exit == 1 and app_env["hermes"].read_text() == before_invalid and
        "not-a-key" not in captured_out.getvalue() + captured_err.getvalue()):
    ok("secrets rejects malformed stdin before changing files and never echoes it")
else: bad("secrets accepted or echoed malformed mobile API key input")
before_oversized = app_env["hermes"].read_text()
prior_stdin, captured_out, captured_err = sys.stdin, io.StringIO(), io.StringIO()
oversized_exit = 0
read_fd, write_fd = os.pipe()
try:
    sys.stdin = os.fdopen(read_fd, "rb")
    os.write(write_fd, b"a" * 66)
    os.close(write_fd)
    try:
        with contextlib.redirect_stdout(captured_out), contextlib.redirect_stderr(captured_err):
            m.make_secrets(rotate=False)
    except SystemExit as e:
        oversized_exit = e.code
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    sys.stdin = prior_stdin
if (oversized_exit == 1 and app_env["hermes"].read_text() == before_oversized and
        "a" * 66 not in captured_out.getvalue() + captured_err.getvalue()):
    ok("secrets rejects oversized stdin without unbounded reads, changes or echo")
else: bad("secrets accepted or echoed oversized mobile API key input")
before_timeout = app_env["hermes"].read_text()
prior_stdin, captured_out, captured_err = sys.stdin, io.StringIO(), io.StringIO()
timeout_exit = 0
read_fd, write_fd = os.pipe()
old_timeout = m.MOBILE_KEY_STDIN_TIMEOUT
m.MOBILE_KEY_STDIN_TIMEOUT = 0.02
try:
    sys.stdin = os.fdopen(read_fd, "rb")
    try:
        with contextlib.redirect_stdout(captured_out), contextlib.redirect_stderr(captured_err):
            m.make_secrets(rotate=False)
    except SystemExit as e:
        timeout_exit = e.code
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    os.close(write_fd)
    sys.stdin = prior_stdin
    m.MOBILE_KEY_STDIN_TIMEOUT = old_timeout
if (timeout_exit == 1 and app_env["hermes"].read_text() == before_timeout and
        "timed out" in captured_out.getvalue() + captured_err.getvalue()):
    ok("secrets bounds incomplete stdin waits and changes nothing on timeout")
else: bad("secrets did not bound or safely reject incomplete stdin")
calls.clear()
retry_mobile_key = "c" * 64
state["fail_hermes_restart_once"] = True
read_fd, write_fd = os.pipe()
prior_stdin = sys.stdin
sys.stdin = os.fdopen(read_fd, "rb")
os.write(write_fd, retry_mobile_key.encode())
os.close(write_fd)
first_restart_failed = False
try:
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        m.make_secrets(rotate=False)
except SystemExit as e:
    first_restart_failed = e.code == 1
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    sys.stdin = prior_stdin
first_written = apps()["hermes"].get("API_SERVER_KEY") == retry_mobile_key
calls.clear()
read_fd, write_fd = os.pipe()
prior_stdin = sys.stdin
sys.stdin = os.fdopen(read_fd, "rb")
os.write(write_fd, retry_mobile_key.encode())
os.close(write_fd)
try:
    m.make_secrets(rotate=False)
finally:
    if not sys.stdin.closed:
        sys.stdin.close()
    sys.stdin = prior_stdin
if first_restart_failed and first_written and recreate("hermes") in calls and running.get("hermes") == "true":
    ok("resending the same mobile key starts Hermes after a failed recreation leaves the container missing")
else: bad("a failed Hermes recreation can be retried with the same mobile key")
running["hermes"] = "true"
before_mf = m.read_env(mf_file)
before_qdrant = qdrant_file.read_text()
calls.clear()
out, pw, env = secrets(True)
after_mf = m.read_env(mf_file)
if apps()["hermes"].get("API_SERVER_KEY") == retry_mobile_key and retry_mobile_key not in out and no_values(out, pw, env):
    ok("secrets rotation retains the independently managed mobile API key")
else: bad("secrets rotation replaced or printed the mobile API key")
if after_mf["POSTGRES_PASSWORD"] == before_mf["POSTGRES_PASSWORD"] and \
        after_mf["DATABASE_URL"] == before_mf["DATABASE_URL"] and \
        after_mf["MANIFEST_ENCRYPTION_KEY"] == before_mf["MANIFEST_ENCRYPTION_KEY"] and \
        after_mf["BETTER_AUTH_SECRET"] != before_mf["BETTER_AUTH_SECRET"] and \
        recreate("manifest-gateway") in calls and \
        not any(v in out for v in before_mf.values()) and no_values(out, pw, env):
    ok("secrets rotation keeps Manifest DB password and encryption key while rotating BETTER_AUTH_SECRET and recreating manifest-gateway")
else: bad(f"manifest secrets rotation: {out!r}")
if qdrant_file.read_text() != before_qdrant and stat.S_IMODE(qdrant_file.stat().st_mode) == 0o600 and \
        re.fullmatch(r"[0-9a-f]{64}", m.read_env(qdrant_file)["QDRANT__SERVICE__API_KEY"]) and \
        "hermes-qdrant secrets: made QDRANT__SERVICE__API_KEY; kept none" in out and \
        recreate("hermes-qdrant") in calls and \
        "hermes-qdrant proof: pass (healthy, unauth /collections 401, authed /collections 200)" in out and \
        qdrant_file.read_text().split("=", 1)[1].strip() not in out and no_values(out, pw, env):
    ok("secrets rotate makes a fresh QDRANT__SERVICE__API_KEY in 0600 qdrant.env, recreates hermes-qdrant and proves 401/200")
else: bad(f"hermes-qdrant rotation: {out!r}")

r = m.manifest_db_proof()
if r == "pass (healthy)": ok("manifest-db proof passes when container health is healthy")
else: bad(f"manifest-db proof healthy: {r}")
health["manifest-db"] = "unhealthy"
r = m.manifest_db_proof()
if r == "FAIL (health unhealthy)": ok("manifest-db proof fails when container health is not healthy")
else: bad(f"manifest-db proof unhealthy: {r}")
health["manifest-db"] = "healthy"

# shared_cross_harness: the real in-container script, run by this host's bash against a stand-in Qdrant on a free port.
class Qd(http.server.BaseHTTPRequestHandler):
    have, seen, put_code = False, [], 200
    def log_message(self, *a): pass
    def answer(self, code):
        self.send_response(code); self.end_headers()
    def do_GET(self):
        Qd.seen.append(("GET", self.path, self.headers.get("api-key")))
        self.answer(200 if Qd.have else 404)
    def do_PUT(self):
        Qd.seen.append(("PUT", self.path, json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
        Qd.have = Qd.put_code == 200
        self.answer(Qd.put_code)
srv = socketserver.TCPServer(("127.0.0.1", 0), Qd)
threading.Thread(target=srv.serve_forever, daemon=True).start()
def script():
    r = system_run(["bash", "-c", m.HERMES_QDRANT_COLLECTION_SCRIPT.replace("/6333", f"/{srv.server_address[1]}"),
                  "x", m.HERMES_SHARED_COLLECTION, m.HERMES_SHARED_COLLECTION_BODY], input="k1\n", capture_output=True, text=True, timeout=30)
    return r.stdout.strip()
first_run, second_run = script(), script()
puts = [s for s in Qd.seen if s[0] == "PUT"]
Qd.have, Qd.put_code = False, 500
refused_put = script()
srv.shutdown(); srv.server_close()
if (first_run, second_run, refused_put) == ("created", "present", "failed 404 500") and \
        puts == [("PUT", "/collections/shared_cross_harness", {"vectors": {"size": 1024, "distance": "Cosine"}})] and \
        ("GET", "/collections/shared_cross_harness", "k1") in Qd.seen:
    ok("the shared collection is created once as 1024 Cosine, then found present; a refused PUT fails")
else: bad(f"ensure script: {first_run!r} {second_run!r} {refused_put!r} {Qd.seen}")
calls.clear()
qkey = m.read_env(qdrant_file)["QDRANT__SERVICE__API_KEY"]
got = []
for answer in ("present", "created", "failed 401 -", ""):
    qdrant["collection"] = answer
    got.append(m.ensure_shared_cross_harness_collection())
qdrant["collection"] = "created"
if got == ["present", "created", "FAIL (GET 401, PUT -)", "FAIL (no answer)"] and qkey not in json.dumps(calls):
    ok("ensure_shared_cross_harness_collection reports present, created or FAIL, with the key never in argv")
else: bad(f"ensure results: {got}")

# Unhealthy hermes-qdrant with unchanged key must fail rather than silently skipping collection bootstrap.
orig_wait, orig_proof = m.HERMES_QDRANT_WAIT, m.hermes_qdrant_proof
m.HERMES_QDRANT_WAIT = 0
m.hermes_qdrant_proof = lambda: "FAIL (starting)"
state["hermes-qdrant"] = "active"
with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
    unhealthy_failed = m.make_hermes_qdrant_secrets(False)
m.HERMES_QDRANT_WAIT, m.hermes_qdrant_proof = orig_wait, orig_proof
state["hermes-qdrant"] = "inactive"
if "hermes-qdrant health" in unhealthy_failed and "hermes-qdrant collection" in unhealthy_failed:
    ok("make_hermes_qdrant_secrets fails loudly when active hermes-qdrant stays unhealthy with an unchanged key")
else: bad(f"unhealthy unchanged-key result: {unhealthy_failed!r}")

# hermes-qdrant proof: healthy + unauth /collections 401/403 + authed 200 through the stdin-piped bash probe.
def qdrant_probe_calls():
    return [c for c in calls if c[:5] == ["docker", "exec", "-i", "hermes-qdrant", "bash"]]
qdrant_key = m.read_env(qdrant_file)["QDRANT__SERVICE__API_KEY"]
calls.clear()
r = m.hermes_qdrant_proof()
probe_calls = qdrant_probe_calls()
if r == "pass (healthy, unauth /collections 401, authed /collections 200)" and probe_calls and \
        qdrant_key not in json.dumps(probe_calls) and "/dev/tcp/127.0.0.1/6333" in probe_calls[0][6] and \
        all(c[4] == "bash" for c in probe_calls):
    ok("hermes-qdrant proof passes on healthy + unauth 401 + authed 200 via stdin-piped bash /dev/tcp, key never in argv")
else: bad(f"hermes-qdrant proof 401/200: {r} {probe_calls}")
qdrant["unauth"] = "403"
r403 = m.hermes_qdrant_proof()
qdrant["unauth"] = "401"
if r403 == "pass (healthy, unauth /collections 403, authed /collections 200)":
    ok("hermes-qdrant proof also accepts 403 for unauthenticated /collections")
else: bad(f"hermes-qdrant proof 403/200: {r403}")
qdrant["unauth"], qdrant["authed_override"] = "200", "200"
r_open = m.hermes_qdrant_proof()
qdrant["unauth"], qdrant["authed_override"] = "401", "401"
r_wrong = m.hermes_qdrant_proof()
qdrant["unauth"], qdrant["authed_override"] = "401", None
if r_open == "FAIL (healthy, unauth /collections 200, authed /collections 200; want 401/403 and 200)" and \
        r_wrong == "FAIL (healthy, unauth /collections 401, authed /collections 401; want 401/403 and 200)":
    ok("hermes-qdrant proof fails when unauthenticated /collections answers 200 and when the authenticated key is refused 401")
else: bad(f"hermes-qdrant proof negative: {r_open} / {r_wrong}")
health["hermes-qdrant"] = "unhealthy"
r_bad = m.hermes_qdrant_proof()
health["hermes-qdrant"] = "healthy"
if r_bad == "FAIL (health unhealthy)":
    ok("hermes-qdrant proof fails when container health is not healthy")
else: bad(f"hermes-qdrant proof unhealthy: {r_bad}")
good_qdrant = qdrant_file.read_text()
qdrant_file.unlink()
r_missing = m.hermes_qdrant_proof()
qdrant_file.write_text("QDRANT__SERVICE__API_KEY=" + ("0" * 32) + "\n")
os.chmod(qdrant_file, 0o600)
r_short = m.hermes_qdrant_proof()
qdrant_file.write_text("QDRANT__SERVICE__API_KEY=" + ("z" * 64) + "\n")
os.chmod(qdrant_file, 0o600)
r_nonhex = m.hermes_qdrant_proof()
if r_missing == "FAIL (healthy, missing or invalid QDRANT__SERVICE__API_KEY)" and \
        r_short == "FAIL (healthy, missing or invalid QDRANT__SERVICE__API_KEY)" and \
        r_nonhex == "FAIL (healthy, missing or invalid QDRANT__SERVICE__API_KEY)":
    ok("hermes-qdrant proof fails closed on missing, short and non-hex QDRANT__SERVICE__API_KEY")
else: bad(f"hermes-qdrant proof bad keys: {r_missing} / {r_short} / {r_nonhex}")
sym_target = t / "qdrant-sym-target.env"
sym_target.write_text(good_qdrant)
os.chmod(sym_target, 0o600)
qdrant_file.unlink()
qdrant_file.symlink_to(sym_target)
r_sym = m.hermes_qdrant_proof()
qdrant_file.unlink()
qdrant_file.write_text(good_qdrant)
os.chmod(qdrant_file, 0o600)
if r_sym == "FAIL (healthy, qdrant secrets unreadable)":
    ok("hermes-qdrant proof fails closed when qdrant.env is a symlink")
else: bad(f"hermes-qdrant proof symlink: {r_sym}")
# vps-apply secrets refuses to overwrite a symlinked qdrant.env, leaving the symlink target untouched.
sym_target.write_text("QDRANT__SERVICE__API_KEY=" + ("f" * 64) + "\n")
sym_before = sym_target.read_text()
qdrant_file.unlink()
qdrant_file.symlink_to(sym_target)
code, text = secrets_exit(False)
qdrant_file.unlink()
qdrant_file.write_text(good_qdrant)
os.chmod(qdrant_file, 0o600)
if code == 1 and "hermes-qdrant secrets failed" in text and sym_target.read_text() == sym_before and \
        "f" * 64 not in text:
    ok("vps-apply secrets refuses a symlinked qdrant.env without overwriting its target or printing the key")
else: bad(f"symlinked qdrant.env: code={code} text={text!r}")
r = m.manifest_gateway_proof(base)
if r == "pass (health 200, healthy)": ok("manifest-gateway proof passes on /api/v1/health 200 healthy")
else: bad(f"manifest-gateway proof healthy: {r}")
bodies["/api/v1/health"] = json.dumps({"status": "degraded"}).encode()
r = m.manifest_gateway_proof(base)
if r.startswith("FAIL") and "degraded" not in r: ok("manifest-gateway proof fails when status is not healthy without printing body")
else: bad(f"manifest-gateway proof degraded: {r}")
bodies["/api/v1/health"] = json.dumps({"status": "healthy", "uptime_seconds": 42}).encode()
r = m.manifest_gateway_proof(dead)
if r.startswith("FAIL: "): ok("manifest-gateway proof fails when nothing listens")
else: bad(f"manifest-gateway proof dead: {r}")

state_file = homes["hermes"] / m.HERMES_STATE
for doc, want, label in (({"gateway_state": "running", "updated_at": "2026-12-01T08:00:05+00:00", "pid": "not-printed"}, "pass", "a running gateway whose state was written since its container started"),
                         ({"gateway_state": "running", "updated_at": "2026-12-01T07:59:59Z"}, "FAIL", "a state written before its container started"),
                         ({"gateway_state": "stopped", "updated_at": "2026-12-01T08:00:05Z"}, "FAIL", "a gateway that is not running")):
    state_file.write_text(json.dumps(doc))
    r = m.hermes_proof()
    if r.startswith(want) and "not-printed" not in r: ok(f"hermes proof: {want} on {label}")
    else: bad(f"hermes proof on {label}: {r}")
state_file.write_text(json.dumps({"gateway_state": "running", "updated_at": "2026-12-01T07:58:00Z", "pid": "not-printed"}))
r = m.hermes_proof()
if r == "FAIL (gateway running: True, written since start: False, restarts: 3, age_s: -120)":
    ok("a failed hermes proof under Docker adds only the restart count and the seconds from start to the state's write")
else: bad(f"hermes proof diagnostics: {r}")
state_file.write_text(json.dumps({"gateway_state": "stopped"}))
r = m.hermes_proof()
if r == "FAIL (gateway running: False, written since start: False, restarts: 3)":
    ok("with no write time in the state, a failed hermes proof adds no age")
else: bad(f"hermes proof with no write time: {r}")
state_file.unlink()
r = m.hermes_proof()
if r.startswith("FAIL"): ok("hermes proof fails when its state file is missing")
else: bad(f"hermes proof with no file: {r}")

key, crt = t / "caddy.key", t / "caddy.crt"
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=*.example.test",
                "-keyout", str(key), "-out", str(crt)], check=True, capture_output=True)
sctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
sctx.load_cert_chain(crt, key)
tls_srv = socket.create_server(("127.0.0.1", 0))
def tls_serve():
    while True:
        try:
            conn, _ = tls_srv.accept()
            with sctx.wrap_socket(conn, server_side=True):
                pass
        except (OSError, ssl.SSLError):
            if tls_srv.fileno() < 0:
                return
threading.Thread(target=tls_serve, daemon=True).start()
tls_port = tls_srv.getsockname()[1]
m.COMPOSE_ENV, m.CADDY_ENV = t / "vps-apps.env", t / "caddy.env"
m.COMPOSE_ENV.write_text("TAILNET_IPV4=127.0.0.1\nVALKEY_UID=1\n")
m.CADDY_ENV.write_text("CF_DNS_API_TOKEN=cf-token-not-printed\nVPS_DOMAIN=example.test\n")
contexts = []
def spy_context():
    contexts.append(ssl.create_default_context())
    return contexts[-1]
m.ssl = types.SimpleNamespace(create_default_context=spy_context, TLSVersion=ssl.TLSVersion, CERT_NONE=ssl.CERT_NONE)
r = m.caddy_proof(port=tls_port)
if r == "pass (healthy, TLS on the tailnet address)" and not any(x in r for x in ("127.0.0.1", "example.test", "cf-token")):
    ok("caddy proof passes on a healthy container serving TLS on the tailnet address, printing neither address nor domain")
else: bad(f"caddy proof: {r}")
if contexts and contexts[-1].minimum_version >= ssl.TLSVersion.TLSv1_2:
    ok("caddy proof's TLS context refuses any version before TLS 1.2")
else: bad(f"caddy proof TLS floor: {[c.minimum_version for c in contexts]}")
health["caddy"] = "unhealthy"
r = m.caddy_proof(port=tls_port)
if r.startswith("FAIL (health unhealthy"): ok("caddy proof fails when Caddy's own health check is not healthy")
else: bad(f"caddy proof unhealthy: {r}")
health["caddy"] = "healthy"
r = m.caddy_proof(port=int(dead.rsplit(":", 1)[1]))
if r.startswith("FAIL (health healthy, TLS: "): ok("caddy proof fails when nothing serves TLS on the tailnet address")
else: bad(f"caddy proof no TLS: {r}")
m.CADDY_ENV.write_text("CF_DNS_API_TOKEN=cf-token-not-printed\n")
r = m.caddy_proof(port=tls_port)
if r == "FAIL (no tailnet address or domain on this host)": ok("caddy proof fails with no domain on the host")
else: bad(f"caddy proof no domain: {r}")
m.CADDY_ENV.write_text("CF_DNS_API_TOKEN=cf-token-not-printed\nVPS_DOMAIN=example.test\n")

state_file.write_text(json.dumps({"gateway_state": "running", "updated_at": "2026-12-01T08:00:05Z"}))
real_caddy_proof = m.caddy_proof
m.caddy_proof = lambda: real_caddy_proof(port=tls_port)
codes.update({"/v1/models": 401, "/healthz": 200})
def docker_status():
    calls.clear()
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        m.status()
    return out.getvalue()
lines = docker_status()
if "vps-apply: runtime: docker" in lines and "vps-apply: valkey: active" in lines and \
        "vps-apply: manifest secrets: BETTER_AUTH_SECRET, DATABASE_URL, MANIFEST_ENCRYPTION_KEY, POSTGRES_PASSWORD" in lines and \
        "vps-apply: hermes-qdrant secrets: QDRANT__SERVICE__API_KEY" in lines and \
        all(f"vps-apply: {c}: active" in lines for c in m.CONTAINERS[1:]) and \
        all(f"vps-apply: {c} proof: pass" in lines for c in ("omniroute", "openclaw", "hermes-qdrant", "hermes", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway", "caddy")) and \
        not any(c[:1] == ["runuser"] or "systemctl" in c for c in calls) and "cf-token" not in lines and "example.test" not in lines:
    ok("status under Docker reads every container's state and runs every proof, Manifest, Hermes Agent and Caddy too")
else: bad(f"docker status: {lines!r}")
m.CADDY_ENV.unlink()
lines = docker_status()
if "vps-apply: caddy: off (no /etc/vps-apps/caddy.env yet)" in lines and "caddy proof" not in lines:
    ok("until the owner's private file exists, status shows Caddy off and runs no Caddy proof")
else: bad(f"docker status without caddy.env: {lines!r}")
mf_file.unlink()
lines = docker_status()
if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines and \
        "vps-apply: manifest-gateway proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines:
    ok("missing Manifest secrets.env after containers exist fails closed instead of reporting off")
else: bad(f"docker status missing manifest secrets after bootstrap: {lines!r}")
for rot, label in ((False, "secrets"), (True, "secrets rotate")):
    code, text = secrets_exit(rot)
    if code == 1 and "manifest secrets failed" in text and not mf_file.exists() and \
            "FAIL: manifest secrets" in m.SUMMARY.read_text().splitlines()[-1]:
        ok(f"{label} refuses to regenerate Manifest DB/encryption keys when secrets.env is missing after bootstrap")
    else: bad(f"{label} after manifest secret loss: exit {code}, exists {mf_file.exists()}, {text!r}")
mf_file.write_text("BETTER_AUTH_SECRET=truncated-only\n")
for rot, label in ((False, "secrets"), (True, "secrets rotate")):
    code, text = secrets_exit(rot)
    if code == 1 and "manifest secrets failed" in text and mf_file.read_text() == "BETTER_AUTH_SECRET=truncated-only\n":
        ok(f"{label} refuses to regenerate Manifest DB/encryption keys when secrets.env is truncated after bootstrap")
    else: bad(f"{label} with truncated manifest secrets.env: exit {code}, {text!r}")
lines = docker_status()
if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines:
    ok("truncated Manifest secrets.env fails closed in status")
else: bad(f"docker status truncated manifest secrets: {lines!r}")
mf_file.unlink()
for u in ("manifest-db", "manifest-gateway"):
    running.pop(u, None)
# Even with no containers and empty DB, an existing empty or short-key secrets.env refuses regeneration across secrets, rotate, and status.
for content, kind in (("", "empty"), ("POSTGRES_PASSWORD=short\nMANIFEST_ENCRYPTION_KEY=short\n", "short-key")):
    mf_file.write_text(content)
    st_lines = docker_status()
    r_ok = all(secrets_exit(rot)[0] == 1 and mf_file.read_text() == content for rot in (False, True))
    if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_lines and r_ok:
        ok(f"{kind} Manifest secrets.env fails closed in status, secrets, and secrets rotate even with absent containers and empty DB")
    else: bad(f"{kind} manifest secrets.env handling: {st_lines!r} r_ok={r_ok}")
mf_file.unlink()
# Inspection errors (daemon error, timeout, OSError) and unreadable DB dir all fail closed in status, secrets, and secrets rotate.
for flag, label in (("docker_inspect_error", "docker daemon error"),
                    ("docker_inspect_timeout", "docker inspect timeout"),
                    ("docker_inspect_oserror", "docker inspect OSError")):
    state[flag] = True
    lines = docker_status()
    c_norm, t_norm = secrets_exit(False)
    c_rot, t_rot = secrets_exit(True)
    state[flag] = False
    if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines and \
            c_norm == 1 and "manifest secrets failed" in t_norm and c_rot == 1 and "manifest secrets failed" in t_rot and \
            not mf_file.exists():
        ok(f"{label} fails closed in status, secrets, and secrets rotate")
    else: bad(f"{label} handling: c_norm={c_norm} c_rot={c_rot}")
mf_db_dir = homes["manifest"] / "db"
mf_db_dir.mkdir(exist_ok=True)
os.chmod(mf_db_dir, 0o000)
try:
    if os.geteuid() != 0:
        lines = docker_status()
        c_norm, _ = secrets_exit(False)
        c_rot, _ = secrets_exit(True)
        if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines and \
                c_norm == 1 and c_rot == 1 and not mf_file.exists():
            ok("unreadable Manifest db/ directory fails closed in status, secrets, and secrets rotate")
        else: bad(f"unreadable manifest db dir: c_norm={c_norm} c_rot={c_rot}")
finally:
    os.chmod(mf_db_dir, 0o700)
real_pwd = m.pwd
def no_manifest_pwnam(name):
    if name == "manifest":
        raise KeyError("manifest")
    return real_pwd.getpwnam(name)
m.pwd = types.SimpleNamespace(getpwnam=no_manifest_pwnam)
lines = docker_status()
c_norm, t_norm = secrets_exit(False)
c_rot, t_rot = secrets_exit(True)
m.pwd = real_pwd
if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in lines and \
        c_norm == 1 and "manifest secrets failed" in t_norm and c_rot == 1 and "manifest secrets failed" in t_rot:
    ok("missing manifest Unix account under Docker fails closed in status, secrets, and secrets rotate")
else: bad(f"missing manifest user handling: c_norm={c_norm} c_rot={c_rot} lines={lines!r}")
# Symlinked Manifest .config, vps-apps, secrets.env, and db/ (even with valid 64-hex secrets) fail closed cleanly without traceback.
import shutil as sh_mf
mf_valid_hex = f"POSTGRES_PASSWORD={'a' * 64}\nMANIFEST_ENCRYPTION_KEY={'b' * 64}\n"
sym_root = t / "mf-symlinks"
(sym_root / "cfg/vps-apps").mkdir(parents=True)
(sym_root / "cfg/vps-apps/secrets.env").write_text(mf_valid_hex)
(sym_root / "va").mkdir()
(sym_root / "va/secrets.env").write_text(mf_valid_hex)
(sym_root / "sec.env").write_text(mf_valid_hex)
(sym_root / "db").mkdir()
# 1) symlinked .config (both populated and empty target)
sh_mf.rmtree(homes["manifest"] / ".config")
(homes["manifest"] / ".config").symlink_to(sym_root / "cfg", target_is_directory=True)
st_cfg = docker_status()
c1, t1 = secrets_exit(False)
c2, t2 = secrets_exit(True)
(homes["manifest"] / ".config").unlink()
(homes["manifest"] / ".config/vps-apps").mkdir(parents=True)
if "vps-apply: manifest secrets: unreadable" in st_cfg and \
        "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_cfg and \
        c1 == 1 and "manifest secrets failed" in t1 and c2 == 1 and "manifest secrets failed" in t2:
    ok("symlinked Manifest .config fails closed cleanly in status (no traceback), secrets, and secrets rotate")
else: bad(f"symlinked manifest .config: c1={c1} c2={c2} st={st_cfg!r}")
# 2) symlinked vps-apps
sh_mf.rmtree(homes["manifest"] / ".config/vps-apps")
(homes["manifest"] / ".config/vps-apps").symlink_to(sym_root / "va", target_is_directory=True)
st_va = docker_status()
c1, t1 = secrets_exit(False)
c2, t2 = secrets_exit(True)
(homes["manifest"] / ".config/vps-apps").unlink()
(homes["manifest"] / ".config/vps-apps").mkdir(parents=True)
if "vps-apply: manifest secrets: unreadable" in st_va and \
        "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_va and \
        c1 == 1 and "manifest secrets failed" in t1 and c2 == 1 and "manifest secrets failed" in t2:
    ok("symlinked Manifest vps-apps directory fails closed cleanly in status, secrets, and secrets rotate")
else: bad(f"symlinked manifest vps-apps: c1={c1} c2={c2} st={st_va!r}")
# 3) symlinked secrets.env
mf_file.symlink_to(sym_root / "sec.env")
st_sf = docker_status()
c1, t1 = secrets_exit(False)
c2, t2 = secrets_exit(True)
mf_file.unlink()
if "vps-apply: manifest secrets: unreadable" in st_sf and \
        "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_sf and \
        c1 == 1 and "manifest secrets failed" in t1 and c2 == 1 and "manifest secrets failed" in t2:
    ok("symlinked Manifest secrets.env fails closed cleanly in status, secrets, and secrets rotate")
else: bad(f"symlinked manifest secrets.env: c1={c1} c2={c2} st={st_sf!r}")
# 4) symlinked db/ even with valid 64-hex secrets.env
mf_file.write_text(mf_valid_hex)
sh_mf.rmtree(mf_db_dir)
mf_db_dir.symlink_to(sym_root / "db", target_is_directory=True)
st_db = docker_status()
c1, t1 = secrets_exit(False)
c2, t2 = secrets_exit(True)
mf_db_dir.unlink()
mf_db_dir.mkdir()
mf_file.unlink()
if "vps-apply: manifest-db proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_db and \
        "vps-apply: manifest-gateway proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)" in st_db and \
        c1 == 1 and "manifest secrets failed" in t1 and c2 == 1 and "manifest secrets failed" in t2:
    ok("symlinked Manifest db/ with valid secrets.env fails closed cleanly in status, secrets, and secrets rotate")
else: bad(f"symlinked manifest db/: c1={c1} c2={c2} st={st_db!r}")
lines = docker_status()
if "vps-apply: manifest-db: off (no manifest secrets.env yet)" in lines and \
        "vps-apply: manifest-gateway: off (no manifest secrets.env yet)" in lines and \
        "manifest-db proof" not in lines and "manifest-gateway proof" not in lines:
    ok("before first bootstrap (no secrets.env, no containers, no db), status shows Manifest off and runs no Manifest proof")
else: bad(f"docker status without manifest secrets.env: {lines!r}")

# BUG-VPS-03: read-only `vitals` subcommand runs free -m, df -h /, uptime with zero extra args.
vitals_calls = []
def vrun(argv, **kw):
    vitals_calls.append((argv, kw.get("shell", False)))
    return subprocess.CompletedProcess(argv, 0, f"out:{' '.join(argv)}\n", "")
m.subprocess.run = vrun
vout = io.StringIO()
with contextlib.redirect_stdout(vout):
    m.vitals()
vtext = vout.getvalue()
if ([c[0] for c in vitals_calls] == [["free", "-m"], ["df", "-h", "/"], ["uptime"]] and
        all(not c[1] for c in vitals_calls) and
        "vps-apply: vitals: memory (free -m)" in vtext and
        "vps-apply: vitals: disk (df -h /)" in vtext and
        "vps-apply: vitals: load (uptime)" in vtext):
    ok("vitals runs free -m, df -h /, uptime without shell=True and prints labeled sections")
else: bad(f"vitals output/calls: {vitals_calls} {vtext!r}")

def vrun_fail(argv, **kw):
    return subprocess.CompletedProcess(argv, 1 if argv[0] == "df" else 0, "ok\n", "")
m.subprocess.run = vrun_fail
vcode, vout, verr = None, io.StringIO(), io.StringIO()
with contextlib.redirect_stdout(vout), contextlib.redirect_stderr(verr):
    try:
        m.vitals()
    except SystemExit as e:
        vcode = e.code
m.subprocess.run = run
if vcode == 1 and "disk (df -h /): FAIL (exit 1)" in verr.getvalue():
    ok("vitals exits 1 when a read-only check fails")
else: bad(f"vitals failure handling: code={vcode} err={verr.getvalue()!r}")

prior_euid = m.os.geteuid
m.os.geteuid = lambda: 0
vex_code, vex_err = None, io.StringIO()
try:
    with contextlib.redirect_stderr(vex_err):
        try:
            m.main(["vitals", "extra"])
        except SystemExit as e:
            vex_code = e.code
finally:
    m.os.geteuid = prior_euid
if vex_code == 2 and "vitals" in vex_err.getvalue():
    ok("vitals rejects extra arguments with exit 2")
else: bad(f"vitals extra arg: code={vex_code} err={vex_err.getvalue()!r}")

sudoers_tpl = Path("hosts/ansible/roles/vps_app_host/templates/sudoers-vps-apply.j2").read_text()
if "{{ vps_app_host_apply_path }} vitals" in sudoers_tpl:
    ok("sudoers-vps-apply.j2 allows vps-apply vitals")
else: bad(f"sudoers-vps-apply.j2 missing vitals: {sudoers_tpl!r}")

vh_script = Path("hosts/ansible/roles/agent_box/files/vps-host.sh").read_text()
if ("bootstrap|apply|secrets [rotate]|status|vitals|log" in vh_script and
        "vitals::1" in vh_script and
        'as_deploy vitals 2>> "$raw" | tee -a "$raw"' in vh_script and
        'as_deploy vitals 2>&1' not in vh_script):
    ok("vps-host.sh usage and dispatch include read-only vitals without leaking SSH stderr")
else: bad("vps-host.sh missing vitals usage/dispatch or leaks SSH stderr")

tls_srv.close()
srv.shutdown()
srv.server_close()
pg.shutdown()
pg.server_close()
sys.exit(fail)
P
r1=$?

python3 -I - hosts/ansible/roles/vps_app_host/files/vps-backup.py "$t/switch" "$PWD/.github/hosts-check/tests" <<'P'
import contextlib, io, sys
from pathlib import Path
sys.path.insert(0, sys.argv[3])
import vps_backup_stub

Path(sys.argv[2]).mkdir()
m, host, valkey = vps_backup_stub.load(sys.argv[1], sys.argv[2])
# Deterministic synthetic free space for the real backup(); the production floor stays in vps-backup.py.
m.free_bytes = lambda path: 100 * 1024 ** 3
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

# Podman runs: each app's secrets file with loopback addresses, its Quadlet files, Paperclip's data volume.
for app, text in {"omniroute": "REDIS_URL=redis://:pw@127.0.0.1:6379\n", "openclaw": "OPENAI_BASE_URL=http://127.0.0.1:20128/v1\n",
                  "hermes": "OPENAI_API_KEY=sk-not-printed\n",
                  "paperclip": "DATABASE_URL=postgres://paperclip:pw@127.0.0.1:5432/paperclip\n"}.items():
    (host.home(app) / ".config/vps-apps/secrets.env").write_text(text)
    units = host.home(app) / ".config/containers/systemd"
    units.mkdir(parents=True)
    for unit in (["paperclip-db", "paperclip"] if app == "paperclip" else [app]):
        (units / f"{unit}.container").write_text("[Container]\n")
host.volume("paperclip-data").mkdir(parents=True)
(host.volume("paperclip-data") / "uploads.bin").write_bytes(b"paperclip files")
host.status = [f"{n} proof: pass" for n in ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway")]
writers = ("paperclip", "openclaw", "hermes", "omniroute")

# Each restore and the final backup leave a mark in the event log; after the final backup the host's dump.rdb is
# made stale, so only a restore from that backup can bring its RDB back.
finals, tamper = [], {"on": False}
for name in ("restore_valkey", "restore_pg", "restore_paperclip_data"):
    def wrap(fn, name=name):
        def inner(*a, **kw):
            host.mark(name)
            return fn(*a, **kw)
        return inner
    setattr(m, name, wrap(getattr(m, name)))
real_backup = m.backup
def backup(trigger):
    host.mark(f"backup {trigger}")
    folder = real_backup(trigger)
    if trigger == "final":
        finals.append(folder)
        (m.VALKEY_DATA / "dump.rdb").write_bytes(b"stale rdb")
        if tamper["on"]:
            (folder / "valkey.rdb").write_bytes(b"tampered")
    return folder
m.backup = backup

def switch(fn):
    host.events.clear()
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        try:
            fn()
            r = None
        except m.Fail as e:
            r = e
    return r, host.events[:], out.getvalue()
def at(ev, pred):
    return next((i for i, e in enumerate(ev) if pred(e)), len(ev) + 1000)
def first(ev, text):
    return at(ev, lambda e: text in e)
def secrets_text():
    return "".join((host.home(a) / ".config/vps-apps/secrets.env").read_text() for a in writers)

r, ev, out = switch(m.to_docker)
check(isinstance(r, m.Fail) and "no owner-run backup" in str(r) and not ev,
      "with no recent owner backup the cutover refuses before it stops or changes anything", (r, ev))

with contextlib.redirect_stdout(io.StringIO()):
    real_backup("owner")
r, ev, out = switch(m.to_docker)
b = first(ev, "backup final")
rv = first(ev, "restore_valkey")
check(r is None and all(first(ev, f"systemctl --user stop {w}.service") < b for w in writers) and
      not any(f"start {w}.service" in e for e in ev for w in writers),
      "the cutover stops every writer before the final backup and starts no Podman writer", (r, out))
check(b < first(ev, "systemctl disable --now valkey") < rv < at(ev, lambda e: e.endswith("up -d --wait valkey")) and
      (m.VALKEY_DATA / "dump.rdb").read_bytes() == (finals[-1] / "valkey.rdb").read_bytes(),
      "the cutover restores the final backup's RDB after the host Valkey stops and before the valkey container starts", ev)
check(rv < first(ev, "restore_pg") < first(ev, "restore_paperclip_data") <
      at(ev, lambda e: e.endswith("/opt/vps-apps up -d valkey omniroute openclaw hermes paperclip-db paperclip")) and
      at(ev, lambda e: e.endswith("up -d --wait paperclip-db")) < first(ev, "restore_pg"),
      "it restores PostgreSQL into a fresh paperclip-db and Paperclip's data before any writer's container starts (skipping Manifest when its secrets.env is absent)", ev)
check(m.runtime() == "docker" and "@valkey:6379" in secrets_text() and "127.0.0.1" not in secrets_text() and
      not list(host.home("paperclip").glob(".config/containers/systemd/*.container")) and
      ev[-1] == f"{m.VPS_APPLY} status" and "proofs: pass" in out,
      "it writes the container names, removes the Quadlet files and ends on every proof passing", (m.runtime(), out))

for app in writers:
    units = host.home(app) / ".config/containers/systemd"
    for unit in (["paperclip-db", "paperclip"] if app == "paperclip" else [app]):
        (units / f"{unit}.container").write_text("[Container]\n")
tamper["on"] = True
r, ev, out = switch(m.to_podman)
check(isinstance(r, m.Fail) and str(r) == "valkey.rdb sha256" and (m.VALKEY_DATA / "dump.rdb").read_bytes() == b"stale rdb" and
      not any("enable --now valkey" in e for e in ev) and not any(f"start {u}.service" in e for e in ev for u in (*writers, "paperclip-db")),
      "a rollback whose final RDB fails its sha256 check stops there: no Valkey and no writer starts", (r, ev[-5:]))
tamper["on"] = False
r, ev, out = switch(m.to_podman)
b = first(ev, "backup final")
rv = first(ev, "restore_valkey")
starts = [first(ev, f"systemctl --user start {w}.service") for w in writers]
check(r is None and first(ev, f"/opt/vps-apps stop {' '.join(writers)}") < b and
      b < at(ev, lambda e: e.endswith("/opt/vps-apps down")) < rv,
      "the rollback stops the writers' containers, takes the final backup from the Docker side, then stops the project", (r, out))
check(rv < first(ev, "enable --now valkey") and rv < min(starts) and
      (m.VALKEY_DATA / "dump.rdb").read_bytes() == (finals[-1] / "valkey.rdb").read_bytes() != b"stale rdb",
      "the rollback restores the Docker side's final RDB before the host Valkey or any Podman writer starts", ev)
check(first(ev, "systemctl --user start paperclip-db.service") < first(ev, "restore_pg") < first(ev, "restore_paperclip_data") < min(starts) and
      max(starts) < len(ev) and m.runtime() == "podman" and "@127.0.0.1:6379" in secrets_text() and "proofs: pass" in out,
      "it restores PostgreSQL and Paperclip's data before the writers start, puts the addresses back and ends on every proof", (ev, out))
valkey.close()
sys.exit(fail)
P
r2=$?
exit $(( r1 | r2 ))
