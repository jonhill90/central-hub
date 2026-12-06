---
id: D-0032
title: Record that the VPS still runs rootless Podman, bring it up to main before any cutover, then move it to Docker Engine and Compose behind a tailnet-only proxy that the owner picks, and serve Paperclip's web UI on the tailnet
status: proposed
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0046]
supersedes: []
superseded-by:
revisit-when: the cutover runs or is dropped; the owner picks Traefik over Caddy or the reverse; Traefik's or Caddy's licence or paid edition changes; Paperclip gets a pull adapter or stops being used; OpenBao is wanted on the VPS; or the VPS is replaced
---

# Record that the VPS still runs rootless Podman, bring it up to main before any cutover, then move it to Docker Engine and Compose behind a tailnet-only proxy that the owner picks, and serve Paperclip's web UI on the tailnet

## Context and Problem Statement

D-0046 (accepted) chose option 5 for the VPS: Docker Engine and Docker Compose behind a tailnet-only Caddy, with rootless Podman (option 1) until the cutover runs. Spec [0011](../specs/0011-vps-docker-compose-caddy.md) describes the cutover and is `proposed`; its code (the `docker` runtime of role `vps_app_host`, `vps-backup`, the `DOCKER-USER` guard and Caddy) is merged, with `vps_app_host_runtime: podman` as the default.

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

This record changes nothing on the VPS. It proposes the order of the steps and leaves the two choices below to the owner.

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

Proposed: **option 1 with A**, unless the owner picks Traefik (option 2). The order is fixed either way.

```mermaid
flowchart LR
  A[1. vps-host apply at main<br/>runtime still podman] --> B[2. rehearse cutover and rollback<br/>twice on a throwaway VM]
  B --> C[3. owner-run vps-backup<br/>verified]
  C --> D[4. owner's go<br/>runtime docker]
  D --> E[5. proofs and 30-minute<br/>memory reading]
  E --> F[6. Paperclip through the proxy<br/>on the tailnet]
```

*In words:* first apply the host role at current `main` with the runtime still `podman`, so `vps-backup` and the guard exist. Then rehearse the cutover and the rollback twice on a throwaway VM. Then the owner runs a verified backup. Then, on the owner's typed go, set the runtime to `docker` and apply. Then run every proof and the memory reading. Last, serve Paperclip's UI through the proxy on the tailnet.

### Rules

1. **Catch up first.** `vps-host apply` at current `main`, runtime still `podman`, before anything else. That is an ordinary pipeline step and changes no runtime.
2. **Rehearse, then back up.** The cutover and the rollback each pass twice on a throwaway AlmaLinux 10 VM (D-0046 rule 12), then an owner-run `vps-backup backup` passes on the VPS. The cutover refuses without a backup from the last six hours.
3. **The cutover waits for the owner's typed go.** It changes the VPS's firewall (the `DOCKER-USER` chain), which the approval rule keeps for the owner (`AGENTS.md` rule 1).
4. **The proxy is Caddy unless the owner picks Traefik.** Either way it listens on the VPS's tailnet address only, admits `100.64.0.0/10` only, and serves one wildcard certificate from Cloudflare's DNS-01 challenge. Picking Traefik needs a STD-0006 row that passes, and changes D-0046 and spec 0011 in place.
5. **Paperclip on the tailnet.** After the cutover, Paperclip gets a route on the proxy and `PAPERCLIP_PUBLIC_URL` names its HTTPS name. This lifts spec 0011's non-goal for Paperclip. No worker takes work from Paperclip until a pull adapter exists (D-0046 rule 14, unchanged).
6. **OpenBao stays off the VPS** (D-0038, D-0046 rule 3).
7. **D-0046 is tidied in place on acceptance** (D-0006): its filename follows its title (D-0008 rule 8), and rules 14 and 16 say what is live.

### Consequences

- Good: the records match the VPS, and the cutover has a fixed, checked order.
- Good: the owner can open Paperclip from any tailnet device.
- Bad: Docker Engine is a root daemon, where rootless Podman had none (D-0046 accepted this for option 5).
- Bad: Paperclip's image is about 17.4 GB under Docker against about 6 GB under Podman, and both stay until the rollback is no longer needed (spec 0011, Footprint).
- Bad: one more name on the proxy for an app that no worker uses yet.

### Confirmation

- `vps-host status` shows a `runtime:` line and the commit of each step.
- `test_vps_compose.sh`, `test_vps_caddy.sh`, `test_vps_backup.sh`, `test_vps_docker_user.sh` and `test_vps_rehearsal.sh` pass at the commit applied.
- After step 6, Paperclip's `/api/health` answers through the proxy from a tailnet device, and the proxy refuses an address outside `100.64.0.0/10`.

### Exit path

`vps_app_host_runtime: podman` and an apply is the rollback, restoring the last backup (spec 0011). The proxy is one container and one config; Caddy and Traefik can replace each other without touching the apps.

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
