---
title: Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first
status: proposed
date: 2026-12-01
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first

## What and why

On 2026-11-30 the owner chose option O2 = A: replace rootless Podman on the VPS with Docker Engine, Docker Compose and a reverse proxy, seven containers (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip` and the proxy), reached over HTTPS from the tailnet only, with certificates from Cloudflare's DNS-01 challenge whose private values stay out of this repository, and with a dev-VM rehearsal and a backup of PostgreSQL and Valkey first (conversation://69fc0603-373b-4067-a717-b3fedf1da53d). O2 = A named Traefik as the proxy. Traefik then failed the STD-0006 check (see Components), and on 2026-12-01 the owner chose Caddy in its place, as long as the owner can use it with no issues (the same conversation). The pattern comes from the owner's other VPS stack, which runs Docker Engine, Compose and a proxy on AlmaLinux 10 with a `100.64.0.0/10` allow list and Cloudflare DNS-01. This spec adapts it to [D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md): no lab reach, nothing on the public address, one Linux user per app, and every change through `vps-apply`. Goal served: the owner's apps on their VPS, OmniRoute reachable from a browser on the tailnet without an SSH tunnel, and OpenClaw's control UI and Paperclip once each app's allowed origin names its HTTPS address (see Out of scope) ([PRD](../PRD.md)).

Today (2026-12-01, `vps-host status` through the box's wrapper) the VPS runs six rootless Podman Quadlet units and Valkey from AlmaLinux's package, and every proof passes: Valkey, OmniRoute, OpenClaw, `paperclip-db` and Paperclip. Hermes Agent has no proof.

## Target layout

One Compose project, `vps-apps`, in `/opt/vps-apps/` on the VPS: `compose.yaml` and Caddy's `Dockerfile`, `Caddyfile` and `apps.caddy` from `hosts/vps-apps/`, and an `.env` the role writes from the host itself (each app user's uid and gid, the tailnet IPv4 address from `tailscale ip -4`, the ACME directory). None of these hold a secret, a host name or a domain.

| Container | Image (pinned by digest, STD-0003) | Runs as | Memory cap | Networks | Host port |
|---|---|---|---|---|---|
| `valkey` | `valkey/valkey:9.1.4` | the host's `valkey` user | 512 MiB | `valkey`, `loop` | 127.0.0.1:6379 |
| `omniroute` | OmniRoute 3.8.53 (D-0046) | user `omniroute` | 2560 MiB | `egress`, `proxy`, `llm`, `valkey` | 127.0.0.1:20128 |
| `openclaw` | OpenClaw 2026.11.3 (D-0046) | user `openclaw` | 3 GiB | `proxy`, `llm`, `loop` | 127.0.0.1:18789 |
| `hermes` | Hermes Agent v0.23.1 (D-0046) | user `hermes` (see below) | 4 GiB | `llm` | none |
| `paperclip-db` | `postgres:16.10-bookworm` (D-0046 rule 18) | user `paperclip` | 512 MiB | `paperclip-db`, `loop` | 127.0.0.1:5432 |
| `paperclip` | Paperclip 2026.1106.0 (D-0046 rule 18) | user `paperclip` | 1536 MiB | `proxy`, `llm`, `paperclip-db`, `loop` | 127.0.0.1:3100 |
| `caddy` | built on the VPS from `caddy:2.11.9-builder-alpine` and `caddy:2.11.9-alpine`, both by digest, with `caddy-dns/cloudflare` v0.2.4 | user `caddy`, no capability | 256 MiB | `egress`, `proxy` | tailnet IPv4:443 |

- **Names, ports and networks** are new: project `vps-apps`, bridges `vps-egress` and `vps-loop`, and the internal networks `proxy`, `llm`, `valkey` and `paperclip-db`. None clashes with the owner's other stack, which uses its own prefix, and ports 80, 2019, 8080 and 8082 are never published here.
- **Internal networks have no way out.** Only `egress` routes to the internet, and only Caddy (ACME, Cloudflare's API) and OmniRoute (model providers) join it. OpenClaw, Hermes Agent and Paperclip reach a model only through OmniRoute on `llm`; Valkey is reachable from OmniRoute only, and `paperclip-db` from Paperclip only, as with the Podman forwards today.
- **`loop` carries the loopback ports only.** Docker publishes no port of a container that sits on internal networks alone (in the local smoke run of the decision log, 6379, 5432, 18789 and 3100 did not answer until a non-internal network was added). The guard below drops every packet forwarded out of `vps-loop`, so it gives no container a way out.
- **Each app container runs as its own Linux user's uid and gid** (`user:` in Compose), with its data in a folder that user owns, so D-0046 rule 2's one-user-per-app ownership carries over and a rollback finds the same files. Caddy gets its own system user, `caddy`, which owns its certificate folder `/var/lib/vps-apps/caddy`. Hermes Agent is the one exception: its image's init (s6-overlay) refuses `user:`, so it starts as root with only `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID` and `SETGID`, remaps its own user to `HERMES_UID` and `HERMES_GID`, and runs the gateway as that user, as the local smoke run showed.
- **Every container** has `no-new-privileges`, drops all capabilities but the ones named here, has a PID limit and a memory cap with as much swap as memory, and logs to rotated files. Caddy keeps no capability at all: it listens on 8443 inside its container, and Compose publishes that as 443 on the tailnet address. No container mounts the Docker socket: Caddy reads its routes from a file, not from Docker.
- **Caddy's image is the one built here.** Its Cloudflare DNS-01 module is outside the stock image, so the role builds `hosts/vps-apps/caddy/Dockerfile` on the VPS: `xcaddy` in the digest-pinned builder stage adds the module at its tag, and the binary goes into the digest-pinned runtime image. Every other image is pulled by digest.
- **Secrets stay where `vps-apply secrets` writes them** today: each app's `~/.config/vps-apps/secrets.env` (mode 600), read by Compose as the container's `env_file`. The addresses in them change from `127.0.0.1` to the container names (`valkey`, `paperclip-db`, `omniroute`), and back again on a rollback, by the role on each apply.

## Security invariants

1. **Nothing new on the public address.** Caddy publishes `<tailnet IPv4>:443` only, and every other published port binds 127.0.0.1. `daemon.json` sets `"ip": "127.0.0.1"`, so a port published with no address lands on loopback, never on `0.0.0.0`. The role's existing check of `ss -Htln` still fails an apply that finds any port but 22 on a public address.
2. **The DOCKER-USER guard.** A oneshot unit, `vps-apps-docker-user.service`, runs after Docker and fills the `DOCKER-USER` chain (iptables over nf_tables, the AlmaLinux 10 default, IPv4 and IPv6). It returns established traffic, drops anything forwarded out of `vps-loop`, returns new traffic that arrives on `tailscale0` or leaves from `vps-egress`, and drops everything else. A port published on any address therefore takes no new connection from the public interface, and the apply proves the chain ends in that drop.
3. **Tailnet only.** Caddy's one site first answers 403 and closes the connection for any client whose address is outside `100.64.0.0/10`, judged on the connection's own address with no forwarded header trusted. That check is a `handle` block placed before the routes, and each route's matcher repeats the range, so an app never sees a client off the tailnet. Measured in the local smoke run: a client off the range got 403, both from another network and through a published port, and a client inside it reached the route.
4. **Private values stay private.** `CF_DNS_API_TOKEN` (a Cloudflare token for one zone, DNS edit) and `VPS_DOMAIN` live only in `/etc/vps-apps/caddy.env` on the VPS (root, mode 600), placed by the owner's secrets step and later by OpenBao (`kv/vps/*`, D-0046 rule 4). Caddy reads the domain when it loads the `Caddyfile` and the token only at run time (`{env.CF_DNS_API_TOKEN}`), so the token never enters its loaded configuration, and its admin API is off. Until that file exists, the role leaves Caddy stopped (its Compose profile `edge`) and every other app runs.
5. **Certificate logs show no app names.** The site is the wildcard `*.<domain>`, so Caddy asks for one wildcard certificate and the public certificate logs name the domain, never an app. D-0046 rule 3 turned down the tailnet's own HTTPS names because they would publish the machine names; this keeps that property.
6. **Lab-blind (D-0046 rule 3).** No grant or route changes. `tag:vps` still reaches nothing in the lab, and c1's egress proxy keeps its one-way grant. The owner's devices (`autogroup:admin`) already reach any port on the tailnet, so 443 needs no policy change. Moving c1's path from 3100, 20128 and 18789 to 443 is a later tailnet apply, out of scope here.

## Backup, restore and cutover

The runtime is a role variable, `vps_app_host_runtime`, `podman` by default. Merging the code changes nothing on the VPS: `vps-host apply` keeps running the Podman units until the variable is `docker`.

1. **`vps-backup backup`** (new, root only; `deploy` may run it through sudo) writes one root-only folder per run under `/var/lib/vps-apply/backups/`, from whichever runtime is running:
   - `paperclip.dump`, from `pg_dump -Fc` inside `paperclip-db`, checked with `pg_restore --list`, with each table's row count;
   - `valkey.rdb`, after a `BGSAVE` that finished;
   - the data folders of OmniRoute, OpenClaw and Hermes Agent, Paperclip's data, and every secrets file, as tar files;
   - `manifest.json` with each file's size and sha256.
   It prints names, sizes and pass or fail only, never a value.
2. **The cutover** is the first `vps-apply host` with `docker` set. It refuses unless an owner-run backup from the last six hours passed, as the proof that backups work on this host. It then stops the writers first: the Paperclip, OpenClaw, Hermes Agent and OmniRoute units, leaving `paperclip-db` and the host's Valkey running with no client. With every writer stopped it takes the **final backup**, the same `vps-backup backup`, and stops unless it passes; only that final backup is restored, so no write made after it can exist. It then stops `paperclip-db` and the host's `valkey` service, installs Docker, writes the guard, normalizes the addresses, starts `paperclip-db` on an empty folder, restores the final dump (`vps-backup restore`, which compares every table's row count with the final manifest), starts the rest, and runs every proof. Valkey's, OmniRoute's, OpenClaw's and Hermes Agent's data folders are not copied: the containers mount the same folders, of which the final backup holds a copy. Paperclip's data moves from its Podman volume `paperclip-data` to `/home/paperclip/data` from the final backup's tar file, checked against the manifest's sha256. It removes the Quadlet files from the app users' folders and leaves the Podman images, volumes and data for the rollback.
3. **The rollback** is the reverse, in the same order: set `podman`, apply. The Podman volumes `paperclip-db` and `paperclip-data` hold the state of the moment of the cutover, so no Podman writer starts before the restore. The role first stops the writers' containers (Paperclip, OpenClaw, Hermes Agent and OmniRoute), leaving `paperclip-db` and `valkey` running with no client, and takes the **final backup** from the Docker side, stopping unless it passes. It then stops the Compose project, puts the addresses back, starts the host's `valkey` service on the same `dump.rdb`, starts only the `paperclip-db` Quadlet unit on an emptied volume, restores the final dump into it (row counts compared with the final manifest), and restores Paperclip's data tar into `paperclip-data` (checked against its sha256). Only then does it start the writers' Quadlet units and run every proof.
4. **Rehearse first (D-0046 rule 12).** The whole cutover and the rollback run twice on a throwaway AlmaLinux 10 VM on the dev VNet, with the Podman stack and stub secrets on it first, before the VPS. The VM uses Let's Encrypt's staging directory.

## Footprint

The VPS has 4 vCPU, 15 GiB of memory and 199 GB of disk (D-0046). Its free memory and disk today are `[not tested]`: `vps-host status` does not report them, and no other path to the VPS is used.

| Container | Memory cap | Idle memory | Image on disk |
|---|---|---|---|
| `valkey` | 512 MiB | 16 MiB `[measured locally]` | 169 MB `[measured locally]` |
| `omniroute` | 2560 MiB | 437 to 492 MiB `[measured locally]` | 2.39 GB `[measured locally]` |
| `openclaw` | 3072 MiB | 1.28 to 1.56 GiB `[measured locally]` | 2.96 GB `[measured locally]` |
| `hermes` | 4096 MiB | 257 to 281 MiB `[measured locally]` | 4.56 GB `[measured locally]` |
| `paperclip-db` | 512 MiB | 279 to 301 MiB `[measured locally]` | 615 MB `[measured locally]` |
| `paperclip` | 1536 MiB | 618 to 635 MiB `[measured locally]` | 17.4 GB `[measured locally]` |
| `caddy` | 256 MiB | 61 to 62 MiB `[measured locally]` | 161 MB `[measured locally]` |
| Docker Engine and containerd | none | about 150 MiB `[estimate]` | about 400 MB `[estimate]` |
| **Total** | **12,544 MiB (12.25 GiB)** | **about 3.1 to 3.5 GiB** `[estimate]` | **about 28.7 GB** `[estimate]` |

- "Measured locally" means readings on 2026-12-01 in Docker Desktop 29.1.3, `linux/amd64` images under emulation, idle, with stub secrets: one reading per app, and two Caddy containers read after about a minute. It is not the VPS and not D-0046 rule 17's 30-minute run. The image sizes are Docker's own figure for its containerd image store (packed plus unpacked), which Docker 29 uses by default.
- The caps reach 12.25 GiB, 0.25 GiB over D-0046's 12 GiB, for Caddy; with the system that leaves about 2.5 GiB of the 15 GiB `[estimate]`. Rule 17's measurement on the VPS still decides any change to a cap.
- Building Caddy's image pulls the 409 MB builder image `[measured locally]` and Go's module cache; the build took about three minutes under emulation `[measured locally]`. The role removes the build cache after a build.
- Paperclip's image is about 17.4 GB in this store, against D-0046's 6 GB from Podman's store. During the cutover the Podman images stay until the rollback is no longer needed, so the VPS needs room for both, about 45 GB `[estimate]`, against 199 GB.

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

- Running the cutover, the rehearsal, or any apply on the VPS; the owner's typed go starts each (owner decision A1).
- Placing `CF_DNS_API_TOKEN` and `VPS_DOMAIN` on the VPS, creating the Cloudflare token, or adding DNS records: secrets and DNS steps for the owner.
- Changing the tailnet policy, including moving c1's egress grant to 443.
- Serving Paperclip's or OpenClaw's control UI in a browser through Caddy. Measured: Paperclip answers 403 to any origin but its `PAPERCLIP_PUBLIC_URL`, which stays `http://127.0.0.1:3100` until the domain is on the VPS, and OpenClaw's control UI allows only its localhost origins. Caddy routes both names, but the owner keeps the SSH tunnel for these two UIs until a later change, made once the domain is on the VPS, names each HTTPS address as the app's allowed origin.
- Removing Podman or the Valkey package from the VPS; a later cleanup after the rollback window.

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/tests/test_vps_compose.sh`: every pulled service has a digest-pinned image, every service a memory cap equal to its swap cap, a PID limit, `no-new-privileges` and `cap_drop: [ALL]`; only Caddy publishes off 127.0.0.1, and only on `${TAILNET_IPV4}:443`; no service mounts the Docker socket; only Caddy and OmniRoute join `egress`; the caps add up to 12,544 MiB.
- [ ] `.github/hosts-check/tests/test_vps_caddy.sh`: both stages of Caddy's `Dockerfile` are pinned by digest and the module by tag; the `Caddyfile` turns the admin API off and reads the token as `{env.CF_DNS_API_TOKEN}`; the 403 for addresses outside `100.64.0.0/10` comes before every route, and every route's matcher repeats the range.
- [ ] `.github/hosts-check/tests/test_vps_docker_user.sh`: the guard script builds the chain in the order above, keeps it on a second run, and does nothing when Docker is not running.
- [ ] `.github/hosts-check/tests/test_vps_backup.sh`: `vps-backup` writes the manifest, refuses a half-finished `BGSAVE`, fails a dump that `pg_restore --list` refuses, fails a restore whose row counts differ, and prints no value.
- [ ] `.github/hosts-check/tests/test_vps_apply.sh`: still passes in Podman mode, and in Docker mode reads state from containers, recreates a container whose secrets changed, writes the container-name addresses, and runs the new Hermes Agent and Caddy proofs.
- [ ] The foss check passes with no exception for the proxy.

### Manual (what the owner checks)

- [ ] The rehearsal VM: two clean cutovers and one rollback, with every proof passing, `pg_restore` row counts equal, and a public-interface probe of 443, 3100, 5432, 6379, 18789 and 20128 refused.
- [ ] The VPS: a passed backup, then the cutover, then `vps-host status` with every proof passing, including Hermes Agent's and Caddy's.
- [ ] From a tailnet device, `https://omniroute.<domain>/api/health` answers 200 with a trusted certificate; from off the tailnet, 443 does not answer.
- [ ] The rehearsal's rollback: a Paperclip row written under Docker just before the rollback is present under Podman after it.

## Points to (read when)

- [D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md): read for the VPS's rules this change keeps.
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
- 2026-12-01: a local smoke run of the Caddy image (Docker Desktop, `linux/amd64`, stub token) found two things the design now handles. The builder stage marks the binary with `cap_net_bind_service`, which a container with no capabilities and `no-new-privileges` refuses to run, so the build removes it and Caddy listens on 8443. And a bare `respond 403` for addresses off the tailnet came after the routes (Caddy orders `handle` before `respond`), so a client off the range got 200; the check is now the first `handle` block and every route repeats the range, and the rerun gave 403 off the range, 200 on it and 404 for an unknown name.
- 2026-12-01: a local smoke run in Docker Desktop with stub secrets found three things the design now handles: Hermes Agent's init refuses `user:`, OpenClaw needs a cache folder its uid owns (a tmpfs), and containers on internal networks alone get no published port (`loop`). It also found that Hermes Agent v0.23.1 serves an API on 127.0.0.1:8642 inside its own container, which neither the host nor another container can reach.
