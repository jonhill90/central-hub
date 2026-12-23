---
id: SPEC-0011
kind: spec
title: Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first
status: proposed
created: 2026-12-01
updated: 2026-12-20
supersedes: []
superseded-by:
---

# Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first

## What and why

On 2026-11-30 the owner chose option O2 = A: replace rootless Podman on the VPS with Docker Engine, Docker Compose and a reverse proxy, seven containers (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip` and the proxy), reached over HTTPS from the tailnet only, with certificates from Cloudflare's DNS-01 challenge whose private values stay out of this repository, and with a dev-VM rehearsal and a backup of PostgreSQL and Valkey first (conversation://69fc0603-373b-4067-a717-b3fedf1da53d). O2 = A named Traefik as the proxy. Traefik then failed the STD-0006 check (see Components), and on 2026-12-01 the owner chose Caddy in its place, as long as the owner can use it with no issues (the same conversation). The pattern comes from the owner's other VPS stack, which runs Docker Engine, Compose and a proxy on AlmaLinux 10 with a `100.64.0.0/10` allow list and Cloudflare DNS-01. This spec adapts it to [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md): no lab reach, nothing on the public address, one Linux user per app, rule 16's one path from c1, and every change through `vps-apply`. Goal served: the owner's apps on their VPS, OmniRoute reachable from a browser on the tailnet without an SSH tunnel, and OpenClaw's control UI and Paperclip once each app's allowed origin names its HTTPS address (see Out of scope) ([PRD](../PRD.md)).

Today (2026-12-01, `vps-host status` through the box's wrapper) the VPS runs five rootless Podman Quadlet units (`omniroute`, `openclaw`, `hermes`, `paperclip-db` and `paperclip`) and Valkey from AlmaLinux's package, and every proof passes: Valkey, OmniRoute, OpenClaw, `paperclip-db` and Paperclip. Hermes Agent has no proof.

## Target layout

One Compose project, `vps-apps`, in `/opt/vps-apps/` on the VPS: `compose.yaml`, `valkey.conf`, Caddy's `Dockerfile`, `Caddyfile` and `apps.caddy`, and Hermes Agent's `hermes/Dockerfile` from `hosts/vps-apps/`, and an `.env` the role writes from the host itself (each app user's uid, gid and home folder, the tailnet IPv4 address from `tailscale ip -4`, the ACME directory). None of these hold a secret, a host name or a domain.

| Container | Image (pinned by digest, STD-0003) | Runs as | Memory cap | Networks | Host ports |
|---|---|---|---|---|---|
| `valkey` | `valkey/valkey:9.1.4` | the host's `valkey` user | 512 MiB `[configured]` | `valkey`, `loop` | 127.0.0.1:6379 |
| `omniroute` | OmniRoute 3.8.53 (D-0046) | user `omniroute` | 2560 MiB `[configured]` | `egress`, `valkey`, `llm-openclaw`, `llm-hermes`, `llm-paperclip`, `edge-omniroute` | 127.0.0.1:20128 and tailnet IPv4:20128 |
| `openclaw` | OpenClaw 2026.11.3 (D-0046) | user `openclaw` | 3072 MiB `[configured]` | `llm-openclaw`, `edge-openclaw`, `loop` | 127.0.0.1:18789 and tailnet IPv4:18789 |
| `hermes` | Hermes Agent v0.23.1 (D-0046) | user `hermes` (see below) | 4096 MiB `[configured]` | `llm-hermes` | none |
| `paperclip-db` | `postgres:16.10-bookworm` (D-0046 rule 18) | user `paperclip` | 1024 MiB `[configured]` | `paperclip-db`, `loop` | 127.0.0.1:5432 |
| `paperclip` | Paperclip 2026.1106.0 (D-0046 rule 18) | user `paperclip` | 1024 MiB `[configured]` | `paperclip-db`, `llm-paperclip`, `edge-paperclip`, `loop` | 127.0.0.1:3100 |
| `caddy` | built on the VPS from `caddy:2.11.9-builder-alpine` and `caddy:2.11.9-alpine`, both by digest, with `caddy-dns/cloudflare` v0.2.4 | user `caddy`, no capability | 256 MiB `[configured]` | `egress`, `edge-omniroute`, `edge-openclaw`, `edge-paperclip` | tailnet IPv4:443 |

- **Every value in the table is configured, not measured:** the pins are D-0046's and the Components section's, the caps are D-0046 rules 1 and 17 plus Caddy's own, and the ports and networks are this spec's.
- **Names, ports and networks** are new: project `vps-apps`, bridges `vps-egress` and `vps-loop`, and the internal networks named in the table. None clashes with the owner's other stack, which uses its own prefix, and ports 80, 2019, 8080 and 8082 are never published here.
- **Each internal network joins two containers that talk, and no others**, so the reach is the one of the Podman forwards today: Valkey from OmniRoute only (`valkey`); `paperclip-db` from Paperclip only (`paperclip-db`); each of OpenClaw, Hermes Agent and Paperclip reaches OmniRoute on its own `llm-*` network and nothing else; Caddy reaches each app it routes on its own `edge-*` network. Paperclip reaches neither Valkey's 6379 nor OpenClaw's 18789, as D-0046 rule 15 says.
- **Two pairs also share a bridge, so they talk by an alias.** Caddy and OmniRoute are both on `egress`, and Paperclip and `paperclip-db` are both on `loop`. On a container that two networks share, Docker's DNS can answer a container name with its bridge address, where `enable_icc` false (and on `vps-loop`, the guard) drops the traffic: the CI network smoke test caught Paperclip failing to reach `paperclip-db` this way. So `omniroute` has the alias `omniroute-edge` on `edge-omniroute` only, which Caddy proxies to, and `paperclip-db` has the alias `paperclip-db-internal` on `paperclip-db` only, which Paperclip's `DATABASE_URL` names. An alias is set per network, so it never resolves to a bridge address.
- **Only `egress` (`vps-egress`, `enable_icc: false`) routes to the internet.** Initially only Caddy and OmniRoute joined `egress`; per the owner's 2026-12-08 decision and subsequent Manifest/Matrix additions (recorded in D-0046 rules 1, 2, 8 and 15), the ten-container outbound connectivity matrix is:

  | Container | Opens connections to |
  |---|---|
  | `valkey` | nothing (`vps-loop` internal-only, zero internet egress) |
  | `omniroute` | internet (`vps-egress`); `valkey:6379` (`valkey`) |
  | `manifest-db` | nothing (`manifest-db` internal-only, zero internet egress) |
  | `manifest-gateway` | internet (`vps-egress`); `manifest-db-internal:5432` (`manifest-db`) |
  | `openclaw` | internet (`vps-egress`, authorized OAuth/channels); `omniroute-llm:20128`; `manifest-llm`; `paperclip-api:3100`; `matrix-server` |
  | `hermes` | internet (`vps-egress`, authorized OAuth/channels); `omniroute-llm:20128`; `manifest-llm`; `paperclip-api:3100`; `matrix-server`; `hermes-qdrant:6333` |
  | `hermes-qdrant` | nothing (`hermes-qdrant` internal-only, zero internet egress) |
  | `paperclip-db` | nothing (`vps-loop` + `paperclip-db` internal-only, zero internet egress) |
  | `paperclip` | internet (`vps-egress`, authorized OAuth/models); `paperclip-db-internal:5432`; `omniroute-llm:20128`; `manifest-llm`; `hermes-worker`; `openclaw-worker` |
  | `matrix` | nothing (`vps-loop` + internal edge/agent networks, zero internet egress) |
  | `caddy` | internet (`vps-egress`, ACME / Cloudflare DNS-01); `omniroute-edge`, `manifest-edge`, `openclaw-edge`, `hermes-edge`, `paperclip-edge`, `matrix-edge` |

  All outbound tailnet traffic remains governed by D-0046 rule 3 (zero-trust narrow-port `/32` grants, off by default; zero SSH, OpenBao `8200`, Proxmox, K8s API, or broad LAN access).
- **`loop` carries the published ports only.** Docker publishes no port of a container that sits on internal networks alone (in the local smoke run of the decision log, 6379, 5432, 18789 and 3100 did not answer until a non-internal network was added). `vps-loop` and `vps-egress` are created with `com.docker.network.bridge.enable_icc` set to `false`, so two containers on the same bridge cannot reach each other over it, and the guard below drops every packet a container on `vps-loop` sends, so `loop` is no way out and no way across.
- **Each app container runs as its own Linux user's uid and gid** (`user:` in Compose), with its data in a folder that user owns, so D-0046 rule 2's one-user-per-app ownership carries over and a rollback finds the same files. Caddy gets its own system user, `caddy`, which owns its certificate folder `/var/lib/vps-apps/caddy`. Hermes Agent is the one exception: its image's init (s6-overlay) refuses `user:`, so it starts as root with only `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID` and `SETGID` (no `SYS_ADMIN`), remaps its own user to `HERMES_UID` and `HERMES_GID`, and runs the gateway as that user, as the local smoke run showed.
- **Every container** has `no-new-privileges`, drops all capabilities but the ones named here, has a PID limit and a memory cap with as much swap as memory, and logs to rotated files. Hermes Agent additionally sets `seccomp=unconfined` and `systempaths=unconfined` (while keeping `no-new-privileges:true`, `cap_drop: [ALL]`, no `SYS_ADMIN`, and `privileged: false`) so unprivileged `bwrap` can create user and PID namespaces and mount `/proc` inside its terminal sandbox (D-0046 rule 2). Caddy keeps no capability at all: it listens on 8443 inside its container, and Compose publishes that as 443 on the tailnet address. No container mounts the Docker socket: Caddy reads its routes from a file, not from Docker.
- **Caddy's and Hermes Agent's images are built on the VPS (D-0046 rules 2 and 18).** Caddy's Cloudflare DNS-01 module is outside the stock image, so the role builds `hosts/vps-apps/caddy/Dockerfile` there: `xcaddy` in the digest-pinned builder stage adds the module at its tag, and the binary goes into the digest-pinned runtime image. Hermes Agent's image is built from `hosts/vps-apps/hermes/Dockerfile`, adding `bubblewrap` (LGPL-2.1), Graphify and the Claude Code CLI on top of its digest-pinned upstream base. Every other image is pulled by digest; D-0046 rule 18 keeps Paperclip's a pulled release.
- **Secrets stay where `vps-apply secrets` writes them** today: each app's `~/.config/vps-apps/secrets.env` (mode 600), read by Compose as the container's `env_file`. Valkey's password stays in `/etc/valkey/vps-secret.conf` (root, group `valkey`, mode 640), which the `valkey` container mounts read-only and its `valkey.conf` includes. The addresses in the secrets files change from `127.0.0.1` to the Docker names (`valkey`, `paperclip-db-internal`, `omniroute`), and back again on a rollback, by the role on each apply. OmniRoute's address is also in the first-start configs `vps-apply secrets` writes into the data folders, OpenClaw's `openclaw.json` and Hermes Agent's `config.yaml`; the role changes that one address in each the same way and leaves the rest of the file alone.
- **Docker starts after the tailnet address exists.** A drop-in orders `docker.service` after `tailscaled.service` and waits until `tailscale ip -4` answers, so the three tailnet ports can bind at boot `[not tested]`.

## Security invariants

1. **Nothing new on the public address.** Three containers publish on the VPS's tailnet IPv4 address and nowhere else off loopback: Caddy on 443, and OmniRoute on 20128 and OpenClaw on 18789 for D-0046 rule 16's path from c1. Every other published port binds 127.0.0.1. `compose.yaml` names 127.0.0.1 or the tailnet address on every published port, because `daemon.json`'s `"ip": "127.0.0.1"` covers Docker's default bridge only: a port published with no address there lands on loopback, but on a network Compose makes it lands on every address. `daemon.json` also sets `"userland-proxy": false`, so every published port goes through the kernel's address translation and the guard sees each forwarded packet. The role's existing check of `ss -Htln` still fails an apply that finds any port but 22 on a public address; the tailnet's addresses are not public to that check.
2. **The DOCKER-USER guard.** A oneshot unit, `vps-apps-docker-user.service`, runs after Docker and fills the `DOCKER-USER` chain (iptables over nf_tables, the AlmaLinux 10 default, IPv4 and IPv6) in this order: return established traffic; drop anything a container on `vps-loop` sends (`-i vps-loop`); return traffic one bridge forwards between two of its own containers (`-m physdev --physdev-is-bridged`: with `br_netfilter` it passes `FORWARD` too, and Docker's own rules then carry it on the internal networks and drop it on `vps-egress`, whose `enable_icc` is false); return new traffic that arrives on `tailscale0` or that a container on `vps-egress` sends; drop everything else. A port published on any address therefore takes no new connection from the public interface, and the apply proves the chain ends in that drop.
3. **Tailnet only.** Caddy's one site first answers 403 and closes the connection for any client whose address is outside `100.64.0.0/10`, judged on the connection's own address with no forwarded header trusted. That check is a `handle` block placed before the routes, and each route's matcher repeats the range, so an app never sees a client off the tailnet. Measured in the local smoke run: a client off the range got 403, both from another network and through a published port, and a client inside it reached the route. OmniRoute's 20128 and OpenClaw's 18789 on the tailnet address are not behind Caddy: the guard keeps them off the public interface, and the tailnet policy decides who reaches them (c1's egress proxy, by rule 16's grant, and the owner's devices).
4. **Private values stay private.** `CF_DNS_API_TOKEN` (a Cloudflare token for one zone, DNS edit) and `VPS_DOMAIN` live only in `/etc/vps-apps/caddy.env` on the VPS (root, mode 600), placed by the owner's secrets step and later by OpenBao (`kv/vps/*`, D-0046 rule 4). Caddy reads the domain when it loads the `Caddyfile` and the token only at run time (`{env.CF_DNS_API_TOKEN}`), so the token never enters its loaded configuration, and its admin API is off. Until that file exists, the role leaves Caddy stopped (its Compose profile `edge`) and every other app runs.
5. **Certificate logs show no app names.** The site is the wildcard `*.<domain>`, so Caddy asks for one wildcard certificate and the public certificate logs name the domain, never an app. D-0046 rule 3 turned down the tailnet's own HTTPS names because they would publish the machine names; this keeps that property.
6. **Zero-trust narrow-port boundary (D-0046 rule 3) and rule 16 preserved.** `tag:vps` reaches zero lab management planes, SSH, OpenBao 8200, or broad LAN subnets, and any VPS-to-lab access is strictly opt-in `/32`-pinned narrow-port HTTPS/DNS under D-0046 rule 3. c1's egress proxy keeps its one-way grant to `tag:vps` on 20128, 18789, and 3100 (`vpsEgressEnabled: true`, spec 0023). The owner's devices (`autogroup:admin`) reach Caddy on 443 over the tailnet.

## Backup, restore and cutover

The runtime is a role variable, `vps_app_host_runtime`, `podman` by default. Merging the code changes nothing on the VPS: `vps-apply host` keeps running the Podman units until the variable is `docker`. Valkey must keep all its state in `dump.rdb`. Today's role does not set `appendonly`, so PR 4A.2a sets `appendonly no` in both files Valkey can read: a role task writes it into the host package's `valkey.conf` (the Podman runtime), and `hosts/vps-apps/valkey.conf` (the Docker runtime) carries the same line. The backup design below rests on that setting: with it, an RDB file is the whole store.

1. **`vps-backup backup`** (new, root only) writes one root-only folder per run under `/var/lib/vps-apply/backups/`, from whichever runtime is running. The owner runs it from their own login; `vps-apply host` runs it as root during a cutover or a rollback. `deploy`'s sudo is unchanged: `vps-apply`'s actions only (D-0046 rule 4).
   - `paperclip.dump`, from `pg_dump -Fc` inside `paperclip-db`, checked with `pg_restore --list`, with each table's row count;
   - `valkey.rdb`, a copy of `dump.rdb` after a `BGSAVE` that finished;
   - the data folders of OmniRoute, OpenClaw and Hermes Agent, Paperclip's data, and every secrets file, as tar files;
   - `manifest.json` with each file's size and sha256.
   It prints names, sizes and pass or fail only, never a value.
2. **The cutover** is the first `vps-apply host` with `docker` set. It refuses unless an owner-run backup from the last six hours passed, as the proof that backups work on this host. It then stops the writers first: the Paperclip, OpenClaw, Hermes Agent and OmniRoute units, leaving `paperclip-db` and the host's Valkey running with no client. With every writer stopped it takes the **final backup**, the same `vps-backup backup`, and stops unless it passes; only that final backup is restored, so no write made after it can exist. It then stops `paperclip-db` and the host's `valkey` service, installs Docker, writes the guard, normalizes the addresses, and restores in this order before any writer starts:
   - **Valkey**: `vps-backup restore` copies the final backup's `valkey.rdb` to `dump.rdb` in Valkey's data folder, owned by `valkey:valkey`, mode 0600, checks its sha256 against the manifest, and stops on a mismatch. Only then does the `valkey` container start, on that folder.
   - **PostgreSQL**: it starts `paperclip-db` on an empty folder and restores the final dump, comparing every table's row count with the final manifest.
   - **Paperclip's data** moves from its Podman volume `paperclip-data` to the `paperclip` user's data folder from the final backup's tar file, checked against the manifest's sha256 and owned by that user.
   OmniRoute's, OpenClaw's and Hermes Agent's data folders are not copied: the containers mount the same folders, of which the final backup holds a copy. It then starts the writers, runs every proof, removes the Quadlet files from the app users' folders, and leaves the Podman images, volumes and data for the rollback.
3. **The rollback** is the reverse, in the same order: set `podman`, apply. The Podman volumes `paperclip-db` and `paperclip-data` and Valkey's data folder hold the state of the moment of the cutover, so no Podman writer starts before the restore. The role first stops the writers' containers (Paperclip, OpenClaw, Hermes Agent and OmniRoute), leaving `paperclip-db` and `valkey` running with no client, and takes the **final backup** from the Docker side, stopping unless it passes. It then stops the Compose project, puts the addresses back, and restores in this order before any writer starts:
   - **Valkey**: `vps-backup restore` copies the Docker side's final `valkey.rdb` to `dump.rdb` in the host Valkey's data folder, owned by `valkey:valkey`, mode 0600, checks its sha256 against that backup's manifest, and stops on a mismatch. Only then does the host's `valkey` service start.
   - **PostgreSQL**: it starts only the `paperclip-db` Quadlet unit on an emptied volume and restores the final dump into it (row counts compared with the final manifest).
   - **Paperclip's data**: it restores the data tar into `paperclip-data` (checked against its sha256), unpacked through `podman unshare` as the `paperclip` user, so the container's own user owns the files, as rule 15 says.
   Only then does it start the writers' Quadlet units and run every proof.
4. **Rehearse first (D-0046 rule 12).** The whole cutover and the rollback run twice on a throwaway AlmaLinux 10 VM on the dev VNet, with the Podman stack, a stub provider and stub secrets on it first and no real key, before the VPS, never during a dev rebuild run or the Sunday GPU block. The VM uses Let's Encrypt's staging directory. It gets 8 GiB of memory and 80 GB of disk, as rule 12 says for option 5: rule 12's 4 GiB is below the seven containers' idle total in the footprint below plus the system. Whether the dev host has that room free is `[not tested]`; if it does not, the rehearsal waits, and so does the cutover.
5. **Measure after the cutover (D-0046 rule 17).** After the first start under Docker, each container's memory is read every 10 seconds for 30 minutes, idle and after making one company and one agent in Paperclip; the reading during one dispatched run waits until a worker fetches work from Paperclip (D-0046 rule 14). A cap changes only as rule 17 says.

## Footprint

The VPS has 4 vCPU, 15 GiB of memory and 199 GB of disk `[sourced: D-0046]`. Its free memory and disk today are `[not tested]`: `vps-host status` does not report them, and no other path to the VPS is used.

| Container | Idle memory | Image on disk |
|---|---|---|
| `valkey` | 16 MiB `[measured locally]` | 169 MB `[measured locally]` |
| `omniroute` | 437 to 492 MiB `[measured locally]` | 2.39 GB `[measured locally]` |
| `openclaw` | 1.28 to 1.56 GiB `[measured locally]` | 2.96 GB `[measured locally]` |
| `hermes` | 257 to 281 MiB `[measured locally]` | 4.56 GB `[measured locally]` |
| `paperclip-db` | 279 to 301 MiB `[measured locally]` | 615 MB `[measured locally]` |
| `paperclip` | 618 to 635 MiB `[measured locally]` | 17.4 GB `[measured locally]` |
| `caddy` | 61 to 62 MiB `[measured locally]` | 161 MB `[measured locally]` |
| Docker Engine and containerd | about 150 MiB `[estimate]` | about 400 MB `[estimate]` |
| **Total** | **about 3.1 to 3.5 GiB** `[estimate]` | **about 28.7 GB** `[estimate]` |

- "Measured locally" means readings on 2026-12-01 in Docker Desktop 29.1.3, `linux/amd64` images under emulation, idle, with stub secrets: one reading per app, and two Caddy containers read after about a minute. It is not the VPS and not D-0046 rule 17's 30-minute run. The image sizes are Docker's own figure for its containerd image store (packed plus unpacked), which Docker 29 uses by default. The totals are sums of these rows and the two estimates.
- The memory caps are the configured limits in the layout table, not measurements: they add up to 12,544 MiB (12.25 GiB) `[configured]`, 0.25 GiB over D-0046 rule 17's 12 GiB, for Caddy. With the system's 0.5 GiB `[sourced: D-0046 rule 1]` that is about 12.75 GiB, leaving about 2.25 GiB of the 15 GiB `[estimate]`, above rule 17's 2 GiB floor for the system. Rule 17's measurement on the VPS still decides any change to a cap.
- Building Caddy's image pulls the 409 MB builder image `[measured locally]` and Go's module cache; the build took about three minutes under emulation `[measured locally]`. The role removes the build cache after a build.
- Paperclip's image is about 17.4 GB in this store `[measured locally]`, against D-0046's 6 GB from Podman's store `[sourced: D-0046]`. During the cutover the Podman images stay until the rollback is no longer needed, so the VPS needs room for both, about 45 GB `[estimate]`, against 199 GB.

## Components (STD-0006)

- **Docker Engine** (`docker-ce`, `docker-ce-cli`, from Moby): Apache-2.0. Docker sells subscriptions for Docker Desktop and Docker Hub, not an edition of the engine; Mirantis Container Runtime, the old enterprise engine, is another company's tested build with support. Pass. Pinned `29.10.0-1.el10` (2026-11-16).
- **Docker Compose** (`docker-compose-plugin`): Apache-2.0, no paid edition. Pass. Pinned `5.7.1-1.el10` (2026-11-11).
- **containerd** (`containerd.io`): the existing row; the same pin as the Kubernetes nodes, `2.3.6-1.el10`.
- **Caddy**: Apache-2.0. Its sponsor page says Caddy has no paywalled features, and that sponsorships buy support and services, not a licence. Pass. Pinned 2.11.9 (2026-11-05).
- **caddy-dns/cloudflare** (Caddy's Cloudflare DNS-01 module): Apache-2.0, with its library `libdns/cloudflare` under MIT; a community module with no paid edition. Pass. Pinned v0.2.4 (2026-03-23), the newest tag.
- **Traefik Proxy**, as O2 = A first named: MIT, but Traefik Labs' own comparison page lists JWT, OpenID Connect and LDAP sign-in, distributed Let's Encrypt and a web application firewall in Traefik Hub only, the paid edition, and says to upgrade to it for them. That is a paid edition holding features back, so under STD-0006 rule 2 Traefik fails, as nginx does. It gets no register row and no exception: nothing here runs it.
- **Exit path for Caddy**: Apache httpd, which D-0055 already runs for Proxmox, in front of the same containers, with lego (MIT) for the DNS-01 certificate from the same Cloudflare zone; the routes are one small file, `apps.caddy`.
- **Valkey**: the existing row, now the `valkey/valkey` image as well as the package.
- **Cloudflare** and **Let's Encrypt**: the existing hosted rows (DNS for certificate challenges, and the certificate authority).

## Out of scope

- Running the cutover, the rehearsal, or any apply on the VPS; the owner's typed go starts each (owner decision A1), since the cutover also writes the `DOCKER-USER` chain, a firewall change.
- Placing `CF_DNS_API_TOKEN` and `VPS_DOMAIN` on the VPS, creating the Cloudflare token, or adding DNS records: secrets and DNS steps for the owner.
- Changing the tailnet policy, including moving c1's egress grant to 443, and publishing Paperclip's 3100 on the tailnet address.
- Serving Paperclip's or OpenClaw's control UI in a browser through Caddy. Measured: Paperclip answers 403 to any origin but its `PAPERCLIP_PUBLIC_URL`, which stays `http://127.0.0.1:3100` until the domain is on the VPS, and OpenClaw's control UI allows only its localhost origins. Caddy routes both names, but the owner keeps the SSH tunnel for these two UIs until a later change, made once the domain is on the VPS, names each HTTPS address as the app's allowed origin.
- OpenClaw's tool sandboxes. Under Docker OpenClaw gets no container engine socket, so its tools stay off (D-0046 rules 2 and 9) until a later change designs rule 9's sandbox proof for Docker.
- Removing Podman or the Valkey package from the VPS; a later cleanup after the rollback window.
- The workers' pull adapter (D-0046 rule 14): how the `acpx` builders and any VPS-side worker fetch work from Paperclip, and the inbound path or network each needs. Until that later change, no worker takes work from Paperclip.
- Chat channels for OpenClaw and Hermes Agent, and the scoped internet egress a bot token would need (D-0046 rule 6, J4).

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/tests/test_vps_compose.sh`: every pulled service has a digest-pinned image, every service a memory cap equal to its swap cap, a PID limit, `no-new-privileges` and `cap_drop: [ALL]`; off 127.0.0.1 only Caddy's 443, OmniRoute's 20128 and OpenClaw's 18789 are published, each on `${TAILNET_IPV4}` only; no service mounts the Docker socket; only Caddy and OmniRoute join `egress`; each internal network has exactly the two members the layout names (the `edge-*` networks Caddy and one app, the `llm-*` networks OmniRoute and one app); `vps-loop` and `vps-egress` set `enable_icc` to `false`; the caps add up to 12,544 MiB.
- [ ] `.github/hosts-check/tests/test_vps_caddy.sh`: both stages of Caddy's `Dockerfile` are pinned by digest and the module by tag; the `Caddyfile` turns the admin API off and reads the token as `{env.CF_DNS_API_TOKEN}`; the 403 for addresses outside `100.64.0.0/10` comes before every route, and every route's matcher repeats the range.
- [ ] `.github/hosts-check/tests/test_vps_docker_user.sh`: the guard script builds the chain in the order above, keeps it on a second run, and does nothing when Docker is not running; `daemon.json` sets `"ip": "127.0.0.1"` and `"userland-proxy": false`.
- [ ] `.github/hosts-check/tests/test_vps_valkey_conf.sh`: the role writes `appendonly no` into the host's `valkey.conf`, and `hosts/vps-apps/valkey.conf`, the file the Docker `valkey` service reads, sets `appendonly no` too.
- [ ] `.github/hosts-check/tests/test_vps_backup.sh`: `vps-backup` writes the manifest, refuses a half-finished `BGSAVE`, fails a dump that `pg_restore --list` refuses, fails a restore whose row counts differ, fails a Valkey restore whose `dump.rdb` sha256 differs from the manifest and starts no Valkey then, leaves `dump.rdb` owned by `valkey:valkey` mode 0600, and prints no value.
- [ ] `.github/hosts-check/tests/test_vps_apply.sh`: still passes in Podman mode, and in Docker mode reads state from containers, recreates a container whose secrets changed, writes the Docker addresses (`paperclip-db-internal` for the database), restores Valkey's RDB before any writer starts in both directions, and runs the new Hermes Agent and Caddy proofs.
- [ ] The foss check passes with no exception for the proxy.

### Manual (what the owner checks)

- [ ] The rehearsal VM: two clean cutovers and one rollback, with every proof passing, `pg_restore` row counts equal, and a public-interface probe of 443, 3100, 5432, 6379, 18789 and 20128 refused.
- [ ] The rehearsal VM, from inside the `paperclip` container: `valkey:6379`, `openclaw:18789`, the tailnet address's 18789 and an internet address do not answer, and `omniroute:20128` does; from inside `openclaw` and `hermes`, an internet address does not answer and `omniroute:20128` does.
- [ ] The VPS: a passed backup, then the cutover, then `vps-host status` with every proof passing, including Hermes Agent's and Caddy's, and rule 17's 30-minute reading under Docker.
- [ ] From a tailnet device, `https://omniroute.<domain>/api/health` answers 200 with a trusted certificate, and the tailnet address's 20128 and 18789 answer; from off the tailnet, 443, 20128 and 18789 do not answer.
- [ ] The rehearsal's rollback: a Paperclip row and a Valkey key, both written under Docker just before the rollback, are present under Podman after it.

## Points to (read when)

- [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md): read for the VPS's rules this change keeps.
- [D-0045](../decisions/0045-keep-the-public-zone-at-cloudflare-with-dns-01-for-certificates.md): read for the public zone at Cloudflare and DNS-01, which this change reuses for the VPS's certificate.
- [D-0055](../decisions/0055-serve-the-proxmox-web-ui-on-443-through-apache-httpd.md): read for the earlier comparison of Caddy with Apache httpd.
- [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md): read before any step on the VPS.
- [Secrets and the VPS](../reference/secrets-and-vps.md): read for where each secret lives.
- [STD-0003](../standards/0003-version-choice.md) and [STD-0006](../standards/0006-free-and-open-source-components.md): read before changing a pin or a component.
- Docker's packet filtering page, <https://docs.docker.com/engine/network/packet-filtering-firewalls/>: read for the guard.
- Caddy's sponsor page, <https://caddyserver.com/sponsor>, its module, <https://github.com/caddy-dns/cloudflare>, and Traefik's feature comparison, <https://doc.traefik.io/traefik/features/>: read for the proxy's STD-0006 check.

## Decision log

- 2026-12-01: rootful Docker in place of rootless Podman (O2 = A). Each container still runs as its app's own uid, so a break-out lands as that user, not root, except Hermes Agent's init, which keeps root inside its container with the capabilities named above. `userns-remap` was weighed and left out: it changes the owner of every data folder and makes the rollback a copy, not a stop and start.
- 2026-12-01: Caddy, not Traefik. O2 = A named Traefik, which fails STD-0006 rule 2; the owner then chose Caddy, which passes with no exception. Caddy needs one custom build for its Cloudflare module, which Traefik did not.
- 2026-12-01: Caddy's admin API is off, so a change to its files takes a restart, and its routes are a file. With no reload there is no reload that cuts open WebSocket connections, the point D-0055 raised against Caddy.
- 2026-12-01: OmniRoute's 20128 and OpenClaw's 18789 are published on the tailnet address as well as loopback, so D-0046 rule 16's grant from c1 needs no tailnet change at the cutover. Moving c1's path onto Caddy's 443 would be a tailnet apply, which A1 keeps as the owner's typed go.
- 2026-12-01: one internal network per pair of containers that talk, and inter-container traffic off on the two bridges, in place of shared `proxy`, `llm` and `loop` networks, which would have let Paperclip reach Valkey and OpenClaw, against D-0046 rule 15.
- 2026-12-01: Paperclip's workers pull. D-0046 rule 14 had Paperclip hand work to the `acpx` builders, but under Docker Paperclip has no egress, and rules 3 and 16 forbid `tag:vps` to start a connection toward c1 or the lab. Giving Paperclip egress or a bridge toward the builders was weighed and left out; instead each worker fetches work from Paperclip, so every connection starts on the worker's side, and the pull adapter is a later change.
- 2026-12-01: the rollback restores Valkey's RDB from the Docker side's final backup, checked by sha256, before the host's Valkey starts, as the cutover does the other way, so a key written under Docker survives a rollback.
- 2026-12-01: a local smoke run of the Caddy image (Docker Desktop, `linux/amd64`, stub token) found two things the design now handles. The builder stage marks the binary with `cap_net_bind_service`, which a container with no capabilities and `no-new-privileges` refuses to run, so the build removes it and Caddy listens on 8443. And a bare `respond 403` for addresses off the tailnet came after the routes (Caddy orders `handle` before `respond`), so a client off the range got 200; the check is now the first `handle` block and every route repeats the range, and the rerun gave 403 off the range, 200 on it and 404 for an unknown name.
- 2026-12-01: a local smoke run in Docker Desktop with stub secrets found three things the design now handles: Hermes Agent's init refuses `user:`, OpenClaw needs a cache folder its uid owns (a tmpfs), and containers on internal networks alone get no published port (`loop`). It also found that Hermes Agent v0.23.1 serves an API on 127.0.0.1:8642 inside its own container, which neither the host nor another container can reach.
- 2026-12-06: the guard returns bridged traffic (`-m physdev --physdev-is-bridged`) before its final drop. Spec 0016's network smoke test, the first run of the guard in a real kernel, found that with `br_netfilter` loaded (Docker loads it for `icc` false) a packet between two containers on one internal network passes `FORWARD`, so the final drop cut Hermes Agent and Paperclip off from OmniRoute and OmniRoute from Valkey. The return only hands that packet back to Docker's own rules: `vps-loop` is dropped before it, `enable_icc` false still drops it on `vps-egress`, and traffic from the public interface is routed, never bridged.
