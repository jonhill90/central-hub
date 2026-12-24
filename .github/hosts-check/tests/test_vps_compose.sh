#!/usr/bin/env bash
# hosts/vps-apps/compose.yaml, the VPS apps' Docker Compose project (docs/specs/0011-vps-docker-compose-caddy.md):
# the eleven services; every pulled image pinned by digest and Caddy's built under a localhost/ name; every service a
# memory cap equal to its swap cap (13,312 MiB in all, paperclip-db at least 1 GiB), a PID limit, no-new-privileges, cap_drop ALL and rotated logs,
# with capabilities added back to Hermes Agent's init only; off 127.0.0.1 only Caddy's 443, OmniRoute's 20128,
# OpenClaw's 18789 and Paperclip's 3100 (spec 0023) are published, each on ${TAILNET_IPV4} only, and nothing on
# 0.0.0.0 or with no address; Paperclip's allowed origin is that address; no Docker socket; only Caddy and OmniRoute on `egress`;
# each internal network has exactly its two members; `loop` and `egress` set enable_icc false; the two pairs that
# also share one of those bridges talk by an alias on their internal network (omniroute-edge, paperclip-db-internal);
# Paperclip reaches neither Valkey nor OpenClaw nor the internet; every app runs as its own user's uid and gid.
# Usage: .github/hosts-check/tests/test_vps_compose.sh   (needs python3 with yaml)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
python3 -I - hosts/vps-apps/compose.yaml <<'P'
import hashlib, json, re, sys
import yaml

doc = yaml.safe_load(open(sys.argv[1]))
s, nets = doc["services"], doc["networks"]
fail = 0
def ok(msg): print(f"ok   {msg}")
def bad(msg):
    global fail
    print(f"FAIL {msg}")
    fail = 1
def check(cond, msg, detail=""):
    ok(msg) if cond else bad(f"{msg}: {detail}")

names = {"valkey", "omniroute", "openclaw", "hermes", "paperclip-db", "paperclip", "manifest-db", "manifest-gateway",
         "matrix", "caddy", "hermes-qdrant", "hermes-memory-facade"}
hermes = s["hermes"]
check({k: v for k, v in hermes["environment"].items() if k.startswith("API_SERVER_")} ==
      {"API_SERVER_ENABLED": "true", "API_SERVER_HOST": "0.0.0.0", "API_SERVER_PORT": "8642"} and
      "ports" not in hermes and "network_mode" not in hermes,
      "Hermes API uses the container network and gets its key only from env_file")
check(hermes["environment"].get("HERMES_WRITE_SAFE_ROOT") == "/opt/data:/var/tmp/hermes-sandbox-work",
      "Hermes adds only the mounted sandbox cwd to HERMES_WRITE_SAFE_ROOT",
      hermes["environment"].get("HERMES_WRITE_SAFE_ROOT"))
want_ro_vols = {
    "${HERMES_HOME:?}/data/knowledge/agent-notebook:/opt/hermes-ro/agent-notebook:ro",
    "${HERMES_HOME:?}/data/knowledge/graphify-out:/opt/hermes-ro/graphify-out:ro",
    "${HERMES_HOME:?}/data/knowledge/interoperable-context:/opt/hermes-ro/interoperable-context:ro",
    "${HERMES_HOME:?}/data/workspace/repos:/opt/hermes-ro/repos:ro",
    "${HERMES_HOME:?}/data/workspace/worktrees:/opt/hermes-ro/worktrees:ro",
    "${HERMES_HOME:?}/data/workspace/pr-bundles:/opt/hermes-ro/pr-bundles:ro",
    "${HERMES_HOME:?}/data/kanban/attachments:/opt/hermes-ro/kanban-attachments:ro",
}
check(want_ro_vols <= set(hermes.get("volumes") or []),
      "Hermes mounts all seven read-only host directories outside /opt/data under /opt/hermes-ro/:ro",
      hermes.get("volumes"))
check(doc.get("name") == "vps-apps" and set(s) == names, "project vps-apps has exactly the twelve services", sorted(s))

pulled = {n: v["image"] for n, v in s.items() if "build" not in v}
check(set(pulled) == names - {"caddy", "hermes"} and all(re.search(r"@sha256:[0-9a-f]{64}$", i) for i in pulled.values()),
      "every pulled service's image is pinned by digest", pulled)
c = s["caddy"]
h = s["hermes"]
check(c.get("build", {}).get("context") == "./caddy" and c.get("build", {}).get("network") == "host" and
      c["image"].startswith("localhost/") and
      h.get("build", {}).get("context") == "./hermes" and h.get("build", {}).get("network") == "host" and
      h["image"].startswith("localhost/"),
      "Caddy and Hermes are the two built images, using host network and localhost/ names that are never pulled",
      (c.get("build"), c.get("image"), h.get("build"), h.get("image")))
h_docker = open("hosts/vps-apps/hermes/Dockerfile").read()
h_froms = re.findall(r"^FROM (\S+)", h_docker, re.M)
check(len(h_froms) == 1 and re.fullmatch(r"docker\.io/nousresearch/hermes-agent@sha256:[0-9a-f]{64}", h_froms[0]) and
      "bubblewrap" in h_docker,
      "hosts/vps-apps/hermes/Dockerfile pins upstream hermes-agent by digest and installs bubblewrap", h_froms)
h_sum = hashlib.sha256(open("hosts/vps-apps/hermes/Dockerfile", "rb").read()).hexdigest()[:12]
check(h["image"].endswith("-" + h_sum),
      "Hermes's image tag ends in its Dockerfile's hash, so a changed Dockerfile is a missing tag that `up` builds, and an unchanged one builds nothing",
      f"{h['image']}; want a tag ending in -{h_sum}")
check("@anthropic-ai/claude-code@2.1.353" in h_docker and "graphifyy==0.9.131" in h_docker and
      "/usr/bin/python3 -m venv /opt/graphify-venv" in h_docker and "/opt/hermes/.venv/bin" not in h_docker,
      "the Claude Code CLI and Graphify are pinned to exact versions, Graphify in a venv apart from Hermes's own")

def mib(v):
    m = re.fullmatch(r"(\d+)([mg])", str(v))
    return int(m.group(1)) * (1024 if m.group(2) == "g" else 1) if m else None
caps = {n: (mib(v.get("mem_limit")), mib(v.get("memswap_limit"))) for n, v in s.items()}
check(all(a and a == b for a, b in caps.values()), "every service has a memory cap equal to its swap cap", caps)
pdb_cap = caps["paperclip-db"]
check(pdb_cap[0] is not None and pdb_cap[0] == pdb_cap[1] and pdb_cap[0] >= 1024,
      "paperclip-db has mem_limit equal to memswap_limit and at least 1 GiB", pdb_cap)
check(sum(a for a, _ in caps.values() if a) == 13312, "the memory caps add up to 13,312 MiB, the 13 GiB D-0046 rule 17 allows",
      sum(a for a, _ in caps.values() if a))
check(all(isinstance(v.get("pids_limit"), int) and v["pids_limit"] > 0 for v in s.values()),
      "every service has a PID limit")
check(all("no-new-privileges:true" in v.get("security_opt", []) and v.get("cap_drop") == ["ALL"] for v in s.values()),
      "every service has no-new-privileges and cap_drop [ALL]")
added = {n: v["cap_add"] for n, v in s.items() if v.get("cap_add")}
check(added == {"hermes": ["CHOWN", "DAC_OVERRIDE", "FOWNER", "SETUID", "SETGID"]},
      "only Hermes Agent gets capabilities back: the five init caps (no SYS_ADMIN)", added)
extra_sec = {n: [x for x in v.get("security_opt", []) if x != "no-new-privileges:true"]
             for n, v in s.items() if [x for x in v.get("security_opt", []) if x != "no-new-privileges:true"]}
check(extra_sec == {"hermes": ["seccomp=unconfined", "systempaths=unconfined"]},
      "only Hermes Agent relaxes seccomp/systempaths for bubblewrap while keeping no-new-privileges:true", extra_sec)
check(all(v.get("logging", {}).get("driver") == "json-file" and v["logging"].get("options", {}).get("max-size")
          for v in s.values()), "every service logs to rotated json files")
users = {n: v.get("user") for n, v in s.items() if n != "hermes"}
want_users = {n: f"${{{k}_UID:?}}:${{{k}_GID:?}}" for n, k in
              {"valkey": "VALKEY", "omniroute": "OMNIROUTE", "openclaw": "OPENCLAW", "paperclip-db": "PAPERCLIP",
               "paperclip": "PAPERCLIP", "manifest-db": "MANIFEST", "manifest-gateway": "MANIFEST",
               "matrix": "MATRIX", "caddy": "CADDY", "hermes-qdrant": "HERMES",
               "hermes-memory-facade": "HERMES"}.items()}
check(users == want_users and "user" not in s["hermes"] and
      s["hermes"]["environment"].get("HERMES_UID") == "${HERMES_UID:?}" and
      s["hermes"]["environment"].get("HERMES_GID") == "${HERMES_GID:?}" and
      "HERMES_DASHBOARD" not in s["hermes"]["environment"] and
      s["hermes"]["environment"].get("HERMES_DASHBOARD_BASIC_AUTH_USERNAME") == "admin",
      "each container runs as its own user's uid and gid; Hermes Agent remaps its user and serves gateway Webapp without legacy HERMES_DASHBOARD=1",
      users)

published, bad_ports = set(), []
for n, v in s.items():
    for p in v.get("ports", []):
        host, _, rest = str(p).partition(":")
        if host == "127.0.0.1":
            continue
        if host == "${TAILNET_IPV4" and rest.startswith("?}:"):
            published.add((n, rest[3:]))
        else:
            bad_ports.append((n, p))
check(not bad_ports, "every published port names an address, 127.0.0.1 or the tailnet address", bad_ports)
check(published == {("caddy", "443:8443"), ("omniroute", "20128:20128"), ("openclaw", "18789:18789"),
                    ("paperclip", "3100:3100")},
      "off loopback only Caddy's 443, OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100, each on "
      "${TAILNET_IPV4} only", published)
check(s["paperclip"]["ports"] == ["127.0.0.1:3100:3100", "${TAILNET_IPV4:?}:3100:3100"] and "ports" not in s["hermes"],
      "Paperclip's 3100 is on loopback and the tailnet address only (spec 0023), and Hermes Agent publishes nothing",
      s["paperclip"]["ports"])
check(s["paperclip"]["environment"]["PAPERCLIP_PUBLIC_URL"] == "http://${TAILNET_IPV4:?}:3100",
      "Paperclip's allowed origin is the tailnet address, so its UI answers there (spec 0023)",
      s["paperclip"]["environment"]["PAPERCLIP_PUBLIC_URL"])
every = [(n, p) for n, v in s.items() for p in v.get("ports", []) if str(p).startswith(("0.0.0.0:", "[::]:", "::"))
         or str(p).count(":") < 2]
check(not every, "no port is published on 0.0.0.0, ::, or with no host address", every)
socks = [(n, vol) for n, v in s.items() for vol in v.get("volumes", []) if "docker.sock" in str(vol)]
check(not socks, "no service mounts the Docker socket", socks)

members = {}
for n, v in s.items():
    for net in v.get("networks", []):
        members.setdefault(net, set()).add(n)
check(members.get("egress") == {"caddy", "omniroute", "manifest-gateway", "openclaw", "hermes", "paperclip"},
      "only Caddy, OmniRoute, Manifest, OpenClaw, Hermes and Paperclip join egress", members.get("egress"))
pairs = {"valkey": {"valkey", "omniroute"}, "paperclip-db": {"paperclip-db", "paperclip"},
         "manifest-db": {"manifest-db", "manifest-gateway"},
         "llm-openclaw": {"omniroute", "openclaw"}, "llm-hermes": {"omniroute", "hermes"},
         "llm-paperclip": {"omniroute", "paperclip"},
         "manifest-openclaw": {"manifest-gateway", "openclaw"}, "manifest-hermes": {"manifest-gateway", "hermes"},
         "manifest-paperclip": {"manifest-gateway", "paperclip"},
         "edge-omniroute": {"caddy", "omniroute"}, "edge-manifest": {"caddy", "manifest-gateway"},
         "edge-openclaw": {"caddy", "openclaw"}, "edge-hermes": {"caddy", "hermes"},
         "edge-paperclip": {"caddy", "paperclip"}, "edge-matrix": {"caddy", "matrix"},
         "paperclip-hermes": {"paperclip", "hermes"}, "paperclip-openclaw": {"paperclip", "openclaw"},
         "matrix-hermes": {"matrix", "hermes"}, "matrix-openclaw": {"matrix", "openclaw"},
         "hermes-qdrant": {"hermes-qdrant", "hermes"},
         "edge-memory-facade": {"caddy", "hermes-memory-facade"},
         "memory-facade-qdrant": {"hermes-memory-facade", "hermes-qdrant"},
         "llm-memory-facade": {"omniroute", "hermes-memory-facade"}}
internal = {n for n, v in nets.items() if (v or {}).get("internal") is True}
check(internal == set(pairs) and all(members.get(n) == p for n, p in pairs.items()),
      "each internal network has exactly the two members the layout names",
      {n: sorted(members.get(n, ())) for n in nets})
check(set(nets) - internal == {"egress", "loop"} and
      all(nets[n].get("driver_opts", {}).get("com.docker.network.bridge.enable_icc") == "false" and
          nets[n]["driver_opts"].get("com.docker.network.bridge.name") == f"vps-{n}" for n in ("egress", "loop")),
      "the two bridges, vps-egress and vps-loop, are the only non-internal networks and set enable_icc false")
check(members.get("loop") == {n for n, v in s.items() if any(str(p).startswith("127.0.0.1:") for p in v.get("ports", []))
                              and "egress" not in v["networks"]},
      "loop joins exactly the containers with a loopback port and no egress", members.get("loop"))
# A pair that also shares an enable_icc false bridge talks by an alias on its internal network only, or the peer's
# container name can resolve to its bridge address, where the traffic is dropped.
aliases = {n: {net: (cfg or {}).get("aliases") for net, cfg in v["networks"].items() if (cfg or {}).get("aliases")}
           for n, v in s.items() if isinstance(v.get("networks"), dict)}
aliases = {n: a for n, a in aliases.items() if a}
both = {tuple(sorted((a, b))) for net in internal for a in members.get(net, ()) for b in members.get(net, ())
        if a != b and any(members.get(x, set()) >= {a, b} for x in ("egress", "loop"))}
check(both == {("caddy", "hermes"), ("caddy", "manifest-gateway"), ("caddy", "omniroute"), ("caddy", "openclaw"),
               ("caddy", "paperclip"), ("hermes", "manifest-gateway"), ("hermes", "omniroute"),
               ("hermes", "paperclip"), ("manifest-gateway", "openclaw"), ("manifest-gateway", "paperclip"),
               ("omniroute", "openclaw"), ("omniroute", "paperclip"), ("openclaw", "paperclip")} and
      aliases == {"omniroute": {"edge-omniroute": ["omniroute-edge"], "llm-openclaw": ["omniroute-llm"],
                                "llm-hermes": ["omniroute-llm"], "llm-paperclip": ["omniroute-llm"],
                                "llm-memory-facade": ["omniroute-llm"]},
                  "manifest-gateway": {"edge-manifest": ["manifest-edge"], "manifest-openclaw": ["manifest-llm"],
                                       "manifest-hermes": ["manifest-llm"], "manifest-paperclip": ["manifest-llm"]},
                  "openclaw": {"edge-openclaw": ["openclaw-edge"], "paperclip-openclaw": ["openclaw-worker"]},
                  "hermes": {"edge-hermes": ["hermes-edge"], "paperclip-hermes": ["hermes-worker"]},
                  "paperclip": {"edge-paperclip": ["paperclip-edge"], "paperclip-hermes": ["paperclip-api"],
                                "paperclip-openclaw": ["paperclip-api"]},
                  "matrix": {"edge-matrix": ["matrix-edge"], "matrix-hermes": ["matrix-server"],
                             "matrix-openclaw": ["matrix-server"]},
                  "paperclip-db": {"paperclip-db": ["paperclip-db-internal"]},
                  "manifest-db": {"manifest-db": ["manifest-db-internal"]},
                  "hermes-memory-facade": {"edge-memory-facade": ["memory-facade-edge"]}},
      "every pair that also shares a bridge talks by an alias on its internal network only, keeping paperclip-db-internal and manifest-db-internal",
      (sorted(both), aliases))
pc = set(s["paperclip"]["networks"])
check(not pc & {"valkey", "llm-openclaw", "llm-hermes", "manifest-db", "edge-hermes", "loop"},
      "Paperclip stays isolated from Valkey, manifest-db, and other app edge/llm networks", pc)
check(set(s["openclaw"]["networks"]) == {"egress", "llm-openclaw", "manifest-openclaw", "edge-openclaw",
                                         "paperclip-openclaw", "matrix-openclaw"} and
      set(s["hermes"]["networks"]) == {"egress", "llm-hermes", "manifest-hermes", "edge-hermes",
                                       "paperclip-hermes", "matrix-hermes", "hermes-qdrant"},
      "OpenClaw and Hermes join egress, OmniRoute, Manifest, Caddy edge, Paperclip worker, and Matrix internal networks, and Hermes its Qdrant")
q = s["hermes-qdrant"]
check("ports" not in q and q.get("env_file") == [{"path": "${HERMES_QDRANT_SECRETS_FILE:-${HERMES_HOME:?}/.config/vps-apps/qdrant.env}", "required": False}] and set(q["networks"]) == {"hermes-qdrant", "memory-facade-qdrant"} and
      q["volumes"] == ["${HERMES_HOME:?}/qdrant:/qdrant/storage"] and
      q["environment"]["QDRANT__STORAGE__SNAPSHOTS_PATH"].startswith("/qdrant/storage/") and
      q["environment"]["QDRANT_INIT_FILE_PATH"].startswith("/qdrant/storage/") and
      q["environment"]["QDRANT__TELEMETRY_DISABLED"] == "true" and "/readyz" in q["healthcheck"]["test"][-1],
      "hermes-qdrant publishes no port, joins its internal networks only, reads its optional qdrant.env, writes only its one folder and is checked on /readyz", q)
mf = s["hermes-memory-facade"]
check("ports" not in mf and mf.get("profiles") == ["memory-facade"] and mf.get("read_only") is True and
      set(mf["networks"]) == {"edge-memory-facade", "memory-facade-qdrant", "llm-memory-facade"} and
      "egress" not in mf["networks"] and "loop" not in mf["networks"] and
      "shared_cross_harness" in mf["environment"].get("MEMORY_FACADE_COLLECTIONS", "").split(",") and
      "mem0migrations" not in mf["environment"].get("MEMORY_FACADE_COLLECTIONS", ""),
      "hermes-memory-facade is opt-in, read-only, has no egress/loop/ports, allows shared_cross_harness, and excludes mem0migrations", mf)
check(all(k not in (v.get("environment") or {}) for v in s.values()
          for k in ("QDRANT__SERVICE__API_KEY", "QDRANT__SERVICE__READ_ONLY_API_KEY")),
      "no service's environment mapping holds QDRANT__SERVICE__API_KEY or QDRANT__SERVICE__READ_ONLY_API_KEY; the key comes only from hermes-qdrant's env_file")
check(s["hermes"].get("env_file") == ["${HERMES_SECRETS_FILE:-${HERMES_HOME:?}/.config/vps-apps/secrets.env}"] and
      "QDRANT" not in json.dumps(s["hermes"]) and "qdrant.env" not in json.dumps(s["hermes"]),
      "the hermes service keeps only its own secrets.env and has zero QDRANT/qdrant.env references, so no bubblewrap sandbox inherits the key")
check("ports" not in s["manifest-db"] and set(s["manifest-db"]["networks"]) == {"manifest-db"} and
      s["manifest-gateway"]["ports"] == ["127.0.0.1:2099:2099"],
      "manifest-db publishes zero host ports on its internal network only, and manifest-gateway binds 127.0.0.1:2099 only",
      (s["manifest-db"].get("ports"), s["manifest-db"].get("networks"), s["manifest-gateway"].get("ports")))

check(c.get("profiles") == ["edge"] and c.get("read_only") is True and
      c.get("env_file") == [{"path": "${CADDY_ENV_FILE:-/etc/vps-apps/caddy.env}", "required": False}],
      "Caddy runs only under the edge profile, read-only, with its private file optional and SOPS-tmpfs overridable")
check(s["manifest-db"].get("env_file") == [{"path": "${MANIFEST_SECRETS_FILE:-${MANIFEST_HOME:?}/.config/vps-apps/secrets.env}", "required": False}] and
      s["manifest-gateway"].get("env_file") == [{"path": "${MANIFEST_SECRETS_FILE:-${MANIFEST_HOME:?}/.config/vps-apps/secrets.env}", "required": False}],
      "Manifest services mark secrets.env optional and SOPS-tmpfs overridable so compose config succeeds on first apply before vps-apply secrets",
      (s["manifest-db"].get("env_file"), s["manifest-gateway"].get("env_file")))
check(s["valkey"]["volumes"][0] == "./valkey.conf:/etc/valkey/valkey.conf:ro" and
      s["valkey"]["command"] == ["valkey-server", "/etc/valkey/valkey.conf"] and "/var/lib/valkey:/data" in s["valkey"]["volumes"],
      "the valkey container reads hosts/vps-apps/valkey.conf and the host package's data folder")
check(s["paperclip"]["environment"]["PAPERCLIP_DEPLOYMENT_MODE"] == "authenticated",
      "Paperclip runs in authenticated mode only (D-0046 rule 20)")
check(s["openclaw"]["environment"].get("NODE_OPTIONS") == "--max-old-space-size=1536",
      "OpenClaw caps main-thread V8 old-space to 1536 MiB inside its 3 GiB container",
      s["openclaw"]["environment"].get("NODE_OPTIONS"))
text = open(sys.argv[1]).read()
sources = [str(vol).split(":")[0] for v in s.values() for vol in v.get("volumes", [])]
check(not re.search(r"\b(?!127\.0\.0\.1\b|0\.0\.0\.0\b)\d{1,3}(\.\d{1,3}){3}\b", text) and
      not any(x.startswith("/home/") for x in sources),
      "compose.yaml holds no host address (only loopback and the in-container 0.0.0.0) and mounts no literal home folder",
      sources)
sys.exit(fail)
P
