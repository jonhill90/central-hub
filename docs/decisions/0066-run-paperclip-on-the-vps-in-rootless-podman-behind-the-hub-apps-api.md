---
id: D-0066
title: Run Paperclip on c1 as a dispatch-only control plane behind central-hub-app's API, keep the internet-facing agents on the lab-blind VPS, and give c1 one narrow tailnet path to them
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
  approved-at: 2026-11-30T15:11:00Z
  approved-commit: fadb808a2ee72dfaee31087ec485e6f7fb241ee6
  approval-ref: "conversation://69fc0603-373b-4067-a717-b3fedf1da53d (2026-11-30T15:11:00Z)"
  approval-names: "the owner's typed words \"accept D-0046 and D-0066\", which name this record by id; the record is D-0066 as it stands on main at fadb808 (last changed in #1042, f6ee351, and unchanged since), apart from these acceptance fields. The message names no PR or head, so the commit is main's head when it was typed"
  check: "verified directly by the Antigravity orchestrator in conversation://69fc0603-373b-4067-a717-b3fedf1da53d at 2026-11-30T15:11:00Z; this change touches only this record's status, date and accepted-evidence and its index row (D-0001)"
  merged: not yet
revisit-when: Paperclip stops publishing release images on GHCR, or a newer release at least two weeks old replaces 2026.1106.0; its measured memory does not fit c1's worker; it adds telemetry or a paid edition; central-hub-app's API changes the control-plane adapter; D-0046 is rejected or changed; or a VPS app needs a path toward c1
---

# Run Paperclip on c1 as a dispatch-only control plane behind central-hub-app's API, keep the internet-facing agents on the lab-blind VPS, and give c1 one narrow tailnet path to them

## Context and Problem Statement

This record **amends D-0046**, which is still proposed, in one place: rule 3, under which every VPS app binds to 127.0.0.1 and the VPS has no path to or from the lab, gets one narrow exception, from c1 toward the VPS only. It is a record of its own so that D-0046 stays as written. It was first drafted on 2026-11-30 as "Paperclip on the VPS"; while still proposed it was revised the same day to the hybrid below, after the drafting, reviewing and orchestrating agents compared the three options and all picked the hybrid.

- **Paperclip** (`paperclipai/paperclip`, MIT, default branch `master`) is a self-hosted control plane that gives agents tasks and hands them to workers. Its server listens on port 3100 and keeps its state in PostgreSQL.
- The agents want a swappable task control plane behind central-hub-app's API, next to the external done gate and the `acpx` workers on the builder host. That is an agent pick.
- **The VPS today** runs Valkey, OmniRoute, OpenClaw and Hermes Agent as rootless Podman Quadlet units, one Linux user each (D-0046). D-0046 rule 3 binds every app to 127.0.0.1 and gives the VPS no grant into the lab. D-0046 rule 1 caps those apps at about 10.5 of the VPS's 15 GiB with the system.
- **c1** already runs central-hub-app and hill90-app behind Argo CD (D-0023), the Cilium Gateway (D-0021) and the lab's Keycloak.
- **The tailnet policy** granted `tag:agent` port 6443 on `tag:vps`, left over from before D-0046; the VPS runs no Kubernetes. The same change as this revision drops that grant and adds a policy test that denies it.

What the upstream files say, read on 2026-11-30 from `master` (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), the releases page and the GHCR package page:

- **Auth mode.** The image sets `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`. The quickstart compose file names `local_trusted` as the mode that skips the login. The full compose file requires `BETTER_AUTH_SECRET`; `doc/DOCKER.md` also names `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` as a separate secret and `PAPERCLIP_PUBLIC_URL` as the auth base URL and host allowlist.
- **Telemetry.** No telemetry switch was found in those files. The v2026.1106.0 release notes name `PAPERCLIP_SENTRY_RUN_FAILURES`, default `off`.
- **Database.** The full compose file runs a separate `postgres:17-alpine` service and sets `DATABASE_URL`. The quickstart sets no `DATABASE_URL`, and `doc/DOCKER.md` calls that store embedded SQLite in one place and embedded PostgreSQL in another. State lives under `PAPERCLIP_HOME=/paperclip`.
- **Image.** The image sets `PORT=3100` and `HOST=0.0.0.0`, exposes 3100, starts through `tini` and `docker-entrypoint.sh`, and has no `USER` line; per `doc/DOCKER.md` the entrypoint changes the `node` user's ids and then drops to it. Its base image `node:24-trixie-slim` has no digest. Both compose files build the image from source.
- **Published image.** `doc/DOCKER.md` names `ghcr.io/paperclipai/paperclip`. The newest release is v2026.1117.0 (published 2026-11-18); the newest at least two weeks old is v2026.1106.0 (2026-11-06). GHCR serves that release as tag `2026.1106.0`, digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da` (see the measurements below); `canary` and `sha-*` tags are there too and are not releases.

What the agents read on c1 on 2026-11-30: for the c1 worker node that runs hill90-app, `kubectl top nodes` showed 7464 MiB (about 7.29 GiB) of memory in use, which it reported as 62% (`kubectl top nodes` divides by the node's capacity, not by what is allocatable), and `kubectl get nodes` showed 12140168 KiB (about 11.58 GiB) allocatable. That leaves about 4.29 GiB of allocatable memory unused (11.58 − 7.29 GiB; 7.29 GiB is about 63% of allocatable), and hill90-app's build init containers use part of that free memory while they run.

What the agents measured later on 2026-11-30, after the first draft:

- **Release image.** GHCR now serves the release tag `2026.1106.0`: `ghcr.io/paperclipai/paperclip:2026.1106.0`, multi-arch index digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`, built 2026-11-06T23:09:51Z from commit `d69631b01b9c658f80bf8bed389863dce82643e1`, port 3100/tcp. It was 24 days old on 2026-11-30, so it meets STD-0003's two weeks.
- **Memory, one throwaway run.** That image and PostgreSQL 16 (`postgres:16-alpine`) ran in a throwaway rootless Podman pod on a lab host, not on c1. Paperclip used 836.3 MB with 12 PIDs, and answered HTTP 200 on `/api/health` 23 s after start, with its database migrations applied and `deploymentMode: authenticated`, `deploymentExposure: private`. PostgreSQL used 102.8 MB with 16 PIDs. Together about 939 MB, under 1 GiB, which fits in the c1 worker's 4.29 GiB unused. This was one idle reading after start, not rule 3's 30-minute run with a dispatched task.

## Decision Drivers

- A swappable control plane (REQ-0002): nothing outside central-hub-app's API depends on Paperclip.
- Internet-facing agents stay lab-blind: the VPS keeps D-0046's limits, and `tag:vps` still reaches nothing in the lab.
- The control plane must reach both kinds of worker, the VPS agents and the `acpx` builders, and be reachable from the owner's phone and browser without an SSH tunnel.
- The Activation gate: only c1 reads this repo (D-0027).
- STD-0003: an image is pinned by the digest of a release at least two weeks old, never a guess.
- Memory: requests and limits come from a measurement, not an estimate.

## Considered Options

1. **Hybrid: Paperclip and a read-only `hub-mcp` on c1**, behind Argo CD, the Cilium Gateway and Keycloak sign-in, next to central-hub-app and hill90-app; OmniRoute, OpenClaw, Hermes Agent and Valkey stay on the lab-blind VPS in rootless Podman (D-0046).
2. **Paperclip on the VPS in rootless Podman, loopback only**, under D-0046's rules (this record's first draft).
3. **Single-node Kubernetes on the VPS** (`k3s` or `kubeadm`) with Argo CD, in place of Podman.

## Decision Outcome

Proposed: **option 1**, because it is the only option where the control plane reaches both kinds of worker and the owner reaches it in a browser, while the internet-facing agents keep D-0046's limits. Every rule below is an agent pick.

Diagram: not applicable until rule 2's proxy is built; the path is one arrow, c1's egress proxy to `tag:vps` on the app ports, and none back.

### Rules

1. **Dispatch-only on c1.** Paperclip on c1 never runs an agent in its own process or pod. Every agent adapter that would run work locally stays off; Paperclip only hands work to remote workers: OpenClaw and Hermes Agent on the VPS, and the `acpx` builders on the builder host. Which upstream setting turns local runs off is read from Paperclip's docs and source before the first deploy and recorded in the change that adds the app; this has not been tested.
2. **One narrow, one-way path from c1 to the VPS (amends D-0046 rule 3).**
   - A dedicated egress proxy pod on c1, built like the share pod (its own tailnet identity and tag, no lab secret, no Kubernetes credential, raw TCP forwarding), is the only device granted a path to `tag:vps`.
   - Its grant names only OmniRoute's port 20128, OpenClaw's port 18789 and Hermes Agent's port on `tag:vps`. Hermes Agent publishes no port today, so its port is added to the grant in the change that publishes one.
   - On the VPS, those apps listen on the VPS's tailnet address for these ports, never on its public address; everything else stays on 127.0.0.1 as D-0046 rule 3 says.
   - `tag:vps` gets no grant toward c1 or the lab. The tailnet policy's `tests` keep denying `tag:vps` the Proxmox host and every lab VLAN, and gain a test that accepts the proxy's tag on each granted port and denies it port 22 and every other port.
   - `tag:agent` reaches `tag:vps` on port 22 only; the old port 6443 grant is gone, and a policy test denies `tag:vps:6443` to `tag:agent`.
3. **Measured memory before scheduling on c1.** The c1 worker had about 4.29 GiB of allocatable memory unused on 2026-11-30, shared with hill90-app's build init containers. Before Paperclip gets requests and limits on c1, Paperclip and its PostgreSQL run on dev with a stub worker: resident memory is read every 10 seconds for 30 minutes, idle, after making one company and one agent, and during one dispatched run. Each limit is the peak plus 25%. If the limits do not fit beside what the worker already runs, Paperclip does not go to prod and this record is revisited. Until that run, the c1 chart's requests and limits come from the throwaway run above: Paperclip requests 512Mi with a 1536Mi limit (836.3 MB measured), PostgreSQL 128Mi with a 384Mi limit (102.8 MB measured), together 1920Mi of limits.
4. **Release-pinned image (STD-0003).** The image is the GHCR release tag `2026.1106.0` (built 2026-11-06T23:09:51Z, 24 days old on 2026-11-30), pinned by its digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`, or a later release at least two weeks old, pinned the same way. A `canary` or `sha-*` tag is not a release, and no image is built from source. The register has a Paperclip row for `image:ghcr.io/paperclipai/paperclip`, and its PostgreSQL is the `postgres:16.10-bookworm` digest hill90-app already pins, under the existing PostgreSQL row.
5. **Zero lock-in exit path (STD-0006, REQ-0002).** central-hub-app talks to Paperclip only through its own API contract, central-hub-app's `openapi/hub-api.yaml`, through one adapter there. `delegate.sh` and `acpx` stay outside Paperclip and keep working without it, as the break-glass way to start, recover or replace it.
6. **Auth, telemetry, database and secrets.**
   - Authenticated mode only: `PAPERCLIP_DEPLOYMENT_MODE=authenticated`, never `local_trusted`. The Gateway route sends sign-in through the lab's Keycloak; `PAPERCLIP_PUBLIC_URL` is the route's name under the private zone.
   - Telemetry: `PAPERCLIP_SENTRY_RUN_FAILURES=off`. Because no general telemetry switch was found, the dev run of rule 3 records every outbound connection the server opens; any connection that is not to a worker or an update it was asked for is an open item before prod.
   - Database: a dedicated PostgreSQL in Paperclip's namespace, with no Gateway route, its own pin and its own memory limit, counted in rule 3.
   - Secrets: `BETTER_AUTH_SECRET`, `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` and the database password come from OpenBao through the External Secrets path c1's other apps use (D-0038), never from git. The chart as written reads `POSTGRES_PASSWORD`, `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET` from key `c1/paperclip`; whether `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` is needed too is read from the release's source before the chart is turned on (not tested).
   - Models: an adapter reaches a model only through OmniRoute's API key, over rule 2's path; no subscription login (D-0046 rule 8).
7. **`hub-mcp` stays read-only.** It holds no write token and gets no route beyond c1's Gateway with Keycloak sign-in.

### Consequences

- Good: the control plane reaches the VPS agents and the `acpx` builders, and the owner reaches it in a browser or on the phone through the Gateway and Keycloak, with no SSH tunnel.
- Good: the internet-facing agents keep D-0046's isolation, one rootless Linux user each, and `tag:vps` still starts nothing toward c1 or the lab.
- Good: Paperclip ships like c1's other apps, through Argo CD, and only c1 reads this repo.
- Good: the stale port 6443 grant is gone and a policy test keeps it out.
- Bad: rule 2 opens a path into the VPS from c1. A compromised c1 pod with the proxy's identity could reach the three app ports; the grant names nothing else.
- Bad: c1's worker had about 4.29 GiB of allocatable memory unused on 2026-11-30, and Paperclip's limits (1920Mi with its database) take almost half of it. The image is pinned and one idle reading is taken (Context); rule 3's 30-minute run is still open.
- Neutral: the c1 chart is written, `hosts/kubernetes/home/c1/apps/paperclip/`, and is off. The root makes its Argo CD Application only with `paperclipEnabled: true`, and the chart makes nothing that waits on a Secret until `secrets.confirmed: true`; CI renders both ways. It is turned on only after the owner accepts this record, `c1/paperclip` holds its secrets in OpenBao, and the follow-up change adds rule 2's egress proxy. It has no Gateway route yet: the gateway app's routes have no switch, and a route into a namespace that does not exist would fail that app's sync.
- Bad: no general telemetry switch was found, so rule 6 relies on watching connections on dev.
- Neutral: the entrypoint's change of user ids under c1's pod security settings is not tested; the chart runs the image as UID 1000 with no root, and the dev run shows whether the entrypoint accepts that and Paperclip can write its data folder.

### Confirmation

- The dev run of rule 3 records peak memory for both containers and the outbound connections of rule 6.
- A request to Paperclip's API with no session is refused, which shows authenticated mode is on.
- The tailnet policy's `tests` pass on every apply: today they deny `tag:agent` port 6443 on `tag:vps`, and deny `tag:vps` the Proxmox host and every lab VLAN.
- The egress proxy's tag, its grant and its `tests` are not in `policy.hujson.tftpl` yet. They are added in the follow-up change that builds the egress proxy, with tests that accept the proxy's tag on each granted port and deny it every other port; from then on they must pass on every apply too.
- On the VPS, `ss -tlnp` shows the granted ports on the tailnet address only, and nothing new on the public address.
- With Paperclip stopped, `delegate.sh` and `acpx` still start and finish a task.

### Exit path

- Paperclip → a thin state API over the same PostgreSQL, behind central-hub-app's API: export with `pg_dump`, point the adapter at the new API, then remove the Argo CD app and the proxy's grant.
- PostgreSQL → any PostgreSQL; the dump is plain SQL.
- The egress proxy → any TCP forwarder with its own tailnet identity; removing its grant closes rule 2's path.

## Pros and Cons of the Options

### Option 2: Paperclip on the VPS in rootless Podman, loopback only

- Good: no new path into the VPS; Paperclip would get D-0046's isolation.
- Bad: D-0046 rule 3 gives the VPS no path to c1 or the builder host, so central-hub-app's adapter on c1 could not reach Paperclip and Paperclip could not hand work to the `acpx` builders.
- Bad: loopback only means the owner reaches it from a phone or browser only through an SSH tunnel.
- Bad: one more app user and one more database on a VPS that D-0046 already fills to about 10.5 of 15 GiB.

### Option 3: single-node Kubernetes on the VPS

- Good: the same Argo CD workflow as c1.
- Bad: the control plane's own memory, which the agents estimate at about 2 GiB (not measured), comes out of the VPS's 15 GiB.
- Bad: it loses the one-rootless-Linux-user-per-app isolation of D-0046.
- Bad: a second cluster reading this repo breaks the Activation gate, under which only c1 reads it (D-0027).
- Bad: it changes neither c1-to-VPS reachability nor phone access.

## More Information

- Sources, read 2026-11-30: <https://github.com/paperclipai/paperclip> (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), <https://github.com/paperclipai/paperclip/releases>, <https://github.com/paperclipai/paperclip/pkgs/container/paperclip>; the release tag `2026.1106.0`, its digest and its labels were read from GHCR, and the memory run was made, later the same day.
- Related: D-0046 (rules 1, 3 and 8), D-0021 (the Gateway), D-0023 (Argo CD), D-0027 (only c1 reads this repo), D-0038 (OpenBao), STD-0003 (versions at least two weeks old), STD-0006 (free and open-source components), REQ-0002 in `docs/PRD.md` (every decision names its exit path), the share pod runbook ([reach-the-shared-node-through-the-share-pod.md](../runbooks/reach-the-shared-node-through-the-share-pod.md)).
