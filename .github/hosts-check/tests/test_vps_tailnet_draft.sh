#!/usr/bin/env bash
# Paperclip on the tailnet, live in hosts/vps-apps/compose.yaml since spec 0023
# (docs/specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md), and the draft override it replaces
# (compose.tailnet.draft.yaml, spec 0016) retired: no compose.tailnet* file is left in hosts/vps-apps/, and no role,
# playbook, template or script under hosts/ names one. Read as files: Paperclip's 3100 is published on 127.0.0.1 and
# ${TAILNET_IPV4} only, its allowed origin is that address, it joins no network but its four (so no way out), no
# service publishes on 0.0.0.0, :: or with no address, and the role copies compose.yaml alone and passes no -f. The
# render, with every published port on 127.0.0.1 or the tailnet address, is checked with real `docker compose config`
# in tests/test_vps_compose_config.sh. The role's .env is rendered with Ansible's own filters: PAPERCLIP_ALLOWED_HOSTNAMES
# holds paperclip.<VPS_DOMAIN> (when set), the VPS's tailnet name and its tailnet address, so c1's vps-egress proxy can
# call Paperclip by name.
# Usage: .github/hosts-check/tests/test_vps_tailnet_draft.sh   (needs python3 with yaml and ansible-core)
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
check(pc["networks"] == {"egress": {}, "paperclip-db": {}, "llm-paperclip": {}, "manifest-paperclip": {},
                         "edge-paperclip": {"aliases": ["paperclip-edge"]},
                         "paperclip-hermes": {"aliases": ["paperclip-api"]},
                         "paperclip-openclaw": {"aliases": ["paperclip-api"]}},
      "Paperclip joins its database, OmniRoute, Manifest, Caddy, egress, and worker networks (paperclip-api)",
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
check(m and [x.strip() for x in m.group(1).split(",")] == ["compose.yaml", "valkey.conf", "caddy/Dockerfile", "caddy/Caddyfile", "caddy/apps.caddy", "hermes/Dockerfile"],
      "the role copies exactly compose.yaml, valkey.conf, Caddy's three files and Hermes's Dockerfile to the VPS",
      m.group(1) if m else "copy loop not found")
check("['docker', 'compose', '--project-directory'" in tasks and "'-f'" not in tasks and "--file" not in tasks,
      "the role's Compose commands pass no -f, so only compose.yaml is read")

# PAPERCLIP_ALLOWED_HOSTNAMES in the role's .env, rendered with Ansible's own filters and tests: c1's vps-egress proxy
# calls Paperclip by the VPS's tailnet name, so the name read from `tailscale status --self --json` (trailing dot
# stripped) is allowed beside paperclip.<VPS_DOMAIN> and the tailnet address, and a missing or odd name is left out.
import json
import jinja2
from ansible.plugins.filter.core import FilterModule
from ansible.plugins.test.core import TestModule
by_name = {t.get("name"): t for t in yaml.safe_load(tasks)}
check(by_name.get("Read this host's tailnet DNS name", {}).get("ansible.builtin.command") == "tailscale status --self --json",
      "the role reads the tailnet name with `tailscale status --self --json` (no `tailscale set`, `up` or login)")
env_task = by_name.get("The project's .env, from this host's own values", {})
env = jinja2.Environment()
env.filters.update(FilterModule().filters())
env.tests.update(TestModule().tests())
content = env.from_string(env_task.get("ansible.builtin.copy", {}).get("content", ""))
def render_env(dom, dns_name, raw=None):
    status = raw if raw is not None else json.dumps({"Self": {"DNSName": dns_name}})
    return content.render(vps_app_host_vps_domain_cmd={"stdout": dom}, vps_app_host_tailnet_ip={"stdout_lines": ["100.64.0.7"]},
                          vps_app_host_tailnet_status={"stdout": status}, vps_app_host_acme_ca="https://acme.example.test",
                          vps_app_host_pw={u: ["x", "1000", "1000", "", f"/home/{u}"] for u in ("valkey", "caddy", "matrix", "manifest")},
                          vps_app_host_app_users=[],
                          vps_app_host_caddy_user="caddy",
                          vps_app_host_matrix_user="matrix",
                          vps_app_host_manifest_user="manifest")
def allowed(dom, dns_name, raw=None):
    out = render_env(dom, dns_name, raw)
    got = [x for x in out.splitlines() if x.startswith("PAPERCLIP_ALLOWED_HOSTNAMES=")]
    return got[0].split("=", 1)[1] if got else None
for dom, name, raw, want, what in (
        ("example.test", "vps.tail.example.", None, "paperclip.example.test,vps.tail.example,100.64.0.7,paperclip-api",
         "with VPS_DOMAIN: paperclip.<domain>, the tailnet name (trailing dot stripped), the tailnet address and paperclip-api"),
        ("", "vps.tail.example.", None, "vps.tail.example,100.64.0.7,paperclip-api",
         "without VPS_DOMAIN: the tailnet name, the tailnet address and paperclip-api"),
        ("example.test", "", None, "paperclip.example.test,100.64.0.7,paperclip-api",
         "with no tailnet name (MagicDNS off): paperclip.<domain>, the tailnet address and paperclip-api"),
        ("", "", "{}", "100.64.0.7,paperclip-api", "with no domain and no Self: the tailnet address and paperclip-api"),
        ("", "bad name,with comma.", None, "100.64.0.7,paperclip-api", "a name that is not a DNS name is left out")):
    got = allowed(dom, name, raw)
    check(got == want, f"PAPERCLIP_ALLOWED_HOSTNAMES {what}", got)
check("MANIFEST_BETTER_AUTH_URL=https://manifest.example.test" in render_env("example.test", "vps.tail.example.").splitlines() and
      "MANIFEST_BETTER_AUTH_URL=http://127.0.0.1:2099" in render_env("", "vps.tail.example.").splitlines(),
      "MANIFEST_BETTER_AUTH_URL switches to https://manifest.<domain> when VPS_DOMAIN is set and falls back to loopback")
lens = [(i, len(x)) for i, x in enumerate(tasks.splitlines(), 1) if len(x) > 160]
check(not lens, "every line of the role's docker.yml is 160 characters or fewer (yamllint)", lens)
sys.exit(fail)
P
