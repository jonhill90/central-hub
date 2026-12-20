#!/usr/bin/env bash
# vps-backup (hosts/ansible/roles/vps_app_host/files/vps-backup.py, docs/specs/0011-vps-docker-compose-caddy.md),
# imported against the stand-in host in vps_backup_stub.py (stand-in PostgreSQL, Podman, Docker, systemd and a Valkey
# that speaks RESP; the real tar). `backup` writes a root-only folder with the dump, the RDB, the data and secrets tar
# files and a manifest of each file's size and sha256 and each table's row count, under either runtime; it refuses a
# BGSAVE still running or failed, and fails, with no manifest, leaving no folder behind, a dump `pg_restore --list`
# refuses. `check-recent` counts
# only an owner-run backup that passed in the last six hours. A restore checks each file's sha256 first: a Valkey RDB
# whose sha256 differs replaces no dump.rdb, and a good one is dump.rdb owned by valkey:valkey, mode 0600; a restore
# whose row counts differ fails. `addresses` swaps each peer address between 127.0.0.1 and the container name and back,
# keeping each file's mode, owner and other lines. `proofs` needs a passed proof for every app (and Caddy's under
# Docker once its private file exists): a missing or failed proof fails. A cutover whose final RDB fails its sha256
# check starts no Valkey and no app; a good one hands Hermes's data folder to the hermes user before the project
# starts, and so does the role on a Docker host, making Hermes's container again after. A command as an app user runs under env -i with only PATH and that user's own
# HOME, USER, LOGNAME and runtime folder, and every command runs from /. Nothing prints a value. Then the role: Docker
# by default, and the cutover's first task is `vps-backup backup`, with no way to pass a failed one, before any change.
# Usage: .github/hosts-check/tests/test_vps_backup.sh   (needs python3 with yaml, tar)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host "$t" "$PWD/.github/hosts-check/tests" <<'P'
import contextlib, io, json, os, stat, sys, types
from pathlib import Path
role, t = Path(sys.argv[1]), Path(os.path.realpath(sys.argv[2]))
sys.path.insert(0, sys.argv[3])
import yaml
import vps_backup_stub

m, host, valkey = vps_backup_stub.load(role / "files/vps-backup.py", t)
# Deterministic synthetic free space for the real backup(); the production floor stays in vps-backup.py.
m.free_bytes = lambda path: 100 * 1024 ** 3
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

def quiet(fn, *a):
    """Run fn; return (its result or the Fail, everything it printed)."""
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        try:
            r = fn(*a)
        except m.Fail as e:
            r = e
    return r, out.getvalue()

secret_values = ["valkey-pw-not-printed", "pg-pw-not-printed", "sk-not-printed", "cf-token-not-printed"]
for app, line in {"omniroute": "REDIS_URL=redis://:valkey-pw-not-printed@127.0.0.1:6379\nJWT_SECRET=sk-not-printed\n",
                  "openclaw": "OPENAI_API_KEY=sk-not-printed\nOPENAI_BASE_URL=http://127.0.0.1:20128/v1\n",
                  "hermes": "OPENAI_API_KEY=sk-not-printed\n",
                  "paperclip": "POSTGRES_PASSWORD=pg-pw-not-printed\n"
                               "DATABASE_URL=postgres://paperclip:pg-pw-not-printed@127.0.0.1:5432/paperclip\n"}.items():
    (host.home(app) / ".config/vps-apps/secrets.env").write_text(line)
    (host.home(app) / "data/state.db").write_bytes(f"{app} data".encode())
m.CADDY_ENV.write_text("CF_DNS_API_TOKEN=cf-token-not-printed\nVPS_DOMAIN=example.test\n")
(m.WORK / "runtime").write_text("docker\n")
def leaked(text): return [v for v in secret_values if v in text]

folder, out = quiet(m.backup, "owner")
man = json.loads((folder / "manifest.json").read_text()) if isinstance(folder, Path) else {}
want_files = {"paperclip.dump", "valkey.rdb", "omniroute-data.tar", "openclaw-data.tar", "hermes-data.tar.gz",
              "paperclip-data.tar", "secrets.tar"}
check(set(man.get("files", {})) == want_files and man["result"] == "pass" and man["trigger"] == "owner" and
      man["runtime"] == "docker" and
      all(f["size"] == (folder / n).stat().st_size and f["sha256"] == m.sha256(folder / n) for n, f in man["files"].items()),
      "backup writes the manifest: each file's size and sha256, the runtime and the trigger", man)
check(man.get("rows") == host.rows and (folder / "valkey.rdb").read_bytes() == (m.VALKEY_DATA / "dump.rdb").read_bytes() and
      valkey.saves == 1, "it holds each table's row count and the RDB of the BGSAVE it waited for", man.get("rows"))
check(stat.S_IMODE(folder.stat().st_mode) == 0o700 and stat.S_IMODE(m.BACKUPS.stat().st_mode) == 0o700,
      "each backup folder and the backups folder are root-only (0700)")
with __import__("tarfile").open(folder / "secrets.tar") as tf:
    names = sorted(tf.getnames())
check(len(names) == 6 and any(n.endswith("caddy.env") for n in names) and any(n.endswith("vps-secret.conf") for n in names),
      "secrets.tar holds the four apps' secrets files, Valkey's password file and Caddy's private file", names)
check(not leaked(out) and "pass (2 tables counted)" in out, "backup prints names, sizes and pass only, no value", out)
check(any("docker exec -i paperclip-db pg_dump" in e for e in host.events), "under Docker it dumps inside the container")

# Mem0's Qdrant folder, once it exists: paused while tar reads it, and running again after, even when tar fails.
store = host.home("hermes") / "qdrant"
(store / "collections").mkdir(parents=True)
(store / "collections/wal.bin").write_bytes(b"qdrant data")
host.docker_containers.add("hermes-qdrant")
n = len(host.events)
fq, out = quiet(m.backup, "qdrant")
seen = [e for e in host.events[n:] if "hermes-qdrant" in e and "inspect" not in e]
with __import__("tarfile").open(fq / "hermes-qdrant.tar") as tf:
    held = any(x.endswith("collections/wal.bin") for x in tf.getnames())
check(held and "hermes-qdrant.tar" in m.manifest(fq)["files"] and len(seen) == 3 and seen[0] == "docker pause hermes-qdrant" and
      seen[1].startswith("tar ") and seen[2] == "docker unpause hermes-qdrant",
      "under Docker it pauses Qdrant, copies its folder, and lets it run again", seen)
host.fail_on = {"hermes-qdrant.tar"}
r, out = quiet(m.backup, "qdrantfail")
check(isinstance(r, m.Fail) and str(r) == "hermes qdrant" and host.events[-1] == "docker unpause hermes-qdrant",
      "a failed Qdrant copy fails the backup and still unpauses Qdrant", (r, host.events[-2:]))
host.fail_on = set()
host.docker_containers.clear()
__import__("shutil").rmtree(store)

(m.WORK / "runtime").unlink()
host.volume("paperclip-data").mkdir(parents=True)
(host.volume("paperclip-data") / "uploads.bin").write_bytes(b"podman volume data")
folder2, out = quiet(m.backup, "podmanrun")
check(isinstance(folder2, Path) and m.manifest(folder2)["runtime"] == "podman" and
      any("podman exec -i paperclip-db pg_dump" in e and "runuser -u paperclip" in e for e in host.events) and
      any("podman unshare tar" in e for e in host.events),
      "under Podman it dumps as the paperclip user and reads Paperclip's data volume through podman unshare", out)
# `vps-apply host` runs it with HOME and cwd inside root-only /var/lib/vps-apply: each command as an app user gets
# that user's own HOME, USER, LOGNAME and runtime folder, and every command runs from /, or rootless Podman fails.
as_paperclip = [c for c in host.calls if c[:4] == ["runuser", "-u", "paperclip", "--"]]
want_env = ["env", "-i", "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin",
            f"HOME={host.home('paperclip')}", "USER=paperclip", "LOGNAME=paperclip",
            f"XDG_RUNTIME_DIR=/run/user/{host.uid('paperclip')}"]
check(as_paperclip and all(c[4:11] == want_env for c in as_paperclip) and
      any("podman" in c and "unshare" in c for c in as_paperclip) and host.cwds and set(host.cwds) == {"/"},
      "as the paperclip user each command runs under env -i with only PATH and its own HOME, USER, LOGNAME and runtime "
      "folder, and every command runs from /",
      (as_paperclip[:2], set(host.cwds)))
(m.WORK / "runtime").write_text("docker\n")

valkey.mode = "stuck"
r, out = quiet(m.valkey_bgsave, 0.2)
check(isinstance(r, m.Fail) and str(r) == "valkey bgsave not finished", "a BGSAVE still running is refused", r)
valkey.mode, valkey.in_progress = "failed", 0
r, out = quiet(m.valkey_bgsave, 0.2)
check(isinstance(r, m.Fail) and str(r) == "valkey bgsave not finished", "a BGSAVE that finished with an error is refused", r)
valkey.mode, valkey.status = "ok", "ok"

host.list_ok = False
before = set(m.BACKUPS.iterdir())
r, out = quiet(m.backup, "badlist")
new = set(m.BACKUPS.iterdir()) - before
check(isinstance(r, m.Fail) and str(r) == "pg_restore --list" and len(new) == 0,
      "a dump that pg_restore --list refuses fails the backup, writes no manifest and removes its folder", r)
host.list_ok = True

r, out = quiet(m.check_recent)
check(r is None and folder.name in out, "check-recent passes on the owner-run backup that passed", out)
man = m.manifest(folder)
for label, edit in (("older than six hours", {"time": man["time"] - 6 * 3600 - 60}), ("that did not pass", {"result": "fail"})):
    (folder / "manifest.json").write_text(json.dumps({**man, **edit}))
    r, out = quiet(m.check_recent)
    check(isinstance(r, m.Fail) and "no owner-run backup" in str(r), f"check-recent refuses an owner backup {label}", out)
(folder / "manifest.json").write_text(json.dumps(man))
final = folder.with_name(folder.name.replace("-owner", "-final"))
folder.rename(final)
r, out = quiet(m.check_recent)
check(isinstance(r, m.Fail), "check-recent does not count a backup the switch took (only owner-run ones)", out)
final.rename(folder)

dump = m.VALKEY_DATA / "dump.rdb"
dump.write_bytes(b"live rdb")
rdb = folder / "valkey.rdb"
good = rdb.read_bytes()
rdb.write_bytes(good + b"tampered")
host.chowns.clear()
r, out = quiet(m.restore_valkey, folder)
check(isinstance(r, m.Fail) and str(r) == "valkey.rdb sha256" and dump.read_bytes() == b"live rdb" and
      not (m.VALKEY_DATA / "dump.rdb.restore").exists(),
      "a Valkey RDB whose sha256 differs from the manifest replaces no dump.rdb and leaves no copy", r)
rdb.write_bytes(good)
host.chowns.clear()
r, out = quiet(m.restore_valkey, folder)
check(r is None and dump.read_bytes() == good and stat.S_IMODE(dump.stat().st_mode) == 0o600 and
      host.chowns == [("dump.rdb.restore", host.uid("valkey"), host.uid("valkey"))] and "sha256 matches" in out,
      "a good RDB becomes dump.rdb, owned by valkey:valkey, mode 0600, its sha256 checked", (r, host.chowns))

host.rows = {"public.companies": "0"}
host.restored = {"public.companies": "2", "public.agents": "4"}
r, out = quiet(m.restore_pg, "docker", folder)
check(isinstance(r, m.Fail) and str(r) == "row counts differ", "a restore whose row counts differ from the manifest fails", r)
host.restored = None
r, out = quiet(m.restore_pg, "docker", folder)
check(r is None and host.rows == m.manifest(folder)["rows"] and "row counts match" in out,
      "a restore whose row counts equal the manifest's passes", out)
(folder / "paperclip.dump").write_bytes(b"tampered")
n = len(host.events)
r, out = quiet(m.restore_pg, "docker", folder)
check(isinstance(r, m.Fail) and str(r) == "paperclip.dump sha256" and not any("pg_restore" in e for e in host.events[n:]),
      "a dump whose sha256 differs is never handed to pg_restore", r)
(folder / "paperclip-data.tar").write_bytes(b"tampered")
r, out = quiet(m.restore_paperclip_data, "docker", folder)
check(isinstance(r, m.Fail) and str(r) == "paperclip-data.tar sha256", "a data tar whose sha256 differs is not unpacked", r)
r, out = quiet(m.restore_paperclip_data, "docker", folder2)
check(r is None and (host.home("paperclip") / "data/uploads.bin").read_bytes() == b"podman volume data" and
      ["chown", "-R", "paperclip:paperclip", str(host.home("paperclip") / "data")] in host.calls,
      "Paperclip's data moves from its Podman volume's backup to the paperclip user's folder, owned by that user", out)

files = {a: host.home(a) / ".config/vps-apps/secrets.env" for a in ("omniroute", "openclaw", "hermes", "paperclip")}
conf = host.home("openclaw") / "data/openclaw.json"
conf.write_text('{"models": {"baseUrl": "http://127.0.0.1:20128/v1", "other": "http://127.0.0.1:9999"}}\n')
(host.home("hermes") / "data/config.yaml").write_text("model:\n  base_url: http://127.0.0.1:20128/v1\n")
for p in [*files.values(), conf]:
    p.chmod(0o600)
before = {p: p.read_text() for p in [*files.values(), conf]}
host.chowns.clear()
r, out = quiet(m.addresses, "docker")
text = {a: p.read_text() for a, p in files.items()}
check("@valkey:6379" in text["omniroute"] and "http://omniroute-llm:20128/v1" in text["openclaw"] + text["hermes"] and
      "@paperclip-db-internal:5432/paperclip" in text["paperclip"] and "127.0.0.1" not in "".join(text.values()) and
      '"baseUrl": "http://omniroute-llm:20128/v1"' in conf.read_text() and "http://127.0.0.1:9999" in conf.read_text() and
      "base_url: http://omniroute-llm:20128/v1" in (host.home("hermes") / "data/config.yaml").read_text(),
      "addresses docker writes the Docker names (paperclip-db's alias) into the secrets files and first-start configs, "
      "nothing else", text)
check(all(stat.S_IMODE(p.stat().st_mode) == 0o600 for p in before) and len(host.chowns) == 5 and not leaked(out) and
      text["hermes"] == before[files["hermes"]] and "hermes secrets" not in out,
      "it keeps each file's mode and owner, prints no value, and leaves Hermes's secrets (no OPENAI_BASE_URL) alone",
      (host.chowns, out))
r, out = quiet(m.addresses, "podman")
check(all(p.read_text() == v for p, v in before.items()), "addresses podman puts every file back as it was")
r, out = quiet(m.addresses, "podman")
check("changed none" in out, "a second run changes nothing", out)
# A DATABASE_URL an earlier version wrote with the container name moves to the alias, and back to loopback.
pc_before = files["paperclip"].read_text()
files["paperclip"].write_text(pc_before.replace("@127.0.0.1:5432/", "@paperclip-db:5432/"))
r, out = quiet(m.addresses, "docker")
moved = "@paperclip-db-internal:5432/paperclip" in files["paperclip"].read_text()
r, out = quiet(m.addresses, "docker")
check(moved and "changed none" in out, "addresses docker moves an old @paperclip-db host to the alias, once", out)
files["paperclip"].write_text(pc_before.replace("@127.0.0.1:5432/", "@paperclip-db:5432/"))
r, out = quiet(m.addresses, "podman")
check(files["paperclip"].read_text() == pc_before, "addresses podman puts an old @paperclip-db host back on loopback")

mf_sec = host.home("manifest") / ".config/vps-apps/secrets.env"
mf_sec.parent.mkdir(parents=True, exist_ok=True)
mf_valid_env = f"POSTGRES_PASSWORD={'a' * 64}\nMANIFEST_ENCRYPTION_KEY={'b' * 64}\n"
mf_sec.write_text(mf_valid_env)
host.status = [f"{n} proof: pass (stand-in)" for n in ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway", "caddy")]
r, out = quiet(m.proofs, 0)
check(r is None and "caddy" in out and "manifest-gateway" in out, "proofs passes when every app's proof, Manifest and Caddy under Docker, passed", out)
for label, status in (("missing", [x for x in host.status if not x.startswith("hermes proof")]),
                      ("failed", [x.replace("hermes proof: pass", "hermes proof: FAIL") for x in host.status]),
                      ("missing Hermes sandbox", [x for x in host.status if not x.startswith("hermes sandbox")]),
                      ("failed Hermes sandbox", [x.replace("hermes sandbox proof: pass", "hermes sandbox proof: FAIL")
                                                 for x in host.status]),
                      ("missing Manifest", [x for x in host.status if not x.startswith("manifest-gateway")]),
                      ("missing Caddy", host.status[:-1])):
    keep, host.status = host.status, status
    r, out = quiet(m.proofs, 0)
    host.status = keep
    who = ("caddy" if "Caddy" in label else "manifest-gateway" if "Manifest" in label else
           "hermes sandbox" if "sandbox" in label else "hermes")
    check(isinstance(r, m.Fail) and str(r) == f"proofs: no pass for {who}", f"proofs fails on a {label} proof", r)
m.CADDY_ENV.unlink()
host.status = host.status[:-1]
r, out = quiet(m.proofs, 0)
check(r is None, "with no private file yet, Caddy's proof is not required", out)
mf_sec.unlink()
host.status = [x for x in host.status if not x.startswith("manifest-")]
r, out = quiet(m.proofs, 0)
check(isinstance(r, m.Fail) and str(r) == "proofs: no pass for manifest-db, manifest-gateway",
      "proofs fails closed without explicit pre-bootstrap off lines from vps-apply status", r)
host.status += ["manifest-db: off (no manifest secrets.env yet)", "manifest-gateway: off (no manifest secrets.env yet)"]
r, out = quiet(m.proofs, 0)
check(r is None, "before first bootstrap (no secrets.env, empty db, and positive off lines), Manifest proofs are not required", out)
pass_status = [f"{n} proof: pass (stand-in)" for n in ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway")]
off_status = list(host.status)
for content, kind in (("", "empty"), ("POSTGRES_PASSWORD=short\nMANIFEST_ENCRYPTION_KEY=short\n", "truncated")):
    mf_sec.write_text(content)
    r_off, _ = quiet(m.proofs, 0)
    host.status = pass_status
    r_pass, _ = quiet(m.proofs, 0)
    host.status = off_status
    check(isinstance(r_off, m.Fail) and str(r_off) == "manifest secrets" and
          isinstance(r_pass, m.Fail) and str(r_pass) == "manifest secrets",
          f"{kind} Manifest secrets.env vetoes proofs with both off and passing status", (r_off, r_pass))
mf_sec.unlink()
real_pwd = m.pwd
def no_manifest_pwnam(name):
    if name == "manifest":
        raise KeyError("manifest")
    return real_pwd.getpwnam(name)
# Invalid local Manifest state must independently veto proofs EVEN WHEN status reports passing Manifest proofs.
m.pwd = types.SimpleNamespace(getpwnam=no_manifest_pwnam)
r_p_off, _ = quiet(m.proofs, 0)
host.status = pass_status
r_p_pass, _ = quiet(m.proofs, 0)
host.status = off_status
(m.WORK / "runtime").unlink()
host.events.clear()
r_c, _ = quiet(m.to_docker)
(m.WORK / "runtime").write_text("docker\n")
m.pwd = real_pwd
check(isinstance(r_p_off, m.Fail) and str(r_p_off) == "manifest secrets" and
      isinstance(r_p_pass, m.Fail) and str(r_p_pass) == "manifest secrets" and
      isinstance(r_c, m.Fail) and str(r_c) == "manifest secrets" and not any("stop" in e for e in host.events),
      "missing manifest Unix account vetoes proofs (even with passing status) and fails closed pre-stop in to_docker()",
      (r_p_off, r_p_pass, r_c))
# Symlinked parent directory (.config) fails closed in proofs (even with passing status) and pre-stop to_docker().
sym_target = t / "sym-manifest-cfg"
(sym_target / "vps-apps").mkdir(parents=True)
(sym_target / "vps-apps/secrets.env").write_text(mf_valid_env)
import shutil as sh
sh.rmtree(host.home("manifest") / ".config")
(host.home("manifest") / ".config").symlink_to(sym_target, target_is_directory=True)
r_sp_off, _ = quiet(m.proofs, 0)
host.status = pass_status
r_sp_pass, _ = quiet(m.proofs, 0)
host.status = off_status
(m.WORK / "runtime").unlink()
host.events.clear()
r_sc, _ = quiet(m.to_docker)
(m.WORK / "runtime").write_text("docker\n")
(host.home("manifest") / ".config").unlink()
(host.home("manifest") / ".config/vps-apps").mkdir(parents=True)
check(isinstance(r_sp_off, m.Fail) and str(r_sp_off) == "manifest secrets" and
      isinstance(r_sp_pass, m.Fail) and str(r_sp_pass) == "manifest secrets" and
      isinstance(r_sc, m.Fail) and str(r_sc) == "manifest secrets" and not any("stop" in e for e in host.events),
      "symlinked parent directory (.config) vetoes proofs (even with passing status) and fails closed pre-stop in to_docker()",
      (r_sp_off, r_sp_pass, r_sc))
# Symlinked vps-apps directory AND symlinked secrets.env file both veto proofs (even with passing status) and pre-stop to_docker().
sym_va_target = t / "sym-manifest-vps-apps"
sym_va_target.mkdir()
(sym_va_target / "secrets.env").write_text(mf_valid_env)
sh.rmtree(host.home("manifest") / ".config/vps-apps")
(host.home("manifest") / ".config/vps-apps").symlink_to(sym_va_target, target_is_directory=True)
host.status = pass_status
r_va_p, _ = quiet(m.proofs, 0)
host.status = off_status
(m.WORK / "runtime").unlink()
host.events.clear()
r_va_c, _ = quiet(m.to_docker)
(m.WORK / "runtime").write_text("docker\n")
(host.home("manifest") / ".config/vps-apps").unlink()
(host.home("manifest") / ".config/vps-apps").mkdir(parents=True)
check(isinstance(r_va_p, m.Fail) and str(r_va_p) == "manifest secrets" and
      isinstance(r_va_c, m.Fail) and str(r_va_c) == "manifest secrets" and not any("stop" in e for e in host.events),
      "symlinked vps-apps directory vetoes proofs (even with passing status) and fails closed pre-stop in to_docker()",
      (r_va_p, r_va_c))
sym_sec_file = t / "sym-manifest-secrets.env"
sym_sec_file.write_text(mf_valid_env)
mf_sec.symlink_to(sym_sec_file)
host.status = pass_status
r_sf_p, _ = quiet(m.proofs, 0)
host.status = off_status
(m.WORK / "runtime").unlink()
host.events.clear()
r_sf_c, _ = quiet(m.to_docker)
(m.WORK / "runtime").write_text("docker\n")
mf_sec.unlink()
check(isinstance(r_sf_p, m.Fail) and str(r_sf_p) == "manifest secrets" and
      isinstance(r_sf_c, m.Fail) and str(r_sf_c) == "manifest secrets" and not any("stop" in e for e in host.events),
      "symlinked secrets.env file vetoes proofs (even with passing status) and fails closed pre-stop in to_docker()",
      (r_sf_p, r_sf_c))
# Symlinked db/ directory WITH valid 64-hex secrets.env must still veto proofs (even with passing status) and pre-stop to_docker().
sym_db_target = t / "sym-manifest-db"
sym_db_target.mkdir()
mf_sec.write_text(mf_valid_env)
(host.home("manifest") / "db").symlink_to(sym_db_target, target_is_directory=True)
host.status = pass_status
r_db_sym_p, _ = quiet(m.proofs, 0)
host.status = off_status
(m.WORK / "runtime").unlink()
host.events.clear()
r_db_sym_c, _ = quiet(m.to_docker)
(m.WORK / "runtime").write_text("docker\n")
(host.home("manifest") / "db").unlink()
mf_sec.unlink()
check(isinstance(r_db_sym_p, m.Fail) and str(r_db_sym_p) == "manifest secrets" and
      isinstance(r_db_sym_c, m.Fail) and str(r_db_sym_c) == "manifest secrets" and not any("stop" in e for e in host.events),
      "symlinked db/ directory with valid secrets.env vetoes proofs (even with passing status) and fails closed pre-stop in to_docker()",
      (r_db_sym_p, r_db_sym_c))
mf_db_marker = host.home("manifest") / "db" / "PG_VERSION"
mf_db_marker.parent.mkdir(parents=True, exist_ok=True)
mf_db_marker.write_text("16\n")
host.status = pass_status
r, out = quiet(m.proofs, 0)
host.status = off_status
check(isinstance(r, m.Fail) and str(r) == "manifest secrets",
      "missing Manifest secrets.env after DB initialization vetoes proofs even with passing status", r)
mf_db_marker.unlink()
os.chmod(mf_db_marker.parent, 0o000)
try:
    if os.geteuid() != 0:
        host.status = pass_status
        r, out = quiet(m.proofs, 0)
        host.status = off_status
        check(isinstance(r, m.Fail) and str(r) == "manifest secrets",
              "unreadable Manifest db/ directory vetoes proofs even with passing status", r)
finally:
    os.chmod(mf_db_marker.parent, 0o700)

# A cutover whose final RDB fails its sha256 check: dump.rdb is not replaced and no Valkey (or anything else) starts.
(m.WORK / "runtime").unlink()
real_backup = m.backup
def tampered(trigger):
    out = real_backup(trigger)
    (out / "valkey.rdb").write_bytes(b"tampered")
    return out
m.backup = tampered
host.events.clear()
r, out = quiet(m.to_docker)
check(isinstance(r, m.Fail) and str(r) == "valkey.rdb sha256" and m.runtime() == "podman" and
      (m.VALKEY_DATA / "dump.rdb").read_bytes() != b"tampered" and not (m.VALKEY_DATA / "dump.rdb.restore").exists() and
      not any(" up " in e or "enable --now valkey" in e or "start" in e.split() for e in host.events) and
      not leaked(out), "a cutover whose final RDB fails its sha256 check starts no Valkey and no app", host.events[-6:])
m.backup = real_backup
host.calls.clear()
r, out = quiet(m.to_docker)
owner = ["chown", "-R", "hermes:hermes", str(host.home("hermes") / "data")]
up_call = next((c for c in host.calls if c[:6] == [*m.COMPOSE, "up", "-d"] and "--wait" not in c), None)
check(r is None and m.runtime() == "docker" and owner in host.calls and up_call is not None and
      host.calls.index(owner) < host.calls.index(up_call) and
      up_call == [*m.COMPOSE, "up", "-d", "valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "paperclip-db", "paperclip"],
      "the cutover hands Hermes's data folder to the hermes user before the project starts and skips Manifest without secrets",
      (r, up_call, host.calls[-12:]))
(m.WORK / "runtime").unlink()
mf_sec.write_text("POSTGRES_PASSWORD=short\nMANIFEST_ENCRYPTION_KEY=short\n")
host.events.clear()
host.calls.clear()
r, out = quiet(m.to_docker)
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("stop" in e for e in host.events),
      "cutover fails closed BEFORE stopping writers or switching runtime when Manifest secrets.env has truncated keys",
      (r, m.runtime(), host.events))
mf_sec.unlink()
mf_db_marker.write_text("16\n")
host.events.clear()
r, out = quiet(m.to_docker)
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("stop" in e for e in host.events),
      "cutover fails closed BEFORE stopping writers when Manifest secrets.env is missing after DB init",
      (r, m.runtime(), host.events))
mf_db_marker.unlink()
os.chmod(mf_db_marker.parent, 0o000)
try:
    if os.geteuid() != 0:
        host.events.clear()
        r, out = quiet(m.to_docker)
        check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
              not any("stop" in e for e in host.events),
              "cutover fails closed BEFORE stopping writers when Manifest db/ is unreadable",
              (r, m.runtime(), host.events))
finally:
    os.chmod(mf_db_marker.parent, 0o700)
host.docker_active = True
host.docker_containers.add("manifest-db")
host.events.clear()
r, out = quiet(m.to_docker)
host.docker_containers.clear()
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("stop" in e for e in host.events),
      "cutover fails closed BEFORE stopping writers when Docker is active and a Manifest container exists without secrets",
      (r, m.runtime(), host.events))
host.docker_inspect_error = True
host.events.clear()
r, out = quiet(m.to_docker)
host.docker_inspect_error = False
host.docker_active = False
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("stop" in e for e in host.events),
      "cutover fails closed BEFORE stopping writers when Docker is active and docker inspect fails",
      (r, m.runtime(), host.events))
host.docker_containers.add("manifest-gateway")
host.events.clear()
r, out = quiet(m.to_docker)
host.docker_containers.clear()
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("up -d" in e for e in host.events),
      "cutover fails closed after starting Docker (before runtime flip or compose up) when a pre-existing Manifest container is discovered",
      (r, m.runtime(), host.events[-6:]))
host.docker_inspect_error = True
host.events.clear()
r, out = quiet(m.to_docker)
host.docker_inspect_error = False
check(isinstance(r, m.Fail) and str(r) == "manifest secrets" and m.runtime() == "podman" and
      not any("up -d" in e for e in host.events),
      "cutover fails closed after starting Docker (before runtime flip or compose up) when docker inspect fails",
      (r, m.runtime(), host.events[-6:]))
mf_sec.write_text(mf_valid_env)
host.status = [f"{n} proof: pass (stand-in)" for n in ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway")]
host.calls.clear()
r, out = quiet(m.to_docker)
up_full = next((c for c in host.calls if c == [*m.COMPOSE, "up", "-d"]), None)
check(r is None and m.runtime() == "docker" and up_full == [*m.COMPOSE, "up", "-d"],
      "the cutover starts the full Compose project (including Manifest) once valid 64-hex Manifest secrets exist",
      (r, up_full, host.calls[-12:]))
(m.WORK / "runtime").write_text("docker\n")

host.euid = 1000
r, out = quiet(m.main, ["backup"])
check(r == 2 and "run it as root" in out, "vps-backup refuses to run as any user but root", out)
host.euid = 0
r, out = quiet(m.main, ["switch", "docker"])
check(r == 0 and "docker already runs; nothing to do" in out, "a switch to the runtime that runs changes nothing", out)
r, out = quiet(m.main, ["restore"])
check(r == 2 and "usage:" in out, "an unknown action prints the usage", out)

defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
docker = yaml.safe_load((role / "tasks/docker.yml").read_text())
cmds = [x.get("ansible.builtin.command") for x in docker]
check(defaults["vps_app_host_runtime"] == "docker",
      "the role's runtime is docker by default since the owner's GO-VPS (spec 0023), behind the backup guard below")
check(cmds[0] == "{{ vps_app_host_backup_path }} backup" and docker[0].get("when") == "vps_app_host_runtime_now == 'podman'" and
      not {"failed_when", "ignore_errors", "check_mode"} & docker[0].keys() and
      cmds.index("{{ vps_app_host_backup_path }} switch docker") > 0 and
      cmds[-1] == "{{ vps_app_host_backup_path }} proofs",
      "the cutover first takes a full backup itself and stops if it fails, and the apply ends on every proof", cmds)
names = [x.get("name") for x in docker]
find, hand, up, again, prove = (names.index(n) for n in (
    "Look for a file in Hermes's data folder the hermes user does not own", "Hand Hermes's data folder to the hermes user",
    "Bring the project up", "Make Hermes's container again after its data folder changed owner",
    "Every container runs and every proof passes"))
check(find < hand < up < again < prove and docker[find].get("changed_when") is False and
      docker[hand].get("when") == docker[again].get("when") == "vps_app_host_hermes_foreign.stdout | default('') | length > 0" and
      cmds[hand] == {"argv": [
          "find", "/home/hermes/data", "(", "-path", "/home/hermes/data/hooks", "-o",
          "-path", "/home/hermes/data/workspace/bin/worktree-pr.sh", ")", "-prune", "-o",
          "(", "!", "-user", "hermes", "-o", "!", "-group", "hermes", ")",
          "-exec", "chown", "-h", "hermes:hermes", "{}", "+",
      ]} and
      cmds[again].endswith("up -d --no-deps --force-recreate hermes"),
      "a Docker host whose Hermes data has a file the hermes user does not own hands it over before the project comes up, "
      "and only then makes Hermes's container again, before the proofs", names)
check("{{ vps_app_host_backup_path }} check-recent" not in cmds,
      "no apply waits on an owner-run backup (the switch's own check-recent finds the role's)", cmds)
# Execute the real Ansible Manifest gate snippet from tasks/docker.yml across every bootstrap and fail-closed case.
import subprocess as sp
gate_task = next(x for x in docker if x.get("name") == "Validate Manifest secrets or positive pre-bootstrap state")
gate_code = gate_task["ansible.builtin.command"]["argv"][3]
gt = t / "ansible-gate"
gbin = gt / "bin"
gbin.mkdir(parents=True)
gmode = gt / "docker.mode"
gshim = gbin / "docker"
gshim.write_text(f"""#!/usr/bin/env python3
import pathlib, sys
mode = pathlib.Path({str(gmode)!r}).read_text().strip()
if mode == "absent":
    sys.stderr.write("Error: No such object: " + sys.argv[-1] + "\\n"); sys.exit(1)
if mode == "exists":
    sys.stdout.write("true\\n"); sys.exit(0)
sys.stderr.write("Cannot connect to the Docker daemon\\n"); sys.exit(1)
""")
gshim.chmod(0o755)
ghome = gt / "manifest"
(ghome / ".config/vps-apps").mkdir(parents=True)
(ghome / "db").mkdir(parents=True)
def run_gate(mode):
    gmode.write_text(mode)
    env = {**os.environ, "PATH": f"{gbin}:{os.environ.get('PATH', '')}"}
    return sp.run([sys.executable, "-I", "-c", gate_code, str(ghome)], capture_output=True, text=True, env=env)
r_boot = run_gate("absent")
check(r_boot.returncode == 0 and r_boot.stdout.strip() == "bootstrap",
      "Ansible Manifest gate returns bootstrap on absent secrets.env, empty db/, and absent containers", (r_boot.returncode, r_boot.stdout, r_boot.stderr))
r_cexist = run_gate("exists")
r_cderr = run_gate("daemon_err")
check(r_cexist.returncode != 0 and r_cderr.returncode != 0,
      "Ansible Manifest gate fails closed when containers exist or docker inspect fails without secrets.env",
      (r_cexist.returncode, r_cderr.returncode))
(ghome / "db/PG_VERSION").write_text("16\n")
r_dbinit = run_gate("absent")
(ghome / "db/PG_VERSION").unlink()
check(r_dbinit.returncode != 0, "Ansible Manifest gate fails closed when db/ is initialized without secrets.env", r_dbinit.returncode)
os.chmod(ghome / "db", 0o000)
try:
    if os.geteuid() != 0:
        r_unr = run_gate("absent")
        check(r_unr.returncode != 0, "Ansible Manifest gate fails closed when db/ is unreadable", r_unr.returncode)
finally:
    os.chmod(ghome / "db", 0o700)
for content, kind in (("", "empty"), ("POSTGRES_PASSWORD=short\nMANIFEST_ENCRYPTION_KEY=short\n", "truncated")):
    (ghome / ".config/vps-apps/secrets.env").write_text(content)
    r_bad = run_gate("absent")
    check(r_bad.returncode != 0, f"Ansible Manifest gate fails closed on {kind} secrets.env", r_bad.returncode)
(ghome / ".config/vps-apps/secrets.env").write_text(mf_valid_env)
r_ready = run_gate("exists")
check(r_ready.returncode == 0 and r_ready.stdout.strip() == "ready",
      "Ansible Manifest gate returns ready only when both 64-hex durable keys are valid", (r_ready.returncode, r_ready.stdout))
# Symlinked db/ directory with valid 64-hex secrets.env must still be rejected before returning ready.
sym_gdb = gt / "sym-db"
sym_gdb.mkdir()
sh.rmtree(ghome / "db")
(ghome / "db").symlink_to(sym_gdb, target_is_directory=True)
r_db_sym = run_gate("exists")
(ghome / "db").unlink()
(ghome / "db").mkdir()
check(r_db_sym.returncode != 0,
      "Ansible Manifest gate rejects symlinked db/ directory even when secrets.env has valid 64-hex keys", r_db_sym.returncode)
sym_gt = gt / "sym-cfg"
(sym_gt / "vps-apps").mkdir(parents=True)
(sym_gt / "vps-apps/secrets.env").write_text(mf_valid_env)
sh.rmtree(ghome / ".config")
(ghome / ".config").symlink_to(sym_gt, target_is_directory=True)
r_sym = run_gate("absent")
check(r_sym.returncode != 0, "Ansible Manifest gate rejects symlinked parent directory (.config)", r_sym.returncode)
(ghome / ".config").unlink()
(ghome / ".config").mkdir()
sym_gva = gt / "sym-vps-apps"
sym_gva.mkdir()
(sym_gva / "secrets.env").write_text(mf_valid_env)
(ghome / ".config/vps-apps").symlink_to(sym_gva, target_is_directory=True)
r_sym_va = run_gate("exists")
(ghome / ".config/vps-apps").unlink()
(ghome / ".config/vps-apps").mkdir()
check(r_sym_va.returncode != 0, "Ansible Manifest gate rejects symlinked vps-apps directory", r_sym_va.returncode)
sym_gsec = gt / "sym-secrets.env"
sym_gsec.write_text(mf_valid_env)
(ghome / ".config/vps-apps/secrets.env").symlink_to(sym_gsec)
r_sym_sec = run_gate("exists")
(ghome / ".config/vps-apps/secrets.env").unlink()
check(r_sym_sec.returncode != 0, "Ansible Manifest gate rejects symlinked secrets.env file", r_sym_sec.returncode)
valkey.close()
sys.exit(fail)
P
