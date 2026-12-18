#!/usr/bin/env python3
"""Build Hermes's profiles, skills and plugins from git with Hermes's own commands (runbook
hermes-orchestration-and-sandboxes.md, "Native build").

  hermes-native-build.py <hermes dir> <skills JSON>

<hermes dir> is hosts/vps-apps/hermes: profiles/<name>/ (distribution.yaml, config.yaml, SOUL.md), skills/<name>/
(Central Hub's own skills) and hermes-pack.yaml (the pinned plugins). <skills JSON> lists the curated skills the
Hermes image ships, as paths under /opt/hermes such as "skills/software-development/github".

Role vps_app_host runs this as root on the VPS. Everything that changes Hermes runs inside the container as the
hermes user (`docker exec -u hermes hermes ...`), so root never writes through a folder the hermes user owns.
  1. Profiles. builder and verifier are installed with `hermes profile install <dir> --force -y` when the profile is
     missing or any key of the distribution's config.yaml, or its SOUL.md, differs from the live one; then this waits
     for the installer's background plugin copies (plugins/.install-*, not its .install-metadata.json) to finish. `hermes profile install` refuses
     the name default, so default gets each differing key with `hermes config set` and its SOUL.md written.
  2. Skills. Every profile keeps the bundled-skill opt-out (.no-bundled-skills) and gets the curated image skills
     and Central Hub's own skills copied in when absent or different. Other skills (an agent's own) are kept.
  3. Plugins. Plugin symlinks (the old hand-made bubblewrap link) are removed; each pack plugin a profile gets is
     installed at its pinned SHA with `hermes -p <p> plugins install <catalog> --ref <sha> --enable --yes-deps`,
     unless .install-metadata.json already records that SHA (then it is only enabled when needed); bundled plugins
     are enabled; `absent` plugins are removed. After any plugin change, `hermes pm install venv` runs once.
Prints `changed: ...` for each change (the role restarts the gateway on one) and never prints a value from a
profile's config. Exits 0 with nothing done when Hermes has no data yet (a host before its first start).
"""
import io
import json
import re
import subprocess
import sys
import tarfile
import time
from pathlib import Path

import yaml

CONTAINER = "hermes"
DATA = "/opt/data"
SHA = re.compile(r"^[0-9a-f]{40}$")
NAME = re.compile(r"^[a-z0-9][a-z0-9-]*$")
SETTLE_SECONDS = 180
IMAGE = "/opt/hermes"
PYTHON = IMAGE + "/.venv/bin/python3"
OPT_OUT = ("This profile opted out of bundled-skill seeding (`hermes skills opt-out`).\n"
           "Written by role vps_app_host: Central Hub seeds a curated set instead.\n")

# Runs inside the container: copy each skill folder into <home>/skills when absent or different.
SKILL_COPY = r"""
import filecmp, json, os, shutil, sys
home, tmp, pairs = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
def same(a, b):
    c = filecmp.dircmp(a, b)
    if c.left_only or c.right_only or c.funny_files:
        return False
    if filecmp.cmpfiles(a, b, c.common_files, shallow=False)[1:] != ([], []):
        return False
    return all(same(os.path.join(a, d), os.path.join(b, d)) for d in c.common_dirs)
marker = os.path.join(home, ".no-bundled-skills")
if not os.path.isfile(marker):
    with open(marker, "w", encoding="utf-8") as f:
        f.write(os.environ["OPT_OUT"])
    print("changed: opt-out")
for src, rel in pairs:
    src = src.replace("@tmp", tmp)
    dst = os.path.join(home, "skills", rel)
    if os.path.islink(dst):
        os.unlink(dst)
    if os.path.isdir(dst) and same(src, dst):
        continue
    if os.path.isdir(dst):
        shutil.rmtree(dst)
    shutil.copytree(src, dst, symlinks=False)
    print("changed: skill " + rel)
"""


class Build:
    def __init__(self, root, skills):
        self.root = Path(root)
        self.skills = skills
        self.changed = []
        self.venv = False

    # Talking to the container, always as the hermes user.
    def sh(self, script, *args, stdin=None, check=True):
        argv = ["docker", "exec", "-i", "-u", "hermes", CONTAINER, "sh", "-c", script, "sh", *args]
        r = subprocess.run(argv, input=stdin if stdin is not None else b"", capture_output=True)
        if check and r.returncode != 0:
            raise SystemExit(f"hermes-native-build: a step inside the container failed: {script.split()[0]} ...\n"
                             + r.stderr.decode(errors="replace")[-2000:])
        return r

    def hermes(self, profile, *args, check=True):
        p = [] if profile == "default" else ["-p", profile]
        argv = ["docker", "exec", "-u", "hermes", CONTAINER, "hermes", *p, *args]
        r = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        if check and r.returncode != 0:
            raise SystemExit(f"hermes-native-build: `hermes {' '.join(p + list(args[:3]))}` failed\n{r.stderr[-2000:]}")
        return r.stdout

    def read(self, path):
        r = self.sh('[ -f "$1" ] && [ ! -L "$1" ] && cat "$1"', path, check=False)
        return r.stdout.decode() if r.returncode == 0 else None

    def note(self, what):
        self.changed.append(what)
        print(f"changed: {what}")

    @staticmethod
    def home(profile):
        return DATA if profile == "default" else f"{DATA}/profiles/{profile}"

    # 1. Profiles.
    def profiles(self):
        names = sorted(p.name for p in (self.root / "profiles").iterdir() if p.is_dir())
        if "default" not in names:
            raise SystemExit("hermes-native-build: profiles/default is missing")
        for name in names:
            if not NAME.match(name):
                raise SystemExit(f"hermes-native-build: bad profile folder name {name!r}")
            src = self.root / "profiles" / name
            manifest = yaml.safe_load((src / "distribution.yaml").read_text())
            if not isinstance(manifest, dict) or manifest.get("name") != name:
                raise SystemExit(f"hermes-native-build: profiles/{name}/distribution.yaml must name {name}")
            want = yaml.safe_load((src / "config.yaml").read_text()) or {}
            soul = (src / "SOUL.md").read_text()
            live_text = self.read(f"{self.home(name)}/config.yaml")
            live = (yaml.safe_load(live_text) or {}) if live_text is not None else None
            if name == "default":
                for key, value in drift(want, live or {}):
                    self.hermes("default", "config", "set", key, encode(value))
                    self.note(f"default {key}")
                if self.read(f"{DATA}/SOUL.md") != soul:
                    self.sh('cat > "$1.tmp" && mv -f "$1.tmp" "$1"', f"{DATA}/SOUL.md", stdin=soul.encode())
                    self.note("default SOUL.md")
                continue
            if live is not None and not drift(want, live) and self.read(f"{self.home(name)}/SOUL.md") == soul:
                continue
            self.sh('d=$(mktemp -d) && tar -x -C "$d" && hermes profile install "$d" --force -y; rc=$?; '
                    'rm -rf "$d"; exit $rc', stdin=tar_of(src, (p.name for p in sorted(src.iterdir()))))
            self.note(f"{name} installed from its distribution")
            self.settle(name)

    def settle(self, name):
        deadline = time.monotonic() + SETTLE_SECONDS
        while True:
            # The installer's own record (.install-metadata.json and its .lock) stays; only its work folders go.
            r = self.sh('[ -d "$1/plugins" ] || exit 0; find "$1/plugins" -mindepth 1 -maxdepth 1 -name ".install-*" '
                        '! -name ".install-metadata.json*"', self.home(name), check=False)
            if not r.stdout.strip():
                return
            if time.monotonic() > deadline:
                raise SystemExit(f"hermes-native-build: {name}'s plugin copies did not settle in {SETTLE_SECONDS} s")
            time.sleep(3)

    # 2. Skills.
    def seed_skills(self, profiles):
        local = self.root / "skills"
        names = sorted(p.name for p in local.iterdir() if p.is_dir()) if local.is_dir() else []
        pairs = [[f"{IMAGE}/{s}", s.split("/", 1)[1]] for s in self.skills] + [[f"@tmp/{n}", n] for n in names]
        blob = tar_of(local, names) if names else tar_of(self.root, [])
        for name in profiles:
            r = self.sh('d=$(mktemp -d) && tar -x -C "$d" && OPT_OUT="$4" "$1" -I -c "$2" "$3" "$d" "$5"; rc=$?; '
                        'rm -rf "$d"; exit $rc',
                        PYTHON, SKILL_COPY, self.home(name), OPT_OUT, json.dumps(pairs), stdin=blob)
            for line in r.stdout.decode().splitlines():
                if line.startswith("changed: "):
                    self.note(f"{name} {line[len('changed: '):]}")

    # 3. Plugins.
    def plugins(self, profiles, pack):
        for name in profiles:
            home = self.home(name)
            r = self.sh('[ -d "$1/plugins" ] || exit 0; find "$1/plugins" -mindepth 1 -maxdepth 1 -type l -print -delete',
                        home)
            for link in r.stdout.decode().split():
                self.note(f"{name} removed plugin symlink {link.rsplit('/', 1)[-1]}")
            listed = {e.get("name"): e for e in json.loads(self.hermes(name, "plugins", "list", "--json") or "[]")}
            meta = json.loads(self.read(f"{home}/plugins/.install-metadata.json") or "{}")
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
                if rev != p["ref"]:
                    force = ["--force"] if (p["dir"] in meta or p["dir"] in listed) else []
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
        if self.venv:
            self.hermes("default", "pm", "install", "venv")
            self.note("dependency environment re-synced (hermes pm install venv)")

    def run(self):
        if self.sh('[ -f "$1/config.yaml" ]', DATA, check=False).returncode != 0:
            print("hermes-native-build: no Hermes data yet; nothing to do")
            return 0
        pack = load_pack(self.root / "hermes-pack.yaml")
        self.profiles()
        profiles = sorted(p.name for p in (self.root / "profiles").iterdir() if p.is_dir())
        self.seed_skills(profiles)
        self.plugins(profiles, pack)
        print(f"hermes-native-build: {len(self.changed)} change(s) on {', '.join(profiles)}")
        return 0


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
    return {"plugins": plugins, "bundled": bundled, "absent": absent}


def leaves(doc, prefix=""):
    """Each non-mapping value of a mapping at its dotted key; a list is one value."""
    out = {}
    for k, v in (doc or {}).items():
        key = f"{prefix}{k}"
        if isinstance(v, dict) and v:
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


def drift(want, live):
    """The (key, wanted value) pairs of the distribution's config.yaml that the live config does not hold."""
    return [(k, v) for k, v in leaves(want).items() if at(live, k) != v]


def encode(value):
    """A `hermes config set` value: a plain string when YAML reads it back as itself, JSON (valid YAML) otherwise."""
    if isinstance(value, str) and value and yaml.safe_load(value) == value:
        return value
    return json.dumps(value)


def tar_of(folder, names):
    """A tar stream of the named entries of folder, regular files and folders only."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        for n in names:
            p = Path(folder) / n
            if p.is_symlink():
                raise SystemExit(f"hermes-native-build: {p} is a symlink")
            tar.add(p, arcname=n, filter=lambda t: None if t.issym() or t.islnk() else t)
    return buf.getvalue()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__.split("\n\n")[1])
    sys.exit(Build(sys.argv[1], json.loads(sys.argv[2])).run())
