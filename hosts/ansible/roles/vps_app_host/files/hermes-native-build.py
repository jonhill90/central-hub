#!/usr/bin/env python3
"""Build Hermes's profiles, skills and plugins from git with Hermes's own commands (runbook
hermes-orchestration-and-sandboxes.md, "Native build").

  hermes-native-build.py <hermes dir> <skills JSON> [<qdrant secrets file>]

<hermes dir> is hosts/vps-apps/hermes: profiles/<name>/ (distribution.yaml, config.yaml, SOUL.md), skills/<name>/
(Central Hub's own skills) and hermes-pack.yaml (the pinned plugins). <skills JSON> lists the curated skills the
Hermes image ships, as paths under /opt/hermes such as "skills/software-development/github". <qdrant secrets file>
is the host-side 0600 qdrant.env holding QDRANT__SERVICE__API_KEY; it is read on the host and written only into
each remote-Mem0 profile's 0600 mem0.json (never printed, never in a container or sandbox env).

Role vps_app_host runs this as root on the VPS. Everything that changes Hermes runs inside the container as the
hermes user (`docker exec -u hermes hermes ...`), so root never writes through a folder the hermes user owns.
  1. Profiles. Every named profile (architect, builder, verifier, ops, researcher, curator) is installed with `hermes profile install <dir> --force -y` when the profile is
     missing or any key of the distribution's config.yaml, or its SOUL.md, differs from the live one. A profile that
     ships SOUL.md.proposed and no SOUL.md is installed without writing SOUL.md (a person promotes the proposal). Then
     this waits for the installer's background plugin copies (plugins/.install-*, not its .install-metadata.json) to finish. `hermes profile install` refuses
     the name default, so default gets each differing key with `hermes config set` and its SOUL.md written.
     On-host `mcp_servers` stay out of git (D-0013): `architect`, `researcher`, `curator` and `ops` preserve their
     non-managed `mcp_servers` across distribution reinstalls and derive a read-only `hub-mcp` entry (pinned to the
     27-tool read-only `tools.include` allowlist) from `default`'s live `mcp_servers.hub-mcp` when present; `builder`
     and `verifier` never receive `hub-mcp` and are held strictly at `mcp_servers: {}`.
  2. Skills. Every profile keeps the bundled-skill opt-out (.no-bundled-skills). A skills JSON list is the fleet.
     A mapping {"fleet": [...], "profiles": {name: [...]}} adds per-profile image skills. skill-audiences.yaml limits
     a Central Hub skill to named profiles; unlisted skills are fleet-wide and are also synced onto live dynamically
     forged profiles (without removals, leaving differently named custom skills, SOUL.md, and config.yaml untouched).
     An obsolete paperclip-bridge directory is removed from Git-managed profiles when it is a real folder. Other skills
     (an agent's own) are kept.
  3. Plugins. Plugin symlinks (the old hand-made bubblewrap link) are removed; each pack plugin a profile gets is
     installed at its pinned SHA with `hermes -p <p> plugins install <catalog> --ref <sha> --enable --yes-deps`,
     unless .install-metadata.json already records that SHA (then it is only enabled when needed); bundled plugins
     are enabled; `absent` plugins are removed; `disabled_bundled` plugins are disabled only when they are enabled.
     Local repo plugins (plugins/<name>/plugin.yaml) are copied onto the profiles named in plugin-audiences.yaml
     (default only when that file is absent) and enabled there. After any plugin install or removal,
     `hermes pm install venv` runs once.
  4. Memory provider config. Hermes classifies mem0.json as a credential path, so `hermes profile install` never
     copies it. When a profile's config.yaml selects `memory.provider: mem0`, the build validates the profile's
     declared mem0.json (mode oss, OmniRoute OpenAI-compatible LLM and embedder, Qdrant at exactly the internal
     hermes-qdrant host and port or the profile's own local path, in collection hermes_<profile>, no cloud key or host, no
     other selector) and writes it to the
     profile home as 0600 through FSOPS, then sets non-secret MEM0_TELEMETRY=false in the profile .env. An
     existing mem0.json is rewritten when its bytes differ or its mode is not exactly 0600. A missing, invalid
     or inconsistent file stops the build before any write (fail closed).
Prints `changed: ...` for each change (the role restarts the gateway on one) and never prints a value from a
profile's config. Exits 0 with nothing done when Hermes has no data yet (a host before its first start).
"""
import copy
import io
import ipaddress
import json
import math
import re
import subprocess
import sys
import tarfile
import time
from pathlib import Path
from urllib.parse import urlsplit

import yaml

CONTAINER = "hermes"
DATA = "/opt/data"
SHA = re.compile(r"^[0-9a-f]{40}$")
QDRANT_KEY_RE = re.compile(r"^[0-9a-f]{64}$")
NAME = re.compile(r"^[a-z0-9][a-z0-9-]*$")
SETTLE_SECONDS = 180
IMAGE = "/opt/hermes"
PYTHON = IMAGE + "/.venv/bin/python3"
OPT_OUT = ("This profile opted out of bundled-skill seeding (`hermes skills opt-out`).\n"
           "Written by role vps_app_host: Central Hub seeds a curated set instead.\n")
# Pack names whose image manifest id differs. Disable every id that is actually enabled.
BUNDLED_DISABLE_ALIASES = {"browser-browseruse": ("browser-browseruse", "browser-browser-use")}

# Runs inside the container as the hermes user. Every path below a profile home is opened one component at a time
# with O_NOFOLLOW (dir_fd), so a symlinked folder anywhere on the way is refused, never followed; new files are made
# with O_CREAT | O_EXCL | O_NOFOLLOW under a random name and renamed into place in their verified folder.
#   skills <home> <tmp> <pairs JSON>   copy each skill folder into <home>/skills/<rel> when absent or different
#   write <home> <name> [mode]         write stdin to <home>/<name> atomically (mode 0600, 0640 or 0644, default 0644)
#   filemode <home> <name>             print the file's octal permission bits ("0600"), or "N" when absent
#   plugins <home> <names JSON>        print {name: dir|empty|missing|symlink|other} for <home>/plugins/<name>
#   envkey <home> <VAR>                ensure <home>/.env carries <VAR> from os.environ (0600, atomic, never printed)
#   envset <home> <VAR> <value>        ensure <home>/.env carries a non-secret literal <VAR>=<value> (0600, atomic)
#   envdrop <home> <VAR>               remove <VAR> from <home>/.env if present (0600, atomic, never prints values)
#   live_profiles <home>               print JSON list of real non-symlink profile names with regular config.yaml
#   local_plugins <home> <tmp> <names> copy local plugin folders from <tmp> into <home>/plugins/<name> when absent/diff
FSOPS = r"""
import json, os, re, secrets, shutil, stat, sys
D = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
def die(msg):
    print("hermes-native-build: " + msg, file=sys.stderr)
    sys.exit(3)
def walk(path, create=False):
    fd = os.open("/", D)
    for part in [x for x in path.split("/") if x]:
        if part in (".", ".."):
            die(f"refusing a path with . or ..: {path}")
        try:
            nfd = os.open(part, D, dir_fd=fd)
        except FileNotFoundError:
            if not create:
                os.close(fd)
                return None
            os.mkdir(part, 0o755, dir_fd=fd)
            nfd = os.open(part, D, dir_fd=fd)
        except OSError:
            die(f"refusing to follow a symlink or non-folder in {path} (at {part})")
        os.close(fd)
        fd = nfd
    return fd
def kind(name, fd):
    try:
        m = os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode
    except FileNotFoundError:
        return None
    return "link" if stat.S_ISLNK(m) else "dir" if stat.S_ISDIR(m) else "file" if stat.S_ISREG(m) else "other"
def newfile(fd, data, mode=0o644):
    tmp = f".hnb-{secrets.token_hex(8)}"
    f = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode, dir_fd=fd)
    os.fchmod(f, mode)
    with os.fdopen(f, "wb") as out:
        out.write(data)
    return tmp
def has_link(dfd):
    for entry in os.listdir(dfd):
        k = kind(entry, dfd)
        if k == "link":
            return True
        if k == "dir":
            sub = os.open(entry, D, dir_fd=dfd)
            try:
                if has_link(sub):
                    return True
            finally:
                os.close(sub)
    return False
def same(src, dfd):
    # True when the real folder at dfd holds exactly src's files and folders, byte for byte, with no symlink.
    # Regular runtime Python bytecode (__pycache__ / .pyc) is ignored, but symlinked bytecode (including nested
    # entries inside __pycache__) is never ignored.
    for entry in os.listdir(dfd):
        if entry == "__pycache__" or entry.endswith(".pyc"):
            k = kind(entry, dfd)
            if k == "link":
                return False
            if entry == "__pycache__" and k == "dir":
                sub = os.open(entry, D, dir_fd=dfd)
                try:
                    if has_link(sub):
                        return False
                finally:
                    os.close(sub)
    want = sorted(n for n in os.listdir(src) if n != "__pycache__" and not n.endswith(".pyc"))
    got = sorted(n for n in os.listdir(dfd) if n != "__pycache__" and not n.endswith(".pyc"))
    if got != want:
        return False
    for n in want:
        k, sp = kind(n, dfd), os.path.join(src, n)
        if os.path.islink(sp):
            die(f"the skill source {sp} is a symlink")
        if os.path.isdir(sp):
            if k != "dir":
                return False
            sub = os.open(n, D, dir_fd=dfd)
            try:
                if not same(sp, sub):
                    return False
            finally:
                os.close(sub)
        else:
            if k != "file":
                return False
            f = os.open(n, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
            with os.fdopen(f, "rb") as a, open(sp, "rb") as b:
                if a.read() != b.read():
                    return False
    return True
def copy(src, dfd):
    for n in sorted(os.listdir(src)):
        sp = os.path.join(src, n)
        if os.path.islink(sp):
            die(f"the skill source {sp} is a symlink")
        if n == "__pycache__" or n.endswith(".pyc"):
            continue
        if os.path.isdir(sp):
            os.mkdir(n, 0o755, dir_fd=dfd)
            sub = os.open(n, D, dir_fd=dfd)
            try:
                copy(sp, sub)
            finally:
                os.close(sub)
        elif os.path.isfile(sp):
            with open(sp, "rb") as f:
                os.rename(newfile(dfd, f.read()), n, src_dir_fd=dfd, dst_dir_fd=dfd)
cmd, home = sys.argv[1], sys.argv[2]
hfd = walk(home)
if cmd == "guard":
    # Every folder from / down to home is real (or home does not exist yet); a symlink anywhere stops the build.
    sys.exit(0)
if cmd == "read":
    # "F" and the file's bytes, or "N" when the folder or file does not exist; a symlink or non-file dies.
    name = sys.argv[3]
    k = None if hfd is None else kind(name, hfd)
    if k is None:
        sys.stdout.write("N")
        sys.exit(0)
    if k != "file":
        die(f"{home}/{name} is a symlink or not a file; refusing to read it")
    with os.fdopen(os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=hfd), "rb") as f:
        sys.stdout.buffer.write(b"F" + f.read())
    sys.exit(0)
if cmd == "filemode":
    # "N" when the file does not exist, else the exact permission bits ("0644"). A symlink or non-file dies.
    name = sys.argv[3]
    k = None if hfd is None else kind(name, hfd)
    if k is None:
        sys.stdout.write("N")
        sys.exit(0)
    if k != "file":
        die(f"{home}/{name} is a symlink or not a file; refusing to read its mode")
    st = os.stat(name, dir_fd=hfd, follow_symlinks=False)
    sys.stdout.write(f"{stat.S_IMODE(st.st_mode):04o}")
    sys.exit(0)
if hfd is None:
    die(f"profile home {home} is missing")
if cmd == "write":
    name = sys.argv[3]
    mode = int(sys.argv[4], 8) if len(sys.argv) > 4 and sys.argv[4] else 0o644
    if mode not in (0o600, 0o640, 0o644):
        die(f"refusing unsupported mode {mode:o} for {name}")
    if kind(name, hfd) not in (None, "file"):
        die(f"{home}/{name} is a symlink or not a file")
    os.rename(newfile(hfd, sys.stdin.buffer.read(), mode), name, src_dir_fd=hfd, dst_dir_fd=hfd)
elif cmd == "plugins":
    pfd = walk(home + "/plugins")
    out = {}
    for n in json.loads(sys.argv[3]):
        k = None if pfd is None else kind(n, pfd)
        if k == "dir":
            sub = os.open(n, D, dir_fd=pfd)
            k = "dir" if os.listdir(sub) else "empty"
            os.close(sub)
        out[n] = {None: "missing", "link": "symlink"}.get(k, k)
    print(json.dumps(out))
elif cmd == "skills":
    tmp, pairs = sys.argv[3], json.loads(sys.argv[4])
    removals = json.loads(sys.argv[5]) if len(sys.argv) > 5 else ["paperclip-bridge"]
    k = kind(".no-bundled-skills", hfd)
    if k == "link" or k == "other" or k == "dir":
        die(f"{home}/.no-bundled-skills is a symlink or not a file")
    if k is None:
        os.rename(newfile(hfd, os.environ["OPT_OUT"].encode()), ".no-bundled-skills", src_dir_fd=hfd, dst_dir_fd=hfd)
        print("changed: opt-out")
    for src, rel in pairs:
        src = src.replace("@tmp", tmp)
        if os.path.islink(src) or not os.path.isdir(src):
            die(f"the skill source {src} is missing or a symlink")
        parent_rel, leaf = os.path.split(rel)
        pfd = walk(f"{home}/skills/{parent_rel}".rstrip("/"), create=True)
        k = kind(leaf, pfd)
        if k == "dir":
            sub = os.open(leaf, D, dir_fd=pfd)
            try:
                if same(src, sub):
                    continue
            finally:
                os.close(sub)
        elif k is not None:
            die(f"{home}/skills/{rel} is a symlink or not a folder; refusing to replace it")
        stage = f".hnb-{secrets.token_hex(8)}"
        os.mkdir(stage, 0o755, dir_fd=pfd)
        sfd = os.open(stage, D, dir_fd=pfd)
        try:
            copy(src, sfd)
        finally:
            os.close(sfd)
        if k == "dir":
            shutil.rmtree(leaf, dir_fd=pfd)
        os.rename(stage, leaf, src_dir_fd=pfd, dst_dir_fd=pfd)
        print("changed: skill " + rel)
    # Obsolete or excluded skills are removed only when they are real folders. A symlink is refused, never followed.
    sroot = walk(home + "/skills")
    if sroot is not None:
        try:
            for leaf in removals:
                if not leaf or "/" in leaf or leaf in (".", ".."):
                    die(f"bad skill removal name {leaf!r}")
                k = kind(leaf, sroot)
                if k is None:
                    continue
                if k != "dir":
                    die(home + "/skills/" + leaf + " is a symlink or not a folder; refusing to remove it")
                shutil.rmtree(leaf, dir_fd=sroot)
                print("changed: removed skill " + leaf)
        finally:
            os.close(sroot)
elif cmd in ("envkey", "envset"):
    var = sys.argv[3]
    if cmd == "envkey":
        val = os.environ.get(var, "")
    else:
        val = sys.argv[4]
    if not re.match(r"^[A-Z][A-Z0-9_]*$", var or ""):
        die(f"refusing bad environment variable name {var!r}")
    if not val:
        sys.exit(0)
    if any(ord(c) < 0x20 or c in "\u0085\u2028\u2029" for c in val):
        die(f"refusing control or line-break character in value for {var}")
    raw_bytes = b""
    existing_mode = None
    try:
        f = os.open(".env", os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0), dir_fd=hfd)
    except FileNotFoundError:
        f = None
    if f is not None:
        try:
            st = os.fstat(f)
            if not stat.S_ISREG(st.st_mode):
                die(f"{home}/.env is not a regular file")
            existing_mode = st.st_mode & 0o777
            fh = os.fdopen(f, "rb")
        except Exception:
            os.close(f)
            raise
        with fh:
            raw_bytes = fh.read()
    text = raw_bytes.decode("utf-8", errors="replace")
    lines = text[:-1].split("\n") if text.endswith("\n") else (text.split("\n") if text else [])
    pat = re.compile(rf"^\s*(?:export\s+)?{re.escape(var)}\s*=")
    want_line = f"{var}={val}"
    out = []
    found = False
    for line in lines:
        if pat.match(line):
            if not found:
                out.append(want_line)
                found = True
        else:
            out.append(line)
    if not found:
        out.append(want_line)
    new_text = ("\n".join(out) + "\n").encode("utf-8")
    if existing_mode == 0o600 and raw_bytes == new_text:
        sys.exit(0)
    tmp = newfile(hfd, new_text, mode=0o600)
    os.rename(tmp, ".env", src_dir_fd=hfd, dst_dir_fd=hfd)
    print(f"changed: {cmd} {var}")
elif cmd == "envdrop":
    var = sys.argv[3]
    if not re.match(r"^[A-Z][A-Z0-9_]*$", var):
        die(f"refusing invalid env var name {var!r}")
    try:
        f = os.open(".env", os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0), dir_fd=hfd)
    except FileNotFoundError:
        sys.exit(0)
    try:
        st = os.fstat(f)
        if not stat.S_ISREG(st.st_mode):
            die(f"{home}/.env is not a regular file")
        fh = os.fdopen(f, "rb")
    except Exception:
        os.close(f)
        raise
    with fh:
        raw_bytes = fh.read()
    text = raw_bytes.decode("utf-8", errors="replace")
    lines = text[:-1].split("\n") if text.endswith("\n") else (text.split("\n") if text else [])
    pat = re.compile(r"^\s*(?:export\s+)?[\x27\x22]?" + re.escape(var) + r"[\x27\x22]?\s*=")
    out = [line for line in lines if not pat.match(line)]
    if len(out) == len(lines):
        sys.exit(0)
    new_text = ("\n".join(out) + "\n").encode("utf-8") if out else b""
    tmp = newfile(hfd, new_text, mode=0o600)
    os.rename(tmp, ".env", src_dir_fd=hfd, dst_dir_fd=hfd)
    print(f"changed: {cmd} {var}")
elif cmd == "live_profiles":
    pfd = walk(home + "/profiles")
    out = []
    if pfd is not None:
        try:
            for n in sorted(os.listdir(pfd)):
                if n == ".deleted" or not re.match(r"^[a-z0-9][a-z0-9_-]{0,63}$", n):
                    continue
                if kind(n, pfd) != "dir":
                    continue
                sub = os.open(n, D, dir_fd=pfd)
                try:
                    if kind("config.yaml", sub) == "file":
                        out.append(n)
                finally:
                    os.close(sub)
        finally:
            os.close(pfd)
    print(json.dumps(out))
elif cmd == "local_plugins":
    tmp, names = sys.argv[3], json.loads(sys.argv[4])
    pfd = walk(home + "/plugins", create=True)
    try:
        for n in names:
            if not n or "/" in n or n in (".", ".."):
                die(f"bad local plugin name {n!r}")
            src = os.path.join(tmp, n)
            if os.path.islink(src) or not os.path.isdir(src):
                die(f"local plugin source {src} is missing or a symlink")
            k = kind(n, pfd)
            if k == "dir":
                sub = os.open(n, D, dir_fd=pfd)
                try:
                    if same(src, sub):
                        continue
                finally:
                    os.close(sub)
            elif k is not None:
                die(f"{home}/plugins/{n} is a symlink or not a folder; refusing to replace it")
            stage = f".hnb-plug-{secrets.token_hex(8)}"
            os.mkdir(stage, 0o755, dir_fd=pfd)
            sfd = os.open(stage, D, dir_fd=pfd)
            try:
                copy(src, sfd)
            finally:
                os.close(sfd)
            if k == "dir":
                shutil.rmtree(n, dir_fd=pfd)
            os.rename(stage, n, src_dir_fd=pfd, dst_dir_fd=pfd)
            print("changed: local plugin " + n)
    finally:
        os.close(pfd)
else:
    die(f"unknown command {cmd}")
"""


class Build:
    def __init__(self, root, skills, qdrant_secrets_file=None):
        self.root = Path(root)
        self.skills = skills
        self.qdrant_secrets_file = qdrant_secrets_file
        self.changed = []
        self.venv = False
        self.memory = {}

    # Talking to the container, always as the hermes user.
    def sh(self, script, *args, stdin=None, check=True, redact_stderr=False):
        argv = ["docker", "exec", "-i", "-u", "hermes", CONTAINER, "sh", "-c", script, "sh", *args]
        r = subprocess.run(argv, input=stdin if stdin is not None else b"", capture_output=True)
        if check and r.returncode != 0:
            if redact_stderr:
                # Never forward any container stderr on config-bearing operations; map known exit
                # codes locally so forged prefixes cannot disclose config values.
                if r.returncode == 3:
                    detail = "(exit 3: refused symlink, non-file, or unsupported mode; stderr suppressed)"
                else:
                    detail = f"(exit {r.returncode}; stderr suppressed)"
            else:
                detail = r.stderr.decode(errors="replace")[-2000:]
            raise SystemExit(f"hermes-native-build: a step inside the container failed: {script.split()[0]} ...\n"
                             + detail)
        return r

    def hermes(self, profile, *args, check=True):
        p = [] if profile == "default" else ["-p", profile]
        argv = ["docker", "exec", "-u", "hermes", CONTAINER, "hermes", *p, *args]
        r = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        if check and r.returncode != 0:
            raise SystemExit(f"hermes-native-build: `hermes {' '.join(p + list(args[:3]))}` failed\n{r.stderr[-2000:]}")
        return r.stdout

    def read(self, path):
        """A file's text, or None when it does not exist. A symlink or non-file there, or any Docker or container
        failure, stops the build: a failed probe is never read as "absent"."""
        # FSOPS opens every folder on the way with O_NOFOLLOW, so a symlinked ancestor is refused too.
        folder, name = path.rsplit("/", 1)
        out = self.fsops("read", folder, name, redact_stderr=True).stdout
        tag, body = out[:1], out[1:]
        if tag == b"F":
            return body.decode()
        if tag == b"N":
            return None
        raise SystemExit(f"hermes-native-build: reading {path} gave no answer")

    def file_mode(self, path):
        """A file's exact octal permission bits ("0600"), or "N" when it does not exist. A symlink or non-file, or
        any Docker or container failure, stops the build: a failed probe is never read as a safe mode."""
        folder, name = path.rsplit("/", 1)
        mode = self.fsops("filemode", folder, name, redact_stderr=True).stdout.decode().strip()
        if mode == "N" or re.fullmatch(r"[0-7]{4}", mode):
            return mode
        raise SystemExit(f"hermes-native-build: reading the mode of {path} gave no answer")

    def fsops(self, *args, stdin=b"", redact_stderr=False):
        return self.sh('OPT_OUT="$2" exec "$1" -I -c "$3" "$4" "$5" "$6" "$7"', PYTHON, OPT_OUT, FSOPS,
                       *(list(args) + [""] * (4 - len(args))), stdin=stdin, redact_stderr=redact_stderr)

    def note(self, what):
        self.changed.append(what)
        print(f"changed: {what}")

    @staticmethod
    def home(profile):
        return DATA if profile == "default" else f"{DATA}/profiles/{profile}"

    def write_config(self, name, doc):
        """Atomically write a profile's config.yaml via FSOPS over stdin (O_NOFOLLOW, no argv or stderr
        disclosure). Never widens permissions: preserves 0600/0640/0644 and defaults all other modes to 0600."""
        home = self.home(name)
        cur_mode = self.file_mode(f"{home}/config.yaml")
        mode = cur_mode if cur_mode in ("0600", "0640", "0644") else "0600"
        payload = yaml.safe_dump(doc, sort_keys=False).encode("utf-8")
        self.fsops("write", home, "config.yaml", mode, stdin=payload, redact_stderr=True)

    # 1. Profiles.
    def profiles(self):
        pdir = self.root / "profiles"
        if pdir.is_symlink() or not pdir.is_dir():
            raise SystemExit("hermes-native-build: profiles must be a real directory")
        names = []
        for p in sorted(pdir.iterdir()):
            if p.is_symlink():
                raise SystemExit(f"hermes-native-build: {p} is a symlink")
            if p.is_dir():
                names.append(p.name)
        if "default" not in names:
            raise SystemExit("hermes-native-build: profiles/default is missing")
        # Read default's live config.yaml first (fail closed without exposing YAML excerpts) so
        # named profiles derive or clear hub-mcp consistently before any destructive reinstall.
        default_live = _safe_load_mapping(self.read(f"{DATA}/config.yaml"), "default/config.yaml")
        default_mcp = default_live.get("mcp_servers")
        if default_mcp is not None and not isinstance(default_mcp, dict):
            raise SystemExit("hermes-native-build: default/config.yaml mcp_servers must be a mapping")
        default_has_hub = isinstance(default_mcp, dict) and "hub-mcp" in default_mcp
        default_ro_hub = derive_ro_hub_mcp(default_mcp.get("hub-mcp")) if default_has_hub else None
        ordered = ["default"] + [n for n in names if n != "default"]
        for name in ordered:
            if not NAME.match(name):
                raise SystemExit(f"hermes-native-build: bad profile folder name {name!r}")
            src = pdir / name
            for sub in src.rglob("*"):
                if sub.is_symlink():
                    raise SystemExit(f"hermes-native-build: {sub} is a symlink")
            manifest = yaml.safe_load((src / "distribution.yaml").read_text())
            if not isinstance(manifest, dict) or manifest.get("name") != name:
                raise SystemExit(f"hermes-native-build: profiles/{name}/distribution.yaml must name {name}")
            want = yaml.safe_load((src / "config.yaml").read_text()) or {}
            soul_path = src / "SOUL.md"
            proposal = src / "SOUL.md.proposed"
            if name == "default" and not soul_path.is_file():
                raise SystemExit("hermes-native-build: profiles/default/SOUL.md is missing")
            if not soul_path.is_file() and not proposal.is_file() and name != "default":
                raise SystemExit(f"hermes-native-build: profiles/{name} needs SOUL.md or SOUL.md.proposed")
            # A proposal is not installed. A person promotes SOUL.md.proposed to SOUL.md; the gate stays on.
            soul = soul_path.read_text() if soul_path.is_file() else None
            cron_path = src / "cron" / "jobs.json"
            cron_want = cron_path.read_text() if cron_path.is_file() else None
            if name == "default":
                live_doc = default_live
                live_dyn = sorted(set(self.live_profiles()) - set(names))
                eff_want = merge_dynamic_default_routes(want, live_doc, live_dyn)
                for key, value in drift(eff_want, live_doc):
                    self.hermes("default", "config", "set", key, encode(value))
                    self.note(f"default {key}")
                if soul is None or self.read(f"{DATA}/SOUL.md") != soul:
                    if soul is None:
                        raise SystemExit("hermes-native-build: profiles/default/SOUL.md is missing")
                    self.fsops("write", DATA, "SOUL.md", stdin=soul.encode())
                    self.note("default SOUL.md")
                continue
            live_text = self.read(f"{self.home(name)}/config.yaml")
            live = _safe_load_mapping(live_text, f"profiles/{name}/config.yaml") if live_text is not None else None
            live_mcp_present = live is not None and "mcp_servers" in live
            live_mcp = live.get("mcp_servers") if live is not None else None
            should_set_mcp, want_mcp = compute_profile_mcp(name, live_mcp, default_has_hub, default_ro_hub)
            soul_ok = True if soul is None else self.read(f"{self.home(name)}/SOUL.md") == soul
            cron_ok = True if cron_want is None else cron_matches(cron_want, self.read(f"{self.home(name)}/cron/jobs.json"))
            if live is not None and not drift(want, live) and soul_ok and cron_ok:
                if should_set_mcp and (not live_mcp_present or not _same_value(live_mcp, want_mcp)):
                    updated = copy.deepcopy(live)
                    updated["mcp_servers"] = copy.deepcopy(want_mcp)
                    self.write_config(name, updated)
                    self.note(f"{name} mcp_servers")
                continue
            # Stage desired mcp_servers into the distribution tar (over stdin, never argv) so
            # the distribution installer writes preserved/derived MCP entries immediately,
            # preventing loss if a later profile fails.
            overrides = None
            if should_set_mcp:
                staged_cfg = copy.deepcopy(want)
                staged_cfg["mcp_servers"] = copy.deepcopy(want_mcp)
                overrides = {"config.yaml": yaml.safe_dump(staged_cfg, sort_keys=False).encode("utf-8")}
            # `--force` replaces the profile folder: first refuse a symlink at profiles/ or profiles/<name>.
            self.fsops("guard", self.home(name))
            self.sh('d=$(mktemp -d) && tar -x -C "$d" && hermes profile install "$d" --force -y; rc=$?; '
                    'rm -rf "$d"; exit $rc',
                    stdin=tar_of(src, (p.name for p in sorted(src.iterdir()) if p.name != "SOUL.md.proposed"),
                                 overrides=overrides),
                    redact_stderr=True)
            self.note(f"{name} installed from its distribution")
            self.settle(name)
            if should_set_mcp:
                post_doc = _safe_load_mapping(self.read(f"{self.home(name)}/config.yaml"), f"profiles/{name}/config.yaml")
                if "mcp_servers" not in post_doc or not _same_value(post_doc.get("mcp_servers"), want_mcp):
                    post_doc["mcp_servers"] = copy.deepcopy(want_mcp)
                    self.write_config(name, post_doc)
                    self.note(f"{name} mcp_servers")

    def settle(self, name):
        deadline = time.monotonic() + SETTLE_SECONDS
        while True:
            # The installer's own record (.install-metadata.json and its .lock) stays; only its work folders go.
            r = self.sh('[ -d "$1/plugins" ] || exit 0; find "$1/plugins" -mindepth 1 -maxdepth 1 -name ".install-*" '
                        '! -name ".install-metadata.json*"', self.home(name))
            if not r.stdout.strip():
                return
            if time.monotonic() > deadline:
                raise SystemExit(f"hermes-native-build: {name}'s plugin copies did not settle in {SETTLE_SECONDS} s")
            time.sleep(3)

    def sync_provider_keys(self, profiles):
        """Sync provider key_env vars from container env into each profile's 0600 .env
        so Hermes's multiplexed gateway secret scope resolves custom providers (e.g. omniroute)."""
        for name in profiles:
            cfg = yaml.safe_load((self.root / "profiles" / name / "config.yaml").read_text()) or {}
            providers = cfg.get("providers") or {}
            seen = []
            if isinstance(providers, dict):
                for entry in providers.values():
                    if isinstance(entry, dict):
                        var = str(entry.get("key_env") or "").strip()
                        if var and re.match(r"^[A-Z][A-Z0-9_]*$", var) and var not in seen:
                            seen.append(var)
            for var in seen:
                r = self.fsops("envkey", self.home(name), var)
                for line in r.stdout.decode().splitlines():
                    if line.startswith("changed: "):
                        self.note(f"{name} {line[len('changed: '):]}")
            for drop_var in ("QDRANT_API_KEY", "QDRANT__SERVICE__API_KEY"):
                rd = self.fsops("envdrop", self.home(name), drop_var)
                for line in rd.stdout.decode().splitlines():
                    if line.startswith("changed: "):
                        self.note(f"{name} {line[len('changed: '):]}")

    def sync_memory_configs(self):
        """Write each selected profile's validated mem0.json (Hermes treats it as a credential store, so the
        distribution installer skips it) and pin MEM0_TELEMETRY=false in that profile's 0600 .env. Identical
        bytes are not enough: a preexisting mem0.json whose mode is not exactly 0600 is rewritten to 0600."""
        for name, text in sorted(self.memory.items()):
            home = self.home(name)
            path = f"{home}/mem0.json"
            if self.read(path) != text or self.file_mode(path) != "0600":
                self.fsops("write", home, "mem0.json", "0600", stdin=text.encode())
                self.note(f"{name} mem0.json")
            for drop_var in ("MEM0_API_KEY", "MEM0_HOST", "QDRANT_API_KEY", "QDRANT__SERVICE__API_KEY"):
                rd = self.fsops("envdrop", home, drop_var)
                for line in rd.stdout.decode().splitlines():
                    if line.startswith("changed: "):
                        self.note(f"{name} {line[len('changed: '):]}")
            for env_var, env_val in (("MEM0_TELEMETRY", "false"), ("MEM0_DIR", f"{home}/.mem0")):
                r = self.fsops("envset", home, env_var, env_val)
                for line in r.stdout.decode().splitlines():
                    if line.startswith("changed: "):
                        self.note(f"{name} {line[len('changed: '):]}")

    def load_memory_configs(self):
        """Read and validate every profile's declared mem0.json before any profile is changed. A profile that
        selects mem0 must ship a valid mem0.json; a profile that does not select it must not ship one. When any
        profile uses the shared hermes-qdrant server, the host-side 0600 Qdrant key is read once and injected into
        the runtime mem0.json only (the Git file stays secret-free)."""
        pdir = self.root / "profiles"
        declared = {}
        for src in sorted(pdir.iterdir()):
            if src.is_symlink() or not src.is_dir():
                continue
            cfg = yaml.safe_load((src / "config.yaml").read_text()) or {}
            memory = cfg.get("memory") if isinstance(cfg, dict) else None
            provider = memory.get("provider") if isinstance(memory, dict) else None
            path = src / "mem0.json"
            if path.is_symlink() or (path.exists() and not path.is_file()):
                raise SystemExit(f"hermes-native-build: profiles/{src.name}/mem0.json must be a regular file")
            if provider == "mem0":
                if not path.is_file():
                    raise SystemExit(f"hermes-native-build: profiles/{src.name} selects mem0 but has no mem0.json")
                text = path.read_text()
                validate_mem0_config(text, src.name)
                declared[src.name] = text
            elif path.exists():
                raise SystemExit(f"hermes-native-build: profiles/{src.name}/mem0.json exists but memory.provider is not mem0")
        remote = [name for name, text in declared.items()
                  if "host" in json.loads(text)["oss"]["vector_store"]["config"]]
        key = None
        if remote:
            if not self.qdrant_secrets_file:
                raise SystemExit("hermes-native-build: missing QDRANT__SERVICE__API_KEY secrets file for remote mem0 "
                                 "(run 'vps-apply secrets' first)")
            key = read_qdrant_api_key(self.qdrant_secrets_file)
        return {name: render_mem0_config(text, name, key if name in remote else None)
                for name, text in declared.items()}

    def check_memory_pack(self, pack):
        """The pinned mem0 plugin must be listed for exactly the profiles that select memory.provider mem0."""
        mem0 = [p for p in pack["plugins"] if p.get("dir") == "mem0"]
        if not self.memory and not mem0:
            return
        if len(mem0) != 1:
            raise SystemExit("hermes-native-build: hermes-pack.yaml needs exactly one mem0 plugin for memory.provider mem0")
        if set(mem0[0]["profiles"]) != set(self.memory):
            raise SystemExit("hermes-native-build: the mem0 plugin profiles must match the profiles selecting memory.provider mem0")

    # 2. Skills.
    def local_audience(self, profiles):
        local = self.root / "skills"
        if local.is_symlink():
            raise SystemExit("hermes-native-build: skills must not be a symlink")
        names = []
        if local.is_dir():
            for p in sorted(local.iterdir()):
                if p.is_symlink():
                    raise SystemExit(f"hermes-native-build: {p} is a symlink")
                if p.is_dir():
                    names.append(p.name)
        path = self.root / "skill-audiences.yaml"
        if path.is_symlink():
            raise SystemExit("hermes-native-build: skill-audiences.yaml must not be a symlink")
        if not path.exists():
            return names, {}
        if not path.is_file():
            raise SystemExit("hermes-native-build: skill-audiences.yaml must be a regular file")
        raw = load_unique_yaml(path.read_text(), "skill-audiences.yaml")
        if not isinstance(raw, dict) or not raw:
            raise SystemExit("hermes-native-build: skill-audiences.yaml must be a non-empty mapping")
        valid_profiles = set(profiles)
        audience = {}
        for skill, who in raw.items():
            if skill not in names:
                raise SystemExit(f"hermes-native-build: skill-audiences.yaml names unknown skill {skill}")
            if not isinstance(who, list) or not who or not all(isinstance(x, str) and x for x in who):
                raise SystemExit(f"hermes-native-build: skill-audiences.yaml {skill} needs a non-empty list of profiles")
            unknown = set(who) - valid_profiles
            if unknown:
                raise SystemExit(f"hermes-native-build: skill-audiences.yaml {skill} names unknown profile(s): "
                                 + ", ".join(sorted(unknown)))
            audience[skill] = who
        return names, audience

    def seed_skills(self, profiles, forged=()):
        names, audience = self.local_audience(profiles)
        image = skill_targets(self.skills, profiles)
        local = self.root / "skills"
        blob = tar_of(local, names) if names else tar_of(self.root, [])
        for name in profiles:
            pairs = [[f"{IMAGE}/{s}", skill_rel(s)] for s in image[name]]
            pairs += [[f"@tmp/{n}", n] for n in names if name in audience.get(n, profiles)]
            removals = ["paperclip-bridge"] + [n for n in names if name not in audience.get(n, profiles)]
            r = self.sh('d=$(mktemp -d) && tar -x -C "$d" && OPT_OUT="$2" "$1" -I -c "$3" skills "$4" "$d" "$5" "$6"; rc=$?; '
                        'rm -rf "$d"; exit $rc',
                        PYTHON, OPT_OUT, FSOPS, self.home(name), json.dumps(pairs), json.dumps(removals), stdin=blob)
            for line in r.stdout.decode().splitlines():
                if line.startswith("changed: "):
                    self.note(f"{name} {line[len('changed: '):]}")
        fleet_local = [n for n in names if n not in audience]
        if forged and fleet_local:
            pairs = [[f"@tmp/{n}", n] for n in fleet_local]
            for name in forged:
                r = self.sh('d=$(mktemp -d) && tar -x -C "$d" && OPT_OUT="$2" "$1" -I -c "$3" skills "$4" "$d" "$5" "$6"; rc=$?; '
                            'rm -rf "$d"; exit $rc',
                            PYTHON, OPT_OUT, FSOPS, self.home(name), json.dumps(pairs), json.dumps([]), stdin=blob)
                for line in r.stdout.decode().splitlines():
                    if line.startswith("changed: "):
                        self.note(f"{name} {line[len('changed: '):]}")

    def live_profiles(self):
        r = self.fsops("live_profiles", DATA)
        return json.loads(r.stdout.decode() or "[]")

    def plugin_audiences(self, profiles):
        """Local plugin names and which profiles get each one, from plugin-audiences.yaml.
        Every plugins/<name>/plugin.yaml directory must be listed once the file exists; an absent file
        keeps the old default-only behavior."""
        local = self.root / "plugins"
        if local.is_symlink():
            raise SystemExit("hermes-native-build: plugins must not be a symlink")
        names = []
        if local.is_dir():
            for p in sorted(local.iterdir()):
                if p.is_symlink():
                    raise SystemExit(f"hermes-native-build: {p} is a symlink")
                if p.is_dir() and (p / "plugin.yaml").is_file():
                    names.append(p.name)
        path = self.root / "plugin-audiences.yaml"
        if path.is_symlink():
            raise SystemExit("hermes-native-build: plugin-audiences.yaml must not be a symlink")
        if not path.exists():
            return names, {name: ["default"] for name in names}
        if not path.is_file():
            raise SystemExit("hermes-native-build: plugin-audiences.yaml must be a regular file")
        raw = load_unique_yaml(path.read_text(), "plugin-audiences.yaml")
        if not isinstance(raw, dict) or not raw:
            raise SystemExit("hermes-native-build: plugin-audiences.yaml must be a non-empty mapping")
        missing = [name for name in names if name not in raw]
        if missing:
            raise SystemExit("hermes-native-build: plugin-audiences.yaml does not list local plugin(s): "
                             + ", ".join(missing))
        valid_profiles = set(profiles)
        audience = {}
        for plugin, who in raw.items():
            if plugin not in names:
                raise SystemExit(f"hermes-native-build: plugin-audiences.yaml names unknown plugin {plugin}")
            if not isinstance(who, list) or not who or not all(isinstance(x, str) and x for x in who):
                raise SystemExit(f"hermes-native-build: plugin-audiences.yaml {plugin} needs a non-empty list of profiles")
            unknown = set(who) - valid_profiles
            if unknown:
                raise SystemExit(f"hermes-native-build: plugin-audiences.yaml {plugin} names unknown profile(s): "
                                 + ", ".join(sorted(unknown)))
            audience[plugin] = who
        return names, audience

    def seed_local_plugins(self, profiles):
        """Copy each local repo-bundled plugin (hosts/vps-apps/hermes/plugins/<name>/) onto the profiles
        in its plugin-audiences.yaml audience (default only when that file is absent), using O_NOFOLLOW
        staging. Returns {profile: [plugin names copied for it]}."""
        names, audience = self.plugin_audiences(profiles)
        if not names:
            return {}
        blob = tar_of(self.root / "plugins", names)
        wanted = {}
        for name in profiles:
            mine = [n for n in names if name in audience.get(n, ["default"])]
            if not mine:
                continue
            r = self.sh('d=$(mktemp -d) && tar -x -C "$d" && "$1" -I -c "$2" local_plugins "$3" "$d" "$4"; rc=$?; '
                        'rm -rf "$d"; exit $rc',
                        PYTHON, FSOPS, self.home(name), json.dumps(mine), stdin=blob)
            for line in r.stdout.decode().splitlines():
                if line.startswith("changed: "):
                    self.note(f"{name} {line[len('changed: '):]}")
                    self.venv = True
            wanted[name] = mine
        return wanted

    # 3. Plugins.
    def plugins(self, profiles, pack, local_plugins=()):
        for name in profiles:
            home = self.home(name)
            r = self.sh('[ -d "$1/plugins" ] || exit 0; find "$1/plugins" -mindepth 1 -maxdepth 1 -type l -print -delete',
                        home)
            for link in r.stdout.decode().split():
                self.note(f"{name} removed plugin symlink {link.rsplit('/', 1)[-1]}")
            raw = self.hermes(name, "plugins", "list", "--json")
            try:
                listed = {e.get("name"): e for e in json.loads(raw)}
            except (ValueError, AttributeError, TypeError):
                raise SystemExit(f"hermes-native-build: `hermes -p {name} plugins list --json` gave no plugin list")
            meta = json.loads(self.read(f"{home}/plugins/.install-metadata.json") or "{}")
            dirs = json.loads(self.fsops("plugins", home, json.dumps([p["dir"] for p in pack["plugins"]])).stdout)
            for gone in pack["absent"]:
                entry = listed.get(gone)
                if gone in meta or (entry and entry.get("source") != "bundled"):
                    self.hermes(name, "plugins", "remove", gone)
                    self.note(f"{name} removed plugin {gone}")
                    self.venv = True
            for p in pack["plugins"]:
                if name not in p["profiles"]:
                    continue
                rev = (meta.get(p["dir"]) or {}).get("revision")
                # The record alone is not enough: the plugin's own folder must be there, real and not empty.
                if rev != p["ref"] or dirs.get(p["dir"]) != "dir":
                    force = ["--force"] if (p["dir"] in meta or p["dir"] in listed or dirs.get(p["dir"]) != "missing") else []
                    self.hermes(name, "plugins", "install", p["catalog"], "--ref", p["ref"], "--enable", "--yes-deps",
                                *force)
                    self.note(f"{name} installed plugin {p['dir']} at {p['ref'][:12]}")
                    self.venv = True
                elif (listed.get(p["dir"]) or {}).get("status") != "enabled":
                    self.hermes(name, "plugins", "enable", p["dir"])
                    self.note(f"{name} enabled plugin {p['dir']}")
            for b in pack["bundled"]:
                if name in b["profiles"] and (listed.get(b["name"]) or {}).get("status") != "enabled":
                    self.hermes(name, "plugins", "enable", b["name"])
                    self.note(f"{name} enabled bundled plugin {b['name']}")
            if isinstance(local_plugins, dict):
                local_by_profile = local_plugins
            else:
                local_by_profile = {"default": list(local_plugins)} if local_plugins else {}
            for lp in local_by_profile.get(name, ()):
                if (listed.get(lp) or {}).get("status") != "enabled":
                    self.hermes(name, "plugins", "enable", lp)
                    self.note(f"{name} enabled local plugin {lp}")
                    self.venv = True
            for gone in pack.get("disabled_bundled") or []:
                for alias in BUNDLED_DISABLE_ALIASES.get(gone, (gone,)):
                    if (listed.get(alias) or {}).get("status") == "enabled":
                        self.hermes(name, "plugins", "disable", alias)
                        self.note(f"{name} disabled bundled plugin {alias}")
        if self.venv:
            self.hermes("default", "pm", "install", "venv")
            self.note("dependency environment re-synced (hermes pm install venv)")

    def run(self):
        # Any Docker failure (exit 125, no daemon, no container) stops the build here, never reads as "no data".
        if self.read(f"{DATA}/config.yaml") is None:
            print("hermes-native-build: no Hermes data yet; nothing to do")
            return 0
        pack = load_pack(self.root / "hermes-pack.yaml")
        self.memory = self.load_memory_configs()
        self.check_memory_pack(pack)
        self.profiles()
        profiles = sorted(p.name for p in (self.root / "profiles").iterdir() if p.is_dir())
        self.sync_memory_configs()
        self.sync_provider_keys(profiles)
        forged = sorted(set(self.live_profiles()) - set(profiles))
        self.seed_skills(profiles, forged=forged)
        local_plugins = self.seed_local_plugins(profiles)
        self.plugins(profiles, pack, local_plugins=local_plugins)
        print(f"hermes-native-build: {len(self.changed)} change(s) on {', '.join(profiles)}")
        return 0


OMNIROUTE_V1 = "http://omniroute-llm:20128/v1"
# compose.yaml's hermes-qdrant service, on an internal network only Hermes shares.
HERMES_QDRANT_HOST, HERMES_QDRANT_PORT = "hermes-qdrant", 6333
ALLOWED_MEM0_EMBEDDERS = {
    "openrouter/baai/bge-m3": 1024,
}
# Read-only hub-mcp allowlist (27 tools: 25 core read-only tools plus lease_list and glossary_check;
# zero write/mutation tools). Derived on-host from default's mcp_servers.hub-mcp so the private URL
# stays out of git (D-0013). builder and verifier never get hub-mcp and stay strictly mcp_servers: {}.
HUB_MCP_RO_PROFILES = frozenset({"architect", "researcher", "curator", "ops"})
HUB_MCP_FORBIDDEN_PROFILES = frozenset({"builder", "verifier"})
HUB_MCP_RO_TOOLS = (
    "hub_orient",
    "notebook_search",
    "notebook_read",
    "c1_read",
    "github_read",
    "graph_query",
    "graph_stats",
    "loop_runs",
    "loop_run_detail",
    "loop_graphs",
    "work_list",
    "work_get",
    "ontology_read",
    "facts_neighbors",
    "facts_path",
    "facts_blast_radius",
    "facts_contradictions",
    "rag_search",
    "chat_list_threads",
    "chat_read_thread",
    "approval_list",
    "gateway_policy_status",
    "gateway_list_tools",
    "hub_capability_list",
    "hub_capability_query",
    "lease_list",
    "glossary_check",
)
_ALLOWED_MCP_TRANSPORTS = frozenset({"http", "streamable-http", "streamable_http", "sse"})
_ALLOWED_OAUTH_URL_KEYS = frozenset({"redirect_uri", "authorization_url", "token_url", "registration_url"})
_ALLOWED_OAUTH_STR_KEYS = frozenset({"client_id", "client_name", "flow", "scope", "resource", "audience"})
_ALLOWED_OAUTH_INT_KEYS = frozenset({"redirect_port", "callback_port"})
_ALLOWED_OAUTH_BOOL_KEYS = frozenset({"pkce", "use_pkce"})
_ALLOWED_OAUTH_KEYS = (
    _ALLOWED_OAUTH_URL_KEYS | _ALLOWED_OAUTH_STR_KEYS | _ALLOWED_OAUTH_INT_KEYS
    | _ALLOWED_OAUTH_BOOL_KEYS | frozenset({"scopes"})
)


_HOST_LABEL_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$")
_NUMERIC_TLD_RE = re.compile(r"^(?:[0-9]+|0[xX][0-9A-Fa-f]+)$")
_MAX_MCP_TIMEOUT_SECONDS = 86400


_MAX_YAML_DEPTH = 64


def _check_acyclic(obj, active, memo, label, depth=0):
    if depth > _MAX_YAML_DEPTH:
        raise SystemExit(f"hermes-native-build: {label} exceeds maximum nesting depth")
    if isinstance(obj, (dict, list, tuple, set, frozenset)):
        oid = id(obj)
        if oid in active:
            raise SystemExit(f"hermes-native-build: {label} contains a cyclic YAML reference")
        if oid in memo:
            height = memo[oid]
            if depth + height > _MAX_YAML_DEPTH:
                raise SystemExit(f"hermes-native-build: {label} exceeds maximum nesting depth")
            return height
        active.add(oid)
        max_child = -1
        try:
            if isinstance(obj, dict):
                for k, v in obj.items():
                    max_child = max(max_child, _check_acyclic(k, active, memo, label, depth + 1))
                    max_child = max(max_child, _check_acyclic(v, active, memo, label, depth + 1))
            else:
                for item in obj:
                    max_child = max(max_child, _check_acyclic(item, active, memo, label, depth + 1))
        finally:
            active.remove(oid)
        height = 1 + max_child
        memo[oid] = height
        return height
    return 0


def _safe_load_mapping(text, label):
    """Parse a YAML config document as an acyclic mapping without ever echoing YAML excerpts or values."""
    if text is None:
        return {}
    try:
        doc = yaml.safe_load(text)
    except Exception:
        raise SystemExit(f"hermes-native-build: {label} is not valid YAML") from None
    if doc is None:
        return {}
    if not isinstance(doc, dict):
        raise SystemExit(f"hermes-native-build: {label} must be a mapping")
    _check_acyclic(doc, set(), {}, label)
    return doc


def _is_valid_host(host):
    if not host or len(host) > 253 or host.endswith(".") or ".." in host or "%" in host:
        return False
    try:
        ipaddress.ip_address(host)
        return True
    except ValueError:
        pass
    labels = host.split(".")
    if _NUMERIC_TLD_RE.fullmatch(labels[-1]):
        return False
    return all(_HOST_LABEL_RE.fullmatch(label) for label in labels)


def _is_clean_http_url(url):
    """True when url is an http(s) URL with a strict RFC 1123 hostname or IP, optional port in 1..65535
    (no empty port), and no whitespace, control characters, embedded credentials, query string, or fragment."""
    if not isinstance(url, str) or not url:
        return False
    if any(c.isspace() or ord(c) < 0x20 or ord(c) == 0x7F for c in url):
        return False
    try:
        parsed = urlsplit(url)
        port = parsed.port
    except ValueError:
        return False
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        return False
    if parsed.username is not None or parsed.password is not None:
        return False
    if parsed.query or parsed.fragment:
        return False
    if not _is_valid_host(parsed.hostname):
        return False
    if port is not None and not (1 <= port <= 65535):
        return False
    # Reject empty ports ("host:"), non-canonical ports, or stray brackets/colons in netloc.
    host_part = f"[{parsed.hostname}]" if ":" in parsed.hostname else parsed.hostname
    expected_netloc = f"{host_part}:{port}" if port is not None else host_part
    if parsed.netloc.lower() != expected_netloc.lower():
        return False
    return True


def _no_control_str(val):
    return isinstance(val, str) and bool(val) and not any(ord(c) < 0x20 or ord(c) == 0x7F for c in val)


def compute_profile_mcp(name, live_mcp, default_has_hub, default_ro_hub):
    """Compute (should_set, desired_mcp_servers) for a named profile.
    - builder/verifier: always strictly {}.
    - architect/researcher/curator/ops: preserve non-hub-mcp entries; when default declares hub-mcp,
      derive its sanitized 27-tool read-only entry (or fail closed and drop hub-mcp if default's
      entry is invalid); when default omits hub-mcp, sanitize any existing specialist hub-mcp to
      read-only or drop it if invalid.
    - any other named profile: preserve existing dict mcp_servers if present (never auto-add hub-mcp)."""
    if name in HUB_MCP_FORBIDDEN_PROFILES:
        return True, {}
    base = copy.deepcopy(live_mcp) if isinstance(live_mcp, dict) else None
    if name in HUB_MCP_RO_PROFILES:
        if default_has_hub:
            if default_ro_hub is not None:
                if base is None:
                    base = {}
                base["hub-mcp"] = copy.deepcopy(default_ro_hub)
            elif base is not None and "hub-mcp" in base:
                del base["hub-mcp"]
        elif base is not None and "hub-mcp" in base:
            sanitized = derive_ro_hub_mcp(base["hub-mcp"])
            if sanitized is not None:
                base["hub-mcp"] = sanitized
            else:
                del base["hub-mcp"]
    if base is not None:
        return True, base
    if live_mcp is not None:
        return True, {}
    return False, None


def derive_ro_hub_mcp(entry):
    """Build a sanitized read-only hub-mcp server entry from an on-host hub-mcp mapping (typically
    default's mcp_servers.hub-mcp). Fail closed: returns None on non-mappings, stdio commands,
    non-empty static headers/env, non-oauth auth, malformed URLs, or secret-bearing oauth fields.
    Always pins tools.include to the 27-tool HUB_MCP_RO_TOOLS allowlist."""
    if not isinstance(entry, dict):
        return None
    for k, v in entry.items():
        if not isinstance(k, str):
            return None
        kl = k.lower()
        if kl in ("command", "args"):
            return None
        if any(w in kl for w in ("header", "env", "secret", "token", "password", "api_key", "apikey",
                                 "credential", "authorization", "cookie")):
            if v not in (None, {}, []):
                return None
    url = entry.get("url")
    if not _is_clean_http_url(url):
        return None
    out = {"url": url}
    if "auth" in entry and entry["auth"] is not None:
        if entry["auth"] != "oauth":
            return None
        out["auth"] = "oauth"
    if "oauth" in entry and entry["oauth"] is not None:
        raw_oauth = entry["oauth"]
        if not isinstance(raw_oauth, dict):
            return None
        clean_oauth = {}
        for k, v in raw_oauth.items():
            if not isinstance(k, str) or k not in _ALLOWED_OAUTH_KEYS:
                return None
            if v is None:
                continue
            if k in _ALLOWED_OAUTH_URL_KEYS:
                if not _is_clean_http_url(v):
                    return None
                clean_oauth[k] = v
            elif k in _ALLOWED_OAUTH_STR_KEYS:
                if not _no_control_str(v):
                    return None
                clean_oauth[k] = v
            elif k in _ALLOWED_OAUTH_INT_KEYS:
                if type(v) is not int or v < 1 or v > 65535:
                    return None
                clean_oauth[k] = v
            elif k in _ALLOWED_OAUTH_BOOL_KEYS:
                if not isinstance(v, bool):
                    return None
                clean_oauth[k] = v
            elif k == "scopes":
                if isinstance(v, str) and _no_control_str(v):
                    clean_oauth[k] = v
                elif isinstance(v, list) and all(_no_control_str(x) for x in v):
                    clean_oauth[k] = list(v)
                else:
                    return None
        if clean_oauth:
            out["oauth"] = clean_oauth
    if "enabled" in entry and entry["enabled"] is not None:
        if not isinstance(entry["enabled"], bool):
            return None
        out["enabled"] = entry["enabled"]
    if "transport" in entry and entry["transport"] is not None:
        if not isinstance(entry["transport"], str) or entry["transport"] not in _ALLOWED_MCP_TRANSPORTS:
            return None
        out["transport"] = entry["transport"]
    for tkey in ("timeout", "connect_timeout"):
        if tkey in entry and entry[tkey] is not None:
            tv = entry[tkey]
            if isinstance(tv, bool) or not isinstance(tv, (int, float)):
                return None
            if isinstance(tv, float) and not math.isfinite(tv):
                return None
            if tv <= 0 or tv > _MAX_MCP_TIMEOUT_SECONDS:
                return None
            out[tkey] = tv
    out["tools"] = {"include": list(HUB_MCP_RO_TOOLS)}
    return out


def validate_mem0_config(text, profile):
    """Validate a profile's declarative mem0.json against the pinned plugin's OSS schema. Fail closed: only
    mode oss with OmniRoute's OpenAI-compatible LLM/embedder and Qdrant (the internal hermes-qdrant server, or a
    local path under the profile) is accepted, in the profile's own collection: exact allowlists at every object level, no duplicate JSON keys, and no cloud key/host/credential anywhere."""
    import json

    label = f"profiles/{profile}/mem0.json"

    def unique_object(pairs):
        obj = {}
        for k, v in pairs:
            if k in obj:
                raise SystemExit(f"hermes-native-build: {label} contains duplicate JSON key {k!r}")
            obj[k] = v
        return obj

    try:
        cfg = json.loads(text, object_pairs_hook=unique_object)
    except (ValueError, TypeError) as exc:
        raise SystemExit(f"hermes-native-build: {label} is not valid JSON: {exc}")
    if not isinstance(cfg, dict):
        raise SystemExit(f"hermes-native-build: {label} must be a JSON object")

    def no_secrets(obj, base=""):
        if isinstance(obj, dict):
            for k, v in obj.items():
                path = f"{base}{k}"
                kl = str(k).lower()
                if kl in ("api_key", "apikey", "openai_api_key", "host", "token", "secret") or kl.endswith("_api_key"):
                    if path == "oss.vector_store.config.host" and v == HERMES_QDRANT_HOST:
                        continue
                    raise SystemExit(f"hermes-native-build: {label} must not set {path}; cloud and self-hosted keys/hosts are refused")
                no_secrets(v, path + ".")
        elif isinstance(obj, list):
            for i, v in enumerate(obj):
                no_secrets(v, f"{base}{i}.")

    no_secrets(cfg)
    extra_top = sorted(str(k) for k in cfg if k not in ("mode", "agent_id", "oss"))
    if extra_top:
        raise SystemExit(f"hermes-native-build: {label} has unsupported top-level key(s): {', '.join(extra_top)}")
    if cfg.get("mode") != "oss":
        raise SystemExit(f"hermes-native-build: {label} must enforce mode: oss")
    if cfg.get("agent_id") != profile:
        raise SystemExit(f"hermes-native-build: {label} agent_id must equal profile name {profile!r}")
    if "MEM0_API_KEY" in text or "MEM0_HOST" in text:
        raise SystemExit(f"hermes-native-build: {label} must not reference MEM0_API_KEY or MEM0_HOST")
    oss = cfg.get("oss")
    if not isinstance(oss, dict):
        raise SystemExit(f"hermes-native-build: {label} needs an oss object")
    extra_oss = sorted(str(k) for k in oss if k not in ("llm", "embedder", "vector_store"))
    if extra_oss:
        raise SystemExit(f"hermes-native-build: {label} oss has unsupported key(s): {', '.join(extra_oss)}")
    for section, allowed_conf in (
        ("llm", ("model", "openai_base_url")),
        ("embedder", ("model", "embedding_dims", "openai_base_url")),
    ):
        block = oss.get(section)
        if not isinstance(block, dict) or block.get("provider") != "openai" or not isinstance(block.get("config"), dict):
            raise SystemExit(f"hermes-native-build: {label} oss.{section} must be provider openai with a config")
        extra_blk = sorted(str(k) for k in block if k not in ("provider", "config"))
        if extra_blk:
            raise SystemExit(f"hermes-native-build: {label} oss.{section} has unsupported key(s): {', '.join(extra_blk)}")
        conf = block["config"]
        extra_conf = sorted(str(k) for k in conf if k not in allowed_conf)
        if extra_conf:
            raise SystemExit(f"hermes-native-build: {label} oss.{section}.config has unsupported key(s): {', '.join(extra_conf)}")
        if not isinstance(conf.get("model"), str) or not conf["model"].strip():
            raise SystemExit(f"hermes-native-build: {label} oss.{section}.config.model is missing")
        if conf.get("openai_base_url") != OMNIROUTE_V1:
            raise SystemExit(f"hermes-native-build: {label} oss.{section}.config.openai_base_url must be {OMNIROUTE_V1}")
        if section == "embedder":
            model = conf["model"]
            dims = conf.get("embedding_dims")
            if model not in ALLOWED_MEM0_EMBEDDERS:
                raise SystemExit(f"hermes-native-build: {label} oss.embedder.config.model {model!r} is not in allowlist {sorted(ALLOWED_MEM0_EMBEDDERS)}")
            want_dims = ALLOWED_MEM0_EMBEDDERS[model]
            if not isinstance(dims, int) or isinstance(dims, bool) or dims != want_dims:
                raise SystemExit(f"hermes-native-build: {label} oss.embedder.config.embedding_dims must be {want_dims} for {model}")
    vector = oss.get("vector_store")
    if not isinstance(vector, dict) or vector.get("provider") != "qdrant" or not isinstance(vector.get("config"), dict):
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store must be qdrant with a config")
    # The pinned plugin reads any of host+port, url or api_key in vector_store.config as a remote selector
    # (OSSBackend.remote), so the config is an exact allowlist: one store, either the shared internal server by its
    # pinned host and port (Mem0's QdrantConfig refuses a url without an api_key) or a local path, plus the profile's own collection and the embedder's dimensions. Nothing else.
    extra = sorted(str(k) for k in vector if k not in ("provider", "config"))
    if extra:
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store has unsupported key(s): {', '.join(extra)};"
                         " qdrant allows only provider and config")
    vconf = vector["config"]
    extra = sorted(str(k) for k in vconf if k not in ("path", "host", "port", "collection_name", "embedding_model_dims"))
    if extra:
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config has unsupported key(s): {', '.join(extra)};"
                         " qdrant allows only path or host and port, collection_name and embedding_model_dims")
    if not NAME.match(profile):
        raise SystemExit(f"hermes-native-build: {label} has an invalid profile name")
    server = "host" in vconf or "port" in vconf
    if ("path" in vconf) == server:
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config needs exactly one of path or host and port")
    if server:
        port = vconf.get("port")
        if vconf.get("host") != HERMES_QDRANT_HOST or type(port) is not int or port != HERMES_QDRANT_PORT:
            raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config server must be host "
                             f"{HERMES_QDRANT_HOST} and port {HERMES_QDRANT_PORT}")
    else:
        want_path = f"{DATA}/mem0_qdrant" if profile == "default" else f"{DATA}/profiles/{profile}/mem0_qdrant"
        if vconf["path"] != want_path:
            raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config.path must be the absolute local path {want_path}")
    # Every profile shares one server, so the collection name is what keeps their memories apart.
    if vconf.get("collection_name") != f"hermes_{profile}":
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config.collection_name must be hermes_{profile}")
    vdims, edims = vconf.get("embedding_model_dims"), oss["embedder"]["config"]["embedding_dims"]
    if not isinstance(vdims, int) or isinstance(vdims, bool) or vdims != edims:
        raise SystemExit(f"hermes-native-build: {label} oss.vector_store.config.embedding_model_dims must be {edims}")


def read_qdrant_api_key(path):
    """Read QDRANT__SERVICE__API_KEY on the host from an absolute, symlink-free, regular 0600 file.
    Fails closed with SystemExit and never echoes the file's contents or the key."""
    import os
    import stat as stat_mod

    label = "hermes-native-build: Qdrant secrets file"
    if not path:
        raise SystemExit(f"{label} is not configured; run 'vps-apply secrets' first")
    p = Path(path)
    if not p.is_absolute():
        raise SystemExit(f"{label} must be an absolute path")
    parts = [x for x in str(p).split("/") if x]
    if not parts or any(x in (".", "..") for x in parts):
        raise SystemExit(f"{label} has an invalid path")
    D = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = None
    try:
        fd = os.open("/", D)
        for part in parts[:-1]:
            nfd = os.open(part, D, dir_fd=fd)
            os.close(fd)
            fd = nfd
        f = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0), dir_fd=fd)
    except OSError:
        raise SystemExit(f"{label} is missing, symlinked or unreadable") from None
    finally:
        if fd is not None:
            os.close(fd)
    try:
        st = os.fstat(f)
        if not stat_mod.S_ISREG(st.st_mode):
            raise SystemExit(f"{label} is not a regular file")
        if (st.st_mode & 0o777) != 0o600:
            raise SystemExit(f"{label} must have mode 0600")
        with os.fdopen(f, "rb") as fh:
            raw = fh.read(65536)
    except SystemExit:
        raise
    except OSError:
        raise SystemExit(f"{label} is unreadable") from None
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise SystemExit(f"{label} is not valid UTF-8") from None
    key = None
    for line in text.splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            if k.strip() == "QDRANT__SERVICE__API_KEY":
                key = v.strip()
    if not isinstance(key, str) or not QDRANT_KEY_RE.fullmatch(key):
        raise SystemExit(f"{label} is missing a valid 64-hex QDRANT__SERVICE__API_KEY")
    return key


def render_mem0_config(text, profile, qdrant_api_key=None):
    """Validate the declarative mem0.json and, for the shared hermes-qdrant server, rewrite only the runtime
    vector_store.config to url + api_key (dropping host/port so every client stays plain HTTP). A local path store
    is returned unchanged. The Git file is never modified."""
    validate_mem0_config(text, profile)
    cfg = json.loads(text)
    vconf = cfg["oss"]["vector_store"]["config"]
    if "host" not in vconf:
        return text
    if not isinstance(qdrant_api_key, str) or not QDRANT_KEY_RE.fullmatch(qdrant_api_key):
        raise SystemExit("hermes-native-build: missing or invalid QDRANT__SERVICE__API_KEY for remote mem0 "
                         "(run 'vps-apply secrets' first)")
    cfg["oss"]["vector_store"]["config"] = {
        "url": f"http://{HERMES_QDRANT_HOST}:{HERMES_QDRANT_PORT}",
        "api_key": qdrant_api_key,
        "collection_name": vconf["collection_name"],
        "embedding_model_dims": vconf["embedding_model_dims"],
    }
    return json.dumps(cfg, indent=2) + "\n"


def load_pack(path):
    pack = yaml.safe_load(Path(path).read_text()) or {}
    plugins, bundled, absent = pack.get("plugins") or [], pack.get("bundled") or [], pack.get("absent") or []
    seen = set()
    for p in plugins:
        for k in ("repo", "ref", "catalog", "dir", "profiles"):
            if not p.get(k):
                raise SystemExit(f"hermes-pack.yaml: a plugin has no {k}")
        if not SHA.match(str(p["ref"])):
            raise SystemExit(f"hermes-pack.yaml: {p['dir']} is not pinned to a 40-character commit SHA")
        seen.add(p["dir"])
    seen |= {b["name"] for b in bundled}
    if seen & set(absent):
        raise SystemExit("hermes-pack.yaml: a plugin is both wanted and absent: " + ", ".join(sorted(seen & set(absent))))
    disabled = pack.get("disabled_bundled") or []
    if not isinstance(disabled, list) or not all(isinstance(x, str) and x for x in disabled):
        raise SystemExit("hermes-pack.yaml: disabled_bundled must be a list of names")
    def expand(items):
        out = set()
        for item in items:
            out.update(BUNDLED_DISABLE_ALIASES.get(item, (item,)))
        return out
    overlap = expand(seen | set(absent)) & expand(disabled)
    if overlap:
        raise SystemExit("hermes-pack.yaml: a plugin is both wanted and disabled: " + ", ".join(sorted(overlap)))
    return {"plugins": plugins, "bundled": bundled, "absent": absent, "disabled_bundled": disabled}


def skill_rel(path):
    """``skills/group/name`` or ``optional-skills/group/name`` -> ``group/name``."""
    parts = str(path).split("/", 1)
    if len(parts) != 2 or not parts[1] or parts[1].startswith("/"):
        raise SystemExit(f"hermes-native-build: bad skill path {path!r}")
    return parts[1]


def skill_targets(spec, profiles):
    """Image skill paths per profile. A list is the fleet. A mapping may hold ``fleet`` (or ``*``)
    and ``profiles: {name: [paths]}``."""
    profiles = list(profiles)
    if isinstance(spec, list):
        for s in spec:
            skill_rel(s)
        return {p: list(spec) for p in profiles}
    if not isinstance(spec, dict):
        raise SystemExit("hermes-native-build: skills JSON must be a list or a mapping")
    fleet = spec.get("fleet", spec.get("*", []))
    per = spec.get("profiles", {})
    if not isinstance(fleet, list) or not isinstance(per, dict):
        raise SystemExit("hermes-native-build: skills JSON fleet must be a list and profiles a mapping")
    unknown = set(per) - set(profiles)
    if unknown:
        raise SystemExit("hermes-native-build: skills JSON names an unknown profile: " + ", ".join(sorted(unknown)))
    out = {}
    for p in profiles:
        extra = per.get(p, [])
        if not isinstance(extra, list):
            raise SystemExit(f"hermes-native-build: skills for {p} must be a list")
        seen, paths = set(), []
        for s in list(fleet) + extra:
            if not isinstance(s, str) or not s:
                raise SystemExit("hermes-native-build: a skill path must be a non-empty string")
            skill_rel(s)
            if s not in seen:
                seen.add(s)
                paths.append(s)
        out[p] = paths
    return out


def load_unique_yaml(text, label):
    """Load YAML mapping while refusing duplicate keys (fail closed)."""
    class UniqueLoader(yaml.SafeLoader):
        pass
    def construct_mapping(loader, node, deep=False):
        seen = set()
        for key_node, _ in node.value:
            key = loader.construct_object(key_node, deep=deep)
            if key in seen:
                raise SystemExit(f"hermes-native-build: {label} has duplicate key {key!r}")
            seen.add(key)
        return yaml.SafeLoader.construct_mapping(loader, node, deep=deep)
    UniqueLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, construct_mapping)
    return yaml.load(text, Loader=UniqueLoader)


def cron_matches(want_text, live_text):
    """True when live cron/jobs.json holds every declared job with matching declared fields."""
    if live_text is None:
        return False
    try:
        want = json.loads(want_text)
        live = json.loads(live_text)
    except (ValueError, TypeError):
        return False
    w_jobs = (want or {}).get("jobs")
    l_jobs = (live or {}).get("jobs")
    if not isinstance(w_jobs, list) or not isinstance(l_jobs, list):
        return False
    by_id = {j.get("id"): j for j in l_jobs if isinstance(j, dict) and j.get("id")}
    for wj in w_jobs:
        if not isinstance(wj, dict) or not wj.get("id"):
            return False
        lj = by_id.get(wj["id"])
        if lj is None:
            return False
        for k, v in wj.items():
            lv = lj.get(k)
            if lv == v:
                continue
            if k == "schedule" and isinstance(v, str) and isinstance(lv, dict) and lv.get("kind") == "cron" and lv.get("expr") == v:
                continue
            return False
    return True


EXACT_MAPPINGS = frozenset({"hosted_rooms.profiles"})


def merge_dynamic_default_routes(want, live, live_dynamic_profiles):
    """Preserve live dynamically forged profiles (created via bot-forge + profile_wire) in default's
    hosted_rooms.profiles and delegation.backends.profile_routes.profiles while pruning any entry
    whose profile directory no longer exists on disk."""
    if not live_dynamic_profiles:
        return want
    eff = copy.deepcopy(want)
    dyn = set(live_dynamic_profiles)
    live_rooms = (live.get("hosted_rooms") or {}).get("profiles") or {}
    if isinstance(live_rooms, dict):
        want_rooms = eff.setdefault("hosted_rooms", {}).setdefault("profiles", {})
        for p in sorted(dyn):
            expected_path = f"/opt/data/profiles/{p}"
            if live_rooms.get(p) == expected_path and p not in want_rooms:
                want_rooms[p] = expected_path
    live_routes = (((live.get("delegation") or {}).get("backends") or {}).get("profile_routes") or {}).get("profiles") or []
    if isinstance(live_routes, list):
        want_routes = eff.setdefault("delegation", {}).setdefault("backends", {}).setdefault("profile_routes", {}).setdefault("profiles", [])
        declared_names = {r.get("name") for r in want_routes if isinstance(r, dict)}
        seen_dyn = set()
        for entry in live_routes:
            if not isinstance(entry, dict):
                continue
            ename = entry.get("name")
            if ename in dyn and ename not in declared_names and ename not in seen_dyn:
                desc = entry.get("description")
                want_routes.append({"name": ename, "description": desc if isinstance(desc, str) else ""})
                seen_dyn.add(ename)
    return eff


def leaves(doc, prefix=""):
    """Each non-mapping value of a mapping at its dotted key; lists, EXACT_MAPPINGS, and mappings with dotted child keys are one value."""
    out = {}
    for k, v in (doc or {}).items():
        key = f"{prefix}{k}"
        if isinstance(v, dict) and v and key not in EXACT_MAPPINGS and not any("." in str(ck) for ck in v):
            out.update(leaves(v, key + "."))
        else:
            out[key] = v
    return out


def at(doc, key):
    for k in key.split("."):
        if not isinstance(doc, dict) or k not in doc:
            return KeyError
        doc = doc[k]
    return doc


def _same_value(a, b, _seen=None):
    """Strict equality that never conflates Python bool with int (True != 1, False != 0)."""
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if isinstance(a, dict) and isinstance(b, dict):
        if len(a) != len(b):
            return False
        pair = (id(a), id(b))
        if _seen is None:
            _seen = set()
        if pair in _seen:
            return True
        _seen.add(pair)
        amap = {(type(k), k): v for k, v in a.items()}
        bmap = {(type(k), k): v for k, v in b.items()}
        return amap.keys() == bmap.keys() and all(_same_value(amap[tk], bmap[tk], _seen) for tk in amap)
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            return False
        pair = (id(a), id(b))
        if _seen is None:
            _seen = set()
        if pair in _seen:
            return True
        _seen.add(pair)
        return all(_same_value(x, y, _seen) for x, y in zip(a, b))
    return a == b


def drift(want, live):
    """The (key, wanted value) pairs of the distribution's config.yaml that the live config does not hold."""
    return [(k, v) for k, v in leaves(want).items() if not _same_value(at(live, k), v)]


def encode(value):
    """A `hermes config set` value: a plain string when empty or YAML reads it back as itself, JSON otherwise."""
    if isinstance(value, str) and (value == "" or yaml.safe_load(value) == value):
        return value
    return json.dumps(value)


def tar_of(folder, names, overrides=None):
    """A tar stream of the named entries of folder, regular files and folders only."""
    overrides = overrides or {}
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        for n in names:
            if n in overrides:
                raw = overrides[n]
                info = tarfile.TarInfo(name=n)
                info.size = len(raw)
                info.mode = 0o600
                tar.addfile(info, io.BytesIO(raw))
                continue
            p = Path(folder) / n
            if p.is_symlink():
                raise SystemExit(f"hermes-native-build: {p} is a symlink")
            if p.is_dir():
                for sub in p.rglob("*"):
                    if sub.is_symlink():
                        raise SystemExit(f"hermes-native-build: {sub} is a symlink")
            tar.add(p, arcname=n, filter=lambda t: None if t.issym() or t.islnk() or "__pycache__" in Path(t.name).parts or t.name.endswith(".pyc") else t)
    return buf.getvalue()


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        raise SystemExit(__doc__.split("\n\n")[1])
    sys.exit(Build(sys.argv[1], json.loads(sys.argv[2]), sys.argv[3] if len(sys.argv) == 4 else None).run())
