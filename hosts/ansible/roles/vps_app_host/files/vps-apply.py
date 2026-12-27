#!/usr/bin/python3 -I
"""vps-apply: the VPS apps host applies its own reviewed setup and makes its own secrets (D-0046).

Installed by the vps_app_host role as /usr/local/sbin/vps-apply, root-owned. User `deploy` may run it
through sudo with these first arguments only (/etc/sudoers.d/vps-apply):

  vps-apply host <commit>     check out <commit> of central-hub, which must be on main, and run
                              hosts/ansible/playbooks/vps-app-host.yml on this host, locally
  vps-apply secrets           make each host secret that does not exist yet (S5), Paperclip's (D-0046 rules 14 to 21),
                              and once OmniRoute runs, one OmniRoute API key each for OpenClaw and Hermes Agent
  vps-apply secrets rotate    make every host secret again, but the passwords an app stored at first start
  vps-apply status            what is applied, which secrets exist (never a value), each app's service
                              state, and OmniRoute's, OpenClaw's, Hermes Agent's and Paperclip's proofs when they
                              run (under Docker also Caddy's)
  vps-apply vitals            read-only memory, root disk usage, and load summary (free -m, df -h /, uptime)

The apps run in rootless Podman until vps-backup's cutover writes `docker` into /var/lib/vps-apply/runtime, and in
the Docker Compose project /opt/vps-apps after it (docs/specs/0011-vps-docker-compose-caddy.md). Each runtime
gives the apps other addresses for each other, and vps-apply writes the ones of the runtime that runs.

`secrets` refuses unless SUDO_USER is `deploy`. That guards against running it by mistake; it is not a
boundary, because a root session can set SUDO_USER itself. What keeps secrets from agent sessions is the
step order: `secrets` runs at S5, only after S4 has removed root from every agent login (D-0046 rule 4).
What it prints holds no secret: commits, file names, counts and pass or fail. Full logs stay in
/var/lib/vps-apply/logs/, root only.
"""
import fcntl
import grp
import http.cookiejar
import json
import os
import pwd
import re
import secrets
import select
import socket
import ssl
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

WORK = Path("/var/lib/vps-apply")
REPO = WORK / "central-hub"
LOGS = WORK / "logs"
SUMMARY = LOGS / "summary.jsonl"
REPO_URL = "https://github.com/jonhill90/central-hub.git"
PLAYBOOK = "playbooks/vps-app-host.yml"
DEPLOY_USER = "deploy"
VPS_BACKUP = "/usr/local/sbin/vps-backup"
MOBILE_KEY_STDIN_TIMEOUT = 5.0
VALKEY_SECRET = Path("/etc/valkey/vps-secret.conf")
VALKEY_PORT = 6379
OMNIROUTE_USER = "omniroute"
OMNIROUTE_SECRETS = "secrets.env"   # under ~omniroute/.config/vps-apps/
# The names OmniRoute 3.8.53 reads. REDIS_URL carries Valkey's password; the others are made here.
OMNIROUTE_NAMES = ("JWT_SECRET", "API_KEY_SECRET", "STORAGE_ENCRYPTION_KEY", "INITIAL_PASSWORD",
                   "OMNIROUTE_WS_BRIDGE_SECRET", "REDIS_URL")
# An older secrets.env's name whose value is kept under the new name (without `rotate`).
OMNIROUTE_LEGACY = {"OMNIROUTE_WS_BRIDGE_SECRET": "VPS_OMNIROUTE_WS_BRIDGE_SECRET"}
OMNIROUTE_URL = "http://127.0.0.1:20128"
# Seconds to wait for OmniRoute's health after this run restarted it, before minting keys.
OMNIROUTE_WAIT = 60
# The address OpenClaw and Hermes use for OmniRoute: inside their containers, pasta's -T,20128 forwards
# loopback 20128 to the host's, so it is the same URL as on the host.
APP_OMNIROUTE_V1 = "http://127.0.0.1:20128/v1"
OPENCLAW_URL = "http://127.0.0.1:18789"
# Each agent app's secrets file names. The first is its own OmniRoute API key, minted on this host. Hermes has no
# OPENAI_BASE_URL: set in its environment, it hung Hermes's context compaction. Its OmniRoute route stays
# model.base_url in config.yaml, and make_app_secrets removes a stale OPENAI_BASE_URL line from Hermes's secrets.env
# (runbook hermes-orchestration-and-sandboxes.md).
APP_NAMES = {"openclaw": ("OMNIROUTE_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENCLAW_GATEWAY_TOKEN"),
             "hermes": ("OPENAI_API_KEY", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD", "HERMES_DASHBOARD_BASIC_AUTH_SECRET")}
# Names an app's secrets file must not hold; make_app_secrets removes them on its next run.
APP_DROPPED = {"hermes": ("OPENAI_BASE_URL", "QDRANT_API_KEY", "QDRANT__SERVICE__API_KEY")}
# First-start config, written only when the file does not exist. No secret is in either: OpenClaw reads
# its gateway token from OPENCLAW_GATEWAY_TOKEN when gateway.auth.token is unset and substitutes
# ${OMNIROUTE_API_KEY} from its environment; Hermes reads the key named by model.key_env. Tools stay off
# until D-0046 rule 9's sandbox proof.
OPENCLAW_CONFIG = {
    "gateway": {"mode": "local", "bind": "lan", "auth": {"mode": "token"},
                "controlUi": {"allowedOrigins": ["http://localhost:18789", "http://127.0.0.1:18789"]}},
    "models": {"mode": "merge", "providers": {"omniroute": {
        "baseUrl": APP_OMNIROUTE_V1, "apiKey": "${OMNIROUTE_API_KEY}", "api": "openai-completions",
        "models": [{"id": "auto", "name": "OmniRoute Auto"}]}}},
    "agents": {"defaults": {"sandbox": {"mode": "off"}}},
    "tools": {"deny": ["*"], "elevated": {"enabled": False}},
}
HERMES_CONFIG = f"""\
# Written once by vps-apply (D-0046); edits here are kept. The key comes from OPENAI_API_KEY in secrets.env.
model:
  provider: custom
  base_url: {APP_OMNIROUTE_V1}
  default: auto
  key_env: OPENAI_API_KEY
agent:
  # Off until their own sandbox proof (D-0046 rules 1 and 9).
  disabled_toolsets: [browser, terminal, code_execution, computer_use]
webapp:
  enabled: true
  host: 0.0.0.0
  port: 9119
"""
APP_CONFIGS = {"openclaw": ("openclaw.json", json.dumps(OPENCLAW_CONFIG, indent=2) + "\n"),
               "hermes": ("config.yaml", HERMES_CONFIG)}
PAPERCLIP_USER = "paperclip"
# Paperclip's secrets file names (D-0046 rule 20). POSTGRES_PASSWORD is its database's; DATABASE_URL carries it.
PAPERCLIP_NAMES = ("POSTGRES_PASSWORD", "DATABASE_URL", "BETTER_AUTH_SECRET", "PAPERCLIP_AGENT_JWT_SECRET")
PAPERCLIP_DB_PORT = 5432
PAPERCLIP_URL = "http://127.0.0.1:3100"
# Seconds to wait for Paperclip's health after this run restarted it: its first start ran its migrations and answered
# after 23 s on 2026-11-30 (D-0046 rule 17).
PAPERCLIP_WAIT = 120
MANIFEST_USER = "manifest"
# Manifest's secrets file names (D-0046). POSTGRES_PASSWORD and MANIFEST_ENCRYPTION_KEY are kept across rotations.
MANIFEST_NAMES = ("POSTGRES_PASSWORD", "DATABASE_URL", "BETTER_AUTH_SECRET", "MANIFEST_ENCRYPTION_KEY")
MANIFEST_HEX_KEY = re.compile(r"^[0-9a-f]{64}$")
MANIFEST_DB_PORT = 5432
MANIFEST_URL = "http://127.0.0.1:2099"
MANIFEST_WAIT = 60
APPS = ("omniroute", "openclaw", "hermes", "paperclip")
# Each app user's units in start order, where it runs more than the one named after it.
APP_UNITS = {"paperclip": ("paperclip-db", "paperclip")}
# The only words a failed `secrets` run records or prints about the agent apps: fixed labels, never a value.
APP_FAIL_LABELS = ("openclaw key", "hermes key", "openclaw restart", "hermes restart", "paperclip restart",
                   "paperclip health", "manifest secrets", "manifest-gateway restart", "manifest-gateway health",
                   "hermes-qdrant secrets", "hermes-qdrant restart", "hermes-qdrant health", "hermes-qdrant collection")
# Qdrant's own API key: a dedicated 0600 file attached only to hermes-qdrant, never to the hermes container env.
HERMES_QDRANT_SECRET_NAME = "qdrant.env"
HERMES_QDRANT_NAMES = ("QDRANT__SERVICE__API_KEY",)
HERMES_QDRANT_HEX_KEY = re.compile(r"^[0-9a-f]{64}$")
HERMES_QDRANT_WAIT = 30
# Runs inside hermes-qdrant with the key on stdin only (never argv or env): prints "<unauth> <authed>" HTTP codes.
HERMES_QDRANT_PROBE_SCRIPT = r"""
read -r key
probe() {
  local hdr="$1" line code
  exec 3<>/dev/tcp/127.0.0.1/6333 || { echo 000; return; }
  printf 'GET /collections HTTP/1.0\r\nHost: localhost\r\n' >&3
  [ -z "$hdr" ] || printf '%s\r\n' "$hdr" >&3
  printf '\r\n' >&3
  IFS= read -r line <&3 || line=""
  exec 3<&- 3>&-
  code=$(printf '%s' "$line" | awk '{print $2}')
  case "$code" in [0-9][0-9][0-9]) printf '%s\n' "$code";; *) echo 000;; esac
}
printf '%s %s\n' "$(probe "")" "$(probe "api-key: $key")"
"""
# The memory facade's shared collection (compose.yaml MEMORY_FACADE_COLLECTIONS), sized for Mem0's bge-m3 embeddings.
HERMES_SHARED_COLLECTION = "shared_cross_harness"
HERMES_SHARED_COLLECTION_BODY = '{"vectors": {"size": 1024, "distance": "Cosine"}}'
# Runs inside hermes-qdrant like the probe above, key on stdin only: $1 the collection's name, $2 its JSON body. Prints
# `present`, `created` or `failed <GET code> <PUT code>`; a PUT that lost a race to another run reads back as present.
HERMES_QDRANT_COLLECTION_SCRIPT = r"""
read -r key
req() {
  local line=""
  exec 3<>/dev/tcp/127.0.0.1/6333 || { echo 000; return; }
  printf '%s /collections/%s HTTP/1.0\r\nHost: localhost\r\napi-key: %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\n\r\n%s' \
    "$1" "$2" "$key" "${#3}" "$3" >&3
  IFS= read -r line <&3 || line=""
  exec 3<&- 3>&-
  line=${line#* }
  case "${line%% *}" in [0-9][0-9][0-9]) echo "${line%% *}";; *) echo 000;; esac
}
got=$(req GET "$1" "")
case "$got" in
  200) echo present ;;
  404) put=$(req PUT "$1" "$2")
       if [ "$put" = 200 ]; then echo created
       elif [ "$(req GET "$1" "")" = 200 ]; then echo present
       else echo "failed $got $put"; fi ;;
  *) echo "failed $got -" ;;
esac
"""
# Docker mode (the spec): the Compose project, its containers in start order, and Caddy's private file.
COMPOSE = ["docker", "compose", "--project-directory", "/opt/vps-apps"]
COMPOSE_ENV = Path("/opt/vps-apps/.env")
CONTAINERS = ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "paperclip-db", "paperclip",
              "manifest-db", "manifest-gateway", "caddy")
CADDY_ENV = Path("/etc/vps-apps/caddy.env")
# Opt-in SOPS + age at-rest -> RAM-only tmpfs secrets (D-0038 rule 10, D-0046 rules 4 and 7).
SOPS_CONFIG = Path("/etc/vps-apps/sops-secrets.json")
SOPS_DIR = Path("/etc/vps-apps/secrets")
SOPS_AGE_KEY = Path("/etc/vps-apps/age-key.txt")
SOPS_TMPFS_DIR = Path("/run/vps-apps/secrets")
SOPS_TMPFS_SIZE = "16M"
SOPS_BIN = Path("/usr/local/libexec/vps-apps/sops")
AGE_KEYGEN_BIN = Path("/usr/local/libexec/vps-apps/age-keygen")
AGE_RECIPIENT_RE = re.compile(r"^age1[0-9a-z]{58}$")
# target -> (encrypted file in SOPS_DIR, decrypted file in SOPS_TMPFS_DIR, sops input_type, sops encrypted type,
#            runtime owner, runtime group, runtime mode)
SOPS_TARGETS = {
    "valkey": ("valkey.sops.json", "valkey.conf", "binary", "json", "root", "valkey", 0o640),
    "omniroute": ("omniroute.sops.env", "omniroute.env", "dotenv", "dotenv", "root", "root", 0o600),
    "openclaw": ("openclaw.sops.env", "openclaw.env", "dotenv", "dotenv", "root", "root", 0o600),
    "hermes": ("hermes.sops.env", "hermes.env", "dotenv", "dotenv", "root", "root", 0o600),
    "hermes-qdrant": ("hermes-qdrant.sops.env", "hermes-qdrant.env", "dotenv", "dotenv", "root", "root", 0o600),
    "paperclip": ("paperclip.sops.env", "paperclip.env", "dotenv", "dotenv", "root", "root", 0o600),
    "manifest": ("manifest.sops.env", "manifest.env", "dotenv", "dotenv", "root", "root", 0o600),
    "caddy": ("caddy.sops.env", "caddy.env", "dotenv", "dotenv", "root", "root", 0o600),
}
# Hermes Agent v0.23.1 writes its gateway's state here, in its data folder (gateway/status.py, gateway_state.json).
HERMES_STATE = "data/gateway_state.json"
# Each Hermes profile (the default one in data/, each named one in data/profiles/<name>/) needs its own bubblewrap
# terminal backend: a profile does not inherit terminal.backend from the default (runbook
# hermes-orchestration-and-sandboxes.md, step 1). The role's "Hold every Hermes profile in the bubblewrap sandbox" task
# writes it; this proof reads it back.
HERMES_DATA = "data"
# The role's vps_app_host_hermes_sandbox_cwd default; the proof wants each profile's terminal.cwd to be exactly this.
HERMES_SANDBOX_CWD = "/var/tmp/hermes-sandbox-work"
HERMES_RO_VERIFY_BIN = Path("/usr/local/sbin/hermes-verify-ro-mounts")
HERMES_SANDBOX_WORKSPACE_PROFILES = frozenset({"builder"})
HERMES_SANDBOX_NETWORK_PROFILES = frozenset({"ops", "researcher"})
USAGE = "usage: vps-apply host <40-hex commit> | secrets [rotate|decrypt|migrate|export-legacy|wipe-tmpfs] | status | vitals"


def die(msg, code=1):
    print(f"vps-apply: {msg}", file=sys.stderr)
    sys.exit(code)


def record(action, commit, result):
    LOGS.mkdir(mode=0o700, parents=True, exist_ok=True)
    line = {"time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "action": action,
            "commit": commit, "result": result}
    with SUMMARY.open("a") as f:
        f.write(json.dumps(line) + "\n")


def runtime():
    """`docker` once vps-backup's cutover has run, `podman` before it and after a rollback."""
    path = WORK / "runtime"
    return "docker" if path.is_file() and path.read_text().strip() == "docker" else "podman"


# Under Docker, the alias compose.yaml gives a peer on the internal network it shares with its client, for a peer
# that also shares the vps-loop bridge with it: there its container name can resolve to its vps-loop address, where
# the traffic is dropped (enable_icc false).
DOCKER_PEER = {"paperclip-db": "paperclip-db-internal", "omniroute": "omniroute-llm"}


def peer(name):
    """The address an app uses for another: Podman's pasta forwards loopback ports, Docker's networks use names."""
    return DOCKER_PEER.get(name, name) if runtime() == "docker" else "127.0.0.1"


def app_omniroute_v1():
    return APP_OMNIROUTE_V1.replace("127.0.0.1", peer("omniroute"))


def git(*args, log):
    return subprocess.run(["git", "-C", str(REPO), *args], check=True, stdout=log, stderr=log)


# What a failed run may print from its log: the last task's title, only if it is a static `name:` in the checked-out
# repo's hosts/ansible, and vps-backup's failure label, only if it is one of the fixed labels below. Anything else in
# the log, a spoofed TASK line or FAIL line included, is never printed.
# Ansible pads its banner with at least three stars (more on a short title).
TASK_LINE = re.compile(r"^TASK \[([^\]\n]+)\] \*{3,}$", re.M)
TASK_NAME = re.compile(r"""^\s*(?:-\s+)?name:[ \t]*(?:"([^"\n]+)"|'([^'\n]+)'|([^"'\s#][^#\n]*?))[ \t]*$""", re.M)
BACKUP_FAIL = re.compile(r"vps-backup: FAIL: ([^\"\\\n]+)")
# Every label vps-backup.py's Fail carries (its `run()` labels and its own raises); keep in step with it.
BACKUP_WRITERS = ("paperclip", "openclaw", "hermes", "omniroute")
BACKUP_PROOFS = ("valkey", "omniroute", "openclaw", "hermes-qdrant", "hermes", "hermes sandbox", "paperclip-db",
                 "paperclip", "manifest-db", "manifest-gateway", "caddy")
BACKUP_FAIL_LABELS = frozenset({
    "valkey auth", "valkey lastsave", "valkey bgsave", "valkey info", "valkey password", "valkey bgsave not finished",
    "row counts", "row counts differ", "podman volume", "pg_dump", "pg_restore --list", "pg_restore", "pg_isready",
    "paperclip-db not ready", "paperclip data", "paperclip data owner", "hermes data owner", "hermes qdrant",
    "hermes ro-mounts (container stopped)", "hermes ro-mounts CONTAINMENT FAILED", "secrets", "manifest secrets", "status", "compose", "guard",
    "backup busy", "backup space", "backup folder", "hermes sqlite", "hermes drill", "hermes-data.tar.gz sha256",
    "valkey stop", "valkey start", "docker start", "docker stop",
    "no owner-run backup that passed in the last six hours; run `vps-backup backup` first",
    *(f"{a} data" for a in BACKUP_WRITERS),
    *(f"{n} sha256" for n in ("paperclip.dump", "paperclip-data.tar", "valkey.rdb", "hermes-data.tar.gz")),
    *(f"{a} {verb}" for a in BACKUP_WRITERS for verb in ("stop", "start", "daemon-reload")),
})


def repo_task_names(root):
    """Every static `name:` value in the YAML under `root`, and its role folders' names."""
    names, roles = set(), set()
    for path in [*root.rglob("*.yml"), *root.rglob("*.yaml")]:
        try:
            found = ("".join(n).strip() for n in TASK_NAME.findall(path.read_text(errors="replace")))
            names.update(n for n in found if n and "{{" not in n and "{%" not in n)
        except OSError:
            continue
    if (root / "roles").is_dir():
        roles = {p.name for p in (root / "roles").iterdir() if p.is_dir()}
    return names, roles


def allowed_task(title, names, roles):
    """`title` as Ansible prints it, `<role> : <name>` or `<name>`, if every part is the repo's own text."""
    role, sep, name = title.partition(" : ")
    return title in names or (sep and role in roles and name in names)


def backup_label(label):
    """`label` if it is one of vps-backup's fixed failure labels (its proofs one built from fixed names), else None."""
    if label in BACKUP_FAIL_LABELS:
        return label
    head = "proofs: no pass for "
    if label.startswith(head) and (missing := label[len(head):].split(", ")) and set(missing) <= set(BACKUP_PROOFS):
        return head + ", ".join(missing)
    return None


def failed_at(raw):
    """`; at TASK [<title>]` and `; vps-backup: FAIL: <label>` from a failed run's log, or "". Each is printed only
    when it is the repo's own task name or a fixed vps-backup label: the log may hold command output, never printed."""
    try:
        text = raw.read_text(errors="replace")
    except OSError:
        return ""
    out = ""
    tasks = TASK_LINE.findall(text)
    if tasks:
        names, roles = repo_task_names(REPO / "hosts/ansible")
        if allowed_task(tasks[-1], names, roles):
            out += f"; at TASK [{tasks[-1]}]"
    fails = [x for x in (backup_label(f.strip()) for f in BACKUP_FAIL.findall(text)) if x]
    return out + (f"; vps-backup: FAIL: {fails[-1]}" if fails else "")


def host(commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        die("host needs a full 40-hex commit of central-hub main", 2)
    LOGS.mkdir(mode=0o700, parents=True, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    raw = LOGS / f"run-{stamp}.txt"
    with raw.open("w") as log:
        os.chmod(raw, 0o600)
        if not (REPO / ".git").is_dir():
            subprocess.run(["git", "clone", "--quiet", "--no-checkout", REPO_URL, str(REPO)],
                           check=True, stdout=log, stderr=log)
        git("fetch", "--quiet", "origin", "main", log=log)
        # Only reviewed code: the commit must be main's head or behind it on main.
        on_main = subprocess.run(["git", "-C", str(REPO), "merge-base", "--is-ancestor", commit, "origin/main"],
                                 stdout=log, stderr=log).returncode == 0
        if not on_main:
            record("host", commit, "refused: not on main")
            die(f"{commit[:12]} is not on central-hub main; nothing applied")
        git("checkout", "--quiet", "--detach", commit, log=log)
        inventory = WORK / "inventory.ini"
        inventory.write_text("[vps_app_host]\nlocalhost ansible_connection=local ansible_python_interpreter=/usr/bin/python3\n")
        os.chmod(inventory, 0o600)
        env = {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin", "HOME": str(WORK),
               "ANSIBLE_CONFIG": str(REPO / "hosts/ansible/ansible.cfg"), "ANSIBLE_NOCOLOR": "1"}
        rc = subprocess.run(["ansible-playbook", "-i", str(inventory), PLAYBOOK],
                            cwd=REPO / "hosts/ansible", env=env, stdout=log, stderr=log).returncode
    result = "ok" if rc == 0 else f"FAIL: ansible-playbook exit {rc}{failed_at(raw)}"
    if rc == 0 and runtime() == "docker" and app_state("hermes-qdrant") == "active":
        proof = wait_hermes_qdrant_ready()
        if not proof.startswith("pass"):
            print(f"vps-apply: hermes-qdrant proof: {proof}", file=sys.stderr)
            rc, result = 1, "FAIL: hermes-qdrant health"
        else:
            collection = ensure_shared_cross_harness_collection()
            print(f"vps-apply: hermes-qdrant collection {HERMES_SHARED_COLLECTION}: {collection}")
            if collection.startswith("FAIL"):
                rc, result = 1, "FAIL: hermes-qdrant collection"
    record("host", commit, result)
    print(f"vps-apply: host {commit[:12]}: {result} (log {raw.name})")
    sys.exit(0 if rc == 0 else 1)


def open_directory_chain(path):
    """Open an absolute directory path without following a symlink in any component."""
    if not path.is_absolute():
        raise ValueError("directory path must be absolute")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open("/", flags)
    try:
        for component in path.parts[1:]:
            next_fd = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except Exception:
        os.close(fd)
        raise


def ensure_owned_directory(path, owner, group, mode=0o700):
    """Create or secure one app-owned directory without following a symlink."""
    parent_fd = open_directory_chain(path.parent)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    try:
        try:
            os.mkdir(path.name, mode, dir_fd=parent_fd)
        except FileExistsError:
            pass
        fd = os.open(path.name, flags, dir_fd=parent_fd)
        try:
            if owner is not None and group is not None:
                os.fchown(fd, pwd.getpwnam(owner).pw_uid, grp.getgrnam(group).gr_gid)
            os.fchmod(fd, mode)
            os.fsync(fd)
        finally:
            os.close(fd)
    finally:
        os.close(parent_fd)


def read_regular_file_checked(path, *, require_single_link=False):
    """Read a regular file without following symlinks and return (bytes, (st_dev, st_ino)).
    When require_single_link is True, refuses hard-linked files (st_nlink != 1)."""
    parent_fd = open_directory_chain(path.parent)
    try:
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent_fd)
        with os.fdopen(fd, "rb") as f:
            st = os.fstat(f.fileno())
            if not stat.S_ISREG(st.st_mode):
                raise OSError("path is not a regular file")
            if require_single_link and st.st_nlink != 1:
                raise OSError("refusing hard-linked secret file")
            return f.read(), (st.st_dev, st.st_ino)
    finally:
        os.close(parent_fd)


def read_regular_bytes(path):
    """Read a regular file without following a symlink in any directory component or in the final name."""
    return read_regular_file_checked(path)[0]


def read_regular_text(path):
    return read_regular_bytes(path).decode("utf-8")


def write_secret_bytes(path, data, owner, group, mode):
    """Atomically replace a secret file without following directory, temp-file, or target symlinks."""
    parent_fd = open_directory_chain(path.parent)
    temp_name = None
    fd = None
    try:
        try:
            existing = os.lstat(path.name, dir_fd=parent_fd)
            if not stat.S_ISREG(existing.st_mode):
                raise OSError("secret target path is a symlink or non-regular file")
        except FileNotFoundError:
            pass
        for _ in range(8):
            candidate = f".{path.name}.{secrets.token_hex(16)}.new"
            try:
                fd = os.open(candidate, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_NONBLOCK,
                             0o600, dir_fd=parent_fd)
                temp_name = candidate
                break
            except FileExistsError:
                continue
        if fd is None or temp_name is None:
            raise FileExistsError("could not allocate a private secret temp file")
        try:
            with os.fdopen(fd, "wb") as f:
                if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                    raise OSError("secret temp path is not a regular file")
                if owner is not None and group is not None:
                    os.fchown(f.fileno(), pwd.getpwnam(owner).pw_uid, grp.getgrnam(group).gr_gid)
                os.fchmod(f.fileno(), mode)
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            try:
                existing = os.lstat(path.name, dir_fd=parent_fd)
                if not stat.S_ISREG(existing.st_mode):
                    raise OSError("secret target path is a symlink or non-regular file")
            except FileNotFoundError:
                pass
            os.replace(temp_name, path.name, src_dir_fd=parent_fd, dst_dir_fd=parent_fd)
            os.fsync(parent_fd)
        except Exception:
            try:
                os.unlink(temp_name, dir_fd=parent_fd)
            except FileNotFoundError:
                pass
            raise
    finally:
        os.close(parent_fd)


def write_secret_file(path, text, owner, group, mode):
    """Atomically replace a secret without following app-controlled directory or temp-file symlinks."""
    write_secret_bytes(path, text.encode("utf-8"), owner, group, mode)


def shred_and_remove_file(path, *, expected_identity=None):
    """Overwrite and unlink a single-link regular plaintext secret file without following symlinks.
    When expected_identity=(st_dev, st_ino) is provided, refuses if the target inode changed."""
    try:
        parent_fd = open_directory_chain(path.parent)
    except FileNotFoundError:
        return False
    try:
        try:
            st = os.lstat(path.name, dir_fd=parent_fd)
        except FileNotFoundError:
            return False
        if not stat.S_ISREG(st.st_mode):
            raise OSError("refusing to shred non-regular file or symlink")
        if st.st_nlink != 1:
            raise OSError("refusing to shred hard-linked file")
        if expected_identity is not None and (st.st_dev, st.st_ino) != expected_identity:
            raise OSError("refusing to shred file whose inode identity changed")
        fd = os.open(path.name, os.O_WRONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent_fd)
        try:
            fst = os.fstat(fd)
            if not stat.S_ISREG(fst.st_mode):
                raise OSError("refusing to shred non-regular file")
            if fst.st_nlink != 1:
                raise OSError("refusing to shred hard-linked file")
            ident = (fst.st_dev, fst.st_ino)
            if ident != (st.st_dev, st.st_ino) or (expected_identity is not None and ident != expected_identity):
                raise OSError("refusing to shred file whose inode identity changed")
            size = max(fst.st_size, 0)
            if size > 0:
                os.lseek(fd, 0, os.SEEK_SET)
                os.write(fd, os.urandom(size))
                os.fsync(fd)
                os.lseek(fd, 0, os.SEEK_SET)
                os.write(fd, b"\x00" * size)
                os.fsync(fd)
            os.ftruncate(fd, 0)
            os.fsync(fd)
            cur = os.lstat(path.name, dir_fd=parent_fd)
            if not stat.S_ISREG(cur.st_mode) or cur.st_nlink != 1 or (cur.st_dev, cur.st_ino) != ident:
                raise OSError("refusing to unlink replaced file")
            os.unlink(path.name, dir_fd=parent_fd)
            os.fsync(parent_fd)
        finally:
            os.close(fd)
        return True
    finally:
        os.close(parent_fd)


def sops_settings():
    """Return SOPS tmpfs settings dict when enabled, or None when absent/disabled. Fails closed on symlinks."""
    if not os.path.lexists(SOPS_CONFIG.parent) and not os.path.lexists(SOPS_CONFIG):
        return None
    try:
        raw = read_regular_bytes(SOPS_CONFIG)
    except FileNotFoundError:
        return None
    doc = json.loads(raw.decode("utf-8"))
    if not isinstance(doc, dict) or doc.get("enabled") is not True:
        return None
    return {
        "sops_bin": Path(doc.get("sops_bin", str(SOPS_BIN))),
        "age_keygen_bin": Path(doc.get("age_keygen_bin", str(AGE_KEYGEN_BIN))),
        "sops_dir": Path(doc.get("sops_dir", str(SOPS_DIR))),
        "age_key_file": Path(doc.get("age_key_file", str(SOPS_AGE_KEY))),
        "tmpfs_dir": Path(doc.get("tmpfs_dir", str(SOPS_TMPFS_DIR))),
        "tmpfs_size": str(doc.get("tmpfs_size", SOPS_TMPFS_SIZE)),
    }


def sops_mode_enabled():
    return sops_settings() is not None


def read_age_secret_key(age_key_path):
    """Read the age private identity line via symlink-free O_NOFOLLOW|O_NONBLOCK + S_ISREG. Never logs it."""
    raw = read_regular_bytes(Path(age_key_path)).decode("utf-8")
    for line in raw.splitlines():
        line = line.strip()
        if line.startswith("AGE-SECRET-KEY-1"):
            return line
    raise OSError("age key file contains no AGE-SECRET-KEY-1 identity")


def age_recipient_from_key(age_key_path=None, age_keygen_bin=None):
    """Derive the public age1... recipient by piping the symlink-checked key file to age-keygen -y on stdin."""
    key_bytes = read_regular_bytes(Path(age_key_path or SOPS_AGE_KEY))
    cmd = [str(age_keygen_bin or AGE_KEYGEN_BIN), "-y"]
    r = subprocess.run(cmd, input=key_bytes, capture_output=True, env={"PATH": USER_PATH}, timeout=30)
    if r.returncode != 0:
        raise RuntimeError("age-keygen failed to derive public recipient")
    recipient = r.stdout.decode("utf-8").strip()
    if not AGE_RECIPIENT_RE.fullmatch(recipient):
        raise RuntimeError("age-keygen returned an invalid recipient")
    return recipient


def sops_encrypt_bytes(plaintext, recipient, *, sops_bin=None, input_type="dotenv", output_type="dotenv"):
    """Encrypt plaintext bytes with SOPS+age via /dev/stdin so SOPS never opens secret paths on disk."""
    if not AGE_RECIPIENT_RE.fullmatch(recipient):
        raise ValueError("invalid age recipient")
    cmd = [
        str(sops_bin or SOPS_BIN),
        "--encrypt",
        "--age", recipient,
        "--input-type", input_type,
        "--output-type", output_type,
        "/dev/stdin",
    ]
    r = subprocess.run(cmd, input=plaintext, capture_output=True, env={"PATH": USER_PATH}, timeout=60)
    if r.returncode != 0 or not r.stdout:
        raise RuntimeError("sops encrypt failed")
    return r.stdout


def sops_decrypt_bytes(ciphertext, *, age_key_path=None, sops_bin=None, input_type="dotenv", output_type="dotenv"):
    """Decrypt SOPS+age ciphertext bytes via /dev/stdin with SOPS_AGE_KEY passed in child env only."""
    secret_key = read_age_secret_key(age_key_path or SOPS_AGE_KEY)
    cmd = [
        str(sops_bin or SOPS_BIN),
        "--decrypt",
        "--input-type", input_type,
        "--output-type", output_type,
        "/dev/stdin",
    ]
    env = {"PATH": USER_PATH, "SOPS_AGE_KEY": secret_key}
    r = subprocess.run(cmd, input=ciphertext, capture_output=True, env=env, timeout=60)
    if r.returncode != 0:
        raise RuntimeError("sops decrypt failed")
    return r.stdout


def sops_encrypt_to_file(plaintext, enc_path, *, age_key_path=None, sops_bin=None, age_keygen_bin=None,
                         input_type="dotenv", output_type="dotenv", owner="root", group="root"):
    """Encrypt plaintext bytes and atomically write 0600 ciphertext to enc_path without following symlinks."""
    recipient = age_recipient_from_key(age_key_path=age_key_path, age_keygen_bin=age_keygen_bin)
    ciphertext = sops_encrypt_bytes(plaintext, recipient, sops_bin=sops_bin,
                                    input_type=input_type, output_type=output_type)
    write_secret_bytes(Path(enc_path), ciphertext, owner, group, 0o600)
    return ciphertext


def sops_decrypt_file_to_tmpfs(enc_path, tmpfs_path, *, age_key_path=None, sops_bin=None,
                               input_type="dotenv", output_type="dotenv", owner="root", group="root", mode=0o600):
    """Read symlink-checked encrypted file, decrypt with SOPS+age, and write atomically into tmpfs_path."""
    ciphertext = read_regular_bytes(Path(enc_path))
    plaintext = sops_decrypt_bytes(ciphertext, age_key_path=age_key_path, sops_bin=sops_bin,
                                   input_type=input_type, output_type=output_type)
    write_secret_bytes(Path(tmpfs_path), plaintext, owner, group, mode)
    return plaintext


def is_tmpfs_mount(path):
    """True when `path` is mounted as tmpfs according to /proc/mounts."""
    mounts = Path("/proc/mounts")
    if not mounts.is_file():
        return False
    target = str(Path(path))
    for line in mounts.read_text(encoding="utf-8", errors="replace").splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[1] == target and parts[2] == "tmpfs":
            return True
    return False


def ensure_tmpfs_mounted(tmpfs_dir, size="16M", *, owner="root", group="root"):
    """Ensure tmpfs_dir exists without symlinks and is mounted as RAM-only tmpfs on Linux."""
    tmpfs_dir = Path(tmpfs_dir)
    if not re.fullmatch(r"[0-9]+[KMG]", size):
        raise ValueError("invalid tmpfs size")
    ensure_owned_directory(tmpfs_dir.parent, owner, group, 0o700)
    ensure_owned_directory(tmpfs_dir, owner, group, 0o700)
    if sys.platform.startswith("linux") and not is_tmpfs_mount(tmpfs_dir):
        opts = f"size={size},mode=0700,uid=0,gid=0,noexec,nosuid,nodev"
        subprocess.run(["mount", "-t", "tmpfs", "-o", opts, "tmpfs", str(tmpfs_dir)], check=True)
        if not is_tmpfs_mount(tmpfs_dir):
            raise RuntimeError("tmpfs mount verification failed")


def sops_legacy_path(target):
    if target == "valkey":
        return VALKEY_SECRET
    if target == "caddy":
        return CADDY_ENV
    if target == "hermes-qdrant":
        try:
            return app_home("hermes") / ".config/vps-apps" / HERMES_QDRANT_SECRET_NAME
        except KeyError:
            return None
    try:
        return app_home(target) / ".config/vps-apps/secrets.env"
    except KeyError:
        return None


def active_secret_path(target):
    """Runtime secret file path: tmpfs file when SOPS mode is enabled, else legacy on-disk path."""
    cfg = sops_settings()
    if cfg is not None:
        return cfg["tmpfs_dir"] / SOPS_TARGETS[target][1]
    return sops_legacy_path(target)


def save_target_secret(target, text, legacy_path, legacy_owner, legacy_group, legacy_mode):
    """Write a secret: SOPS+age encrypted at rest + RAM-only tmpfs when enabled, else legacy on-disk 0600/0640."""
    cfg = sops_settings()
    if cfg is None:
        write_secret_file(legacy_path, text, legacy_owner, legacy_group, legacy_mode)
        return
    enc_name, rt_name, in_type, enc_type, rt_owner, rt_group, rt_mode = SOPS_TARGETS[target]
    raw = text.encode("utf-8")
    ensure_owned_directory(cfg["sops_dir"], "root", "root", 0o700)
    ensure_tmpfs_mounted(cfg["tmpfs_dir"], cfg["tmpfs_size"])
    sops_encrypt_to_file(
        raw, cfg["sops_dir"] / enc_name,
        age_key_path=cfg["age_key_file"], sops_bin=cfg["sops_bin"], age_keygen_bin=cfg["age_keygen_bin"],
        input_type=in_type, output_type=enc_type, owner="root", group="root",
    )
    write_secret_bytes(cfg["tmpfs_dir"] / rt_name, raw, rt_owner, rt_group, rt_mode)


def sops_decrypt_all(cfg=None, *, mount_tmpfs=True, chown_files=True):
    """Decrypt every present SOPS+age secret file into RAM-only tmpfs. Fails closed on symlinks or decrypt errors."""
    cfg = cfg or sops_settings()
    if cfg is None:
        die("SOPS tmpfs secrets mode is not enabled (/etc/vps-apps/sops-secrets.json missing)")
    if mount_tmpfs:
        ensure_tmpfs_mounted(cfg["tmpfs_dir"], cfg["tmpfs_size"])
    sops_fd = open_directory_chain(cfg["sops_dir"])
    decrypted = []
    try:
        for target, (enc_name, rt_name, in_type, enc_type, rt_owner, rt_group, rt_mode) in SOPS_TARGETS.items():
            try:
                st = os.lstat(enc_name, dir_fd=sops_fd)
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(st.st_mode):
                raise OSError(f"encrypted secret {enc_name} is a symlink or non-regular file")
            sops_decrypt_file_to_tmpfs(
                cfg["sops_dir"] / enc_name,
                cfg["tmpfs_dir"] / rt_name,
                age_key_path=cfg["age_key_file"],
                sops_bin=cfg["sops_bin"],
                input_type=enc_type,
                output_type=in_type,
                owner=(rt_owner if chown_files else None),
                group=(rt_group if chown_files else None),
                mode=rt_mode,
            )
            decrypted.append(target)
    finally:
        os.close(sops_fd)
    print(f"vps-apply: sops decrypt: decrypted {', '.join(decrypted) or 'none'}")
    return decrypted


def sops_migrate_all(cfg=None, *, mount_tmpfs=True, chown_files=True):
    """Encrypt legacy plaintext VPS secrets with SOPS+age, verify round-trip decryption, populate tmpfs, then shred."""
    cfg = cfg or sops_settings()
    if cfg is None:
        die("SOPS tmpfs secrets mode is not enabled (/etc/vps-apps/sops-secrets.json missing)")
    if mount_tmpfs:
        ensure_tmpfs_mounted(cfg["tmpfs_dir"], cfg["tmpfs_size"])
    migrated, decrypted = [], []
    for target, (enc_name, rt_name, in_type, enc_type, rt_owner, rt_group, rt_mode) in SOPS_TARGETS.items():
        legacy = sops_legacy_path(target)
        enc_path = cfg["sops_dir"] / enc_name
        rt_path = cfg["tmpfs_dir"] / rt_name
        legacy_exists = False
        if legacy is not None:
            try:
                lfd = open_directory_chain(legacy.parent)
            except FileNotFoundError:
                lfd = None
            if lfd is not None:
                try:
                    try:
                        lst = os.lstat(legacy.name, dir_fd=lfd)
                        if not stat.S_ISREG(lst.st_mode):
                            raise OSError(f"legacy secret for {target} is a symlink or non-regular file")
                        if lst.st_nlink != 1:
                            raise OSError(f"legacy secret for {target} is hard-linked; refusing migration")
                        legacy_exists = True
                    except FileNotFoundError:
                        legacy_exists = False
                finally:
                    os.close(lfd)
        if legacy_exists:
            plain, orig_identity = read_regular_file_checked(legacy, require_single_link=True)
            sops_encrypt_to_file(
                plain, enc_path,
                age_key_path=cfg["age_key_file"], sops_bin=cfg["sops_bin"], age_keygen_bin=cfg["age_keygen_bin"],
                input_type=in_type, output_type=enc_type,
                owner=("root" if chown_files else None), group=("root" if chown_files else None),
            )
            verified = sops_decrypt_file_to_tmpfs(
                enc_path, rt_path,
                age_key_path=cfg["age_key_file"], sops_bin=cfg["sops_bin"],
                input_type=enc_type, output_type=in_type,
                owner=(rt_owner if chown_files else None), group=(rt_group if chown_files else None),
                mode=rt_mode,
            )
            if verified != plain:
                raise RuntimeError(f"SOPS round-trip verification mismatch for {target}; legacy plaintext kept")
            shred_and_remove_file(legacy, expected_identity=orig_identity)
            migrated.append(target)
        else:
            sfd = open_directory_chain(cfg["sops_dir"])
            try:
                try:
                    est = os.lstat(enc_name, dir_fd=sfd)
                    enc_exists = True
                except FileNotFoundError:
                    enc_exists = False
                    est = None
            finally:
                os.close(sfd)
            if enc_exists:
                if not stat.S_ISREG(est.st_mode):
                    raise OSError(f"encrypted secret {enc_name} is a symlink or non-regular file")
                sops_decrypt_file_to_tmpfs(
                    enc_path, rt_path,
                    age_key_path=cfg["age_key_file"], sops_bin=cfg["sops_bin"],
                    input_type=enc_type, output_type=in_type,
                    owner=(rt_owner if chown_files else None), group=(rt_group if chown_files else None),
                    mode=rt_mode,
                )
                decrypted.append(target)
    print(f"vps-apply: sops migrate: migrated {', '.join(migrated) or 'none'}; decrypted {', '.join(decrypted) or 'none'}")
    return migrated, decrypted


def sops_legacy_target(target):
    """Return (legacy_path, owner, group, mode) for target, or None if app user is absent."""
    if target == "valkey":
        return VALKEY_SECRET, "root", "valkey", 0o640
    if target == "caddy":
        return CADDY_ENV, "root", "root", 0o600
    if target == "hermes-qdrant":
        try:
            return (app_home("hermes") / ".config/vps-apps" / HERMES_QDRANT_SECRET_NAME,
                    "hermes", "hermes", 0o600)
        except KeyError:
            return None
    try:
        return app_home(target) / ".config/vps-apps/secrets.env", target, target, 0o600
    except KeyError:
        return None


def sops_export_legacy(cfg=None, *, chown_files=True):
    """Decrypt each present SOPS+age file back to its legacy 0600/0640 path for clean rollback off SOPS mode.
    Fails closed if any target has a live tmpfs file without matching encrypted ciphertext, so rollback never wipes
    the only remaining runtime copy."""
    cfg = cfg or sops_settings()
    if cfg is None:
        print("vps-apply: sops export-legacy: exported none (SOPS mode not active)")
        return []
    tmpfs_fd = None
    sops_fd = None
    try:
        try:
            tmpfs_fd = open_directory_chain(cfg["tmpfs_dir"])
        except FileNotFoundError:
            tmpfs_fd = None

        def tmpfs_has(rt_name):
            if tmpfs_fd is None:
                return False
            try:
                os.lstat(rt_name, dir_fd=tmpfs_fd)
                return True
            except FileNotFoundError:
                return False

        try:
            sops_fd = open_directory_chain(cfg["sops_dir"])
        except FileNotFoundError:
            for target, (_enc_name, rt_name, *_rest) in SOPS_TARGETS.items():
                if tmpfs_has(rt_name):
                    raise RuntimeError(
                        f"sops export-legacy: missing ciphertext for active tmpfs target {target}; aborting before wipe"
                    ) from None
            print("vps-apply: sops export-legacy: exported none")
            return []

        to_export = []
        for target, (enc_name, rt_name, in_type, enc_type, *_rest) in SOPS_TARGETS.items():
            try:
                st = os.lstat(enc_name, dir_fd=sops_fd)
            except FileNotFoundError:
                if tmpfs_has(rt_name):
                    raise RuntimeError(
                        f"sops export-legacy: missing ciphertext for active tmpfs target {target}; aborting before wipe"
                    ) from None
                continue
            if not stat.S_ISREG(st.st_mode):
                raise OSError(f"encrypted secret {enc_name} is a symlink or non-regular file")
            dest = sops_legacy_target(target)
            if dest is None:
                raise OSError(f"legacy user missing for encrypted secret target {target}")
            to_export.append((target, enc_name, in_type, enc_type, dest))

        exported = []
        for target, enc_name, in_type, enc_type, (legacy_path, leg_owner, leg_group, leg_mode) in to_export:
            ciphertext = read_regular_bytes(cfg["sops_dir"] / enc_name)
            plaintext = sops_decrypt_bytes(
                ciphertext,
                age_key_path=cfg["age_key_file"],
                sops_bin=cfg["sops_bin"],
                input_type=enc_type,
                output_type=in_type,
            )
            eff_owner = leg_owner if chown_files else None
            eff_group = leg_group if chown_files else None
            if target not in ("valkey", "caddy"):
                ensure_owned_directory(legacy_path.parent.parent, eff_owner, eff_group, 0o700)
                ensure_owned_directory(legacy_path.parent, eff_owner, eff_group, 0o700)
            elif target == "caddy":
                ensure_owned_directory(legacy_path.parent, eff_owner, eff_group, 0o700)
            write_secret_bytes(legacy_path, plaintext, eff_owner, eff_group, leg_mode)
            exported.append(target)
    finally:
        if sops_fd is not None:
            os.close(sops_fd)
        if tmpfs_fd is not None:
            os.close(tmpfs_fd)
    print(f"vps-apply: sops export-legacy: exported {', '.join(exported) or 'none'}")
    return exported


def sops_wipe_tmpfs(cfg=None):
    """Remove decrypted runtime secrets from RAM-only tmpfs without following symlinks."""
    cfg = cfg or sops_settings()
    if cfg is None:
        return []
    try:
        tfd = open_directory_chain(cfg["tmpfs_dir"])
    except FileNotFoundError:
        return []
    removed = []
    try:
        for target, (_, rt_name, *_rest) in SOPS_TARGETS.items():
            try:
                st = os.lstat(rt_name, dir_fd=tfd)
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(st.st_mode):
                raise OSError(f"tmpfs secret {rt_name} is a symlink or non-regular file")
            os.unlink(rt_name, dir_fd=tfd)
            removed.append(target)
        os.fsync(tfd)
    finally:
        os.close(tfd)
    print(f"vps-apply: sops wipe-tmpfs: removed {', '.join(removed) or 'none'}")
    return removed


def read_env(path):
    out = {}
    try:
        parent_fd = open_directory_chain(path.parent)
    except FileNotFoundError:
        return out
    try:
        try:
            fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent_fd)
        except FileNotFoundError:
            return out
        with os.fdopen(fd, "r") as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                raise OSError("secret env path is not a regular file")
            for line in f.read().splitlines():
                if "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    out[k] = v
    finally:
        os.close(parent_fd)
    return out


def read_mobile_api_key_stdin():
    """Read at most one 64-hex key and optional LF; wait for EOF no longer than five seconds."""
    if sys.stdin.isatty():
        return None
    try:
        fd = sys.stdin.fileno()
    except (AttributeError, OSError, ValueError):
        die("secrets cannot safely read mobile API key stdin")
    data = bytearray()
    deadline = time.monotonic() + MOBILE_KEY_STDIN_TIMEOUT
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            die("mobile API key stdin timed out; nothing changed")
        try:
            ready, _, _ = select.select([fd], [], [], remaining)
        except (OSError, ValueError):
            die("secrets cannot safely read mobile API key stdin")
        if not ready:
            die("mobile API key stdin timed out; nothing changed")
        chunk = os.read(fd, 66 - len(data))
        if not chunk:
            break
        data.extend(chunk)
        if len(data) > 65:
            die("secrets accepts one 64-character lowercase hex mobile API key and optional LF on stdin")
    raw = bytes(data)
    if not raw:
        return None
    if not re.fullmatch(rb"[0-9a-f]{64}\n?", raw):
        die("secrets accepts one 64-character lowercase hex mobile API key and optional LF on stdin")
    return raw[:64].decode("ascii")


def make_secrets(rotate):
    """Reconcile VPS secrets; an optional mobile API key arrives only through stdin and never enters logs."""
    if os.environ.get("SUDO_USER") != DEPLOY_USER:
        die(f"secrets runs only through sudo by {DEPLOY_USER}, after the narrowing (D-0046 S5); nothing made")
    mobile_api_key = read_mobile_api_key_stdin()
    if mobile_api_key is not None and runtime() != "docker":
        die("a mobile API key on stdin requires the Docker runtime; nothing changed")
    made, kept = [], []
    # Valkey's password, in the file valkey.conf includes; readable by Valkey's group only.
    valkey_path = active_secret_path("valkey")
    valkey_pw = None
    if valkey_path is not None and not rotate:
        try:
            m = re.search(r"^requirepass (\S+)$", read_regular_text(valkey_path), re.M)
            valkey_pw = m.group(1) if m else None
        except FileNotFoundError:
            valkey_pw = None
    if valkey_pw:
        kept.append("valkey password")
    else:
        valkey_pw = secrets.token_urlsafe(32)
        save_target_secret("valkey", f"requirepass {valkey_pw}\n", VALKEY_SECRET, "root", "valkey", 0o640)
        made.append("valkey password")
    # OmniRoute's own secrets and Valkey's password, in a file only its user reads (or RAM-only tmpfs under SOPS).
    home = Path(pwd.getpwnam(OMNIROUTE_USER).pw_dir)
    legacy_path = home / ".config/vps-apps" / OMNIROUTE_SECRETS
    path = active_secret_path(OMNIROUTE_USER)
    old = read_env(path)
    have = {} if rotate else old
    want = {}
    for name in OMNIROUTE_NAMES:
        if name == "REDIS_URL":
            want[name] = f"redis://:{valkey_pw}@{peer('valkey')}:{VALKEY_PORT}"
            (kept if old.get(name) == want[name] else made).append(name)
        elif name == "INITIAL_PASSWORD" and old.get(name):
            # Kept even on `rotate`: OmniRoute hashes INITIAL_PASSWORD into its SQLite store at first boot and
            # ignores later changes to the env, so a new value here would no longer sign in. Change it in
            # OmniRoute's dashboard, then here, to change it.
            want[name] = old[name]
            kept.append(name)
        elif prev := have.get(name) or have.get(OMNIROUTE_LEGACY.get(name)):
            want[name] = prev
            kept.append(name)
        else:
            want[name] = secrets.token_urlsafe(32)
            made.append(name)
    # Only these names are written: an older file's VPS_* names are dropped.
    if want != old:
        if not sops_mode_enabled():
            ensure_owned_directory(home / ".config", OMNIROUTE_USER, OMNIROUTE_USER)
            ensure_owned_directory(legacy_path.parent, OMNIROUTE_USER, OMNIROUTE_USER)
        save_target_secret(OMNIROUTE_USER, "".join(f"{k}={v}\n" for k, v in want.items()),
                           legacy_path, OMNIROUTE_USER, OMNIROUTE_USER, 0o600)
    if "valkey password" in made and runtime() == "docker":
        subprocess.run([*COMPOSE, "restart", "valkey"], check=True, capture_output=True)
    elif "valkey password" in made:
        subprocess.run(["systemctl", "enable", "--quiet", "valkey"], check=True)
        subprocess.run(["systemctl", "restart", "valkey"], check=True)
    result = f"made {len(made)}, kept {len(kept)}"
    action = "secrets rotate" if rotate else "secrets"
    print(f"vps-apply: secrets: made {', '.join(made) or 'none'}; kept {', '.join(kept) or 'none'}")
    # A running OmniRoute reads its secrets at start only. One that is not running starts with them later.
    restarted = False
    if want != old and app_state(OMNIROUTE_USER) == "active":
        r = restart_app(OMNIROUTE_USER)
        if r is None or r.returncode != 0:
            record(action, "", f"{result}; FAIL: omniroute restart")
            die("omniroute restart failed")
        print(f"vps-apply: {OMNIROUTE_USER}: restarted")
        restarted = True
    failed = make_app_secrets(rotate, restarted, mobile_api_key) + make_paperclip_secrets(rotate) + \
        make_manifest_secrets(rotate) + make_hermes_qdrant_secrets(rotate)
    # Only the fixed labels are recorded or printed, whatever the list holds.
    labels = ", ".join(label for label in APP_FAIL_LABELS if label in failed)
    if failed:
        record(action, "", f"{result}; FAIL: {labels or 'app secrets'}")
        die(f"{labels or 'app secrets'} failed")
    record(action, "", result)


def app_home(app):
    return Path(pwd.getpwnam(app).pw_dir)


def make_app_secrets(rotate, omniroute_restarted, mobile_api_key=None):
    """OpenClaw's and Hermes Agent's secrets files and first-start config. The Hermes mobile API key may be supplied
    through stdin and is never printed. Each app gets its own OmniRoute API key; returns fixed failure labels only."""
    plans, need_mint = {}, []
    docker = runtime() == "docker"
    for app, names in APP_NAMES.items():
        legacy_path = app_home(app) / ".config/vps-apps/secrets.env"
        path = active_secret_path(app)
        old = read_env(path)
        have = {} if rotate else old
        plans[app] = (legacy_path, old, have)
        if not have.get(names[0]):
            need_mint.append(app)
    minted, failed = {}, []
    if need_mint:
        if app_state(OMNIROUTE_USER) != "active" or \
                (omniroute_restarted and not health_ready(OMNIROUTE_URL, OMNIROUTE_WAIT)):
            print(f"vps-apply: secrets: skipped {', '.join(need_mint)} (omniroute not active yet)")
            for app in need_mint:
                del plans[app]
        else:
            try:
                session = omniroute_login()
                for app in need_mint:
                    minted[app] = omniroute_mint_key(session, f"{app}-vps")
            except MintError as e:
                print(f"vps-apply: secrets: {', '.join(a for a in need_mint if a not in minted)}: "
                      f"FAIL (omniroute key: {e.step} {e.status})", file=sys.stderr)
                failed += [f"{a} key" for a in need_mint if a not in minted]
                for app in need_mint:
                    if app not in minted:
                        del plans[app]
    if mobile_api_key is not None and "hermes" not in plans and "hermes key" not in failed:
        failed.append("hermes key")
    for app, (path, old, have) in plans.items():
        names = APP_NAMES[app]
        api = minted.get(app) or have[names[0]]
        want = {"OPENAI_API_KEY": api}
        if app == "openclaw":
            want["OPENAI_BASE_URL"] = app_omniroute_v1()
            want["OMNIROUTE_API_KEY"] = api
            want["OPENCLAW_GATEWAY_TOKEN"] = have.get("OPENCLAW_GATEWAY_TOKEN") or secrets.token_urlsafe(32)
        elif app == "hermes":
            want["HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"] = (
                have.get("HERMES_DASHBOARD_BASIC_AUTH_PASSWORD") or secrets.token_urlsafe(24)
            )
            want["HERMES_DASHBOARD_BASIC_AUTH_SECRET"] = (
                have.get("HERMES_DASHBOARD_BASIC_AUTH_SECRET") or secrets.token_urlsafe(32)
            )
            if docker:
                want["API_SERVER_KEY"] = mobile_api_key or old.get("API_SERVER_KEY") or secrets.token_urlsafe(32)
                names += ("API_SERVER_KEY",)
            elif old.get("API_SERVER_KEY"):
                # Keep the Docker key across a Podman rollback without generating one there.
                want["API_SERVER_KEY"] = old["API_SERVER_KEY"]
        want = {k: want[k] for k in sorted(want)}
        # Names from the fixed list only, never read out of a dict that holds values. The file is written from want
        # alone, so a dropped name present in the old file is removed by that write.
        made = [k for k in sorted(names) if old.get(k) != want[k]]
        dropped = [k for k in APP_DROPPED.get(app, ()) if k in old]
        home = app_home(app)
        # A supplied key always runs Compose up: this also recovers missing/inactive Hermes after failed recreation.
        force_hermes_up = app == "hermes" and mobile_api_key is not None
        if want != old:
            if not sops_mode_enabled():
                ensure_owned_directory(home / ".config", app, app)
                ensure_owned_directory(path.parent, app, app)
            save_target_secret(app, "".join(f"{k}={v}\n" for k, v in want.items()), path, app, app, 0o600)
        # First-start config only: an existing file is the owner's or the app's own, never overwritten.
        conf_name, conf_text = APP_CONFIGS[app]
        conf = home / "data" / conf_name
        seeded = not conf.exists()
        if seeded:
            ensure_owned_directory(conf.parent, app, app)
            write_secret_file(conf, conf_text.replace(APP_OMNIROUTE_V1, app_omniroute_v1()), app, app, 0o600)
        print(f"vps-apply: {app} secrets: made {', '.join(made) or 'none'}; "
              + (f"removed {', '.join(dropped)}; " if dropped else "")
              + f"{conf_name}: {'written' if seeded else 'kept'}")
        # Like OmniRoute: a running app reads its secrets file at start only.
        if force_hermes_up or (want != old and app_state(app) == "active"):
            r = restart_app(app)
            if r is None or r.returncode != 0:
                print(f"vps-apply: {app}: restart FAIL", file=sys.stderr)
                failed.append(f"{app} restart")
            else:
                print(f"vps-apply: {app}: restarted")
    return failed


def make_paperclip_secrets(rotate):
    """Paperclip's secrets file (D-0046 rule 20), restarted with it when it runs. Returns the fixed labels of what
    failed; prints names and proofs only, never a value."""
    try:
        home = app_home(PAPERCLIP_USER)
    except KeyError:
        print(f"vps-apply: secrets: skipped {PAPERCLIP_USER} (no such user yet; run host first)")
        return []
    legacy_path = home / ".config/vps-apps/secrets.env"
    path = active_secret_path(PAPERCLIP_USER)
    old = read_env(path)
    have = {} if rotate else old
    # Kept even on `rotate`: PostgreSQL sets its password from POSTGRES_PASSWORD only when its data folder is empty,
    # at first start, so a new value here would no longer sign in. Change it with ALTER USER, then here, to change it.
    # Hex, so DATABASE_URL needs no escaping.
    db_password = old.get("POSTGRES_PASSWORD") or secrets.token_hex(32)
    want = {"POSTGRES_PASSWORD": db_password,
            "DATABASE_URL": f"postgres://paperclip:{db_password}@{peer('paperclip-db')}:{PAPERCLIP_DB_PORT}/paperclip"}
    for name in ("BETTER_AUTH_SECRET", "PAPERCLIP_AGENT_JWT_SECRET"):
        want[name] = have.get(name) or secrets.token_hex(32)
    # Names from the fixed list only, never read out of a dict that holds values.
    made = [k for k in PAPERCLIP_NAMES if old.get(k) != want[k]]
    kept = [k for k in PAPERCLIP_NAMES if k not in made]
    if want != old:
        if not sops_mode_enabled():
            ensure_owned_directory(home / ".config", PAPERCLIP_USER, PAPERCLIP_USER)
            ensure_owned_directory(legacy_path.parent, PAPERCLIP_USER, PAPERCLIP_USER)
        save_target_secret(PAPERCLIP_USER, "".join(f"{k}={v}\n" for k, v in want.items()),
                           legacy_path, PAPERCLIP_USER, PAPERCLIP_USER, 0o600)
    print(f"vps-apply: paperclip secrets: made {', '.join(made) or 'none'}; kept {', '.join(kept) or 'none'}")
    failed = []
    # A running Paperclip reads its secrets at start only. Its database's password never changes here, so the
    # database is not restarted. A Paperclip that is not running is started by `vps-apply host`.
    if want != old and app_state(PAPERCLIP_USER) == "active":
        r = restart_app(PAPERCLIP_USER)
        if r is None or r.returncode != 0:
            print(f"vps-apply: {PAPERCLIP_USER}: restart FAIL", file=sys.stderr)
            return ["paperclip restart"]
        print(f"vps-apply: {PAPERCLIP_USER}: restarted")
        if not health_ready(PAPERCLIP_URL, PAPERCLIP_WAIT):
            print(f"vps-apply: {PAPERCLIP_USER}: health FAIL after restart", file=sys.stderr)
            failed.append("paperclip health")
    if app_state(PAPERCLIP_USER, "paperclip-db") == "active":
        print(f"vps-apply: paperclip-db proof: {paperclip_db_proof()}")
    if app_state(PAPERCLIP_USER) == "active":
        print(f"vps-apply: paperclip proof: {paperclip_proof()}")
    return failed


def make_manifest_secrets(rotate):
    """Manifest's secrets file under Docker (D-0046), restarted with it when manifest-gateway runs. Returns fixed
    failure labels only; prints names and proofs only, never a value."""
    if runtime() != "docker":
        return []
    try:
        home = app_home(MANIFEST_USER)
    except KeyError:
        print(f"vps-apply: manifest secrets: FAIL ({MANIFEST_USER} user missing under docker)", file=sys.stderr)
        return ["manifest secrets"]
    legacy_path = home / ".config/vps-apps/secrets.env"
    path = active_secret_path(MANIFEST_USER)
    existed = path.exists() or path.is_symlink()
    try:
        old = read_env(path)
    except OSError:
        print("vps-apply: manifest secrets: FAIL (secrets.env unreadable or non-regular; refusing to overwrite)",
              file=sys.stderr)
        return ["manifest secrets"]
    if not manifest_db_chain_safe():
        print("vps-apply: manifest secrets: FAIL (db directory chain unreadable or symlinked; refusing to proceed)",
              file=sys.stderr)
        return ["manifest secrets"]
    if not manifest_durable_keys_valid(old) and (existed or manifest_has_durable_state()):
        print("vps-apply: manifest secrets: FAIL (secrets.env missing, empty, or truncated; refusing to regenerate keys)",
              file=sys.stderr)
        return ["manifest secrets"]
    have = {} if rotate else old
    # Kept even on `rotate`: PostgreSQL sets POSTGRES_PASSWORD only on first initdb, and MANIFEST_ENCRYPTION_KEY
    # encrypts stored provider credentials in Manifest's database.
    db_password = old.get("POSTGRES_PASSWORD") or secrets.token_hex(32)
    enc_key = old.get("MANIFEST_ENCRYPTION_KEY") or secrets.token_hex(32)
    want = {"POSTGRES_PASSWORD": db_password,
            "DATABASE_URL": f"postgresql://manifest:{db_password}@manifest-db-internal:{MANIFEST_DB_PORT}/manifest",
            "BETTER_AUTH_SECRET": have.get("BETTER_AUTH_SECRET") or secrets.token_hex(32),
            "MANIFEST_ENCRYPTION_KEY": enc_key}
    # Names from the fixed list only, never read out of a dict that holds values.
    made = [k for k in MANIFEST_NAMES if old.get(k) != want[k]]
    kept = [k for k in MANIFEST_NAMES if k not in made]
    if want != old:
        if not sops_mode_enabled():
            ensure_owned_directory(home / ".config", MANIFEST_USER, MANIFEST_USER)
            ensure_owned_directory(legacy_path.parent, MANIFEST_USER, MANIFEST_USER)
        save_target_secret(MANIFEST_USER, "".join(f"{k}={v}\n" for k, v in want.items()),
                           legacy_path, MANIFEST_USER, MANIFEST_USER, 0o600)
    print(f"vps-apply: manifest secrets: made {', '.join(made) or 'none'}; kept {', '.join(kept) or 'none'}")
    failed = []
    if want != old and app_state("manifest-gateway") == "active":
        r = restart_app("manifest-gateway")
        if r is None or r.returncode != 0:
            print("vps-apply: manifest-gateway: restart FAIL", file=sys.stderr)
            return ["manifest-gateway restart"]
        print("vps-apply: manifest-gateway: restarted")
        if not health_ready(MANIFEST_URL, MANIFEST_WAIT, "/api/v1/health"):
            print("vps-apply: manifest-gateway: health FAIL after restart", file=sys.stderr)
            failed.append("manifest-gateway health")
    if app_state("manifest-db") == "active":
        print(f"vps-apply: manifest-db proof: {manifest_db_proof()}")
    if app_state("manifest-gateway") == "active":
        print(f"vps-apply: manifest-gateway proof: {manifest_gateway_proof()}")
    return failed


def make_hermes_qdrant_secrets(rotate):
    """Qdrant's own 64-hex API key in a dedicated 0600 qdrant.env under the hermes user's config folder (or SOPS
    tmpfs). Attached only to hermes-qdrant, never to hermes's container env. Returns fixed failure labels only."""
    if runtime() != "docker":
        return []
    try:
        home = app_home("hermes")
    except KeyError:
        print("vps-apply: hermes-qdrant secrets: FAIL (hermes user missing under docker)", file=sys.stderr)
        return ["hermes-qdrant secrets"]
    legacy_path = home / ".config/vps-apps" / HERMES_QDRANT_SECRET_NAME
    path = active_secret_path("hermes-qdrant")
    try:
        old = read_env(path)
    except OSError:
        print("vps-apply: hermes-qdrant secrets: FAIL (qdrant.env unreadable or non-regular; refusing to overwrite)",
              file=sys.stderr)
        return ["hermes-qdrant secrets"]
    have = {} if rotate else old
    prev = have.get("QDRANT__SERVICE__API_KEY")
    key = prev if isinstance(prev, str) and HERMES_QDRANT_HEX_KEY.fullmatch(prev) else secrets.token_hex(32)
    want = {"QDRANT__SERVICE__API_KEY": key}
    # Names from the fixed list only, never read out of a dict that holds values.
    made = [k for k in HERMES_QDRANT_NAMES if old.get(k) != want[k]]
    kept = [k for k in HERMES_QDRANT_NAMES if k not in made]
    if want != old:
        if not sops_mode_enabled():
            ensure_owned_directory(home / ".config", "hermes", "hermes")
            ensure_owned_directory(legacy_path.parent, "hermes", "hermes")
        save_target_secret("hermes-qdrant", "".join(f"{k}={v}\n" for k, v in want.items()),
                           legacy_path, "hermes", "hermes", 0o600)
    print(f"vps-apply: hermes-qdrant secrets: made {', '.join(made) or 'none'}; kept {', '.join(kept) or 'none'}")
    failed = []
    if want != old and app_state("hermes-qdrant") == "active":
        r = restart_app("hermes-qdrant")
        if r is None or r.returncode != 0:
            print("vps-apply: hermes-qdrant: restart FAIL", file=sys.stderr)
            return ["hermes-qdrant restart"]
        print("vps-apply: hermes-qdrant: restarted")
    if app_state("hermes-qdrant") == "active":
        proof = wait_hermes_qdrant_ready()
        print(f"vps-apply: hermes-qdrant proof: {proof}")
        if proof.startswith("pass"):
            collection = ensure_shared_cross_harness_collection()
            print(f"vps-apply: hermes-qdrant collection {HERMES_SHARED_COLLECTION}: {collection}")
            if collection.startswith("FAIL"):
                failed.append("hermes-qdrant collection")
        else:
            print("vps-apply: hermes-qdrant: health FAIL, skipping collection bootstrap", file=sys.stderr)
            failed.append("hermes-qdrant health")
            failed.append("hermes-qdrant collection")
    return failed


def wait_hermes_qdrant_ready():
    """Poll hermes_qdrant_proof() until it passes or HERMES_QDRANT_WAIT elapses."""
    deadline = time.monotonic() + HERMES_QDRANT_WAIT
    while True:
        proof = hermes_qdrant_proof()
        if proof.startswith("pass"):
            return proof
        if time.monotonic() >= deadline:
            return proof
        time.sleep(2)


class MintError(Exception):
    """A failed OmniRoute sign-in or key request: a fixed step label and an HTTP status or fixed reason, never a value."""

    def __init__(self, step, status):
        super().__init__(step, status)
        self.step, self.status = step, status


def health_ready(base, wait, path="/api/health"):
    """True once an app's health endpoint answers 200, polling for up to `wait` seconds."""
    deadline = time.monotonic() + wait
    while True:
        try:
            if http_code(f"{base}{path}") == 200:
                return True
        except (OSError, ValueError):
            pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(2)


def omniroute_post(opener, url, step, body):
    """POST JSON with no proxy; return (status, parsed JSON). `step` is a fixed label for errors; nothing sent or
    read here is ever put in one."""
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json"})
    try:
        with opener.open(req, timeout=10) as r:
            status, raw = r.status, r.read()
    except urllib.error.HTTPError as e:
        code = int(e.code)
        e.close()
        raise MintError(step, f"HTTP {code}") from None
    except (OSError, ValueError):
        raise MintError(step, "no answer") from None
    try:
        return status, json.loads(raw)
    except ValueError:
        raise MintError(step, "answer is not JSON") from None


def omniroute_login(base=None):
    """Sign in to OmniRoute's management API with the INITIAL_PASSWORD in OmniRoute's own secrets file; return an
    opener that holds the session cookie. The password is read here and goes nowhere but the login request."""
    base = base or OMNIROUTE_URL
    env = read_env(active_secret_path(OMNIROUTE_USER))
    if not env.get("INITIAL_PASSWORD"):
        raise MintError("auth/login", "no INITIAL_PASSWORD")
    jar = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPCookieProcessor(jar))
    status, body = omniroute_post(opener, f"{base}/api/auth/login", "auth/login",
                                  {"password": env["INITIAL_PASSWORD"]})
    if status != 200 or not isinstance(body, dict) or body.get("success") is not True or not len(jar):
        raise MintError("auth/login", f"HTTP {int(status)} with no session")
    opener.omniroute_base = base
    return opener


def omniroute_mint_key(session, name):
    """Make one OmniRoute API key named `name`; return it. The key is only ever written to a 0600 file."""
    status, body = omniroute_post(session, f"{session.omniroute_base}/api/keys", "api/keys", {"name": name})
    key = body.get("key") if isinstance(body, dict) else None
    if status not in (200, 201) or not isinstance(key, str) or not key or "\n" in key:
        raise MintError("api/keys", f"HTTP {int(status)} with no key")
    return key


USER_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin"


def as_user(user, argv):
    """argv as `user`, in an emptied environment (`env -i`) holding only a fixed PATH and that user's own HOME, USER,
    LOGNAME and runtime folder: runuser keeps the caller's environment, HOME included (root-only /var/lib/vps-apply
    under `vps-apply host`, which rootless Podman cannot use). Run it with cwd="/" for the same reason. Raises KeyError
    when the user is missing."""
    pw = pwd.getpwnam(user)
    return ["runuser", "-u", user, "--", "env", "-i", f"PATH={USER_PATH}",
            f"HOME={pw.pw_dir}", f"USER={user}", f"LOGNAME={user}", f"XDG_RUNTIME_DIR=/run/user/{pw.pw_uid}", *argv]


def user_systemctl(app, *args):
    """systemctl --user as the app's user. None when the user or runuser is missing; never raises."""
    try:
        return subprocess.run(as_user(app, ["systemctl", "--user", *args]), capture_output=True, text=True,
                              timeout=120, cwd="/")
    except (KeyError, OSError, subprocess.SubprocessError):
        return None


def docker_inspect(name, fmt):
    """One field of a container's `docker inspect`, or "" when it is missing; never raises."""
    try:
        r = subprocess.run(["docker", "inspect", "-f", fmt, name], capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def app_state(app, unit=None):
    """The state of one of the app user's units, by default the one named after the app. Under Docker, of the
    container of that name: `active` while it runs."""
    if runtime() == "docker":
        running = docker_inspect(unit or app, "{{.State.Running}}")
        return {"true": "active", "false": "inactive"}.get(running, "unknown")
    r = user_systemctl(app, "is-active", f"{unit or app}.service")
    return (r.stdout.strip() or "unknown") if r is not None else "unknown"


def verify_hermes_ro_mounts(require_running=True):
    """Verify Hermes's /opt/hermes-ro/* bind mounts via the shared verifier; returns True only on exit 0.
    Uses a 120s timeout (> 3x30s verifier budget) and propagates fixed sanitized containment diagnostics."""
    try:
        home = app_home("hermes")
    except KeyError:
        print("vps-apply: hermes ro-mounts: CONTAINMENT FAILED (hermes user missing)", file=sys.stderr)
        return False
    try:
        r = subprocess.run(
            [str(HERMES_RO_VERIFY_BIN), str(home), "true" if require_running else "false"],
            capture_output=True, text=True, errors="replace", timeout=120,
        )
    except (OSError, subprocess.SubprocessError):
        print("vps-apply: hermes ro-mounts: CONTAINMENT FAILED (verifier execution error)", file=sys.stderr)
        return False
    if r.returncode == 0:
        return True
    # Only explicit EXIT_CONTAINED (10) proves containment; generic crash rc=1 or rc=20 is CONTAINMENT FAILED.
    if r.returncode == 10:
        print("vps-apply: hermes ro-mounts: FAIL (container stopped and confirmed)", file=sys.stderr)
    else:
        print(f"vps-apply: hermes ro-mounts: CONTAINMENT FAILED (verifier rc={r.returncode})", file=sys.stderr)
    return False


def restart_app(app):
    """Restart an app so it reads its secrets file again. Under Docker the container is made again, since Compose
    reads env_file when it creates one. None when it cannot run; never raises."""
    if runtime() != "docker":
        return user_systemctl(app, "restart", f"{app}.service")
    r = None
    verified = False
    try:
        r = subprocess.run([*COMPOSE, "up", "-d", "--no-deps", "--force-recreate", app],
                           capture_output=True, text=True, errors="replace", timeout=300)
    except (OSError, subprocess.SubprocessError, UnicodeDecodeError):
        r = None
    finally:
        if app == "hermes":
            verified = verify_hermes_ro_mounts(require_running=(r is not None and r.returncode == 0))
    if app == "hermes" and not verified:
        return None
    return r


def manifest_secrets_file():
    """Path to Manifest's 0600 secrets file once the manifest user exists (or tmpfs path under SOPS), or None."""
    return active_secret_path(MANIFEST_USER)


def manifest_durable_keys_valid(env):
    """True only when both durable Manifest keys are present as full 64-hex secrets."""
    return bool(MANIFEST_HEX_KEY.fullmatch(env.get("POSTGRES_PASSWORD", "")) and
                MANIFEST_HEX_KEY.fullmatch(env.get("MANIFEST_ENCRYPTION_KEY", "")))


def docker_container_absent(name):
    """True ONLY when `docker inspect` positively reports the container does not exist. Any daemon/timeout/OS error
    returns False (fail closed)."""
    try:
        r = subprocess.run(["docker", "inspect", "-f", "{{.State.Running}}", name],
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return False
    if r.returncode == 0:
        return False
    err = (r.stderr or "").lower()
    return "no such object" in err or "no such container" in err


def manifest_db_chain_safe():
    """True only when manifest user resolves, home is a symlink-free real directory (or absent), and db/ (if present)
    is a symlink-free readable directory."""
    try:
        home = app_home(MANIFEST_USER)
    except KeyError:
        return False
    try:
        home_fd = open_directory_chain(home)
    except FileNotFoundError:
        return True
    except OSError:
        return False
    try:
        try:
            db_fd = os.open("db", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=home_fd)
        except FileNotFoundError:
            return True
        try:
            os.listdir(db_fd)
            return True
        finally:
            os.close(db_fd)
    except OSError:
        return False
    finally:
        os.close(home_fd)


def manifest_has_durable_state():
    """Fail-closed check for prior Manifest deployment. Returns False ONLY with positive evidence of first bootstrap:
    resolved manifest user, readable non-symlink empty/absent DB folder (walking directory chain with O_NOFOLLOW),
    AND `docker inspect` positively reporting neither Manifest container exists."""
    try:
        home = app_home(MANIFEST_USER)
    except KeyError:
        return True
    try:
        home_fd = open_directory_chain(home)
    except FileNotFoundError:
        home_fd = None
    except OSError:
        return True
    if home_fd is not None:
        try:
            try:
                db_fd = os.open("db", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=home_fd)
            except FileNotFoundError:
                db_fd = None
            if db_fd is not None:
                try:
                    if os.listdir(db_fd):
                        return True
                finally:
                    os.close(db_fd)
        except OSError:
            return True
        finally:
            os.close(home_fd)
    for name in ("manifest-db", "manifest-gateway"):
        if not docker_container_absent(name):
            return True
    return False


def status():
    last = None
    if SUMMARY.is_file():
        for line in SUMMARY.read_text().splitlines():
            entry = json.loads(line)
            if entry["action"] == "host" and entry["result"] == "ok":
                last = entry
    print(f"vps-apply: last good host apply: {last['commit'][:12] + ' at ' + last['time'] if last else 'none'}")
    sops_on = sops_mode_enabled()
    if sops_on:
        print("vps-apply: sops tmpfs secrets: active")
    valkey_path = active_secret_path("valkey")
    valkey_present = valkey_path is not None and valkey_path.is_file()
    names = sorted(read_env(active_secret_path(OMNIROUTE_USER)))
    print(f"vps-apply: valkey password file: {'present' if valkey_present else 'absent'}")
    print(f"vps-apply: omniroute secrets: {', '.join(names) or 'none'}")
    docker = runtime() == "docker"
    for app in (*APP_NAMES, PAPERCLIP_USER, *((MANIFEST_USER, "hermes-qdrant") if docker else ())):
        try:
            sec_path = active_secret_path(app)
            names = ["no such user"] if sec_path is None else sorted(read_env(sec_path))
        except KeyError:
            names = ["no such user"]
        except OSError:
            names = ["unreadable"]
        print(f"vps-apply: {app} secrets: {', '.join(names) or 'none'}")
    print(f"vps-apply: runtime: {runtime()}")
    if docker:
        active = app_state("valkey")
    else:
        active = subprocess.run(["systemctl", "is-active", "valkey"], capture_output=True, text=True).stdout.strip()
    print(f"vps-apply: valkey: {active}")
    if active == "active" and valkey_present:
        print(f"vps-apply: valkey proof: {valkey_proof()}")
    units = [(c, c) for c in CONTAINERS[1:]] if docker else \
        [(app, unit) for app in APPS for unit in APP_UNITS.get(app, (app,))]
    proofs = {OMNIROUTE_USER: omniroute_proof, "openclaw": openclaw_proof,
              "hermes-qdrant": hermes_qdrant_proof, "hermes": hermes_proof,
              "paperclip-db": paperclip_db_proof, PAPERCLIP_USER: paperclip_proof,
              "manifest-db": manifest_db_proof, "manifest-gateway": manifest_gateway_proof, "caddy": caddy_proof}
    caddy_path = active_secret_path("caddy")
    for app, unit in units:
        if unit == "caddy" and (caddy_path is None or not caddy_path.is_file()):
            # The role leaves Caddy stopped until the owner's private values are on the host (the spec).
            caddy_label = "SOPS tmpfs caddy.env" if sops_on else "/etc/vps-apps/caddy.env"
            print(f"vps-apply: caddy: off (no {caddy_label} yet)")
            continue
        if unit in ("manifest-db", "manifest-gateway"):
            mf_sec = manifest_secrets_file()
            existed = mf_sec is not None and (mf_sec.exists() or mf_sec.is_symlink())
            read_failed = False
            try:
                mf_env = read_env(mf_sec) if mf_sec is not None else {}
            except OSError:
                mf_env = {}
                read_failed = True
            if read_failed or not manifest_db_chain_safe() or not manifest_durable_keys_valid(mf_env):
                if not read_failed and not existed and not manifest_has_durable_state():
                    # First apply creates the manifest user and Compose file before `vps-apply secrets` writes secrets.env.
                    print(f"vps-apply: {unit}: off (no manifest secrets.env yet)")
                else:
                    # Fail closed if secrets.env is missing/empty/truncated/symlinked or db chain is unsafe.
                    print(f"vps-apply: {unit}: {app_state(app, unit)}")
                    print(f"vps-apply: {unit} proof: FAIL (manifest secrets.env missing or incomplete after bootstrap)")
                continue
        state = app_state(app, unit)
        print(f"vps-apply: {unit}: {state}")
        if state == "active":
            print(f"vps-apply: {unit} proof: {proofs[unit]()}")
            if unit == "hermes":
                print(f"vps-apply: hermes sandbox proof: {hermes_sandbox_proof()}")
    print(f"vps-apply: backup proof: {backup_proof()}")


def backup_proof():
    """One line for vps-apply status from `vps-backup check-recent`: the passing backup's folder name, the fixed
    no-recent line, or the exception name. Never prints stderr or any path outside the backups folder."""
    try:
        r = subprocess.run([VPS_BACKUP, "check-recent"], capture_output=True, text=True, timeout=60)
        if r.returncode == 0:
            m = re.search(r"vps-backup: recent owner backup: (\S+): pass", r.stdout or "")
            if not m:
                raise ValueError("no folder name")
            return f"pass ({m.group(1)})"
        if r.returncode == 1:
            return "fail (no owner-run backup that passed in the last six hours)"
        raise RuntimeError("unexpected exit")
    except Exception as e:
        return f"fail (check-recent {type(e).__name__})"


def valkey_ask(lines):
    with socket.create_connection(("127.0.0.1", VALKEY_PORT), timeout=5) as c:
        c.sendall("".join(f"{x}\r\n" for x in lines).encode())
        # One simple-string or error reply per command; read until all have come or the server closes.
        out = b""
        while out.count(b"\r\n") < len(lines) and (chunk := c.recv(4096)):
            out += chunk
    return out.decode(errors="replace").splitlines()


def valkey_proof():
    """No password: refused. With the password: PONG. Prints neither the password nor Valkey's answer text."""
    try:
        text = read_regular_text(active_secret_path("valkey"))
    except OSError:
        return "FAIL: no password in the file"
    m = re.search(r"^requirepass (\S+)$", text, re.M)
    if not m:
        return "FAIL: no password in the file"
    try:
        bare = valkey_ask(["PING"])
        authed = valkey_ask([f"AUTH {m.group(1)}", "PING"])
    except OSError as e:
        return f"FAIL: {type(e).__name__}"
    refused = bool(bare) and bare[0].startswith("-NOAUTH")
    answered = authed[-1:] == ["+PONG"]
    return "pass (no password refused, password answered)" if refused and answered else \
        f"FAIL (no password refused: {refused}, password answered: {answered})"


def http_code(url):
    """The HTTP status of a GET, with no proxy and no credentials. The body is never read out."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(urllib.request.Request(url), timeout=5) as r:
            return r.status
    except urllib.error.HTTPError as e:
        e.close()
        return e.code


def omniroute_proof(base=None):
    """Health answers 200, and /v1/models with no API key is refused with 401 (REQUIRE_API_KEY=true)."""
    base = base or OMNIROUTE_URL
    try:
        health = http_code(f"{base}/api/health")
        bare = http_code(f"{base}/v1/models")
    except (OSError, ValueError) as e:
        return f"FAIL: {type(e).__name__}"
    return f"pass (health {health}, unauth /v1/models {bare})" if health == 200 and bare == 401 else \
        f"FAIL (health {health}, unauth /v1/models {bare}; want 200 and 401)"


def openclaw_proof(base=None):
    """The gateway's liveness endpoint /healthz answers 200 on the host's loopback publish."""
    base = base or OPENCLAW_URL
    try:
        code = http_code(f"{base}/healthz")
    except (OSError, ValueError) as e:
        return f"FAIL: {type(e).__name__}"
    return "pass (healthz 200)" if code == 200 else f"FAIL (healthz {code}; want 200)"


def paperclip_db_proof(port=None):
    """PostgreSQL answers on the host's loopback port: its reply to an SSLRequest is one byte, S or N. No sign-in,
    so no password is used; the database's password rule is the image's own."""
    port = port or PAPERCLIP_DB_PORT
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=5) as c:
            # SSLRequest: length 8, then the code 80877103 (PostgreSQL protocol, Message Formats).
            c.sendall((8).to_bytes(4, "big") + (80877103).to_bytes(4, "big"))
            reply = c.recv(1)
    except OSError as e:
        return f"FAIL: {type(e).__name__}"
    return f"pass (127.0.0.1:{int(port)} answers PostgreSQL)" if reply in (b"S", b"N") else \
        f"FAIL (127.0.0.1:{int(port)} is not PostgreSQL)"


def parse_time(text):
    """An ISO 8601 time as Hermes Agent or Docker writes it (Docker's has nanoseconds), or None."""
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)?", str(text).strip())
    if not m:
        return None
    zone = "+00:00" if m.group(3) in (None, "Z") else m.group(3)
    return datetime.fromisoformat(m.group(1) + (m.group(2) or "")[:7] + zone)


def container_started():
    """When Hermes Agent's container last started, from the runtime that runs it, or None."""
    if runtime() == "docker":
        return parse_time(docker_inspect("hermes", "{{.State.StartedAt}}"))
    try:
        r = subprocess.run(as_user("hermes", ["podman", "inspect", "-f", "{{.State.StartedAt}}", "hermes"]),
                           capture_output=True, text=True, timeout=30, cwd="/")
    except (KeyError, OSError, subprocess.SubprocessError):
        return None
    # Podman prints Go's time format: "2026-12-01 08:00:00.123456789 +0000 UTC".
    m = re.match(r"(\S+) (\S+) ([+-]\d\d)(\d\d)", r.stdout.strip())
    return parse_time(f"{m.group(1)}T{m.group(2)}{m.group(3)}:{m.group(4)}") if m else None


def hermes_proof(path=None, started=None):
    """Hermes Agent publishes no port, so its proof is its own gateway state file: `running`, written since its
    container last started, so a state left by an earlier run does not count. It prints no part of the file; a FAIL
    adds only the container's restart count under Docker and the seconds from its start to the state's write."""
    path = path or app_home("hermes") / HERMES_STATE
    started = started or container_started()
    try:
        doc = json.loads(Path(path).read_text())
    except (OSError, ValueError) as e:
        return f"FAIL: {type(e).__name__}"
    state = doc.get("gateway_state") if isinstance(doc, dict) else None
    updated = parse_time(doc.get("updated_at", "")) if isinstance(doc, dict) else None
    fresh = bool(updated and started and updated >= started)
    if state == "running" and fresh:
        return "pass (gateway running, state written since the container started)"
    more = ""
    if runtime() == "docker" and (restarts := docker_inspect("hermes", "{{.RestartCount}}")).isdigit():
        more += f", restarts: {restarts}"
    if updated and started:
        more += f", age_s: {int((updated - started).total_seconds())}"
    return f"FAIL (gateway running: {state == 'running'}, written since start: {fresh}{more})"


def hermes_sandbox_proof(data=None):
    """Every Hermes profile holds its terminal in bubblewrap, with the sandbox plugin enabled and home_default_deny
    all. Its config.yaml, parsed as YAML, has terminal.backend bubblewrap, terminal.cwd the shared sandbox cwd,
    plugins.entries.bubblewrap.enabled true, plugins.entries.bubblewrap.settings.home_default_deny all,
    plugins.entries.bubblewrap.settings.profile restricted (workspace for builder, network for ops and researcher),
    each at its own key, and the plugin is a real folder in the profile's own plugins folder, where
    `hermes plugins install` puts it: a plugin symlink (the old hand-made link) fails. memory.provider may be empty or
    name a provider for a reviewed memory experiment; the baseline config.yaml keeps it "". The hermes user writes
    this folder, so nothing is followed through a symlink: a symlinked data, profiles, profile or plugins folder or
    config.yaml fails, as does a profile folder with no config.yaml (a left-over bench folder). Prints profile names
    only, never a value."""
    try:
        import yaml
    except ImportError:
        return "FAIL (no PyYAML to read the profiles' config.yaml)"
    data = Path(data) if data else app_home("hermes") / HERMES_DATA
    dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fds = []

    def opendir(name, fd):
        """A real folder's fd, None if absent, or "symlink" for a symlink or a non-folder."""
        try:
            mode = os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode
        except FileNotFoundError:
            return None
        if not stat.S_ISDIR(mode):
            return "symlink"
        fds.append(os.open(name, dir_flags, dir_fd=fd))
        return fds[-1]

    def at(doc, key):
        for k in key.split("."):
            doc = doc.get(k) if isinstance(doc, dict) else None
        return doc

    try:
        try:
            fds.append(open_directory_chain(data))
        except (OSError, ValueError):
            return "FAIL (no data folder, or a symlink in its path)"
        homes, bad, total = [("default", fds[-1], True)], [], 1
        named = opendir("profiles", fds[0])
        if named == "symlink":
            return "FAIL (the profiles folder is a symlink or not a folder)"
        safe = lambda s: s.encode("unicode_escape").decode("ascii")
        for name in sorted(os.listdir(named)) if isinstance(named, int) else ():
            if stat.S_ISLNK(os.stat(name, dir_fd=named, follow_symlinks=False).st_mode):
                bad.append(f"{safe(name)}: symlink")
                total += 1
            elif name == ".deleted":
                continue
            elif isinstance(home := opendir(name, named), int):
                homes.append((name, home, False))
                total += 1
        shared = opendir("plugins", fds[0])
        shared_ok = isinstance(shared, int) and isinstance(opendir("bubblewrap", shared), int)
        for name, home, is_root in homes:
            label = name if is_root else safe(f"profiles/{name}" if name == "default" else name)
            try:
                fd = os.open("config.yaml", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=home)
            except FileNotFoundError:
                bad.append(f"{label}: no config")
                continue
            except OSError:
                bad.append(f"{label}: config symlink")
                continue
            with os.fdopen(fd, encoding="utf-8") as f:
                if not stat.S_ISREG(os.fstat(fd).st_mode):
                    bad.append(f"{label}: config symlink")
                    continue
                try:
                    doc = yaml.safe_load(f)
                except (yaml.YAMLError, UnicodeDecodeError):
                    doc = None
            if not isinstance(doc, dict):
                bad.append(f"{label}: config")
                continue

            plugins = shared if is_root else opendir("plugins", home)
            if at(doc, "terminal.backend") != "bubblewrap":
                bad.append(f"{label}: backend")
            elif at(doc, "terminal.cwd") != HERMES_SANDBOX_CWD:
                bad.append(f"{label}: cwd")
            elif at(doc, "plugins.entries.bubblewrap.settings.home_default_deny") != "all":
                bad.append(f"{label}: home_default_deny")
            elif at(doc, "plugins.entries.bubblewrap.settings.profile") != (
                    "restricted" if is_root else
                    ("network" if name in HERMES_SANDBOX_NETWORK_PROFILES else
                     ("workspace" if name in HERMES_SANDBOX_WORKSPACE_PROFILES else "restricted"))):
                bad.append(f"{label}: profile")
            elif at(doc, "plugins.entries.bubblewrap.enabled") is not True:
                bad.append(f"{label}: plugin enabled")
            elif not shared_ok or not isinstance(plugins, int):
                bad.append(f"{label}: plugin")
            elif not is_root:
                try:
                    ok = stat.S_ISDIR(os.stat("bubblewrap", dir_fd=plugins, follow_symlinks=False).st_mode)
                except OSError:
                    ok = False
                if not ok:
                    bad.append(f"{label}: plugin")
    except OSError:
        return "FAIL (a profile folder changed while it was read)"
    finally:
        for fd in fds:
            os.close(fd)
    if not bad:
        return f"pass ({total}/{total} profiles: terminal.backend bubblewrap, home_default_deny all, profile parity)"
    return f"FAIL ({total - len(bad)}/{total} profiles; {', '.join(bad)})"


def compose_env(name):
    """One value of /opt/vps-apps/.env (no secret is in it), or None."""
    return read_env(COMPOSE_ENV).get(name)


def caddy_proof(address=None, domain=None, port=443):
    """Caddy's own health check is healthy, and its 443 on the tailnet address answers TLS with a certificate for a
    name under the domain. Neither the address nor the domain is printed."""
    health = docker_inspect("caddy", "{{.State.Health.Status}}") if address is None else "healthy"
    address = address or compose_env("TAILNET_IPV4")
    domain = domain or read_env(active_secret_path("caddy")).get("VPS_DOMAIN")
    if not address or not domain:
        return "FAIL (no tailnet address or domain on this host)"
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    # Staging certificates are not trusted, and the trust check is the manual one; this proves Caddy serves TLS.
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    try:
        with socket.create_connection((address, port), timeout=10) as raw, \
                ctx.wrap_socket(raw, server_hostname=f"omniroute.{domain}") as tls:
            cert = tls.getpeercert(binary_form=True)
    except (OSError, ValueError) as e:
        return f"FAIL (health {health or 'none'}, TLS: {type(e).__name__})"
    return "pass (healthy, TLS on the tailnet address)" if health == "healthy" and cert else \
        f"FAIL (health {health or 'none'}, certificate: {bool(cert)})"


def find_key(doc, key):
    """The first value of `key` anywhere in a parsed JSON document, or None."""
    if isinstance(doc, dict):
        if key in doc:
            return doc[key]
        doc = list(doc.values())
    if isinstance(doc, list):
        for item in doc:
            if (found := find_key(item, key)) is not None:
                return found
    return None


def paperclip_proof(base=None):
    """/api/health answers 200 and names authenticated mode (D-0046 rule 20). Only the status and whether the mode
    matched are printed, never the body."""
    base = base or PAPERCLIP_URL
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(urllib.request.Request(f"{base}/api/health"), timeout=5) as r:
            code, raw = r.status, r.read(65536)
    except urllib.error.HTTPError as e:
        code, raw = int(e.code), b""
        e.close()
    except (OSError, ValueError) as e:
        return f"FAIL: {type(e).__name__}"
    try:
        authenticated = find_key(json.loads(raw), "deploymentMode") == "authenticated"
    except ValueError:
        authenticated = False
    return "pass (health 200, authenticated mode)" if code == 200 and authenticated else \
        f"FAIL (health {int(code)}, authenticated mode: {authenticated}; want 200 and True)"


def hermes_qdrant_proof():
    """hermes-qdrant publishes no host port: healthy, unauthenticated /collections 401/403, and authenticated 200.
    The key travels on stdin to a bash /dev/tcp probe inside the container; it is never in argv, env or output."""
    health = docker_inspect("hermes-qdrant", "{{.State.Health.Status}}")
    if health != "healthy":
        return f"FAIL (health {health or 'none'})"
    try:
        env = read_env(active_secret_path("hermes-qdrant"))
    except (KeyError, OSError):
        return "FAIL (healthy, qdrant secrets unreadable)"
    key = env.get("QDRANT__SERVICE__API_KEY", "")
    if not isinstance(key, str) or not HERMES_QDRANT_HEX_KEY.fullmatch(key):
        return "FAIL (healthy, missing or invalid QDRANT__SERVICE__API_KEY)"
    try:
        r = subprocess.run(["docker", "exec", "-i", "hermes-qdrant", "bash", "-c", HERMES_QDRANT_PROBE_SCRIPT],
                           input=f"{key}\n", capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError) as e:
        return f"FAIL (healthy, probe: {type(e).__name__})"
    m = re.fullmatch(r"(\d{3}) (\d{3})", (r.stdout or "").strip()) if r.returncode == 0 else None
    if not m:
        return "FAIL (healthy, probe gave no answer)"
    u, a = m.group(1), m.group(2)
    if u in ("401", "403") and a == "200":
        return f"pass (healthy, unauth /collections {u}, authed /collections {a})"
    return f"FAIL (healthy, unauth /collections {u}, authed /collections {a}; want 401/403 and 200)"


def ensure_shared_cross_harness_collection():
    """Make HERMES_SHARED_COLLECTION in hermes-qdrant if it is missing; an existing one is left as it is. Returns
    `present`, `created` or `FAIL (...)`. The key goes on stdin, never argv, env or output."""
    try:
        key = read_env(active_secret_path("hermes-qdrant")).get("QDRANT__SERVICE__API_KEY", "")
    except (KeyError, OSError):
        return "FAIL (qdrant secrets unreadable)"
    if not HERMES_QDRANT_HEX_KEY.fullmatch(key):
        return "FAIL (missing or invalid QDRANT__SERVICE__API_KEY)"
    try:
        r = subprocess.run(["docker", "exec", "-i", "hermes-qdrant", "bash", "-c", HERMES_QDRANT_COLLECTION_SCRIPT,
                            "ensure-collection", HERMES_SHARED_COLLECTION, HERMES_SHARED_COLLECTION_BODY],
                           input=f"{key}\n", capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as e:
        return f"FAIL ({type(e).__name__})"
    answer = (r.stdout or "").strip()
    if r.returncode == 0 and answer in ("present", "created"):
        return answer
    codes = re.fullmatch(r"failed (\d{3}) (\d{3}|-)", answer)
    return f"FAIL (GET {codes.group(1)}, PUT {codes.group(2)})" if codes else "FAIL (no answer)"


def manifest_db_proof():
    """manifest-db publishes no host port (internal network only), so its proof is its Docker health status."""
    health = docker_inspect("manifest-db", "{{.State.Health.Status}}")
    return "pass (healthy)" if health == "healthy" else f"FAIL (health {health or 'none'})"


def manifest_gateway_proof(base=None):
    """/api/v1/health answers 200 with status=healthy on the loopback publish. Never prints the body."""
    base = base or MANIFEST_URL
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        with opener.open(urllib.request.Request(f"{base}/api/v1/health"), timeout=5) as r:
            code, raw = r.status, r.read(65536)
    except urllib.error.HTTPError as e:
        code, raw = int(e.code), b""
        e.close()
    except (OSError, ValueError) as e:
        return f"FAIL: {type(e).__name__}"
    try:
        healthy = find_key(json.loads(raw), "status") == "healthy"
    except ValueError:
        healthy = False
    return "pass (health 200, healthy)" if code == 200 and healthy else \
        f"FAIL (health {int(code)}, healthy: {healthy}; want 200 and True)"


def acquire_lock(lock_name):
    """Acquire an exclusive non-blocking lock file under WORK without following symlinks."""
    WORK.mkdir(mode=0o700, parents=True, exist_ok=True)
    parent_fd = open_directory_chain(WORK)
    try:
        fd = os.open(lock_name, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600, dir_fd=parent_fd)
    finally:
        os.close(parent_fd)
    lock = os.fdopen(fd, "w")
    try:
        if not stat.S_ISREG(os.fstat(lock.fileno()).st_mode):
            lock.close()
            die("lock path is not a regular file")
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        lock.close()
        die("another vps-apply run is going; try again when it ends")
    return lock


def vitals():
    """Read-only host vitals: memory (free -m), disk (df -h /), and load (uptime). Never prints secrets or host identity."""
    checks = (
        ("memory (free -m)", ["free", "-m"]),
        ("disk (df -h /)", ["df", "-h", "/"]),
        ("load (uptime)", ["uptime"]),
    )
    ok = True
    for label, argv in checks:
        print(f"vps-apply: vitals: {label}")
        try:
            r = subprocess.run(argv, capture_output=True, text=True, timeout=15)
        except (OSError, subprocess.SubprocessError) as e:
            print(f"vps-apply: vitals: {label}: FAIL ({type(e).__name__})", file=sys.stderr)
            ok = False
            continue
        if r.stdout:
            print(r.stdout.rstrip())
        if r.returncode != 0:
            print(f"vps-apply: vitals: {label}: FAIL (exit {r.returncode})", file=sys.stderr)
            ok = False
    if not ok:
        sys.exit(1)


def main(argv):
    if os.geteuid() != 0:
        die("run it through sudo", 2)
    WORK.mkdir(mode=0o700, parents=True, exist_ok=True)
    # `status` and `vitals` only read, so they take no lock: vps-backup runs `status` for its proofs inside a `host` run.
    # `host` and `secrets*` use separate lock files (`host.lock` vs `secrets.lock`) so `vps-apply host` running
    # Ansible tasks (`vps-apps-secrets.service` / `vps-apply secrets migrate`) never deadlocks against itself
    # while concurrent `host` runs or concurrent `secrets*` runs stay strictly serialized.
    lock = None
    try:
        match argv:
            case ["host", commit]:
                lock = acquire_lock("host.lock")
                host(commit)
            case ["secrets"]:
                lock = acquire_lock("secrets.lock")
                make_secrets(rotate=False)
            case ["secrets", "rotate"]:
                lock = acquire_lock("secrets.lock")
                make_secrets(rotate=True)
            case ["secrets", "decrypt"]:
                lock = acquire_lock("secrets.lock")
                sops_decrypt_all()
            case ["secrets", "migrate"]:
                lock = acquire_lock("secrets.lock")
                sops_migrate_all()
            case ["secrets", "export-legacy"]:
                lock = acquire_lock("secrets.lock")
                sops_export_legacy()
            case ["secrets", "wipe-tmpfs"]:
                lock = acquire_lock("secrets.lock")
                sops_wipe_tmpfs()
            case ["status"]:
                status()
            case ["vitals"]:
                vitals()
            case _:
                die(USAGE, 2)
    finally:
        if lock is not None:
            lock.close()


if __name__ == "__main__":
    main(sys.argv[1:])
