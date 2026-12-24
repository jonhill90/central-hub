#!/usr/bin/env python3
"""Checks Caddy's own JSON for the VPS (`caddy adapt` of hosts/vps-apps/caddy/Caddyfile), which is what Caddy runs,
so the order and the matchers are judged after Caddy's adapter has sorted the directives
(docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md):

- the admin API is off; HTTPS on 8443 with no redirect server; no plain listener but the loopback health answer;
- the wildcard site's first route that answers is the 403 with the connection closed for any address outside
  100.64.0.0/10; each app route matches its own name and the range again, and proxies to its container on its edge
  network (OmniRoute by its alias there, omniroute-edge);
- the one certificate is the wildcard, from the ACME directory given, by Cloudflare DNS-01 with the token read at run
  time ({env.CF_DNS_API_TOKEN}), never the stub value the test set.

Usage: check_caddy_json.py <adapt.json> --domain example.test --acme <directory> --token-value <stub>
"""
import argparse
import json
import sys

RANGE = ["100.64.0.0/10"]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("adapted")
    ap.add_argument("--domain", required=True)
    ap.add_argument("--acme", required=True)
    ap.add_argument("--token-value", required=True)
    args = ap.parse_args(argv)
    raw = open(args.adapted).read()
    doc = json.loads(raw)
    fail = 0

    def check(cond, msg, detail=""):
        nonlocal fail
        print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
        fail |= not cond

    check(doc.get("admin", {}).get("disabled") is True, "the admin API is off", doc.get("admin"))
    http = doc.get("apps", {}).get("http", {})
    servers = http.get("servers", {})
    listens = sorted(a for s in servers.values() for a in s.get("listen", []))
    check(http.get("https_port") == 8443 and listens == sorted([":8443", "127.0.0.1:8082"]),
          "Caddy listens on 8443 and the loopback health answer only (no port 80)", listens)
    check(all(s.get("automatic_https", {}).get("disable_redirects") is True for s in servers.values()),
          "no server makes an HTTP-to-HTTPS redirect listener")

    site = next((s for s in servers.values() if s.get("listen") == [":8443"]), {})
    routes = site.get("routes", [])
    wild = [r for r in routes if any(m.get("host") == [f"*.{args.domain}"] for m in r.get("match", []))]
    check(len(routes) == 1 and len(wild) == 1, "the 8443 server has one site, the wildcard of the domain",
          [r.get("match") for r in routes])
    sub = []
    if wild:
        sub = next((h.get("routes", []) for h in wild[0].get("handle", []) if h.get("handler") == "subroute"), [])
    # Headers are deferred and answer nothing; the first route with a match is the first that can answer.
    answering = [r for r in sub if r.get("match")]
    first = answering[0] if answering else {}

    def leaf(route):
        """The handlers a route ends in, through its nested subroutes."""
        out = []
        for h in route.get("handle", []):
            if h.get("handler") == "subroute":
                for r in h.get("routes", []):
                    out += leaf(r)
            else:
                out.append(h)
        return out

    check(first.get("match") == [{"not": [{"remote_ip": {"ranges": RANGE}}]}] and
          leaf(first) == [{"close": True, "handler": "static_response", "status_code": 403}],
          "the site's first answering route is 403 with the connection closed for any address outside 100.64.0.0/10",
          first)
    apps = []
    for r in answering[1:]:
        for m in r.get("match", []):
            if "host" in m:
                handlers = leaf(r)
                dials = [u["dial"] for h in handlers if h.get("handler") == "reverse_proxy"
                         for u in h.get("upstreams", [])]
                apps.append((m["host"][0], m.get("remote_ip", {}).get("ranges"), dials))
                if dials == ["hermes-edge:8642"]:
                    pattern = m.get("path_regexp", {}).get("pattern", "")
                    check(pattern.startswith("^/gateway/") and pattern.endswith("$") and
                          [h.get("strip_path_prefix") for h in handlers if h["handler"] == "rewrite"] ==
                          ["/gateway"], "the mobile API matcher and prefix strip survive Caddy adaptation")
    # OmniRoute by its alias on edge-omniroute: Caddy shares egress with it too, where its name could resolve.
    upstreams = (("omniroute", "omniroute-edge:20128"), ("openclaw", "openclaw-edge:18789"),
                 ("hermes", "hermes-edge:8642"), ("hermes", "hermes-edge:9119"),
                 ("paperclip", "paperclip-edge:3100"), ("matrix", "matrix-edge:6167"),
                 ("manifest", "manifest-edge:2099"), ("memory", "memory-facade-edge:8650"))
    want = [(f"{a}.{args.domain}", RANGE, [u]) for a, u in upstreams]
    check(apps == want, "each app route matches its own name and the tailnet range again, and proxies to its container "
          "on its edge network", apps)
    last = sub[-1] if sub else {}
    check(not last.get("match") and leaf(last) == [{"handler": "static_response", "status_code": 404}],
          "an unknown name under the domain gets 404")

    policies = doc.get("apps", {}).get("tls", {}).get("automation", {}).get("policies", [])
    wildcard = next((p for p in policies if p.get("subjects") == [f"*.{args.domain}"]), {})
    issuer = (wildcard.get("issuers") or [{}])[0]
    dns = issuer.get("challenges", {}).get("dns", {}).get("provider", {})
    check(issuer.get("module") == "acme" and issuer.get("ca") == args.acme,
          "the wildcard certificate comes from the ACME directory given", issuer.get("ca"))
    check(dns == {"api_token": "{env.CF_DNS_API_TOKEN}", "name": "cloudflare"},
          "by Cloudflare DNS-01, the token read at run time as {env.CF_DNS_API_TOKEN}", dns)
    check(args.token_value not in raw, "the token's value never enters the loaded configuration")
    return fail


if __name__ == "__main__":
    sys.exit(main())
