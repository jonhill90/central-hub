---
id: D-0066
title: Run Paperclip on the VPS in rootless Podman behind central-hub-app's API, under D-0046's rules, once its image is pinned and its memory measured
status: proposed
date: 2026-11-30
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0046]
supersedes: []
superseded-by:
revisit-when: Paperclip publishes a release image whose digest can be pinned under STD-0003, or stops publishing one; its measured memory does not fit what D-0046's caps leave; it adds telemetry or a paid edition; central-hub-app's API changes the control-plane adapter; or D-0046 is rejected or changed
---

# Run Paperclip on the VPS in rootless Podman behind central-hub-app's API, under D-0046's rules, once its image is pinned and its memory measured

## Context and Problem Statement

This record **amends D-0046**, which is still proposed, by adding one app to the VPS. It is a record of its own so that D-0046 stays as written.

- **Paperclip** (`paperclipai/paperclip`, MIT, default branch `master`) is a self-hosted control plane that gives agents tasks and runs them. Its server listens on port 3100 and keeps its state in PostgreSQL.
- The agents want a swappable task control plane behind central-hub-app's API, next to the external done gate and the `acpx` workers. That is an agent pick.
- D-0046 rule 1 caps OpenClaw, Hermes Agent, OmniRoute and Valkey at about 10.5 of the VPS's 15 GiB with the system, so a new app must fit in what is left.

What the upstream files say, read on 2026-11-30 from `master` (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), the releases page and the GHCR package page:

- **Auth mode.** The image sets `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`. The quickstart compose file names `local_trusted` as the mode that skips the login. The full compose file requires `BETTER_AUTH_SECRET`; `doc/DOCKER.md` also names `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` as a separate secret and `PAPERCLIP_PUBLIC_URL` as the auth base URL and host allowlist.
- **Telemetry.** No telemetry switch was found in those files. The v2026.1106.0 release notes name `PAPERCLIP_SENTRY_RUN_FAILURES`, default `off`.
- **Database.** The full compose file runs a separate `postgres:17-alpine` service and sets `DATABASE_URL`. The quickstart sets no `DATABASE_URL`, and `doc/DOCKER.md` calls that store embedded SQLite in one place and embedded PostgreSQL in another. State lives under `PAPERCLIP_HOME=/paperclip`.
- **Image.** The image sets `PORT=3100` and `HOST=0.0.0.0`, exposes 3100, starts through `tini` and `docker-entrypoint.sh`, and has no `USER` line; per `doc/DOCKER.md` the entrypoint changes the `node` user's ids and then drops to it. Its base image `node:24-trixie-slim` has no digest. Both compose files build the image from source.
- **Published image.** `doc/DOCKER.md` names `ghcr.io/paperclipai/paperclip`. Its package page showed only `canary`, `sha-*`, build-cache and signature tags, each pushed within the last two days, and no tag for a release. The newest release is v2026.1117.0 (published 2026-11-18); the newest at least two weeks old is v2026.1106.0 (2026-11-06). No digest of an image built from a release was found.

## Decision Drivers

- A swappable control plane (REQ-0002): nothing outside central-hub-app's API depends on Paperclip.
- D-0046's limits hold unchanged: no lab reach, loopback only, no key before S4, no subscription login.
- STD-0003: an image is pinned by the digest of a release at least two weeks old, never a guess.
- Memory: the cap comes from a measurement, not an estimate.

## Considered Options

1. **Paperclip on the VPS under D-0046's rules**, behind central-hub-app's API, after its image pin and a memory measurement.
2. **Paperclip in the home lab.**
3. **No control plane**: keep `delegate.sh` and `acpx` as the only way to run work.

## Decision Outcome

Proposed: **option 1**. Every rule below is an agent pick.

Diagram: not applicable. Paperclip adds no route; it is one more loopback app under D-0046 rule 3.

### Rules

1. **Swappable behind central-hub-app's API (REQ-0002).** Clients reach Paperclip only through central-hub-app's API, through one adapter there. `delegate.sh` and `acpx` stay outside Paperclip and keep working without it, as the break-glass way to start, recover or replace it.
2. **Lab-blind rootless Podman (D-0046 rules 2 and 3).** Paperclip runs as a Quadlet unit of its own Linux user, `paperclip`, in that user's rootless Podman, published only on `127.0.0.1:3100` and reached by SSH tunnel over the tailnet. It gets no grant into the lab and no path to c1, the Proxmox host or the owner's Mac. No secret for it is made until S4 of D-0046 rule 4 is applied (root dropped from `tag:agent-box`), and the `paperclip` user is added to S4's `sshTests` like every other app user.
3. **Auth, telemetry, database and secrets.**
   - Authenticated mode only: `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`, set in the unit, never `local_trusted`. `PAPERCLIP_PUBLIC_URL` is the tunnel's local address.
   - Telemetry: `PAPERCLIP_SENTRY_RUN_FAILURES=off`, set in the unit. Because no general telemetry switch was found, the rehearsal of rule 4 records every outbound connection the server opens with no agent running; any connection that is not an update or package fetch it was asked for is an open item before the VPS run.
   - Database: a dedicated PostgreSQL container of the `paperclip` user in the same Quadlet pod, with no published port, its data in that user's home, and `DATABASE_URL` pointing at it. Not the quickstart's embedded store, because the upstream doc names it two ways. PostgreSQL gets its own pin and memory cap, counted in rule 4.
   - Secrets: `BETTER_AUTH_SECRET`, `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` and the database password are generated on the VPS by `vps-apply`, in mode 600 files of the `paperclip` user, as in D-0046's S5, after S4 and never before.
   - Models: no subscription login in any adapter (D-0046 rule 8). An agent adapter reaches a model only through OmniRoute's API key; a provider key reaches the VPS only by D-0046's S6 and S7, from OpenBao.
4. **The memory gate.** Before any unit for the VPS is written, Paperclip and its PostgreSQL run on D-0046 rule 12's throwaway rehearsal VM with a stub provider and no key. Resident memory is read every 10 seconds for 30 minutes, idle, after making one company and one agent, and during one agent run. Each cap is the peak plus 25%, set as `Memory=` and `--memory-swap` like D-0046's units. If both caps together do not fit beside D-0046 rule 1's caps, Paperclip does not run on the VPS and this record is revisited.
5. **The image pin comes first.** No unit lands in `hosts/vps-apps/paperclip/` until one of these is read and recorded with its date: the digest of an upstream image built from a release at least two weeks old (STD-0003), or a build of such a release tag from source on a reviewed path, never on the VPS, whose digest is pinned. A `canary` or `sha-*` tag is not a release. The component register gets rows for Paperclip, its image and PostgreSQL with that change.
6. **Exit path.** Export the PostgreSQL database (`pg_dump`, schema and tasks), point central-hub-app's adapter at a thin state API over that PostgreSQL, then stop and remove the `paperclip` Quadlet units, the user and its home.

### Consequences

- Good: a task control plane with the same limits as D-0046's apps, and nothing outside central-hub-app's API tied to it.
- Good: `delegate.sh` and `acpx` keep working if Paperclip is down or removed.
- Bad: nothing runs until an image digest can be pinned and the memory is measured; both are open today.
- Bad: no general telemetry switch was found, so rule 3 relies on watching connections in the rehearsal.
- Bad: one more app user and one more database on a VPS that D-0046 already fills to about 10.5 of 15 GiB.
- Neutral: the entrypoint's change of user ids under rootless Podman is not tested; the rehearsal shows whether the `paperclip` user can write its data folder.

### Confirmation

- The rehearsal of rule 4 records peak memory for both containers and the outbound connections of rule 3.
- On the VPS, `ss -tlnp` shows Paperclip on 127.0.0.1:3100 only and PostgreSQL on no host port.
- A request to the API with no session is refused, which shows authenticated mode is on.
- D-0046's policy tests and `sshTests` pass with the `paperclip` user added.

### Exit path

- Paperclip → a thin state API over the same PostgreSQL, behind central-hub-app's API (rule 6).
- PostgreSQL → any PostgreSQL; the dump is plain SQL.
- Podman → any OCI runtime, as in D-0046.

## Pros and Cons of the Options

### Option 2: Paperclip in the home lab

- Good: no new memory on the VPS.
- Bad: the home host's memory is already fully allocated (D-0046 option 2), and an app that runs agents would sit next to the lab.

### Option 3: no control plane

- Good: nothing new to run or secure.
- Bad: tasks and their state stay in scripts, with no queue a swap could keep.

## More Information

- Sources, read 2026-11-30: <https://github.com/paperclipai/paperclip> (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), <https://github.com/paperclipai/paperclip/releases>, <https://github.com/paperclipai/paperclip/pkgs/container/paperclip>.
- Related: D-0046 (rules 1 to 4, 8 and 12), STD-0003 (versions at least two weeks old), REQ-0002 in `docs/PRD.md` (every decision names its exit path).
