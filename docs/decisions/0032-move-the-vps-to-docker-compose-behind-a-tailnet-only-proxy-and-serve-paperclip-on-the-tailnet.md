---
id: D-0032
title: Move the VPS to Docker Compose behind a tailnet-only proxy that the owner picks, and serve Paperclip on the tailnet, after recording that it still runs rootless Podman and bringing it up to main
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0032 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: the cutover runs or is dropped; Caddy's licence or paid edition changes; Paperclip gets a pull adapter or stops being used; OpenBao is wanted on the VPS; or the VPS is replaced
---

# Move the VPS to Docker Compose behind a tailnet-only proxy that the owner picks, and serve Paperclip on the tailnet, after recording that it still runs rootless Podman and bringing it up to main

## Context and Problem Statement

> **Status note (aligned in place under D-0006):** The cutover decided below completed live on 2026-12-09 (`vps_app_host_runtime: docker`, spec 0023); the VPS now runs all eleven services (`valkey`, `omniroute`, `openclaw`, `hermes`, `hermes-qdrant`, `paperclip-db`, `paperclip`, `manifest-db`, `manifest-gateway`, `matrix`, and `caddy`) in Docker Compose (`hosts/vps-apps/compose.yaml`) behind Caddy on the tailnet (D-0046), with rootless Podman kept as the rollback runtime (`vps-backup switch podman`). Under spec 0023, `hosts/vps-apps/compose.yaml` publishes Paperclip's port 3100 directly on the tailnet address alongside OmniRoute (20128) and OpenClaw (18789) (replacing the earlier draft override), `hosts/ansible/roles/vps_app_host/` manages the live Docker Compose stack, on-host secrets, Hermes read-only binds under `/opt/hermes-ro/`, and `vps-apply`/`vps-backup`, and c1's `vpsEgressEnabled` is `true` in `hosts/kubernetes/home/c1/root/values.yaml` (live since 2026-12-08, D-0046 rule 16). The historical 2026-12-06 pre-cutover observation is preserved below for provenance.

D-0046 (accepted) chose option 5 for the VPS: Docker Engine and Docker Compose behind a tailnet-only Caddy, with rootless Podman (option 1) until the cutover ran. Spec [0011](../specs/0011-vps-docker-compose-caddy.md) describes the cutover and its code (the `docker` runtime of role `vps_app_host`, `vps-backup`, the `DOCKER-USER` guard and Caddy) is merged and live.

A read-only check on 2026-12-06 at 10:06 UTC (`vps-host status` and `vps-host log` through the agent box's wrapper, and one read-only shell as `deploy`, with no `sudo`) found:

- **Runtime:** rootless Podman 6.1.1, one Linux user per app; Docker Engine, containerd and Docker Compose are not installed. Five containers run (OmniRoute, OpenClaw, Hermes Agent, Paperclip and its PostgreSQL), and Valkey runs as a host service.
- **The host's role is from `94ec514`**, the last good `vps-apply host`, at 2026-11-30T18:45:36Z. The installed `vps-apply` matches that commit, not `main`; `vps-backup` and the `DOCKER-USER` guard, which the cutover needs first, are not on the host.
- **No proxy:** neither Caddy nor Traefik nor nginx. Every app listens on 127.0.0.1 only; Paperclip on 127.0.0.1:3100.
- **No OpenBao on the VPS**, as D-0038 and D-0046 rule 3 intend.

So the VPS matches D-0046's interim option 1 at a six-day-old commit, not its chosen end state. Three further facts:

- D-0046's filename still says rootless Podman while its title says Docker Compose and Caddy.
- D-0046 rule 16's tailnet listener for c1 is not live (`vpsEgressEnabled: false` in `hosts/kubernetes/home/c1/root/values.yaml`).
- The owner's other VPS stack uses Docker CE with Traefik v2.11 and an `ipWhiteList` of `100.64.0.0/10`, while D-0046 rejected Traefik for failing STD-0006 rule 2 and chose Caddy.

The owner has also asked whether Paperclip can be used. Today it cannot be opened except by an SSH tunnel: its UI answers only for `PAPERCLIP_PUBLIC_URL=http://127.0.0.1:3100`, spec 0011 keeps it off Caddy, and no worker takes work from it (D-0046 rule 14).

This record changes nothing on the VPS. It sets the order of the steps, aligns the tailnet-only proxy with Caddy (D-0046), and adds Paperclip to the proxy on the tailnet.

### VPS now and after the cutover

```mermaid
flowchart LR
  subgraph NOW["Now: rootless Podman, one Linux user per app, no proxy"]
    direction TB
    N1["user omniroute<br/>OmniRoute 127.0.0.1:20128"]
    N2["user openclaw<br/>OpenClaw 127.0.0.1:18789"]
    N3["user hermes<br/>Hermes Agent, no port"]
    N4["user paperclip<br/>Paperclip 127.0.0.1:3100<br/>paperclip-db 127.0.0.1:5432"]
    N5["Valkey, a host service<br/>127.0.0.1:6379"]
    N1 --> N5
  end
  ST["owner's SSH tunnel<br/>over the tailnet"] --> N4
  subgraph TGT["Target: Docker Engine and Compose, project vps-apps"]
    direction TB
    C["Caddy, tailnet address :443<br/>(D-0046)"]
    O["omniroute<br/>tailnet address and 127.0.0.1 :20128"]
    W["openclaw<br/>tailnet address and 127.0.0.1 :18789"]
    P["paperclip<br/>tailnet address and 127.0.0.1 :3100"]
    V["valkey container<br/>internal network valkey"]
    D["paperclip-db<br/>internal network paperclip-db"]
    H["hermes, no port"]
    C -->|"edge-omniroute"| O
    C -->|"edge-openclaw"| W
    C -->|"edge-paperclip"| P
    O -->|"valkey"| V
    P -->|"paperclip-db"| D
    W -->|"llm-openclaw"| O
    H -->|"llm-hermes"| O
    P -->|"llm-paperclip"| O
  end
  TD["owner's tailnet devices"] -->|"443"| C
  X["c1 vps-egress<br/>D-0046 rule 16, live"] -->|"20128"| O
  X -->|"18789"| W
  X -->|"3100"| P
```

*In words:* on 2026-12-06 (the pre-cutover read-only check), each app ran in rootless Podman under its own Linux user: OmniRoute, OpenClaw, Hermes Agent (no port) and Paperclip with its PostgreSQL, every port on the host's 127.0.0.1 only, Paperclip on 127.0.0.1:3100. Valkey ran as a host service, not a container, and there was no proxy at all, so the owner opened Paperclip only by an SSH tunnel over the tailnet, and c1 had no way in. After the cutover (spec 0011, spec 0023, `hosts/vps-apps/compose.yaml`), the apps run as one eleven-service Docker Compose project (adding Manifest, `hermes-qdrant`, and Tuwunel Matrix under D-0046), Valkey runs as a container, and each pair that talks shares one internal network of its own. Caddy listens on the VPS's tailnet address only, on 443, as built (`hosts/vps-apps/caddy/`, D-0046). OmniRoute's 20128, OpenClaw's 18789, and Paperclip's 3100 are published directly on the tailnet address beside 127.0.0.1 in `hosts/vps-apps/compose.yaml`. c1's vps-egress proxy (D-0046 rule 16, live since 2026-12-08 with `vpsEgressEnabled: true` in `hosts/kubernetes/home/c1/root/values.yaml`) is the only lab device the tailnet policy lets reach those ports, one way.

## Decision Drivers

- **Honest state:** the records say what runs, not what is planned.
- **A verified backup before any cutover** (spec 0011).
- **Tailnet only:** no new listener on the public address (D-0046 rule 3).
- **FOSS with no open core** (STD-0006).
- **The owner's own pattern** where it does not break the rules above.
- **Paperclip usable** from the owner's devices, on the tailnet.

## Considered Options

For the proxy:

1. **Caddy**, as D-0046 and spec 0011 say (built, not run).
2. **Traefik**, as the owner's other VPS stack runs.
3. **Stay on rootless Podman** with no proxy, and use SSH tunnels.

For Paperclip:

- A. **Serve its UI through the proxy on the tailnet**, with `PAPERCLIP_PUBLIC_URL` set to that HTTPS name.
- B. **Keep it on an SSH tunnel** only.

## Decision Outcome

Accepted: **option 1 (Caddy, matching D-0046) with A (Paperclip on the tailnet)**. The order of steps is fixed.

```mermaid
flowchart LR
  A[1. vps-host apply at main<br/>runtime still podman] --> B[2. rehearse cutover and rollback<br/>twice on a throwaway VM]
  B --> C[3. owner's go<br/>runtime docker]
  C --> D[4. the apply's own vps-backup<br/>verified, before any change]
  D --> E[5. proofs and 30-minute<br/>memory reading]
  E --> F[6. Paperclip through the proxy<br/>on the tailnet]
```

*In words:* first apply the host role at current `main` with the runtime still `podman`, so `vps-backup` and the guard exist. Then rehearse the cutover and the rollback twice on a throwaway VM. Then, on the owner's typed go, set the runtime to `docker` and apply; the apply first takes and verifies a full backup and changes nothing unless it passes. Then run every proof and the memory reading. Last, serve Paperclip's UI through the proxy on the tailnet.

### Rules

1. **Catch up first.** `vps-host apply` at current `main`, runtime still `podman`, before anything else. That is an ordinary pipeline step and changes no runtime.
2. **Back up before switching (optional rehearsal).** Large runtime cutovers may be rehearsed on a throwaway AlmaLinux 10 VM when helpful, but routine VPS config changes do not require a double dev-VM rehearsal (D-0046 rule 12). The cutover's apply runs `vps-backup backup` on the VPS as its first step, before any change, and stops unless it passes: the dump checked with `pg_restore --list`, Valkey's RDB after a finished BGSAVE, the data and secrets tar files, and a sha256 manifest. The switch still refuses without a backup from the last six hours, and still restores its final backup only after every sha256 and row count matches.
3. **The cutover waits for the owner's typed go.** It changes the VPS's firewall (the `DOCKER-USER` chain), which the approval rule keeps for the owner (`AGENTS.md` rule 1).
4. **The proxy is Caddy (D-0046).** It listens on the VPS's tailnet address only, admits `100.64.0.0/10` only, and serves one wildcard certificate from Cloudflare's DNS-01 challenge. Traefik was rejected under STD-0006 rule 2 in D-0046.
5. **Paperclip on the tailnet.** Paperclip is served behind Caddy on the tailnet with `PAPERCLIP_PUBLIC_URL` naming its HTTPS origin, lifting spec 0011's initial non-goal and orchestrating remote VPS workers under D-0046 rules 14 and 15.
6. **OpenBao stays off the VPS** (D-0038, D-0046 rule 3).
7. **D-0046 is tidied in place on acceptance** (D-0006): its filename follows its title (part C32), and rule 16 says what is live. Rule 14 is not tidied here: it was changed on 2026-12-07 so that the `acpx` builders take their work from loop-engine's harness queue (D-0009).

### Consequences

- Good: the records match the VPS, and the cutover has a fixed, checked order.
- Good: the owner can open Paperclip from any tailnet device.
- Bad: Docker Engine is a root daemon, where rootless Podman had none (D-0046 accepted this for option 5).
- Bad: Paperclip's image is about 17.4 GB under Docker against about 6 GB under Podman, and both stay until the rollback is no longer needed (spec 0011, Footprint).
- Neutral: Paperclip adds one more tailnet route on Caddy and orchestrates remote VPS workers (Hermes Agent and OpenClaw) under D-0046 rules 14 and 15.

### Confirmation

- `vps-host status` shows a `runtime:` line and the commit of each step.
- `test_vps_compose.sh`, `test_vps_caddy.sh`, `test_vps_backup.sh`, `test_vps_docker_user.sh` and `test_vps_rehearsal.sh` pass at the commit applied.
- After step 6, Paperclip's `/api/health` answers through the proxy from a tailnet device, and the proxy refuses an address outside `100.64.0.0/10`.

### Exit path

`vps_app_host_runtime: podman` and an apply is the rollback, restoring the last backup (spec 0011). The proxy is one container and one config; Caddy can be replaced without touching the apps.

## Pros and Cons of the Options

### 1. Caddy

- Good: built and tested in this repository; passes STD-0006.
- Bad: not the owner's other stack, so two proxy setups to know.

### 2. Traefik

- Good: the same as the owner's other VPS stack.
- Bad: D-0046 found it fails STD-0006 rule 2; picking it needs that verdict revisited, and the proxy code rewritten.

### 3. Stay on Podman

- Good: nothing changes and nothing runs as a root daemon.
- Bad: D-0046 chose option 5, and the apps stay reachable only by tunnel.

### B. Paperclip on a tunnel only

- Good: no new name.
- Bad: the owner cannot use Paperclip from a phone or browser on the tailnet.

## More Information

- Sources: D-0046; spec [0011](../specs/0011-vps-docker-compose-caddy.md); `hosts/ansible/roles/vps_app_host/` (defaults and `files/vps-apply.py`); `hosts/vps-apps/`; the runbook [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md); the read-only check of 2026-12-06 described in the Context.
- Diagram: above.
