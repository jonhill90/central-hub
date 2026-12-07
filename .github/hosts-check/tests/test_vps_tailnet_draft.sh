#!/usr/bin/env bash
# Paperclip on the tailnet, live in hosts/vps-apps/compose.yaml since spec 0023
# (docs/specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md), and the draft override it replaces
# (compose.tailnet.draft.yaml, spec 0016) retired: no compose.tailnet* file is left in hosts/vps-apps/, and no role,
# playbook, template or script under hosts/ names one. Read as files: Paperclip's 3100 is published on 127.0.0.1 and
# ${TAILNET_IPV4} only, its allowed origin is that address, it joins no network but its four (so no way out), no
# service publishes on 0.0.0.0, :: or with no address, and the role copies compose.yaml alone and passes no -f. The
# render, with every published port on 127.0.0.1 or the tailnet address, is checked with real `docker compose config`
# in tests/test_vps_compose_config.sh.
# Usage: .github/hosts-check/tests/test_vps_tailnet_draft.sh   (needs python3 with yaml)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
python3 -I - hosts/vps-apps hosts <<'P'
import re, sys
from pathlib import Path
import yaml

apps, hosts = Path(sys.argv[1]), Path(sys.argv[2])
base = yaml.safe_load((apps / "compose.yaml").read_text())
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

left = sorted(p.name for p in apps.glob("compose*.y*ml") if p.name != "compose.yaml")
check(not left, "hosts/vps-apps/ holds compose.yaml alone: the tailnet draft is retired, not kept beside it", left)
named = sorted(str(p) for p in hosts.rglob("*") if p.is_file() and "compose.tailnet" in p.read_text(errors="replace"))
check(not named, "no role, playbook, template or script under hosts/ names a compose.tailnet file", named)

s = base["services"]
pc = s["paperclip"]
check(pc["ports"] == ["127.0.0.1:3100:3100", "${TAILNET_IPV4:?}:3100:3100"],
      "Paperclip's 3100 is published on loopback and ${TAILNET_IPV4} only (required, so an unset address fails the render)",
      pc["ports"])
check(pc["environment"].get("PAPERCLIP_PUBLIC_URL") == "http://${TAILNET_IPV4:?}:3100",
      "Paperclip's allowed origin is the tailnet address", pc["environment"].get("PAPERCLIP_PUBLIC_URL"))
check(pc["environment"].get("PAPERCLIP_DEPLOYMENT_MODE") == "authenticated" and
      pc["environment"].get("PAPERCLIP_DEPLOYMENT_EXPOSURE") == "private",
      "Paperclip stays in authenticated mode with private exposure (D-0046 rule 20)")
check(pc["networks"] == ["paperclip-db", "llm-paperclip", "edge-paperclip", "loop"],
      "Paperclip joins its database's, OmniRoute's, Caddy's and the loop network only: no egress, no way out",
      pc["networks"])
forbidden = {"network_mode", "extra_hosts", "dns", "dns_search", "cap_add", "privileged", "devices", "pid", "ipc",
             "userns_mode"}
check(not forbidden & set(pc), "Paperclip has no host network, host entry, DNS server, capability or device",
      sorted(forbidden & set(pc)))
everywhere = [(n, p) for n, v in s.items() for p in v.get("ports", [])
              if str(p).startswith(("0.0.0.0:", "[::]:", "::")) or str(p).count(":") < 2]
check(not everywhere, "no service publishes on 0.0.0.0, :: or with no host address", everywhere)
check(all(f"${{TAILNET_IPV4:?}}:{p}:{p}" in s[n]["ports"] for n, p in
          (("omniroute", 20128), ("openclaw", 18789), ("paperclip", 3100))),
      "OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100 are on the tailnet address, c1's three granted ports")

tasks = (hosts / "ansible/roles/vps_app_host/tasks/docker.yml").read_text()
m = re.search(r"loop: \[(compose\.yaml[^\]]*)\]", tasks)
check(m and [x.strip() for x in m.group(1).split(",")] == ["compose.yaml", "valkey.conf", "caddy/Dockerfile", "caddy/Caddyfile", "caddy/apps.caddy"],
      "the role copies exactly compose.yaml, valkey.conf and Caddy's three files to the VPS",
      m.group(1) if m else "copy loop not found")
check("['docker', 'compose', '--project-directory'" in tasks and "'-f'" not in tasks and "--file" not in tasks,
      "the role's Compose commands pass no -f, so only compose.yaml is read")
sys.exit(fail)
P
