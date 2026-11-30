---
id: D-0066
title: Run Paperclip on the lab-blind VPS in rootless Podman as a dispatch-only control plane behind central-hub-app's API, and give c1 one narrow one-way tailnet path to the VPS
status: accepted
date: 2026-11-30
decision-makers: [owner]
proposed-by: drafting-agent
consulted: [reviewing-agent]
waits-on: [D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-11-30T18:20:31Z
  approved-commit: 79275b8f3e991f4c2384bb1eea3e1708daddd289
  approval-ref: "conversation://69fc0603-373b-4067-a717-b3fedf1da53d (2026-11-30T18:20:31Z)"
  approval-names: "the owner's choice on 2026-11-30 at 18:20:31 UTC of option 2, Paperclip on the VPS in rootless Podman beside Valkey, OmniRoute, OpenClaw and Hermes Agent, after the c1 deploy of #1045 ran out of disk and was reverted in #1046. It amends the record the owner accepted on 2026-11-30 at 15:11:00 UTC (conversation://69fc0603-373b-4067-a717-b3fedf1da53d, main at fadb808). The choice names no PR or head, so the commit is main's head when it was made"
  check: "the owner's choice was read by the Antigravity orchestrator in conversation://69fc0603-373b-4067-a717-b3fedf1da53d at 2026-11-30T18:20:31Z; the amended text is cleared by the reviewer thread on the head of the PR that makes it (D-0042)"
  merged: not yet
revisit-when: Paperclip stops publishing release images on GHCR, or a newer release at least two weeks old replaces 2026.1106.0; its measured memory does not fit beside the VPS's other apps; it adds telemetry or a paid edition; central-hub-app's API changes the control-plane adapter; D-0046 is rejected or changed; a VPS app needs a path toward c1; or c1's worker gets enough root disk for the image and the owner wants it moved back
---

# Run Paperclip on the lab-blind VPS in rootless Podman as a dispatch-only control plane behind central-hub-app's API, and give c1 one narrow one-way tailnet path to the VPS

## Context and Problem Statement

This record **amends D-0046** in one place: rule 3, under which every VPS app binds to 127.0.0.1 and the VPS has no path to or from the lab, gets one narrow exception, from c1 toward the VPS only. It is a record of its own so that D-0046 stays as written.

Its history, all on 2026-11-30: it was first drafted as Paperclip on the VPS; while still proposed it was revised to a hybrid that put Paperclip on c1, after the drafting, reviewing and orchestrating agents compared the three options; the owner accepted that hybrid at 15:11:00 UTC; the c1 deploy then failed for want of disk (below); and at 18:20:31 UTC the owner chose option 2, Paperclip on the VPS, and this record was amended to say so (conversation://69fc0603-373b-4067-a717-b3fedf1da53d).

- **Paperclip** (`paperclipai/paperclip`, MIT, default branch `master`) is a self-hosted control plane that gives agents tasks and hands them to workers. Its server listens on port 3100 and keeps its state in PostgreSQL.
- The agents want a swappable task control plane behind central-hub-app's API, next to the external done gate and the `acpx` workers on the builder host. That is an agent pick.
- **The VPS** runs Valkey, OmniRoute, OpenClaw and Hermes Agent as rootless Podman Quadlet units, one Linux user each (D-0046). D-0046 rule 3 binds every app to 127.0.0.1 and gives the VPS no grant into the lab. It has 15 GiB of memory and a 199 GB disk.
- **c1** runs central-hub-app and hill90-app behind Argo CD (D-0023), the Cilium Gateway (D-0021) and the lab's Keycloak, and the read-only `hub-mcp` chart (#1048).
- **The tailnet policy** grants the c1 egress proxy's tag `tag:c1-vps-egress` only tcp:20128 and tcp:18789 on `tag:vps` (#1043), with tests that deny it every other port and deny `tag:vps` any path back. The old port 6443 grant to `tag:agent` is gone, and a test denies it.

What the upstream files say, read on 2026-11-30 from `master` (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), the releases page and the GHCR package page:

- **Auth mode.** The image sets `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`. The quickstart compose file names `local_trusted` as the mode that skips the login. The full compose file requires `BETTER_AUTH_SECRET`; `doc/DOCKER.md` also names `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` as a separate secret and `PAPERCLIP_PUBLIC_URL` as the auth base URL and host allowlist.
- **Telemetry.** No telemetry switch was found in those files. The v2026.1106.0 release notes name `PAPERCLIP_SENTRY_RUN_FAILURES`, default `off`.
- **Database.** The full compose file runs a separate `postgres:17-alpine` service and sets `DATABASE_URL`. The quickstart sets no `DATABASE_URL`, and `doc/DOCKER.md` calls that store embedded SQLite in one place and embedded PostgreSQL in another. State lives under `PAPERCLIP_HOME=/paperclip`.
- **Image.** The image sets `PORT=3100` and `HOST=0.0.0.0`, exposes 3100, starts through `tini` and `docker-entrypoint.sh`, and has no `USER` line; per `doc/DOCKER.md` the entrypoint changes the `node` user's ids and then drops to it. Its base image `node:24-trixie-slim` has no digest. Both compose files build the image from source.
- **Published image.** `doc/DOCKER.md` names `ghcr.io/paperclipai/paperclip`. The newest release is v2026.1117.0 (published 2026-11-18); the newest at least two weeks old is v2026.1106.0 (2026-11-06). GHCR serves that release as tag `2026.1106.0`, digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`; `canary` and `sha-*` tags are there too and are not releases.

What the agents measured on 2026-11-30:

- **Release image.** `ghcr.io/paperclipai/paperclip:2026.1106.0`, multi-arch index digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`, built 2026-11-06T23:09:51Z from commit `d69631b01b9c658f80bf8bed389863dce82643e1`, port 3100/tcp. It was 24 days old on 2026-11-30, so it meets STD-0003's two weeks. Unpacked, it takes about 6 GB of disk.
- **Memory, one throwaway run.** That image and PostgreSQL 16 ran in a throwaway rootless Podman pod on a lab host. Paperclip used 836.3 MB with 12 PIDs, and answered HTTP 200 on `/api/health` 23 s after start, with its database migrations applied and `deploymentMode: authenticated`, `deploymentExposure: private`. PostgreSQL used 102.8 MB with 16 PIDs. Together about 939 MB. This was one idle reading after start, not rule 4's 30-minute run with a dispatched task.
- **The c1 deploy ran out of disk.** #1045 turned Paperclip on in c1. Its database, its ExternalSecret and its Gateway route came up. Pulling the image on c1's worker node, which had about 5 GB free on its root disk, set the node's `DiskPressure` condition to `True`, and #1046 turned Paperclip off again. c1's worker cannot hold the image without a larger root disk.

## Decision Drivers

- A swappable control plane (REQ-0002): nothing outside central-hub-app's API depends on Paperclip.
- Internet-facing agents stay lab-blind: the VPS keeps D-0046's limits, and `tag:vps` still reaches nothing in the lab.
- Disk and memory: the host must hold the 6 GB image and Paperclip's measured memory beside what it already runs.
- The Activation gate: only c1 reads this repo (D-0027).
- STD-0003: an image is pinned by the digest of a release at least two weeks old, never a guess.
- Memory caps come from a measurement, not an estimate.

## Considered Options

1. **Hybrid: Paperclip on c1**, behind Argo CD, the Cilium Gateway and Keycloak sign-in, next to central-hub-app and hill90-app; OmniRoute, OpenClaw, Hermes Agent and Valkey stay on the lab-blind VPS (accepted at 15:11:00 UTC, then replaced by option 2).
2. **Paperclip on the VPS in rootless Podman, loopback only**, under D-0046's rules, with c1 reaching it only through rule 3's one-way path.
3. **Single-node Kubernetes on the VPS** (`k3s` or `kubeadm`) with Argo CD, in place of Podman.

## Decision Outcome

Chosen: **option 2**, the owner's choice of 2026-11-30 at 18:20:31 UTC, after option 1's deploy ran out of disk on c1's worker. The VPS has the disk, and Paperclip gets D-0046's isolation. Every rule below is an agent pick unless it cites the owner.

Diagram: not applicable until rule 3's proxy carries Paperclip's port; the path is one arrow, c1's egress proxy to `tag:vps` on the granted ports, and none back.

### Rules

1. **Dispatch-only.** Paperclip never runs an agent in its own container. Every agent adapter that would run work locally stays off; Paperclip only hands work to remote workers: OpenClaw and Hermes Agent beside it on the VPS, and the `acpx` builders on the builder host. Which upstream setting turns local runs off is read from Paperclip's docs and source before the first task is dispatched, and recorded in the change that sets it; this has not been tested.
2. **How it runs on the VPS (D-0046 rules 2 and 3).**
   - Its own Linux user `paperclip`, with rootless Podman, subordinate IDs and linger, no password, no login shell, no sudo, no Podman socket in any container and no host networking, made by role `vps_app_host`.
   - Two Quadlet units of that user, `hosts/vps-apps/paperclip/paperclip-db.container` (PostgreSQL) and `hosts/vps-apps/paperclip/paperclip.container`, started in that order; Paperclip's unit requires the database's.
   - Ports on the host's 127.0.0.1 only: Paperclip 3100, its database 5432. Nothing new listens on the public address, and every apply checks it.
   - Paperclip's container uses `Network=pasta:-T,5432,-T,20128`, which forwards only its loopback ports 5432 (its database) and 20128 (OmniRoute) to the host's 127.0.0.1, as OmniRoute's container reaches Valkey. Valkey's 6379 and OpenClaw's 18789 stay out of its reach.
   - Data in two Podman named volumes of that user, `paperclip-db` and `paperclip-data`. Each image's entrypoint starts as the container's root, which is the `paperclip` user, and hands its data folder to its own user, so no host folder's owner changes under a running app.
   - The owner reaches its web UI by an SSH tunnel over the tailnet to 127.0.0.1:3100 (D-0046 rule 3); `PAPERCLIP_PUBLIC_URL` is `http://127.0.0.1:3100` until rule 3's path carries Paperclip's port.
3. **One narrow, one-way path from c1 to the VPS (amends D-0046 rule 3).**
   - A dedicated egress proxy pod on c1, `apps/vps-egress`, built like the share pod (its own tailnet identity and tag, no lab secret, no Kubernetes credential, raw TCP forwarding), is the only device granted a path to `tag:vps`.
   - Its grant names only OmniRoute's port 20128 and OpenClaw's port 18789 on `tag:vps`, and Paperclip's 3100 once a follow-up change adds it for central-hub-app's adapter. Hermes Agent publishes no port; its port is added in the change that publishes one.
   - On the VPS, those apps listen on the VPS's tailnet address for these ports, never on its public address; everything else stays on 127.0.0.1 as D-0046 rule 3 says.
   - `tag:vps` gets no grant toward c1 or the lab. The tailnet policy's `tests` keep denying `tag:vps` the Proxmox host and every lab VLAN, accept the proxy's tag on each granted port and deny it port 22 and every other port.
   - `tag:agent` reaches `tag:vps` on port 22 only, and a policy test denies `tag:vps:6443` to `tag:agent`.
4. **Memory caps from the measurement, inside the VPS's 15 GiB.** Paperclip `Memory=1536m` and its database `Memory=512m`, each with as much swap as memory and no more, 2 GiB together against about 939 MB measured. D-0046 rule 1's caps add up to 10 GiB (OpenClaw 3, Hermes Agent 4, OmniRoute 2.5, Valkey 0.5), about 10.5 of 15 GiB with the system; with Paperclip's 2 GiB the caps reach 12 GiB, about 12.5 GiB with the system, leaving about 2.5 GiB. The caps are ceilings, not use: the apps' resident memory is far below them. After the first start on the VPS, resident memory of both containers is read every 10 seconds for 30 minutes, idle, after making one company and one agent, and during one dispatched run. If a peak plus 25% is over its cap, the cap is raised in the unit file only if the sum still leaves at least 2 GiB for the system; otherwise this record is revisited.
5. **Release-pinned images (STD-0003).** Paperclip is the GHCR release tag `2026.1106.0`, pinned by its digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`, or a later release at least two weeks old, pinned the same way. A `canary` or `sha-*` tag is not a release, and no image is built from source or on the VPS. Its database is the `postgres:16.10-bookworm` digest hill90-app already pins. The register has a Paperclip row for `image:ghcr.io/paperclipai/paperclip`; PostgreSQL is under its existing row.
6. **Zero lock-in exit path (STD-0006, REQ-0002).** central-hub-app talks to Paperclip only through its own API contract, central-hub-app's `openapi/hub-api.yaml`, through one adapter there. `delegate.sh` and `acpx` stay outside Paperclip and keep working without it, as the break-glass way to start, recover or replace it.
7. **Auth, telemetry, database and secrets.**
   - Authenticated mode only: `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`, never `local_trusted`.
   - Telemetry: `PAPERCLIP_SENTRY_RUN_FAILURES=off`. Because no general telemetry switch was found, rule 4's run also records every outbound connection the server opens; any connection that is not to a worker, OmniRoute or an update it was asked for is an open item.
   - Database: its own PostgreSQL, user and database `paperclip`, reached by password on the host's loopback only, with its own pin and its own memory cap.
   - Secrets: `vps-apply secrets` makes them on the VPS, as for OmniRoute (D-0046 rule 4, S5), in `~paperclip/.config/vps-apps/secrets.env`, mode 600: `POSTGRES_PASSWORD`, `DATABASE_URL` (which carries it), `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET`, each 32 random bytes in hex. They are never in git, never printed, and never leave the VPS. `secrets rotate` makes the two signing secrets again and keeps `POSTGRES_PASSWORD`, because PostgreSQL sets its password only on its first start with an empty data folder; it is changed with `ALTER USER` first. The units start only once the file holds all four names. Whether `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` is needed too is read from the release's source before the first task is dispatched (not tested).
   - Models: an adapter reaches a model only through OmniRoute, on loopback port 20128 with its own OmniRoute API key; no subscription login (D-0046 rule 8). No key is minted for Paperclip until an adapter needs one.
8. **`hub-mcp` stays read-only.** It holds no write token and gets no route beyond c1's Gateway with Keycloak sign-in.

### Consequences

- Good: the 6 GB image sits on the VPS's 199 GB disk, and c1's worker keeps its disk.
- Good: Paperclip gets D-0046's isolation, its own rootless Linux user, and `tag:vps` still starts nothing toward c1 or the lab.
- Good: it reaches OpenClaw, Hermes Agent and OmniRoute over loopback on the same host, with no new tailnet grant.
- Good: it reuses the role's proven pieces: Quadlet units, `vps-apply secrets`, the start guard on required names and the public-port check.
- Bad: the `acpx` builders and central-hub-app's adapter reach it only after the follow-up change adds port 3100 to rule 3's path; until then the owner reaches it by SSH tunnel only, not from a phone through the Gateway.
- Bad: rule 3 opens a path into the VPS from c1. A compromised c1 pod with the proxy's identity could reach the granted app ports; the grant names nothing else.
- Bad: the memory caps of the VPS's apps come to about 12.5 of 15 GiB with the system, so the next app on the VPS needs a measurement or a cap taken from another.
- Bad: no general telemetry switch was found, so rule 7 relies on watching connections.
- Neutral: Paperclip ships through `vps-apply host`, from reviewed `main`, not through Argo CD. The c1 chart, `hosts/kubernetes/home/c1/apps/paperclip/`, is off and is removed in a follow-up change.
- Neutral: not yet run on the VPS: the first start of both units, the entrypoints under rootless Podman's default user mapping with named volumes, and `pasta`'s two `-T` forwards.

### Confirmation

- `vps-apply status` shows `paperclip-db` and `paperclip` `active`, `paperclip-db proof: pass` (127.0.0.1:5432 answers PostgreSQL) and `paperclip proof: pass (health 200, authenticated mode)` (`GET /api/health` on 127.0.0.1:3100 answers 200 and names authenticated mode). `vps-apply secrets` waits up to 120 s for that health after it restarts Paperclip, and fails if it does not come.
- Every apply fails if a port other than 22 listens on a public address, and if either unit's generated service has no `--memory` cap.
- Rule 4's run records peak memory for both containers and the outbound connections of rule 7.
- A request to Paperclip's API with no session is refused, which shows authenticated mode is on.
- The tailnet policy's `tests` pass on every apply: they deny `tag:agent` port 6443 on `tag:vps`, deny `tag:vps` the Proxmox host and every lab VLAN, and accept the proxy's tag only on the granted ports.
- With Paperclip stopped, `delegate.sh` and `acpx` still start and finish a task.

### Exit path

- Paperclip → a thin state API over the same PostgreSQL, behind central-hub-app's API: export with `pg_dump`, point the adapter at the new API, then remove the two units, the user and the proxy's grant on 3100.
- PostgreSQL → any PostgreSQL; the dump is plain SQL.
- The VPS → c1 or another host with the disk: the units and the dump move as they are; the c1 chart in git history is the starting point.
- The egress proxy → any TCP forwarder with its own tailnet identity; removing its grant closes rule 3's path.

## Pros and Cons of the Options

### Option 1: Paperclip on c1

- Good: the owner reaches it in a browser or on the phone through the Gateway and Keycloak, with no SSH tunnel, and it reaches the `acpx` builders directly.
- Good: it ships through Argo CD like c1's other apps.
- Bad: measured on 2026-11-30, pulling the image set c1's worker to `DiskPressure` (#1045, reverted in #1046); it needs a larger root disk first.
- Bad: its limits (1920Mi with its database) take almost half of the worker's 4.29 GiB unused allocatable memory, shared with hill90-app's build init containers.
- Bad: it reaches the VPS agents only over rule 3's path.

### Option 3: single-node Kubernetes on the VPS

- Good: the same Argo CD workflow as c1.
- Bad: the control plane's own memory, which the agents estimate at about 2 GiB (not measured), comes out of the VPS's 15 GiB.
- Bad: it loses the one-rootless-Linux-user-per-app isolation of D-0046.
- Bad: a second cluster reading this repo breaks the Activation gate, under which only c1 reads it (D-0027).

## More Information

- Sources, read 2026-11-30: <https://github.com/paperclipai/paperclip> (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), <https://github.com/paperclipai/paperclip/releases>, <https://github.com/paperclipai/paperclip/pkgs/container/paperclip>; the release tag `2026.1106.0`, its digest and its labels were read from GHCR, and the memory run was made, later the same day. PostgreSQL's SSLRequest, which the database proof sends: <https://www.postgresql.org/docs/16/protocol-message-formats.html>.
- Related: D-0046 (rules 1, 2, 3, 4 and 8), D-0021 (the Gateway), D-0023 (Argo CD), D-0027 (only c1 reads this repo), STD-0003 (versions at least two weeks old), STD-0006 (free and open-source components), REQ-0002 in `docs/PRD.md` (every decision names its exit path), the VPS host runbook ([set-up-the-vps-app-host.md](../runbooks/set-up-the-vps-app-host.md)).
