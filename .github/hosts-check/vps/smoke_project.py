#!/usr/bin/env python3
"""Turns the VPS apps project into a stand-in project for CI (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md):
either its render (`docker compose config --format json` of hosts/vps-apps/compose.yaml, a .json file), for the
network smoke test, or compose.yaml itself (a .yaml file), whose ${...} variables then stay for the .env the role
writes, for the AlmaLinux rehearsal.

Kept exactly as written: the project name, every network (names, bridge names, enable_icc false, internal), each
service's networks with their aliases, published ports, user, capabilities, no-new-privileges, read-only root,
memory and PID limits and profiles (Caddy's `edge`).
Replaced: each image by BusyBox (pinned by digest, as role k8s_storage pins it), whose httpd answers GET /hostname
on every port the app listens on inside its container. Dropped, because the stand-in needs none and the runner has
none of them: builds, env files, mounts, tmpfs, health checks, start order and environment. So the test
judges the network the real project makes, not the apps.

Usage: smoke_project.py <render.json|compose.yaml> <out.json> [--extra-unaddressed-port N]
--extra-unaddressed-port adds a service `unaddressed` that publishes N with no host address, on Docker's default
bridge, to show that daemon.json's "ip": "127.0.0.1" lands such a port on loopback. The default bridge, because "ip"
sets only that network's binding address: a network Compose makes binds an unaddressed port to every address.
"""
import argparse
import json

BUSYBOX = "docker.io/library/busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec"
# The port each app listens on inside its container (compose.yaml and the spec's table). Hermes Agent listens on none.
LISTEN = {"valkey": [6379], "omniroute": [20128], "openclaw": [18789], "hermes": [9119], "hermes-qdrant": [6333], "hermes-memory-facade": [8650], "paperclip-db": [5432],
          "paperclip": [3100], "manifest-db": [5432], "manifest-gateway": [2099], "matrix": [6167], "caddy": [8443]}
KEEP = ("networks", "ports", "user", "cap_drop", "cap_add", "security_opt", "read_only", "mem_limit",
        "memswap_limit", "pids_limit", "container_name", "profiles")


def command(ports):
    starts = " ".join(f"httpd -p {p} -h /etc;" for p in ports)
    return ["sh", "-c", f"{starts} exec sleep 86400"]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("render")
    ap.add_argument("out")
    ap.add_argument("--extra-unaddressed-port", type=int)
    args = ap.parse_args(argv)
    if args.render.endswith((".yaml", ".yml")):
        import yaml  # only for the raw file; the render is JSON
        doc = yaml.safe_load(open(args.render))
    else:
        doc = json.load(open(args.render))
    services = {}
    for name, svc in doc["services"].items():
        if name not in LISTEN:
            raise SystemExit(f"smoke_project: no listen ports known for service {name}; add it to LISTEN")
        s = {k: svc[k] for k in KEEP if k in svc}
        # Hermes Agent's real image starts as root to remap its user; the stand-in needs no capability for that.
        s.pop("cap_add", None)
        s.update(image=BUSYBOX, command=command(LISTEN[name]), restart="no", pull_policy="missing")
        services[name] = s
    out = {"name": doc["name"], "networks": doc["networks"], "services": services}
    if args.extra_unaddressed_port:
        services["unaddressed"] = {"image": BUSYBOX, "command": command([80]), "restart": "no",
                                   "network_mode": "bridge",
                                   "ports": [{"target": 80, "published": str(args.extra_unaddressed_port), "protocol": "tcp"}]}
    json.dump(out, open(args.out, "w"), indent=1)


if __name__ == "__main__":
    main()
