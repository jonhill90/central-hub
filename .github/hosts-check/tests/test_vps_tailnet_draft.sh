#!/usr/bin/env bash
# The tailnet draft for the VPS apps (hosts/vps-apps/compose.tailnet.draft.yaml, docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md),
# read as a file: it is marked a draft, is not active (role vps_app_host neither copies it nor names it, and no
# playbook, template or script under hosts/ does), changes Paperclip only, publishes on ${TAILNET_IPV4} only, adds no
# network, host entry, DNS server, capability or mount, and names no address, lab range or tailnet name. The merged
# render, with every published port on 127.0.0.1 or the tailnet address, is checked with real `docker compose config`
# in tests/test_vps_compose_config.sh.
# Usage: .github/hosts-check/tests/test_vps_tailnet_draft.sh   (needs python3 with yaml)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
python3 -I - hosts/vps-apps/compose.tailnet.draft.yaml hosts/vps-apps/compose.yaml hosts/ansible <<'P'
import re, sys
from pathlib import Path
import yaml

draft_path, base_path, ansible = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
text = draft_path.read_text()
draft = yaml.safe_load(text)
base = yaml.safe_load(base_path.read_text())
fail = 0
def check(cond, msg, detail=""):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
    fail |= not cond

check(text.startswith("# DRAFT, NOT ACTIVE") and draft.get("x-status") == "draft-awaiting-owner-decision",
      "the file says it is a draft awaiting the owner's decision, in its first line and its x-status")
check(set(draft) == {"x-status", "services"} and "name" not in draft,
      "it holds services only: no project name, network or volume of its own", sorted(draft))
s = draft["services"]
check(set(s) == {"paperclip"} and set(s["paperclip"]) == {"ports", "environment"},
      "it changes Paperclip's ports and environment only", {k: sorted(v) for k, v in s.items()})
check(s["paperclip"]["ports"] == ["${TAILNET_IPV4:?}:3100:3100"],
      "Paperclip's 3100 is published on ${TAILNET_IPV4} only (required, so an unset address fails the render)",
      s["paperclip"]["ports"])
check(s["paperclip"]["environment"] == {"PAPERCLIP_PUBLIC_URL": "http://${TAILNET_IPV4:?}:3100"},
      "Paperclip's allowed origin is the tailnet address, nothing else in its environment changes",
      s["paperclip"]["environment"])
forbidden = {"networks", "network_mode", "extra_hosts", "dns", "dns_search", "cap_add", "privileged", "volumes",
             "devices", "pid", "ipc", "userns_mode", "security_opt", "build", "image", "user"}
check(not any(forbidden & set(v) for v in s.values()),
      "no network, host entry, DNS server, capability, mount, image or user is added (Paperclip keeps no way out)")
base_pc = base["services"]["paperclip"]
check("egress" not in base_pc["networks"] and "egress" not in base["services"]["openclaw"]["networks"],
      "in the base, Paperclip and OpenClaw are not on egress, and the draft adds no network to change that")
check(all(f"${{TAILNET_IPV4:?}}:{p}:{p}" in base["services"][n]["ports"] for n, p in (("omniroute", 20128), ("openclaw", 18789))),
      "OmniRoute's 20128 and OpenClaw's 18789 are already on the tailnet address in the base, so the draft adds Paperclip only")
body = "\n".join(x.split("#", 1)[0] for x in text.splitlines())
check(not re.search(r"\b\d{1,3}(\.\d{1,3}){3}\b", body) and not re.search(r"(?i)\.ts\.net\b|tailscale0|\b10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.", body),
      "it names no address, lab range, interface or tailnet name: the address comes from the host's own .env")

# Not active: nothing under hosts/ansible names the draft, and the role's copy list leaves it out.
named = [str(p) for p in ansible.rglob("*") if p.is_file() and "compose.tailnet" in p.read_text(errors="replace")]
check(not named, "no role, playbook, template or script under hosts/ansible names the draft", named)
tasks = (ansible / "roles/vps_app_host/tasks/docker.yml").read_text()
m = re.search(r"loop: \[(compose\.yaml[^\]]*)\]", tasks)
check(m and [x.strip() for x in m.group(1).split(",")] == ["compose.yaml", "valkey.conf", "caddy/Dockerfile", "caddy/Caddyfile", "caddy/apps.caddy"],
      "the role copies exactly compose.yaml, valkey.conf and Caddy's three files to the VPS, not the draft",
      m.group(1) if m else "copy loop not found")
check("['docker', 'compose', '--project-directory'" in tasks and "'-f'" not in tasks and "--file" not in tasks,
      "the role's Compose commands pass no -f, so only compose.yaml is read")
sys.exit(fail)
P
