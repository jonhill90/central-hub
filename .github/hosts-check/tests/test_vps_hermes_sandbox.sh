#!/usr/bin/env bash
# Hermes profile sandbox parity (runbook hermes-orchestration-and-sandboxes.md, step 1): the role's "Hold every Hermes
# profile in the bubblewrap sandbox" task in hosts/ansible/roles/vps_app_host/tasks/docker.yml, run for real against a
# stand-in data folder with a `docker` stand-in that writes each `hermes config set` and `plugins enable` into the
# profile's config.yaml. It sets terminal.backend bubblewrap, the shared cwd, home_default_deny all and the plugin
# in the default profile and in every named one, links the plugin relatively into each named profile, gives only the
# workspace profiles home_allow and a read-write bind of /opt/data/workspace, removes an empty profile folder, stops
# on a profile folder with files but no config.yaml, and changes nothing on a second run.
# vps-apply's hermes_sandbox_proof passes only when every profile holds, and prints profile names, never a value.
# Usage: .github/hosts-check/tests/test_vps_hermes_sandbox.sh   (needs python3 with PyYAML)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
python3 -I - hosts/ansible/roles/vps_app_host "$t" <<'P'
import importlib.machinery, importlib.util, json, os, subprocess, sys
from pathlib import Path

import yaml

role, t = Path(sys.argv[1]), Path(sys.argv[2])
fail = 0
def check(cond, msg, detail=""):
    global fail
    if cond:
        print(f"ok   {msg}")
    else:
        fail = 1
        print(f"FAIL {msg}: {detail}")

defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
tasks = yaml.safe_load((role / "tasks/docker.yml").read_text())
names = [x.get("name") for x in tasks]
task = tasks[names.index("Hold every Hermes profile in the bubblewrap sandbox")]
restart = tasks[names.index("Restart Hermes's gateway after a profile's sandbox changed")]
argv = task["ansible.builtin.command"]["argv"]
check(argv[:3] == ["python3", "-I", "-c"] and argv[4].endswith("/data") and
      argv[5] == "{{ vps_app_host_hermes_sandbox_cwd }}" and
      argv[6] == "{{ vps_app_host_hermes_workspace_profiles | to_json }}",
      "the task runs its own code on the hermes data folder, the sandbox cwd and the workspace profiles", argv[4:])
check(names.index("Restart Hermes after enabling gateway Webapp") < names.index(task["name"]) < names.index(restart["name"])
      < names.index("Every container runs and every proof passes") and
      restart.get("when") == "'changed' in (vps_app_host_hermes_sandbox.stdout | default(''))",
      "the sandbox task runs after Hermes's container is up, restarts the gateway only on a change, before the proofs")
check(defaults["vps_app_host_hermes_sandbox_cwd"] == "/var/tmp/hermes-sandbox-work" and
      defaults["vps_app_host_hermes_workspace_profiles"] == ["builder"],
      "by default the cwd is /var/tmp/hermes-sandbox-work and only builder sees the workspace")
code = argv[3]

# The docker stand-in: `exec hermes install ...` is recorded; `exec -u hermes hermes hermes [-p name] config set k v`
# and `plugins enable bubblewrap` write the profile's config.yaml as Hermes would.
data = t / "data"
log = t / "docker.log"
bin_ = t / "bin"
bin_.mkdir()
(bin_ / "docker").write_text(f"""#!{sys.executable}
import json, sys
from pathlib import Path
import yaml
data, log = Path({str(data)!r}), Path({str(log)!r})
a = sys.argv[1:]
with log.open("a") as f:
    f.write(json.dumps(a) + "\\n")
if a[:2] == ["exec", "hermes"]:
    sys.exit(0)
assert a[:5] == ["exec", "-u", "hermes", "hermes", "hermes"], a
a = a[5:]
home = data
if a[:1] == ["-p"]:
    home, a = data / "profiles" / a[1], a[2:]
cfg = home / "config.yaml"
doc = yaml.safe_load(cfg.read_text()) or {{}}
if a[:2] == ["config", "set"]:
    node = doc
    *path, last = a[2].split(".")
    for k in path:
        node = node.setdefault(k, {{}})
    node[last] = yaml.safe_load(a[3])
elif a[:3] == ["plugins", "enable", "bubblewrap"]:
    doc.setdefault("plugins", {{}}).setdefault("enabled", []).append("bubblewrap")
else:
    sys.exit(f"unexpected: {{a}}")
cfg.write_text(yaml.safe_dump(doc, sort_keys=False))
""")
(bin_ / "docker").chmod(0o755)
env = {**os.environ, "PATH": f"{bin_}:{os.environ.get('PATH', '')}"}
def run(workspace=("builder",)):
    log.write_text("")
    r = subprocess.run([sys.executable, "-I", "-c", code, str(data), "/var/tmp/hermes-sandbox-work", json.dumps(list(workspace))],
                       capture_output=True, text=True, env=env)
    return r, [json.loads(x) for x in log.read_text().splitlines()]

(data / "plugins/bubblewrap").mkdir(parents=True)
(data / "config.yaml").write_text("model:\n  default: m\nplugins:\n  enabled:\n  - google\n")
for p in ("architect", "builder"):
    (data / "profiles" / p).mkdir(parents=True)
    (data / "profiles" / p / "config.yaml").write_text("model:\n  default: m\n")
(data / "profiles/bench-mem-empty").mkdir()
# A named profile already in the sandbox, with an old absolute link that resolves only in the container.
done = data / "profiles/ops"
(done / "plugins").mkdir(parents=True)
(done / "plugins/bubblewrap").symlink_to("/opt/data/plugins/bubblewrap")
(done / "config.yaml").write_text("plugins:\n  enabled:\n    - bubblewrap\n  entries:\n    bubblewrap:\n      settings:\n"
                                  "        home_default_deny: all\nterminal:\n  backend: bubblewrap\n"
                                  "  cwd: /var/tmp/hermes-sandbox-work\n")

loader = importlib.machinery.SourceFileLoader("vps_apply", str(role / "files/vps-apply.py"))
spec = importlib.util.spec_from_loader("vps_apply", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
before = m.hermes_sandbox_proof(data)
check(before.startswith("FAIL (0/5 profiles;") and "default: backend" in before and "bench-mem-empty: no config" in before
      and "ops: plugin" in before and "/var/tmp" not in before,
      "the proof fails before the task, naming each profile and what it lacks, never a value", before)

r, calls = run()
check(r.returncode == 0, "the task runs", r.stderr)
check(not (data / "profiles/bench-mem-empty").exists() and "removed empty profile folder bench-mem-empty" in r.stdout,
      "an empty profile folder is removed", r.stdout)
check(["exec", "hermes", "install", "-d", "-o", "hermes", "-g", "hermes", "-m", "0750", "/var/tmp/hermes-sandbox-work"] in calls,
      "the sandbox cwd is made in the container, owned by hermes")
for p in ("architect", "builder", "ops"):
    link = data / "profiles" / p / "plugins/bubblewrap"
    check(link.is_symlink() and os.readlink(link) == "../../../plugins/bubblewrap" and link.is_dir(),
          f"{p} links the shared plugin relatively, so the link resolves on the host too", os.readlink(link))
docs = {p: yaml.safe_load((data / ("profiles/" + p if p != "default" else "") / "config.yaml").read_text())
        for p in ("default", "architect", "builder", "ops")}
for p, doc in docs.items():
    bw = doc["plugins"]["entries"]["bubblewrap"]
    check(doc["terminal"] == {"backend": "bubblewrap", "cwd": "/var/tmp/hermes-sandbox-work"} and
          bw["settings"]["home_default_deny"] == "all" and "bubblewrap" in doc["plugins"]["enabled"],
          f"{p}: terminal.backend bubblewrap, the shared cwd, home_default_deny all and the plugin enabled", doc)
check(docs["builder"]["plugins"]["entries"]["bubblewrap"]["settings"].get("home_allow") == ["workspace"] and
      docs["builder"]["plugins"]["entries"]["bubblewrap"]["settings"].get("binds") ==
      [{"src": "/opt/data/workspace", "readonly": False}] and
      not {"home_allow", "binds"} & docs["architect"]["plugins"]["entries"]["bubblewrap"]["settings"].keys(),
      "only the workspace profile sees /opt/data/workspace, read-write")
check(not any("-p" in c and "ops" in c for c in calls), "a profile already in the sandbox is not written again", calls)
check(["exec", "-u", "hermes", "hermes", "hermes", "config", "set", "terminal.backend", "bubblewrap"] in calls and
      not any(c[5:7] == ["-p", "default"] for c in calls), "the default profile is written with no -p", calls)
proof = m.hermes_sandbox_proof(data)
check(proof == "pass (4/4 profiles: terminal.backend bubblewrap, home_default_deny all)", "the proof passes after the task", proof)

r2, calls2 = run()
check(r2.returncode == 0 and "changed" not in r2.stdout and all(c[:2] == ["exec", "hermes"] for c in calls2),
      "a second run changes nothing", (r2.stdout, calls2))

(data / "profiles/stray").mkdir()
(data / "profiles/stray/notes.md").write_text("x")
r3, _ = run()
check(r3.returncode != 0 and "stray has files but no config.yaml" in r3.stderr and (data / "profiles/stray/notes.md").exists(),
      "a profile folder with files but no config.yaml stops the task and keeps its files", r3.stderr)
check(m.hermes_sandbox_proof(data).startswith("FAIL (4/5 profiles; stray: no config)"), "and fails the proof")
(data / "profiles/stray/notes.md").unlink()
(data / "profiles/stray").rmdir()

cfg = data / "profiles/architect/config.yaml"
cfg.write_text(cfg.read_text().replace("backend: bubblewrap", "backend: local"))
check(m.hermes_sandbox_proof(data) == "FAIL (3/4 profiles; architect: backend)", "a profile back on the local backend fails")
r4, calls4 = run()
check(r4.returncode == 0 and "changed: architect terminal.backend" in r4.stdout and
      m.hermes_sandbox_proof(data).startswith("pass"), "and the task puts it back", r4.stdout)
check(not m.hermes_sandbox_proof(t / "missing").startswith("pass"), "a missing data folder fails the proof")
sys.exit(fail)
P
