---
id: D-0046
title: Run OmniRoute, OpenClaw, Hermes Agent and Paperclip on the VPS in Docker Compose behind a tailnet-only Caddy with no lab reach and one narrow path in from c1, narrow the VPS's SSH logins before any key lands, and keep their config in hosts/ until the agents can make repos
status: accepted
date: 2026-11-30
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0038]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-11-30T15:11:00Z
  approved-commit: fadb808a2ee72dfaee31087ec485e6f7fb241ee6
  approval-ref: "conversation://69fc0603-373b-4067-a717-b3fedf1da53d (2026-11-30T15:11:00Z)"
  approval-names: "typed acceptance naming D-0046 and D-0066 on 2026-11-30; the record is D-0046 as it stands on main at fadb808 (last changed in #522, 7a49d47, and unchanged since), apart from these acceptance fields. The message names no PR or head, so the commit is main's head when it was typed"
  check: "verified directly by the Antigravity orchestrator in conversation://69fc0603-373b-4067-a717-b3fedf1da53d at 2026-11-30T15:11:00Z; this change touches only this record's status, date and accepted-evidence and its index row (D-0001)"
  merged: "PR #1044 merged at 2026-11-30T15:17Z as 3987501; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: an app needs more memory than its cap or the VPS has; an app needs to reach the lab or a model on the home GPU, or a path toward c1; the owner wants a chat channel for an app; the agents get a GitHub account that can create repositories; OpenBao's production store or the owner's sign-in to it changes; Paperclip stops publishing release images on GHCR, a newer release at least two weeks old replaces 2026.1106.0, or it adds telemetry or a paid edition; central-hub-app's API changes the control-plane adapter; c1's worker gets enough root disk for Paperclip's image and the owner wants it moved back; the lab gets a second always-on host outside Proxmox that agents can rebuild from, or the agents get a hardware or out-of-band reach to the Proxmox host; tailscale is replaced (D-0043); Caddy adds a paid edition or its Cloudflare module stops being kept up; or the VPS is replaced
---

# Run OmniRoute, OpenClaw, Hermes Agent and Paperclip on the VPS in Docker Compose behind a tailnet-only Caddy with no lab reach and one narrow path in from c1, narrow the VPS's SSH logins before any key lands, and keep their config in hosts/ until the agents can make repos

## Context and Problem Statement

At 08:23:08 UTC on 2026-11-14 the owner asked to host OpenClaw and Hermes on their VPS, as part of the lab's network, and said the lab also needs OmniRoute (cmsg_01X43rfNYp4H1dL1V2dkfkwNB4NvHXxTVXu6Mw171TiuAq).

- **OpenClaw** (`openclaw/openclaw`) and **Hermes Agent** (`NousResearch/hermes-agent`) are self-hosted AI agents that run tools and talk to chat platforms. **OmniRoute** (`cheaper-inference/OmniRoute`, formerly `diegosouzapw/OmniRoute`) is a gateway that gives one OpenAI-style endpoint in front of many model providers.
- The VPS is already a node on the lab's tailnet, tagged `tag:vps`. No grant has `tag:vps` as its source, so it starts no connection to the lab. It has 4 vCPU, 15 GiB of memory and 199 GB of disk, and runs nothing yet.
- Today `tag:agent` and `tag:github-actions` may log in to it as root (the tailnet policy's `ssh` block). Agents that hold API keys must not sit on a host where every agent session is root.
- The repository's PRD says the apps themselves "live in their own repos" (`docs/PRD.md`, Non-goals), but the agents cannot create a repository.
- No D-0038 secrets store holds real secrets yet, and the owner has no sign-in to one.

Paperclip joins them. On 2026-11-30 at 18:20:31 UTC the owner chose Paperclip on the VPS in rootless Podman beside the other apps (conversation://69fc0603-373b-4067-a717-b3fedf1da53d), after a deploy of it on c1 ran out of disk.

- **Paperclip** (`paperclipai/paperclip`, MIT, default branch `master`) is a self-hosted control plane that gives agents tasks and hands them to workers. Its server listens on port 3100 and keeps its state in PostgreSQL. The agents want a swappable task control plane behind central-hub-app's API, next to the external done gate and the `acpx` workers on the builder host; that is an agent pick.
- **Upstream files**, read on 2026-11-30 from `master` (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), the releases page and the GHCR package page: the image sets `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`, and the quickstart names `local_trusted` as the mode that skips the login; the full compose file requires `BETTER_AUTH_SECRET` and runs a separate `postgres:17-alpine` service with `DATABASE_URL`; `doc/DOCKER.md` also names `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` and `PAPERCLIP_PUBLIC_URL`. No telemetry switch was found; the v2026.1106.0 release notes name `PAPERCLIP_SENTRY_RUN_FAILURES`, default `off`. The image sets `PORT=3100` and `HOST=0.0.0.0`, starts through `tini` and `docker-entrypoint.sh`, and its entrypoint drops to the `node` user. The newest release at least two weeks old on 2026-11-30 is v2026.1106.0 (2026-11-06), served on GHCR as tag `2026.1106.0`, digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`; `canary` and `sha-*` tags are not releases.
- **Measured on 2026-11-30.** That image, built 2026-11-06T23:09:51Z from commit `d69631b01b9c658f80bf8bed389863dce82643e1`, takes about 6 GB of disk unpacked. In one throwaway rootless Podman run on a lab host, Paperclip used 836.3 MB with 12 PIDs and answered HTTP 200 on `/api/health` 23 s after start in authenticated, private mode; PostgreSQL 16 used 102.8 MB with 16 PIDs; together about 939 MB, one idle reading, not rule 17's 30-minute run. On c1, #1045 turned Paperclip on; pulling the image on c1's worker, which had about 5 GB free on its root disk, set the node's `DiskPressure` condition to `True`, and #1046 turned it off again.
- **The tailnet policy** grants the c1 egress proxy's tag `tag:c1-vps-egress` only tcp:3100, tcp:20128 and tcp:18789 on `tag:vps` (#1043, extended for Paperclip in #1060), with tests that deny it every other port and deny `tag:vps` any path back. The old port 6443 grant to `tag:agent` is gone, and a test denies it.

## Decision Drivers

- **The owner's ask**: the three apps on their VPS, on the lab's network.
- **No lab reach for internet-facing agents**: they read untrusted messages and run tools.
- **No key on a host where agent sessions are root.**
- **FOSS with no paid feature in use, and an exit path** (STD-0006, REQ-0032).
- **Every change through the pipeline** on the agent box, and the owner's taps only for the steps the owner keeps.
- **No subscription login in a third-party product** (D-0009): Anthropic does not let third-party products route requests through Free, Pro or Max plan credentials, so a subscription is used only by the provider's own command-line client.
- **A swappable control plane** (REQ-0002): nothing outside central-hub-app's API depends on Paperclip.
- **Disk and memory**: the host must hold Paperclip's 6 GB image and its measured memory beside what it already runs, with memory caps from a measurement, not an estimate.
- **The Activation gate**: only c1 reads this repo (D-0027).
- **Release-pinned images** (STD-0003): an image is pinned by the digest of a release at least two weeks old, never a guess.

## Considered Options

1. **The VPS, rootless Podman, one user per app, loopback only**, reached over the tailnet by SSH tunnel.
2. **A VM in the home lab.**
3. **The VPS with a rootful container engine**, all apps under one user.
4. **Don't host them**: use hosted equivalents.
5. **The VPS with Docker Engine and Docker Compose, each container as its own app user's uid, behind Caddy on the tailnet address only**, close to how the owner's other VPS stack runs.

For Paperclip: on c1, behind Argo CD, the Cilium Gateway and Keycloak sign-in, next to central-hub-app and hill90-app (P1); on the VPS in rootless Podman, loopback only, under the rules here (P2); or single-node Kubernetes on the VPS (`k3s` or `kubeadm`) with Argo CD, in place of Podman (P3).

## Decision Outcome

Chosen: **option 1** until the cutover runs on the VPS, then **option 5** in its place (next paragraph); for Paperclip **P2** until the same cutover, after which Paperclip runs on the VPS in option 5's Compose project under the same rules (rule 15). Option 1 and P2 were the owner's choice of 2026-11-30 at 18:20:31 UTC, after P1's deploy ran out of disk on c1's worker: the VPS has the disk, and Paperclip gets the same isolation as the other apps. Every rule below is an agent pick unless it cites the owner.

On 2026-11-30 the owner chose option O2 = A (conversation://69fc0603-373b-4067-a717-b3fedf1da53d): option 5 replaces option 1's rootless Podman, with a dev-VM rehearsal and a backup of PostgreSQL and Valkey first. O2 = A named Traefik as the proxy; Traefik fails STD-0006 rule 2, and on 2026-12-01 the owner chose Caddy in its place (the same conversation). Its design, footprint and cutover are [the spec](../specs/0011-vps-docker-compose-caddy.md). Until the cutover runs on the VPS, the VPS keeps running the Podman units of option 1, and `vps_app_host_runtime` stays `podman`.

Diagram: not applicable. The apps add no route to the lab; the only network paths are the tailnet SSH logins in rule 4 and rule 16's one arrow, c1's egress proxy to `tag:vps` on the granted ports, and none back.

### Rules

1. **What runs.** OmniRoute, OpenClaw and Hermes Agent, all MIT with no paid edition in use, and Valkey (BSD-3-Clause) as OmniRoute's Redis-protocol store. Not Redis: Redis Ltd holds features back in a paid edition (STD-0006 rule 2). Light use only, with memory caps: OpenClaw 3 GiB, Hermes Agent 4 GiB with browser tools off, OmniRoute 2.5 GiB, Valkey 0.5 GiB, about 10.5 of 15 GiB with the system. With Paperclip's caps (rule 17) about 12.5 of 15 GiB. No local model on the VPS. No Nous Portal subscription.
2. **How it runs.** One Docker Compose project, `vps-apps`, from `hosts/vps-apps/compose.yaml`, on Docker Engine and Docker Compose from Docker's package repository (option 5, the owner's O2 = A). Each app keeps its own Linux user, and its container runs as that user's uid and gid with its data in a folder the user owns; Hermes Agent's image starts as root with five capabilities and drops to its user's uid itself, and Caddy runs as its own `caddy` user with no capability. Every container has its memory cap from rules 1 and 17, Caddy's being 256 MiB, `no-new-privileges`, all other capabilities dropped and a PID limit, and none mounts the Docker socket. Caddy's cap is the one new cap: the caps then come to 12.25 GiB, about 12.75 GiB with the system, leaving about 2.25 GiB, above rule 17's 2 GiB floor. Each internal Compose network joins only two containers that talk, so each app reaches only what rule 15 and the spec name. Only Caddy (its certificate authority and Cloudflare's API), OmniRoute (the model providers) and Paperclip (Claude/Codex subscription OAuth, owner call 2026-12-08) join the one network that routes to the internet (`vps-egress`, `enable_icc: false`). OpenClaw and Hermes Agent have no internet egress under option 5: their chat channels are off (rule 6, J4), they reach a model only through OmniRoute, and a tool of theirs that would fetch from the internet does not work; a later change that adds a bot token adds that app's scoped egress with it. Paperclip stays isolated from Valkey, OpenClaw, Hermes Agent, and the home lab (rules 3 and 15). OpenClaw's gateway runs in its image's own container; its tool sandboxes stay off until the sandbox proof in rule 9, and under option 5, where it gets no container engine socket, until a later change designs that proof for Docker. Before the cutover, each app runs as a rootless Podman Quadlet unit of its user (`hosts/vps-apps/<app>/<app>.container`), as it did under option 1.
3. **No new listener on the public address.** Every app's host port binds to 127.0.0.1. Under option 5, Caddy takes 443 on the VPS's tailnet address only, lets in `100.64.0.0/10` only, and serves one wildcard certificate from Cloudflare's DNS-01 challenge, so certificate logs name the domain and never an app or machine; the domain and the Cloudflare token stay on the VPS, never in git. A `DOCKER-USER` chain drops every new connection from the public interface to a container. Before the cutover to option 5, the owner reaches a dashboard by an SSH tunnel over the tailnet, which `autogroup:admin` may already open; after it, OmniRoute also answers through Caddy on the tailnet, and OpenClaw's control UI and Paperclip stay on the tunnel until each app's allowed origin (Paperclip's `PAPERCLIP_PUBLIC_URL`) names its HTTPS address. Tailscale Serve is not used: it needs the tailnet's HTTPS certificates turned on, which they are not, and turning them on publishes the machine names to a public ledger. The VPS gets no grant into the lab, and a policy test, added at S1, proves `tag:vps` reaches no lab address. The one exception is rule 16's path from c1 toward the VPS.
4. **SSH logins are narrowed before any key, token or secret lands.** In this order, each a pipeline job:
   - **S1**, tailnet apply 1: remove `tag:github-actions`'s grant and SSH rule (nothing in this repository uses them; other repositories and the tailnet's devices were not checked); let `tag:agent-box` reach `tag:vps` on tcp:22 as `root` and `deploy`; narrow `tag:agent` to `deploy` only; and add the policy test of rule 3, which denies `tag:vps` the Proxmox host and an address in every lab VLAN, so the tailnet refuses any later policy that gives the VPS lab reach. This reverses the policy's line "tag:agent-box gets no destination of its own" and changes its deny test for `tag:vps:22`.
   - **S2**, a new box wrapper, `vps-host`, that runs the reviewed host role on the VPS over Tailscale SSH. It is a box limit, and so is its timer if it gets one.
   - **S3**, the first host apply, through `vps-host`, as root, once: Podman, the app users, user `deploy`, and the VPS's own wrapper `vps-apply`. `deploy` may run `vps-apply` with sudo and nothing else. No secret is made or placed.
   - **S4**, tailnet apply 2: drop `root` from `tag:agent-box`, leaving `deploy`, and add `sshTests` that deny `root` and every app user from `tag:agent` and `tag:agent-box`.
   - **S5**: `vps-apply` makes the generated secrets on the VPS (Valkey's password, OmniRoute's API key and bridge secret), each in a mode 600 file of its app user, after S4 and never before. Any made earlier is rotated.
   - **S6**: a new OpenBao AppRole for the VPS job whose policy reads only `kv/data/vps/*`. The job runs on the agent box, because rule 3 gives `tag:vps` no lab reach and so the VPS can't reach OpenBao itself.
   - **S7**: the job reads the provider key from OpenBao, and `vps-apply` writes it to OmniRoute's env file. The job, on the box, reads the key with S6's AppRole and hands it to `vps-apply` over the `deploy` login. So the key passes through the agent box, and S7 is a secrets step (copying secrets onto the agent box) and waits for the owner's tap J5.
5. **Holds.** S1 and S3 wait until S2 is installed on the box, so `tag:agent` never loses root on the VPS before `vps-host` exists. Once the agents pass a box limit change's digest, the box installs the change itself when a line in `hosts/ansible/agent-box-limit-approvals.txt` names its exact digest (agent pick 232). That route never writes the box's inventory, and `vps-host` needs the VPS's name, which stays in the private inventory (rule 11). So S2 installs by an approvals line only if it needs no new inventory value, and otherwise by one controller apply.
6. **The owner's own steps, named in their smallest form.** None is hidden in a tap.
   - **J1** (money and secrets): create one model-provider API key, with billing and a monthly spend cap set in the provider's console. OmniRoute fronts all three apps, so one key serves them.
   - **J2** (secrets): type that key themselves into OpenBao's web UI on 443, path `kv/vps/provider-key`. No chat paste, no Mac step, no typed line.
   - **J3**: one tap on a card that names S1, S4 and S6 and their commits (firewall and tailnet, access rights). S2 is a box limit, so it needs no tap. If a card may name only one plan, two cards back to back.
   - **J4**: no chat bot tokens at first. A bot token is a later step of its own, only if the owner wants a chat channel.
   - **J5** (secrets): one tap on a card that names S7 and its commit, after J2. It is not part of J3, because it copies a secret onto the agent box.
7. **The key intake is gated.** The apps hold no provider key until two things exist: D-0038's production store (the dev store holds nothing of value by design), and the owner's sign-in to its web UI. The sign-in is agent pick 233: an OIDC login against Keycloak realm `lab`, role `owner`, policy `vps-intake` on `kv/data/vps/*`. Its code is on `main`, but the production store does not exist, so neither does pick 233 on it. Until then the VPS stops at S5: host built, generated secrets only, no external key.
8. **No subscription login in a proxy or gateway.** No subscription login in OmniRoute, in a proxy or in any gateway; a subscription is used only by the provider's own command-line client on the agent box, through `acpx` (D-0009). No CLIProxyAPI sidecar; OmniRoute uses official provider APIs and API keys only.
9. **OpenClaw's tools go live only after the sandbox proof.** On the rehearsal VM first, then the VPS: a tool call runs in a sandbox container of the `openclaw` user; from inside it, the user's env file and 127.0.0.1's OmniRoute and Valkey ports can't be reached; root's Podman holds no container. If any check fails, OpenClaw runs with tools off.
10. **The pipeline's scope.** The agent box's pipeline also covers the VPS host's setup, through `vps-host` and `vps-apply`. Never its teardown: the VPS node stays out of every teardown, unchanged.
11. **Where the code lives: an exception to the PRD.** The host layer and OmniRoute are platform, in `hosts/vps-apps/`. OpenClaw's and Hermes Agent's config goes there too, in `hosts/vps-apps/openclaw/` and `hosts/vps-apps/hermes/`, although the PRD puts apps in their own repos. Reason: no route for the agents to create a repository was found. GitHub's REST docs list `POST /user/repos` for installation access tokens with the "Repository creation" permission, but whether that works for an app installed on a personal account is not shown there, a request about it is open with no answer, and the app's permissions on this account were not read; giving it that permission would be an access right. The agents' session tools may not create one. This exception's revisit trigger was reviewed on 2026-12-07, after central-hub-app and Starter-Hub (D-0067) got repositories of their own and the agent box gained a repository-creation wrapper, and the owner kept the rule as it stands. Only config goes there: no secrets, host names or chat channel ids; those stay in the private inventory.
12. **Rehearse at home first, never during a rebuild.** Each runbook runs twice on a throwaway AlmaLinux 10 VM on the dev VNet (4 GiB), with a stub provider and no key. Option 5's cutover and rollback rehearsal VM gets 8 GiB and 80 GB of disk, because its seven containers idle at about 3.1 to 3.5 GiB and both runtimes' images take about 45 GB (the spec's footprint, estimates); if the dev host has no room for it, the rehearsal waits, and so does the cutover. That VM never runs during a dev rebuild run or the Sunday GPU block; the rebuild's rule counts it as a new VM to keep stopped.
13. **The CI runner stays at home** on its own VM, off the host that runs these apps.
14. **Paperclip is dispatch-only, and its workers pull.** It never runs an agent in its own container. Every agent adapter that would run work locally stays off; Paperclip only holds work for remote workers on the VPS: OpenClaw and Hermes Agent beside it. The `acpx` builders take their work from loop-engine's harness queue on c1 over its worker route (D-0009), not from Paperclip. Paperclip never opens a connection to a worker: each worker fetches its work from Paperclip's API, so every connection starts on the worker's side, and rules 3 and 16 keep `tag:vps` from starting any connection toward c1 or the lab. Under option 5, Paperclip has no internet egress and no route to OpenClaw, Hermes Agent or the builder host; it reaches only `paperclip-db` on 5432 and `omniroute` on 20128 (rule 15). The pull adapters are a later change: OpenClaw's and Hermes Agent's need a network to Paperclip that a later change names; until then no worker takes work from Paperclip, and `delegate.sh` and `acpx` dispatch as they do today (rule 19). Which upstream setting turns local runs off, and how a worker fetches work, are read from Paperclip's docs and source before the first task is dispatched, and recorded in the change that sets them; this has not been tested.
15. **How Paperclip runs on the VPS (rules 2 and 3).** Until the cutover to option 5, as P2:
    - Its own Linux user `paperclip`, with rootless Podman, subordinate IDs and linger, no password, no login shell, no sudo, no Podman socket in any container and no host networking, made by role `vps_app_host`.
    - Two Quadlet units of that user, `hosts/vps-apps/paperclip/paperclip-db.container` (PostgreSQL) and `hosts/vps-apps/paperclip/paperclip.container`, started in that order; Paperclip's unit requires the database's.
    - Ports on the host's 127.0.0.1 only: Paperclip 3100, its database 5432. Nothing new listens on the public address, and every apply checks it.
    - Paperclip's container uses `Network=pasta:-T,5432,-T,20128`, which forwards only its loopback ports 5432 (its database) and 20128 (OmniRoute) to the host's 127.0.0.1, as OmniRoute's container reaches Valkey. Valkey's 6379 and OpenClaw's 18789 stay out of its reach.
    - Data in two Podman named volumes of that user, `paperclip-db` and `paperclip-data`. Each image's entrypoint starts as the container's root, which is the `paperclip` user, and hands its data folder to its own user, so no host folder's owner changes under a running app.
    - The owner reaches its web UI by an SSH tunnel over the tailnet to 127.0.0.1:3100 (rule 3); `PAPERCLIP_PUBLIC_URL` is `http://127.0.0.1:3100` until rule 16's path carries Paperclip's port.
    - Under option 5, after the cutover: the same `paperclip` user, its two containers `paperclip-db` and `paperclip` in the Compose project, run as that user's uid with their data in folders it owns; ports 3100 on loopback and the tailnet address and 5432 on loopback only. Paperclip reaches its database on the internal network `paperclip-db` (alias `paperclip-db-internal`) and OmniRoute on its own internal network `llm-paperclip` (alias `omniroute-paperclip`), each shared with that one container, so Valkey's 6379 and OpenClaw's 18789 stay out of its reach. Caddy reaches Paperclip on `edge-paperclip` via alias `paperclip-edge`. Per the owner's 2026-12-08 decision (to allow Claude/Codex subscription OAuth for subsidized tokens), `paperclip` also joins `egress` (`vps-egress`, `enable_icc: false`) for outbound internet OAuth/model calls while staying completely isolated from Valkey, OpenClaw, Hermes Agent, and the home lab (rule 3).
16. **One narrow, one-way path from c1 to the VPS** (the one exception to rule 3). It is live on c1 since 2026-12-08: `vpsEgressEnabled` is `true` in `hosts/kubernetes/home/c1/root/values.yaml`, after the owner's tailnet apply of its grant and the proxy's key in OpenBao. Setting it back to `false` closes the path.
    - A dedicated egress proxy pod on c1, `apps/vps-egress`, built like the share pod (its own tailnet identity and tag, no lab secret, no Kubernetes credential, raw TCP forwarding), is the only device granted a path to `tag:vps`.
    - Its grant names only Paperclip's port 3100, OmniRoute's port 20128 and OpenClaw's port 18789 on `tag:vps`. Hermes Agent publishes no port; its port is added in the change that publishes one.
    - On the VPS, those apps listen on the VPS's tailnet address for these ports, never on its public address; everything else stays on 127.0.0.1 as rule 3 says. Under option 5, Docker publishes Paperclip's 3100, OmniRoute's 20128 and OpenClaw's 18789 on the tailnet IPv4 address beside 127.0.0.1, and the `DOCKER-USER` chain takes new connections to them from the tailnet's interface only, so this grant works across the cutover with no tailnet policy change. Moving this path onto Caddy's 443 would be a later tailnet change.
    - `tag:vps` gets no grant toward c1 or the lab. The tailnet policy's `tests` keep denying `tag:vps` the Proxmox host and every lab VLAN, accept the proxy's tag on each granted port and deny it port 22 and every other port.
    - `tag:agent` reaches `tag:vps` on port 22 only, and a policy test denies `tag:vps:6443` to `tag:agent`.
17. **Paperclip's memory caps come from the measurement, inside the VPS's 15 GiB.** Paperclip `Memory=1536m` and its database `Memory=512m` (under option 5, `mem_limit` in `compose.yaml`), each with as much swap as memory and no more, 2 GiB together against about 939 MB measured. Rule 1's caps add up to 10 GiB; with Paperclip's 2 GiB the caps reach 12 GiB, about 12.5 GiB with the system, leaving about 2.5 GiB. The caps are ceilings, not use. After the first start on the VPS, resident memory of both containers is read every 10 seconds for 30 minutes, idle and after making one company and one agent; a reading during one dispatched run follows once a worker fetches work from it (rule 14). If a peak plus 25% is over its cap, the cap is raised in the unit file (under option 5, in `compose.yaml`) only if the sum still leaves at least 2 GiB for the system; otherwise this record is revisited.
18. **Release-pinned images (STD-0003).** Paperclip is the GHCR release tag `2026.1106.0`, pinned by its digest `sha256:d6584f05cf57a4b26c117eb083725f18c1fe69ddafa7d16c9f8cce83f6fa17da`, or a later release at least two weeks old, pinned the same way. A `canary` or `sha-*` tag is not a release, and no Paperclip image is built from source or on the VPS. Under option 5 the one image built on the VPS is Caddy's (rule 2), from two digest-pinned release images and its module's release tag. Its database is the `postgres:16.10-bookworm` digest hill90-app already pins. The register has a Paperclip row for `image:ghcr.io/paperclipai/paperclip`; PostgreSQL is under its existing row.
19. **Zero lock-in exit path (STD-0006, REQ-0002).** central-hub-app talks to Paperclip only through its own API contract, central-hub-app's `openapi/hub-api.yaml`, through one adapter there. `delegate.sh` and `acpx` stay outside Paperclip and keep working without it, as the break-glass way to start, recover or replace it.
20. **Paperclip's auth, telemetry, database and secrets.**
    - Authenticated mode only: `PAPERCLIP_DEPLOYMENT_MODE=authenticated` and `PAPERCLIP_DEPLOYMENT_EXPOSURE=private`, never `local_trusted`.
    - Telemetry: `PAPERCLIP_SENTRY_RUN_FAILURES=off`. Because no general telemetry switch was found, rule 17's run also records every outbound connection the server opens; any connection that is not to its database or OmniRoute is an open item, since its workers fetch work from it and it opens no connection to them (rule 14). Under option 5 its networks route nowhere else (rule 15), so such a connection fails rather than leaves the VPS, and is still recorded as an open item.
    - Database: its own PostgreSQL, user and database `paperclip`, reached by password on the host's loopback only (under option 5, on its own internal network `paperclip-db`, with its host port still on loopback only), with its own pin and its own memory cap.
    - Secrets: `vps-apply secrets` makes them on the VPS, as for OmniRoute (rule 4, S5), in `~paperclip/.config/vps-apps/secrets.env`, mode 600: `POSTGRES_PASSWORD`, `DATABASE_URL` (which carries it), `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET`, each 32 random bytes in hex. They are never in git, never printed, and never leave the VPS. `secrets rotate` makes the two signing secrets again and keeps `POSTGRES_PASSWORD`, because PostgreSQL sets its password only on its first start with an empty data folder; it is changed with `ALTER USER` first. The units start only once the file holds all four names. Whether `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` is needed too is read from the release's source before the first task is dispatched (not tested).
    - Models: an adapter reaches a model only through OmniRoute, on loopback port 20128 (under option 5, `omniroute:20128` on Paperclip's own internal network) with its own OmniRoute API key; no subscription login (rule 8). No key is minted for Paperclip until an adapter needs one.
21. **`hub-mcp` writes only through loop-engine.** It holds loop-engine's API token for that, offers its write tools only to callers in its admin groups, never writes a database itself, and gets no route beyond c1's Gateway with Keycloak sign-in (D-0073).

### Not decided here

- **A rebuild login on the VPS.** On 2026-11-18 at 06:04:55 UTC the owner said the VPS would also serve as another jump box for rebuilding Proxmox if the host went down (cmsg_01X43rfNYp4H1dL1V2dkfkwNXDyf8bn8y8AKU2K7JFBKhu). The design below answers that. It is proposed only: it is not accepted, not built, and nothing in it is in force. It needs its own acceptance before any step, and rule 3 holds in full until then.

### Proposed future extension (not yet implemented): a rebuild login that reaches the lab through its own tailnet node

The lab's only tailnet route is the connector CT 900, a container on the Proxmox host (`docs/runbooks/set-up-tailnet-client-in-ct-900.md`), so when Proxmox is down no tailnet route to the lab exists, from the VPS or anywhere; the agent box and the firewall go down with it. Options weighed: a second tailnet node on the VPS for rebuild only, with a lab route from an always-on device outside Proxmox (proposed); giving `tag:vps` the lab route (rejected: the apps that read untrusted messages would reach the lab); or no lab reach from the VPS (today: a Proxmox outage leaves no agent route to the lab).

- **Rule 3 stays** for `tag:vps` and the app users; the extension adds one thing beside it and removes nothing.
- **A second node, `tag:rebuild-jump`.** A second `tailscaled` in userspace-networking mode as Linux user `rebuild`, with its own state folder and a control socket (`--socket`) only `rebuild` and root can open. Its SOCKS5 or HTTP proxy is not started, because those listen on TCP any local user can open; the only path is `tailscale --socket=<that socket> nc <host> <port>` run by `rebuild`. Only `tag:rebuild-jump` gets a grant: tcp:22 to the Proxmox host's management address and to the lab connector's route.
- **A route that survives Proxmox down** needs a tailnet connector on an always-on device outside Proxmox, on the host's management network. No device is picked; buying one is money and goes on its own card. Until it exists, the extension gives no more than today's route through CT 900.
- **Keys.** `rebuild` makes its own SSH key pair on the VPS; the private key never leaves it and is mode 600. The public key is installed on the Proxmox host as an account of its own for the agents, by the pipeline; granting its rights is an access right, the owner's tap.
- **Who may sign in as `rebuild`:** `tag:agent` and `autogroup:admin`, by an SSH rule with `dst: tag:vps` and `users: ["rebuild"]`; not `tag:agent-box`, `deploy` or any app user. `tag:agent`'s `autogroup:nonroot` on `tag:vps` is replaced with named users, and an `sshTests` entry denies `rebuild` to every other tag.
- **Policy tests** deny `tag:vps` and every app user's node any lab address, and accept `tag:rebuild-jump` only to the Proxmox host's management address and the connector's route.
- **Order, each step its own pipeline job and, where the step is the owner's, its own card:** the extension accepted; the connector device named; after S1, a tailnet apply adding `tag:rebuild-jump`, its grants, its SSH rule and the tests; the host role adds user `rebuild` and its `tailscaled`; the node's auth key goes in OpenBao and onto the VPS (a secrets step); then a rebuild drill from the VPS against the dev VNet, and a real "Proxmox host down" drill with the connector device up. Once that drill passes, the path is recorded as the break-glass reach of the Activation gate, item 7.
- **Costs:** root on the VPS can use both nodes, so the tailnet step waits for S1 and S4; one more secret (the node's auth key) and one more key live on a public-internet VPS; the connector device is a new always-on machine; a second `tailscaled` in userspace mode is not yet tested on this VPS.

### Consequences

- Good: the apps run with no route into the lab, and none of them listens on the internet.
- Good: once S4 is applied, no agent session can read the apps' key files on the VPS, and the tailnet itself refuses a policy that brings root back.
- Good: every app and the store have an exit (below), and all are FOSS.
- Bad: the apps hold no provider key until the production secrets store exists with pick 233's owner sign-in on it (rule 7).
- Bad: S1 and S3 wait for S2's install, which takes one controller apply if `vps-host` needs a value not yet in the box's inventory (rule 5).
- Bad: the box gets a path to the VPS it did not have, though only as `deploy` after S4.
- Bad: Tailscale SSH signs in with the box's node key, so any session on the box can use the box's VPS login, not only the `vps-host` wrapper, and the wrapper's session limits do not bind it. Limits: between S1 and S4 that login includes `root`, while the VPS holds no secret (S5 comes after S4); after S4 it is `deploy`, whose sudo runs `vps-apply`'s four actions only, and the app users' secret files are not readable by `deploy`.
- Bad: S6's AppRole is on the agent box, so a box session can read the provider key from OpenBao, not only S7's job. Its policy reads only `kv/data/vps/*`. J5 is the owner's tap for S7's copy, but nothing on the box enforces it: once J2 has stored the key, the AppRole can read it without J5.
- Bad: app config sits in the platform repository, against the PRD's non-goal, until the agents can make repos.
- Bad: light use only. A coding agent through OmniRoute (10 GiB or more) or Hermes with browser tools does not fit.
- Neutral: the VPS's own firewall is a step of the owner's, not changed here. Option 5 adds only the `DOCKER-USER` chain, written by the cutover, which the owner's typed go starts (A1).
- Good: Paperclip's 6 GB image sits on the VPS's 199 GB disk, and c1's worker keeps its disk.
- Good: Paperclip gets the apps' isolation, its own rootless Linux user, reaches its database and OmniRoute over loopback on the same host with no new tailnet grant (under option 5, on their own internal networks, as rule 15 says), opens no connection to its workers, which fetch work from it (rule 14), and reuses the role's proven pieces: Quadlet units, `vps-apply secrets`, the start guard on required names and the public-port check.
- Bad: central-hub-app's adapter reaches Paperclip only once rule 16's `vpsEgressEnabled` proxy is on, and no worker takes work from Paperclip until a later change wires its pull adapter (rule 14).
- Bad: rule 16 opens a path into the VPS from c1. A compromised c1 pod with the proxy's identity could reach the granted app ports; the grant names nothing else.
- Bad: the memory caps of the VPS's apps come to about 12.5 of 15 GiB with the system (about 12.75 with Caddy under option 5), so the next app on the VPS needs a measurement or a cap taken from another.
- Bad: no general Paperclip telemetry switch was found, so rule 20 relies on watching connections.
- Neutral: Paperclip ships through `vps-apply host`, from reviewed `main`, not through Argo CD.
- Good: under option 5 the owner reaches OmniRoute in a browser on the tailnet over HTTPS, with no SSH tunnel, and OpenClaw's control UI and Paperclip the same way once each app's allowed origin names its HTTPS address.
- Bad: under option 5 the Docker daemon runs as root. A container break-out lands as the app's own uid, except in Hermes Agent's init, which keeps root inside its container with a few capabilities.
- Bad: Caddy's Cloudflare module is outside its stock image, so the VPS builds Caddy's image from two digest-pinned images and the module's tag.
- Neutral: not yet run on the VPS: the first start of both Paperclip units, the entrypoints under rootless Podman's default user mapping with named volumes, and `pasta`'s two `-T` forwards.

### Confirmation

- The tailnet policy's tests and `sshTests` pass on every apply: `tag:vps` reaches no lab address, and no `tag:agent` or `tag:agent-box` login as root or an app user is allowed.
- On the VPS, `ss -tlnp` shows nothing new on a public address after each apply.
- OmniRoute answers a test request through the API key; Valkey refuses a client with no password.
- OpenClaw's sandbox proof (rule 9) passes before its tools go live.
- Memory of each app is measured after 24 hours against its cap.
- The component register has rows for Podman, catatonit, Node 24, Valkey, OmniRoute and its image, OpenClaw, Hermes Agent and its image, and the model provider as `hosted`. They are added with the code that pulls them in, so the FOSS check sees each source.
- `vps-apply status` shows `paperclip-db` and `paperclip` `active`, `paperclip-db proof: pass` (127.0.0.1:5432 answers PostgreSQL) and `paperclip proof: pass (health 200, authenticated mode)` (`GET /api/health` on 127.0.0.1:3100 answers 200 and names authenticated mode). `vps-apply secrets` waits up to 120 s for that health after it restarts Paperclip, and fails if it does not come.
- Every apply fails if a port other than 22 listens on a public address, and if either Paperclip unit's generated service has no `--memory` cap (under option 5, if any container in `compose.yaml` has no memory cap equal to its swap cap).
- Rule 17's run records peak memory for both Paperclip containers and the outbound connections of rule 20.
- A request to Paperclip's API with no session is refused, which shows authenticated mode is on.
- The tailnet policy's `tests` pass on every apply: they deny `tag:agent` port 6443 on `tag:vps`, deny `tag:vps` the Proxmox host and every lab VLAN, and accept the proxy's tag only on the granted ports.
- With Paperclip stopped, `delegate.sh` and `acpx` still start and finish a task.
- Under option 5: `vps-apply status` shows every container running and passes the Hermes Agent proof (its gateway state is `running` with a fresh heartbeat) and the Caddy proof (its health check and a TLS answer on the tailnet address); every container has its memory cap equal to its swap cap; the `DOCKER-USER` chain ends in its drop; Valkey's RDB is restored with its sha256 checked before any writer starts, in the cutover and the rollback; and a probe of the app ports from the public interface is refused.

### Exit path

- OmniRoute → any OpenAI-style gateway, or the apps call the provider directly.
- OpenClaw ↔ Hermes Agent: each can stand in for the other.
- Docker Engine ↔ Podman: the images are standard OCI images, and `vps_app_host_runtime` switches between the two: the other apps keep the same data folders, and Valkey's RDB file (checked by sha256) and Paperclip's database and data move by the final backup and its restore (the spec's cutover and rollback).
- Caddy → Apache httpd (D-0055's proxy) with lego (MIT) for the DNS-01 certificate; the routes are one file.
- Valkey → OmniRoute's in-memory fallback.
- The hosted model provider → another provider behind OmniRoute, or a local model on the home GPU after a design of its own.
- The VPS → a home VM; the host role is not tied to the provider.
- `hosts/vps-apps/openclaw/` and `hosts/vps-apps/hermes/` → their own repositories, one folder each, once the agents can create one.
- Paperclip → a thin state API over the same PostgreSQL, behind central-hub-app's API: export with `pg_dump`, point the adapter at the new API, then remove the two units, the user and the proxy's grant on 3100. PostgreSQL → any PostgreSQL; the dump is plain SQL.
- Paperclip on the VPS → c1 or another host with the disk: the units and the dump move as they are; the c1 chart in git history is the starting point.
- The egress proxy → any TCP forwarder with its own tailnet identity; removing its grant closes rule 16's path.

## Pros and Cons of the Options

### Option 2: a VM in the home lab

- Good: no new SSH path from the box.
- Bad: the home host's memory is already fully allocated, and it is off at times.
- Bad: internet-facing agents would sit on the same host as the lab.

### Option 3: a rootful container engine

- Good: one daemon, familiar tooling.
- Bad: a container break-out is root on the host, and one user would hold every app's keys.
- Option 5 keeps the rootful engine but runs each container as its own app user's uid with its own secrets file, which answers the second point and most of the first.

### Option 4: don't host them

- Good: nothing to run.
- Bad: it does not do what the owner asked.

### Paperclip P1: on c1

- Good: the owner reaches it in a browser or on the phone through the Gateway and Keycloak, with no SSH tunnel, and it ships through Argo CD like c1's other apps.
- Bad: measured on 2026-11-30, pulling the image set c1's worker to `DiskPressure` (#1045, reverted in #1046); it needs a larger root disk first.
- Bad: its limits (1920Mi with its database) take almost half of the worker's 4.29 GiB unused allocatable memory, shared with hill90-app's build init containers, and it reaches the VPS agents only over rule 16's path.

### Paperclip P3: single-node Kubernetes on the VPS

- Good: the same Argo CD workflow as c1.
- Bad: the control plane's own memory, which the agents estimate at about 2 GiB (not measured), comes out of the VPS's 15 GiB, and it loses the one-rootless-Linux-user-per-app isolation of rule 2.
- Bad: a second cluster reading this repo breaks the Activation gate, under which only c1 reads it (D-0027).

## More Information

- Evidence: research batch RB-0230 (2026-11-14), which read each project's licence file, README and official docs and measured package listings and network state on the VPS, with RB-0234 (2026-11-18) for the proposed rebuild login.
- Paperclip sources, read 2026-11-30: <https://github.com/paperclipai/paperclip> (`Dockerfile`, `doc/DOCKER.md`, `docker/docker-compose.yml`, `docker/docker-compose.quickstart.yml`, `.env.example`), <https://github.com/paperclipai/paperclip/releases>, <https://github.com/paperclipai/paperclip/pkgs/container/paperclip>; the release tag `2026.1106.0`, its digest and its labels were read from GHCR, and the memory run was made, later the same day. PostgreSQL's SSLRequest, which the database proof sends: <https://www.postgresql.org/docs/16/protocol-message-formats.html>.
- The VPS host runbook: [set-up-the-vps-app-host.md](../runbooks/set-up-the-vps-app-host.md).
- Option 5: [the spec](../specs/0011-vps-docker-compose-caddy.md), with its footprint and component checks; Docker's packet filtering page, <https://docs.docker.com/engine/network/packet-filtering-firewalls/>; Caddy's sponsor page, <https://caddyserver.com/sponsor>, and Traefik's feature comparison, <https://doc.traefik.io/traefik/features/>, read 2026-12-01.
- Related: D-0009 (loop-engine's harness queue and worker route, which feed the `acpx` builders), D-0021 (the Gateway), D-0023 (Argo CD), D-0027 (only c1 reads this repo), D-0038 (the secrets store), D-0043 (tailscale is a swappable stopgap), STD-0003 (versions at least two weeks old), STD-0006 (free and open-source components), REQ-0002 in `docs/PRD.md` (every decision names its exit path).
