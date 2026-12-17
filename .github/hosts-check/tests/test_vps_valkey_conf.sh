#!/usr/bin/env bash
# Valkey keeps all its state in dump.rdb under both runtimes (docs/specs/0011-vps-docker-compose-caddy.md, "Backup,
# restore and cutover"), which vps-backup's RDB copy rests on: role vps_app_host writes `appendonly no` into the host
# package's valkey.conf (the Podman runtime) whatever the runtime, replacing any appendonly line, and
# hosts/vps-apps/valkey.conf, the file the Docker `valkey` service reads, sets `appendonly no` too, keeps its RDB as
# /data/dump.rdb (the host's /var/lib/valkey) and includes the password file. The role copies that file into the
# Compose project.
# Usage: .github/hosts-check/tests/test_vps_valkey_conf.sh   (needs python3 with yaml)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
python3 -I - hosts/ansible/roles/vps_app_host hosts/vps-apps <<'P'
import re, sys
from pathlib import Path
import yaml

role, apps = Path(sys.argv[1]), Path(sys.argv[2])
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

defaults = yaml.safe_load((role / "defaults/main.yml").read_text())
tasks = yaml.safe_load((role / "tasks/main.yml").read_text())
hits = [x for x in tasks if (x.get("ansible.builtin.lineinfile") or {}).get("line", "").startswith("appendonly")]
task = hits[0] if len(hits) == 1 else {}
li = task.get("ansible.builtin.lineinfile", {})
check(len(hits) == 1 and li.get("path") == "{{ vps_app_host_valkey_conf }}" and li.get("line") == "appendonly no" and
      li.get("regexp") == "^appendonly " and defaults["vps_app_host_valkey_conf"] == "/etc/valkey/valkey.conf",
      "the role writes `appendonly no` into the host package's /etc/valkey/valkey.conf", hits)
check("when" not in task and task.get("notify") == "Restart Valkey if it runs",
      "it does so under either runtime, with no condition, and restarts a running host Valkey", task)
# What lineinfile does with that regexp and line: the last matching line becomes the line, or the line is added.
for before in ("port 6379\nappendonly yes\n", "port 6379\n", "appendonly no\n"):
    lines = before.splitlines()
    idx = [i for i, x in enumerate(lines) if re.search(li.get("regexp", "^$"), x)]
    if idx:
        lines[idx[-1]] = li.get("line", "")
    else:
        lines.append(li.get("line", ""))
    check([x for x in lines if x.startswith("appendonly")] == ["appendonly no"],
          f"a host valkey.conf of {before!r} ends with appendonly no only", lines)
order = [x.get("name", "") for x in tasks]
check(order.index(task.get("name")) < order.index("Valkey runs once its password exists"),
      "the setting is written before the host Valkey starts", order)

conf = [x.strip() for x in (apps / "valkey.conf").read_text().splitlines() if x.strip() and not x.startswith("#")]
check([x for x in conf if x.startswith("appendonly")] == ["appendonly no"],
      "hosts/vps-apps/valkey.conf, the Docker valkey service's file, sets appendonly no and nothing else for it", conf)
check({"dir /data", "dbfilename dump.rdb", "include /etc/valkey/vps-secret.conf", "protected-mode yes"} <= set(conf) and
      not any(x.startswith("requirepass") for x in conf),
      "it keeps dump.rdb in /data, includes the password file and holds no password", conf)
v = yaml.safe_load((apps / "compose.yaml").read_text())["services"]["valkey"]
check("./valkey.conf:/etc/valkey/valkey.conf:ro" in v["volumes"] and "/var/lib/valkey:/data" in v["volumes"] and
      "${VALKEY_SECRET_CONF:-/etc/valkey/vps-secret.conf}:/etc/valkey/vps-secret.conf:ro" in v["volumes"],
      "the valkey container reads that file, the host's data folder and the password file read-only")
docker = yaml.safe_load((role / "tasks/docker.yml").read_text())
copied = [x["loop"] for x in docker if x.get("name") == "The Compose project's files from hosts/vps-apps/"]
check(copied and "valkey.conf" in copied[0], "the role copies hosts/vps-apps/valkey.conf into the Compose project", copied)
sys.exit(fail)
P
