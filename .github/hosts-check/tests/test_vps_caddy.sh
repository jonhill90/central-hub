#!/usr/bin/env bash
# Caddy for the VPS apps (hosts/vps-apps/caddy/, docs/specs/0011-vps-docker-compose-caddy.md): both stages of its
# Dockerfile pinned by digest and the Cloudflare module by tag, the builder's file capability removed; the Caddyfile
# turns the admin API off, reads the token at run time only ({env.CF_DNS_API_TOKEN}), listens on 8443 and serves one
# wildcard site; in apps.caddy the 403 (and close) for addresses outside 100.64.0.0/10 is the first handle block, comes
# before every route, trusts no forwarded header, and every route's matcher repeats the range; and Compose runs Caddy as
# its own user with no capability, 443 on the tailnet address to 8443 inside.
# Usage: .github/hosts-check/tests/test_vps_caddy.sh   (needs python3 with yaml)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
python3 -I - hosts/vps-apps <<'P'
import re, sys
from pathlib import Path
import yaml

d = Path(sys.argv[1])
fail = 0
def ok(msg): print(f"ok   {msg}")
def bad(msg):
    global fail
    print(f"FAIL {msg}")
    fail = 1
def check(cond, msg, detail=""):
    ok(msg) if cond else bad(f"{msg}: {detail}")

def lines(text):
    """Directive lines without comments or blank lines."""
    return [x.split("#", 1)[0].strip() for x in text.splitlines() if x.split("#", 1)[0].strip()]

def blocks(text):
    """The top-level directives of a Caddyfile block body, each as (first line, body lines), in file order."""
    out, depth, cur = [], 0, None
    for x in lines(text):
        if depth == 0:
            cur = (x.rstrip("{").strip(), [])
            out.append(cur)
        elif cur is not None:
            cur[1].append(x)
        depth += x.count("{") - x.count("}")
    return out

docker = (d / "caddy/Dockerfile").read_text()
froms = re.findall(r"^FROM (\S+)", docker, re.M)
check(len(froms) == 2 and all(re.fullmatch(r"docker\.io/library/caddy:2\.11\.9-(builder-)?alpine@sha256:[0-9a-f]{64}", f)
                              for f in froms), "both stages of Caddy's Dockerfile are pinned by digest", froms)
check(re.search(r"xcaddy build v2\.11\.9 --with github\.com/caddy-dns/cloudflare@v\d+\.\d+\.\d+\b", docker),
      "the Cloudflare DNS-01 module is pinned by tag")
check("setcap -r /usr/bin/caddy" in docker and not re.search(r"^USER\s+(root|0)\b", docker, re.M) and
      not re.search(r"^EXPOSE", docker, re.M), "the build removes the binary's file capability and sets no root user")

cf = (d / "caddy/Caddyfile").read_text()
top = blocks(cf)
glob = top[0][1] if top and top[0][0] == "" else []
check("admin off" in glob, "the global options turn the admin API off", glob)
check("https_port 8443" in glob and not any(x.startswith("http_port") for x in glob) and
      "auto_https disable_redirects" in glob, "Caddy listens on 8443 inside, with no port 80 redirect")
check("dns cloudflare {env.CF_DNS_API_TOKEN}" in lines(cf) and "{$CF_DNS_API_TOKEN}" not in cf,
      "the token is read at run time as {env.CF_DNS_API_TOKEN}, never substituted into the loaded config")
sites = [h for h, _ in top if h and not h.startswith(("(", "import"))]
check(sites == ["http://127.0.0.1:8082", "*.{$VPS_DOMAIN}"],
      "one wildcard site for the domain and the loopback health answer, nothing else", sites)
health = dict(top)["http://127.0.0.1:8082"]
check("bind 127.0.0.1" in health, "the health answer binds loopback inside the container only")
check("import tailnet_apps" in dict(top)["*.{$VPS_DOMAIN}"] and ("import apps.caddy", []) in top,
      "the site imports the tailnet check and routes from apps.caddy")

apps = (d / "caddy/apps.caddy").read_text()
snip = dict(blocks(apps)).get("(tailnet_apps)", [])
body = blocks("\n".join(snip))
handles = [h for h, _ in body if h.startswith("handle")]
check(handles and handles[0] == "handle @not_tailnet", "the first handle block is the tailnet check", handles)
first_route = min((i for i, (h, _) in enumerate(body) if h.startswith("handle") and h != "handle @not_tailnet"), default=-1)
check(body.index(next(b for b in body if b[0] == "handle @not_tailnet")) < first_route,
      "the 403 comes before every route")
check(("@not_tailnet not remote_ip 100.64.0.0/10", []) in body and
      dict(body)["handle @not_tailnet"][:2] == ["respond 403 {", "close"],
      "@not_tailnet is any address outside 100.64.0.0/10, answered 403 with the connection closed")
check(not any(h.startswith("respond") for h, _ in body),
      "no bare respond at the top of the snippet, which Caddy would run after the handle routes")
check(not re.search(r"trusted_proxies|client_ip|X-Forwarded-For", "\n".join(lines(apps) + lines(cf))),
      "no forwarded header is trusted: the check reads the connection's own address")
matchers = {h.split()[0]: b for h, b in body if h.startswith("@") and h != "@not_tailnet not remote_ip 100.64.0.0/10"}
routes = {h.split()[1]: b for h, b in body if h.startswith("handle @") and h != "handle @not_tailnet"}
check(routes and set(routes) == set(matchers) and all("remote_ip 100.64.0.0/10" in matchers[r] for r in routes),
      "every route's matcher repeats the tailnet range", {r: matchers.get(r) for r in routes})
upstream = {r: b[0] for r, b in routes.items()}
mobile = routes.pop("@hermes_mobile", [])
upstream.pop("@hermes_mobile", None)
mobile_match = matchers.get("@hermes_mobile", [])
pattern = next((line.split(" ", 1)[1] for line in mobile_match if line.startswith("path_regexp ")), r"(?!)")
check("host hermes.{$VPS_DOMAIN}" in mobile_match and
      handles.index("handle @hermes_mobile") < handles.index("handle @hermes") and
      mobile == ["uri strip_prefix /gateway", "reverse_proxy hermes-edge:8642", "}"],
      "the mobile API route is scoped to the Hermes host and precedes the Webapp fallback")
allowed = ("/health", "/health/detailed", "/v1/capabilities", "/v1/models", "/v1/skills", "/v1/toolsets",
           "/v1/runs", "/v1/runs/run_1", "/v1/runs/run_1/events", "/v1/runs/run_1/stop",
           "/v1/runs/run_1/steer", "/v1/runs/run_1/approval", "/v1/runs/run_1/clarify",
           "/api/model/options", "/api/sessions", "/api/sessions/session-1",
           "/api/sessions/session-1/messages", "/api/sessions/agent:main:local:dm:abc/messages",
           "/api/sessions/agent:main:local:dm:abc/messages/msg-1", "/api/sessions/session-1/chat",
           "/api/sessions/session-1/chat/stream", "/api/jobs", "/api/jobs/job-1", "/api/jobs/job-1/run")
denied = ("/api/sessions", "/v1/runs", "/gateway", "/gateway/api/config", "/gateway/api/env",
          "/gateway/api/status", "/gateway/v1/responses", "/gateway/v1/runs/run_1/extra",
          "/gateway/api/sessions/id/extra", "/gateway/api/platforms/webhook/events")
check(all(re.fullmatch(pattern, "/gateway" + p) for p in allowed) and
      not any(re.search(pattern, p) for p in denied),
      "the mobile path allowlist admits client endpoints and excludes Webapp and unrelated API paths")
check(upstream == {"@omniroute": "reverse_proxy omniroute-edge:20128", "@openclaw": "reverse_proxy openclaw-edge:18789",
                   "@hermes": "reverse_proxy hermes-edge:9119", "@paperclip": "reverse_proxy paperclip-edge:3100",
                   "@matrix": "reverse_proxy matrix-edge:6167", "@manifest": "reverse_proxy manifest-edge:2099",
                   "@memory": "reverse_proxy memory-facade-edge:8650"} and
      all(f"host {r[1:]}.{{$VPS_DOMAIN}}" in matchers[r] for r in routes),
      "the seven routes send each app's name to its container on its edge network by alias", upstream)
c_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["omniroute"]["networks"]
check(c_nets.get("edge-omniroute") == {"aliases": ["omniroute-edge"]},
      "omniroute-edge is OmniRoute's alias on edge-omniroute, so Caddy never dials its egress address", c_nets)
o_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["openclaw"]["networks"]
check(o_nets.get("edge-openclaw") == {"aliases": ["openclaw-edge"]},
      "openclaw-edge is OpenClaw's alias on edge-openclaw, so Caddy never dials its egress address", o_nets)
h_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["hermes"]["networks"]
check(h_nets.get("edge-hermes") == {"aliases": ["hermes-edge"]},
      "hermes-edge is Hermes's alias on edge-hermes, so Caddy never dials its egress address", h_nets)
p_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["paperclip"]["networks"]
check(p_nets.get("edge-paperclip") == {"aliases": ["paperclip-edge"]},
      "paperclip-edge is Paperclip's alias on edge-paperclip, so Caddy never dials its egress address", p_nets)
m_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["matrix"]["networks"]
check(m_nets.get("edge-matrix") == {"aliases": ["matrix-edge"]},
      "matrix-edge is Matrix's alias on edge-matrix", m_nets)
mf_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["manifest-gateway"]["networks"]
check(mf_nets.get("edge-manifest") == {"aliases": ["manifest-edge"]},
      "manifest-edge is Manifest's alias on edge-manifest, so Caddy never dials its egress address", mf_nets)
mem_nets = yaml.safe_load((d / "compose.yaml").read_text())["services"]["hermes-memory-facade"]["networks"]
check(mem_nets.get("edge-memory-facade") == {"aliases": ["memory-facade-edge"]},
      "memory-facade-edge is hermes-memory-facade's alias on edge-memory-facade", mem_nets)
check(handles[-1] == "handle" and dict(body)["handle"] == ["respond 404", "}"],
      "the last handle block answers 404 for an unknown name", handles)
check(not re.search(r"\b\d{1,3}(\.\d{1,3}){3}\b(?<!100\.64\.0\.0)", apps) and
      not re.search(r"[a-z0-9-]+\.(com|net|org|io|dev|app)\b", apps) and not re.search(r"^\S+\.(com|net|org|io|dev|app) \{", cf, re.M),
      "apps.caddy holds no domain and no address but the tailnet range, and no site names a literal domain")

c = yaml.safe_load((d / "compose.yaml").read_text())["services"]["caddy"]
check(c["user"] == "${CADDY_UID:?}:${CADDY_GID:?}" and c["cap_drop"] == ["ALL"] and "cap_add" not in c and
      c["ports"] == ["${TAILNET_IPV4:?}:443:8443"] and "/var/run/docker.sock" not in str(c.get("volumes")),
      "Compose runs Caddy as its own user with no capability and no Docker socket, 443 on the tailnet address to 8443")
sys.exit(fail)
P
