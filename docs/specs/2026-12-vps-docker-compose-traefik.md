---
title: Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Traefik, with a verified backup first
status: proposed
date: 2026-12-01
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Traefik, with a verified backup first

## What and why

On 2026-11-30 the owner chose option O2 = A: replace rootless Podman on the VPS with Docker Engine, Docker Compose and Traefik, seven containers (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip`, `traefik`), reached over HTTPS from the tailnet only, with certificates from Cloudflare's DNS-01 challenge whose private values stay out of this repository, and with a dev-VM rehearsal and a backup of PostgreSQL and Valkey first (conversation://69fc0603-373b-4067-a717-b3fedf1da53d). The pattern comes from the owner's other VPS stack, which runs Docker Engine, Compose and Traefik on AlmaLinux 10 with a `100.64.0.0/10` allow list and Cloudflare DNS-01. This spec adapts it to [D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md): no lab reach, nothing on the public address, one Linux user per app, and every change through `vps-apply`. Goal served: the owner's apps on their VPS, OmniRoute and OpenClaw reachable from a browser on the tailnet without an SSH tunnel, and Paperclip once its public URL names its HTTPS address (see Out of scope) ([PRD](../PRD.md)).

Today (2026-12-01, `vps-host status` through the box's wrapper) the VPS runs six rootless Podman Quadlet units and Valkey from AlmaLinux's package, and every proof passes: Valkey, OmniRoute, OpenClaw, `paperclip-db` and Paperclip. Hermes Agent has no proof.

## Target layout

One Compose project, `vps-apps`, in `/opt/vps-apps/` on the VPS: `compose.yaml` and Traefik's `dynamic.yml` from `hosts/vps-apps/`, and an `.env` the role writes from the host itself (each app user's uid and gid, the tailnet IPv4 address from `tailscale ip -4`, the ACME directory). None of these hold a secret, a host name or a domain.

| Container | Image (pinned by digest, STD-0003) | Runs as | Memory cap | Networks | Host port |
|---|---|---|---|---|---|
| `valkey` | `valkey/valkey:9.1.4` | the host's `valkey` user | 512 MiB | `valkey`, `loop` | 127.0.0.1:6379 |
| `omniroute` | OmniRoute 3.8.53 (D-0046) | user `omniroute` | 2560 MiB | `egress`, `proxy`, `llm`, `valkey` | 127.0.0.1:20128 |
| `openclaw` | OpenClaw 2026.11.3 (D-0046) | user `openclaw` | 3 GiB | `proxy`, `llm`, `loop` | 127.0.0.1:18789 |
| `hermes` | Hermes Agent v0.23.1 (D-0046) | user `hermes` (see below) | 4 GiB | `llm` | none |
| `paperclip-db` | `postgres:16.10-bookworm` (D-0046 rule 18) | user `paperclip` | 512 MiB | `paperclip-db`, `loop` | 127.0.0.1:5432 |
| `paperclip` | Paperclip 2026.1106.0 (D-0046 rule 18) | user `paperclip` | 1536 MiB | `proxy`, `llm`, `paperclip-db`, `loop` | 127.0.0.1:3100 |
| `traefik` | `traefik:v3.7.19` | the image's root, with `NET_BIND_SERVICE` only | 256 MiB | `egress`, `proxy` | tailnet IPv4:443 |

- **Names, ports and networks** are new: project `vps-apps`, bridges `vps-egress` and `vps-loop`, and the internal networks `proxy`, `llm`, `valkey` and `paperclip-db`. None clashes with the owner's other stack, which uses its own prefix, and ports 80, 8080 and 8082 are never published here.
- **Internal networks have no way out.** Only `egress` routes to the internet, and only Traefik (ACME, Cloudflare's API) and OmniRoute (model providers) join it. OpenClaw, Hermes Agent and Paperclip reach a model only through OmniRoute on `llm`; Valkey is reachable from OmniRoute only, and `paperclip-db` from Paperclip only, as with the Podman forwards today.
- **`loop` carries the loopback ports only.** Docker publishes no port of a container that sits on internal networks alone (in the local smoke run of the decision log, 6379, 5432, 18789 and 3100 did not answer until a non-internal network was added). The guard below drops every packet forwarded out of `vps-loop`, so it gives no container a way out.
- **Each app container runs as its own Linux user's uid and gid** (`user:` in Compose), with its data in a folder that user owns, so D-0046 rule 2's one-user-per-app ownership carries over and a rollback finds the same files. Hermes Agent is the one exception: its image's init (s6-overlay) refuses `user:`, so it starts as root with only `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID` and `SETGID`, remaps its own user to `HERMES_UID` and `HERMES_GID`, and runs the gateway as that user, as the local smoke run showed.
- **Every container** has `no-new-privileges`, drops all capabilities but the ones named here, has a PID limit and a memory cap with as much swap as memory, and logs to rotated files. No container mounts the Docker socket: Traefik reads its routes from a file, not from Docker.
- **Secrets stay where `vps-apply secrets` writes them** today: each app's `~/.config/vps-apps/secrets.env` (mode 600), read by Compose as the container's `env_file`. The addresses in them change from `127.0.0.1` to the container names (`valkey`, `paperclip-db`, `omniroute`), and back again on a rollback, by the role on each apply.

## Security invariants

1. **Nothing new on the public address.** Traefik binds `<tailnet IPv4>:443` only, and every other published port binds 127.0.0.1. `daemon.json` sets `"ip": "127.0.0.1"`, so a port published with no address lands on loopback, never on `0.0.0.0`. The role's existing check of `ss -Htln` still fails an apply that finds any port but 22 on a public address.
2. **The DOCKER-USER guard.** A oneshot unit, `vps-apps-docker-user.service`, runs after Docker and fills the `DOCKER-USER` chain (iptables over nf_tables, the AlmaLinux 10 default, IPv4 and IPv6). It returns established traffic, drops anything forwarded out of `vps-loop`, returns new traffic that arrives on `tailscale0` or leaves from `vps-egress`, and drops everything else. A port published on any address therefore takes no new connection from the public interface, and the apply proves the chain ends in that drop.
3. **Tailnet only.** Traefik's routers carry the `tailnet-only` middleware first (`ipAllowList`, `100.64.0.0/10`), the name Traefik v3 uses. Measured: a request from a source off the tailnet got 403 before any app saw it.
4. **Private values stay private.** `CF_DNS_API_TOKEN` (a Cloudflare token for one zone, DNS edit) and `VPS_DOMAIN` live only in `/etc/vps-apps/traefik.env` on the VPS (root, mode 600), placed by the owner's secrets step and later by OpenBao (`kv/vps/*`, D-0046 rule 4). Traefik's `dynamic.yml` reads the domain through the file provider's templating. Until that file exists, the role leaves Traefik stopped (its Compose profile `edge`) and every other app runs.
5. **Certificate logs show no app names.** Each router asks for one wildcard certificate, the domain and `*.<domain>`, so the public certificate logs name the domain, never an app. D-0046 rule 3 turned down the tailnet's own HTTPS names because they would publish the machine names; this keeps that property.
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
3. **The rollback** is the reverse: set `podman`, apply. The role stops the Compose project, starts the host's Valkey and the Quadlet units again, and puts the addresses back. The Podman volumes `paperclip-db` and `paperclip-data` hold the state of the moment of the cutover, so the rollback first stops the writers, takes a final backup from the Docker side, and restores its dump and Paperclip's data tar into the Podman units, as the cutover does the other way.
4. **Rehearse first (D-0046 rule 12).** The whole cutover and the rollback run twice on a throwaway AlmaLinux 10 VM on the dev VNet, with the Podman stack and stub secrets on it first, before the VPS.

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
| `traefik` | 256 MiB | 82 to 111 MiB `[measured locally]` | 250 MB `[measured locally]` |
| Docker Engine and containerd | none | about 150 MiB `[estimate]` | about 400 MB `[estimate]` |
| **Total** | **12,544 MiB (12.25 GiB)** | **about 3.5 GiB** `[estimate]` | **about 28.7 GB** `[estimate]` |

- "Measured locally" means one reading on 2026-12-01 in Docker Desktop 29.1.3, `linux/amd64` images under emulation, idle, with stub secrets. It is not the VPS and not D-0046 rule 17's 30-minute run. The image sizes are Docker's own figure for its containerd image store (packed plus unpacked), which Docker 29 uses by default.
- The caps reach 12.25 GiB, 0.25 GiB over D-0046's 12 GiB, for Traefik; with the system that leaves about 2.5 GiB of the 15 GiB `[estimate]`. Rule 17's measurement on the VPS still decides any change to a cap.
- Paperclip's image is about 17.4 GB in this store, against D-0046's 6 GB from Podman's store. During the cutover the Podman images stay until the rollback is no longer needed, so the VPS needs room for both, about 45 GB `[estimate]`, against 199 GB.

## Components (STD-0006)

- **Docker Engine** (`docker-ce`, `docker-ce-cli`, from Moby): Apache-2.0. Docker sells subscriptions for Docker Desktop and Docker Hub, not an edition of the engine; Mirantis Container Runtime, the old enterprise engine, is another company's tested build with support. Pass. Pinned `29.10.0-1.el10` (2026-11-16).
- **Docker Compose** (`docker-compose-plugin`): Apache-2.0, no paid edition. Pass. Pinned `5.7.1-1.el10` (2026-11-11).
- **containerd** (`containerd.io`): the existing row; the same pin as the Kubernetes nodes, `2.3.6-1.el10`.
- **Traefik Proxy**: MIT. Traefik Labs' own comparison page lists JWT, OpenID Connect and LDAP sign-in, distributed Let's Encrypt and a web application firewall in Traefik Hub only, the paid edition, and says to upgrade to it for them. That is a paid edition holding features back, so under STD-0006 rule 2 Traefik fails, as nginx does. The owner named Traefik in O2 = A; the register row says `fail`, and its exception is `pending`, waiting for the owner's call: keep Traefik, or move to the exit path. None of the held-back features is used here.
- **Exit path for Traefik**: Caddy (Apache-2.0), whose project says it has no paywalled features and sells only support and sponsorships; its Cloudflare DNS-01 module needs a custom build. The routes are one small file, so the move is a new `dynamic` file and one service.
- **Valkey**: the existing row, now the `valkey/valkey` image as well as the package.
- **Cloudflare**: the existing hosted row (DNS for certificate challenges).

## Out of scope

- Running the cutover, the rehearsal, or any apply on the VPS; the owner's typed go starts each (owner decision A1).
- Placing `CF_DNS_API_TOKEN` and `VPS_DOMAIN` on the VPS, creating the Cloudflare token, or adding DNS records: secrets and DNS steps for the owner.
- Changing the tailnet policy, including moving c1's egress grant to 443.
- Serving Paperclip through Traefik. Measured: Paperclip answers 403 to any origin but its `PAPERCLIP_PUBLIC_URL`, which stays `http://127.0.0.1:3100` until the domain is on the VPS. OpenClaw's control UI allows only its localhost origins for the same reason.
- Removing Podman or the Valkey package from the VPS; a later cleanup after the rollback window.

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/tests/test_vps_compose.sh`: every service has a digest-pinned image, a memory cap equal to its swap cap, a PID limit, `no-new-privileges` and `cap_drop: [ALL]`; only Traefik publishes off 127.0.0.1, and only on `${TAILNET_IPV4}:443`; no service mounts the Docker socket; only Traefik and OmniRoute join `egress`; the caps add up to 12,544 MiB.
- [ ] `.github/hosts-check/tests/test_vps_docker_user.sh`: the guard script builds the chain in the order above, keeps it on a second run, and does nothing when Docker is not running.
- [ ] `.github/hosts-check/tests/test_vps_backup.sh`: `vps-backup` writes the manifest, refuses a half-finished `BGSAVE`, fails a dump that `pg_restore --list` refuses, fails a restore whose row counts differ, and prints no value.
- [ ] `.github/hosts-check/tests/test_vps_apply.sh`: still passes in Podman mode, and in Docker mode reads state from containers, recreates a container whose secrets changed, writes the container-name addresses, and runs the new Hermes Agent and Traefik proofs.
- [ ] The foss check passes, with Traefik reported as a `pending` exception.

### Manual (what the owner checks)

- [ ] The rehearsal VM: two clean cutovers and one rollback, with every proof passing, `pg_restore` row counts equal, and a public-interface probe of 443, 3100, 5432, 6379, 18789 and 20128 refused.
- [ ] The VPS: a passed backup, then the cutover, then `vps-host status` with every proof passing, including Hermes Agent's and Traefik's.
- [ ] From a tailnet device, `https://omniroute.<domain>/api/health` answers 200 with a trusted certificate; from off the tailnet, 443 does not answer.

## Points to (read when)

- [D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md): read for the VPS's rules this change keeps.
- [D-0045](../decisions/0045-keep-the-public-zone-at-cloudflare-with-dns-01-for-certificates.md): read for the public zone at Cloudflare and DNS-01, which this change reuses for the VPS's certificate.
- [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md): read before any step on the VPS.
- [Secrets and the VPS](../reference/secrets-and-vps.md): read for where each secret lives.
- [STD-0003](../standards/0003-version-choice.md) and [STD-0006](../standards/0006-free-and-open-source-components.md): read before changing a pin or a component.
- Docker's packet filtering page, <https://docs.docker.com/engine/network/packet-filtering-firewalls/>, and Traefik's feature comparison, <https://doc.traefik.io/traefik/features/>: read for the guard and for Traefik's paid edition.

## Decision log

- 2026-12-01: rootful Docker in place of rootless Podman (O2 = A). Each container still runs as its app's own uid, so a break-out lands as that user, not root, except Hermes Agent's init and Traefik, which keep root inside their containers with the capabilities named above. `userns-remap` was weighed and left out: it changes the owner of every data folder and makes the rollback a copy, not a stop and start.
- 2026-12-01: Traefik's static configuration is its command-line flags only and its routes are a file. A mounted static file and flags are exclusive in Traefik, and the owner's other stack once lost a setting that way; and no Docker socket in Traefik means no root-equivalent socket in an internet-facing container.
- 2026-12-01: Traefik v3.7.19, not v2.11 as in the owner's other stack: v3 is the current major, and its allow-list key is `ipAllowList`.
- 2026-12-01: a local smoke run in Docker Desktop with stub secrets found three things the design now handles: Hermes Agent's init refuses `user:`, OpenClaw needs a cache folder its uid owns (a tmpfs), and containers on internal networks alone get no published port (`loop`). It also found that Hermes Agent v0.23.1 serves an API on 127.0.0.1:8642 inside its own container, which neither the host nor another container can reach.
