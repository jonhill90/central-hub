#!/usr/bin/env python3
"""The Traefik configuration on docs/reference/vps-proxy-caddy-vs-traefik-draft.md keeps the Caddy layout's rules (spec 0018).

Reads the page's two YAML blocks (the first line of each names its file: traefik.yml, dynamic.yml) and fails when:
  static    an entry point other than websecure on :8443 and ping on loopback; a provider other than file (no Docker
            socket); the dashboard or the insecure API on; ACME not Cloudflare DNS-01 on Let's Encrypt's staging directory;
            a token written into the file
  dynamic   the middleware tailscale-only is not exactly ipAllowList of 100.64.0.0/10 with no ipStrategy; ipWhiteList, the
            Traefik v2 name a v3 image ignores without an error, anywhere; a router that is not on websecure with
            tailscale-only first and the cloudflare resolver, or whose host is not <app>.<the VPS_DOMAIN template>; a
            route or backend that differs from hosts/vps-apps/caddy/apps.caddy's
It does not start Traefik: no Traefik image may enter a pull request until STD-0006 allows it.

Usage: check_traefik_draft.py [repo root]   (needs ruamel.yaml, from requirements.txt)
"""
import re
import sys
from pathlib import Path

from ruamel.yaml import YAML

PAGE = "docs/reference/vps-proxy-caddy-vs-traefik-draft.md"
CADDY = "hosts/vps-apps/caddy/apps.caddy"
TAILNET = "100.64.0.0/10"
DOMAIN = '{{ env "VPS_DOMAIN" }}'
STAGING = "https://acme-staging-v02.api.letsencrypt.org/directory"


def blocks(text):
    """{file name: YAML text} for each ```yaml block whose first line is `# <name>: ...`."""
    out = {}
    for body in re.findall(r"^```yaml\n(.*?)^```$", text, re.S | re.M):
        m = re.match(r"# ([a-z.]+\.yml):", body)
        if m:
            out[m.group(1)] = body
    return out


def caddy_routes(text):
    """{app: backend host:port} from apps.caddy: each `handle @<app>` block's reverse_proxy."""
    return dict(re.findall(r"handle @(\w+) \{\n(?:\s*#[^\n]*\n)*\s*reverse_proxy (\S+)\n", text))


def check(root):
    root = Path(root)
    problems = []
    page = (root / PAGE).read_text()
    found = blocks(page)
    for name in ("traefik.yml", "dynamic.yml"):
        if name not in found:
            problems.append(f"{PAGE}: no ```yaml block that starts '# {name}:'")
    if problems:
        return problems
    yaml = YAML(typ="safe")
    static, dynamic = yaml.load(found["traefik.yml"]), yaml.load(found["dynamic.yml"])
    if "ipWhiteList" in found["traefik.yml"] + found["dynamic.yml"]:
        problems.append("ipWhiteList is Traefik v2's name; a v3 image ignores it and serves with no allow list")
    if re.search(r"(?i)(token|password|secret)\s*:", found["traefik.yml"] + found["dynamic.yml"]):
        problems.append("a credential key in the configuration: the token comes from the private env file at run time")

    # static
    eps = static.get("entryPoints") or {}
    if set(eps) != {"websecure", "ping"}:
        problems.append(f"traefik.yml: entry points {sorted(eps)}, want websecure and ping only (no port 80)")
    if (eps.get("websecure") or {}).get("address") != ":8443":
        problems.append("traefik.yml: websecure must listen on :8443, which Compose publishes on the tailnet address's 443")
    if not str((eps.get("ping") or {}).get("address", "")).startswith("127.0.0.1:"):
        problems.append("traefik.yml: the ping entry point must be on loopback")
    if set(static.get("providers") or {}) != {"file"}:
        problems.append(f"traefik.yml: providers {sorted(static.get('providers') or {})}, want file only (no Docker socket)")
    api = static.get("api") or {}
    if api.get("dashboard") is not False or api.get("insecure") is not False:
        problems.append("traefik.yml: api.dashboard and api.insecure must both be false")
    acme = ((static.get("certificatesResolvers") or {}).get("cloudflare") or {}).get("acme") or {}
    if (acme.get("dnsChallenge") or {}).get("provider") != "cloudflare":
        problems.append("traefik.yml: resolver cloudflare must use the cloudflare DNS-01 challenge")
    if acme.get("caServer") != STAGING:
        problems.append("traefik.yml: the ACME directory must be Let's Encrypt's staging one until the role names production")
    if acme.get("httpChallenge") or acme.get("tlsChallenge"):
        problems.append("traefik.yml: DNS-01 only, no HTTP or TLS challenge")
    if (static.get("global") or {}).get("sendAnonymousUsage") is not False:
        problems.append("traefik.yml: global.sendAnonymousUsage must be false")

    # dynamic
    http = dynamic.get("http") or {}
    allow = (http.get("middlewares") or {}).get("tailscale-only") or {}
    if set(allow) != {"ipAllowList"} or allow["ipAllowList"] != {"sourceRange": [TAILNET]}:
        problems.append(f"dynamic.yml: tailscale-only must be exactly ipAllowList sourceRange [{TAILNET}], no ipStrategy")
    routers, services = http.get("routers") or {}, http.get("services") or {}
    want = caddy_routes((root / CADDY).read_text())
    if not want:
        problems.append(f"{CADDY}: no routes found")
    if set(routers) != set(want):
        problems.append(f"dynamic.yml: routers {sorted(routers)}, but {CADDY} routes {sorted(want)}")
    for name, r in routers.items():
        mids = r.get("middlewares") or []
        if not mids or mids[0] != "tailscale-only":
            problems.append(f"dynamic.yml: router {name} must name tailscale-only first")
        if r.get("entryPoints") != ["websecure"]:
            problems.append(f"dynamic.yml: router {name} must be on websecure only")
        if (r.get("tls") or {}).get("certResolver") != "cloudflare":
            problems.append(f"dynamic.yml: router {name} must use certResolver cloudflare")
        if r.get("rule") != f"Host(`{name}.{DOMAIN}`)":
            problems.append(f"dynamic.yml: router {name}'s rule must be Host(`{name}.{DOMAIN}`), the zone from the environment")
        svc = (services.get(r.get("service")) or {}).get("loadBalancer", {}).get("servers") or []
        urls = [s.get("url") for s in svc]
        if name in want and urls != [f"http://{want[name]}"]:
            problems.append(f"dynamic.yml: router {name} reaches {urls}, but {CADDY} proxies to {want[name]}")
    return problems


def main(argv):
    problems = check(argv[1] if len(argv) > 1 else ".")
    for p in problems:
        print(f"traefik draft: {p}", file=sys.stderr)
    if problems:
        return 1
    print("traefik draft: the page's Traefik configuration keeps the Caddy layout's rules and routes")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
