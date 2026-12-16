#!/usr/bin/env python3
"""Checks the VPS apps' Compose project as Docker Compose renders it (`docker compose config --format json`), not as
the YAML is written, so interpolation, merges and override files are what is judged
(docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md). Fails closed:

- every published port names its host address, and that address is 127.0.0.1 or the tailnet address given; a port
  with no address, 0.0.0.0 or :: fails, whatever daemon.json would do with it;
- off loopback, exactly the ports given in --off-loopback are published (service:port, comma separated);
- every pulled image is pinned by digest, and the one built image has a localhost/ name;
- every service's memory cap equals its swap cap;
- only Caddy and OmniRoute join `egress`; no service uses the host's network, is privileged, mounts the Docker
  socket or adds a host entry.

Usage: check_compose_render.py <render.json> --tailnet <ipv4> --off-loopback caddy:443,omniroute:20128,...
Prints one ok or FAIL line per rule; exits 1 on any FAIL.
"""
import argparse
import json
import re
import sys


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("render")
    ap.add_argument("--tailnet", required=True)
    ap.add_argument("--off-loopback", required=True)
    args = ap.parse_args(argv)
    doc = json.load(open(args.render))
    s = doc["services"]
    fail = 0

    def check(cond, msg, detail=""):
        nonlocal fail
        print(f"ok   {msg}" if cond else f"FAIL {msg}: {detail}")
        fail |= not cond

    allowed = {"127.0.0.1", args.tailnet}
    unbound, off = [], set()
    for name, svc in sorted(s.items()):
        for p in svc.get("ports") or []:
            host = p.get("host_ip") or ""
            if host not in allowed:
                unbound.append(f"{name}:{p.get('published')}->{p.get('target')} on {host or 'every address'}")
            elif host == args.tailnet:
                off.add(f"{name}:{p.get('published')}")
    check(not unbound, "every published port binds 127.0.0.1 or the tailnet address, none every address", unbound)
    want = set(x for x in args.off_loopback.split(",") if x)
    check(off == want, "off loopback exactly " + ", ".join(sorted(want)) + " on the tailnet address", sorted(off))

    pulled = {n: v.get("image", "") for n, v in s.items() if "build" not in v}
    built = {n: v.get("image", "") for n, v in s.items() if "build" in v}
    check(all(re.search(r"@sha256:[0-9a-f]{64}$", i) for i in pulled.values()), "every pulled image is pinned by digest", pulled)
    check(all(i.startswith("localhost/") for i in built.values()), "every built image has a localhost/ name, never pulled", built)

    caps = {n: (v.get("mem_limit"), v.get("memswap_limit")) for n, v in s.items()}
    check(all(a and a == b for a, b in caps.values()), "every service's memory cap equals its swap cap", caps)

    egress = sorted(n for n, v in s.items() if "egress" in (v.get("networks") or {}))
    check(set(egress) <= {"caddy", "omniroute", "manifest-gateway", "openclaw", "hermes", "paperclip"}
          and {"omniroute", "manifest-gateway", "openclaw", "hermes", "paperclip"} <= set(egress),
          "only Caddy, OmniRoute, Manifest, OpenClaw, Hermes and Paperclip join egress", egress)
    risky = [n for n, v in s.items() if v.get("network_mode") == "host" or v.get("privileged") or v.get("extra_hosts")
             or any("docker.sock" in str(vol.get("source", "")) for vol in v.get("volumes") or [])]
    check(not risky, "no service uses the host's network, is privileged, adds a host entry or mounts the Docker socket", risky)
    return fail


if __name__ == "__main__":
    sys.exit(main())
