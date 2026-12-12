# Secrets and the VPS

Where the lab's secrets live, how they reach the apps, and how the apps on the VPS outside the home are laid out. Every value named here is a key name or a path, never the value (CLAUDE.md rule 4).

## Two stores: OpenBao and SOPS

OpenBao is what c1's apps read at run time. SOPS holds encrypted copies of what a rebuild needs before OpenBao is up, and a copy of every secret written into OpenBao (D-0038).

```mermaid
flowchart LR
  W[box's secrets-store wrapper] -->|1. write| S[SOPS file<br/>encrypted with age]
  W -->|2. write| B[OpenBao in c1<br/>namespace openbao]
  B -->|ExternalSecret| E[External Secrets]
  E --> K[Kubernetes Secret<br/>read by the app]
  S -.->|restore source after a rebuild| B
```

*In words:* a secret is written to its SOPS file first and to OpenBao second, in the same run of the agent box's `secrets-store` wrapper, and the run fails if either write fails. External Secrets turns OpenBao entries into the Kubernetes Secrets the apps read (D-0051).

| Item | How it is set | Source |
|---|---|---|
| OpenBao | Chart `openbao`, pinned by version and SHA-256, MPL-2.0, in namespace `openbao` on dev's cluster and on prod's. Integrated (Raft) storage on local-path volumes. | D-0038 rules 1 to 3 |
| Reaching it | By name on 443 like every c1 app. An optional admin address lets only the agent box reach it from outside the cluster. | D-0038 rules 3 and 14 to 17 |
| Unseal | Seal `static`: its key is in a file on the node that runs OpenBao, outside the folders c1's backup copies; a rebuild writes it back from its SOPS copy. | D-0038 rule 4 |
| Key names | `kv/<cluster>/<app>/<field>`, so moving an ExternalSecret changes only its store. | D-0038 rule 7 |
| Backups | An hourly Raft snapshot CronJob in c1, and an off-site copy sent by the agent box with restic to the D-0033 target. | D-0038 rule 8 |
| Fail loudly | A failed OpenBao read fails the run that asked for it; nothing falls back to a file. | D-0038 rule 9 |
| SOPS | SOPS with age encrypts the private bootstrap files: the private inventory, the `home.tfvars` files, the env files and the OpenTofu state. | D-0038 rule 10 |
| Drift check | A weekly `secrets-store compare` fails when OpenBao and SOPS differ, naming the key and never the value. | D-0038 rule 11, Confirmation 9 |
| Rebuild order | Seal key back, OpenBao installed, its newest snapshot restored, and only then does any ExternalSecret sync. | D-0038 rule 13 |

Setup and day-to-day use: [Set up the secrets store](../runbooks/set-up-the-secrets-store.md) and [Seed namespace secret-source on c1](../runbooks/seed-secret-source.md). OpenBao also signs the short-lived SSH certificates for the lab's Linux boxes (D-0064, [Sign in to the lab's Linux boxes with SSH certificates](../runbooks/sign-in-to-linux-boxes-with-ssh-certificates.md)).

## The VPS apps

A rented server outside the home runs OmniRoute, OpenClaw, Hermes Agent, and Paperclip in Docker Engine and Docker Compose (project `vps-apps`) behind a tailnet-only Caddy, with zero-trust narrow-port lab access off by default and no SSH or management reach into the lab (D-0046, [spec 0011](../specs/0011-vps-docker-compose-caddy.md), [spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md)). That Docker Compose layout is live on the VPS at `5206ec2d` (verified 2026-12-09: all seven containers `active` with `proof: pass`, including the authenticated Hermes web dashboard behind Caddy on `edge-hermes` -> `hermes-edge:9119`; see [The Docker runtime](#the-docker-runtime-live)). Rootless Podman (`vps_app_host_runtime: podman`) remains the rollback runtime via `vps-backup switch`. How the VPS sits on the tailnet is on [DNS and Tailscale](dns-and-tailscale.md#the-vps-on-the-tailnet-zero-trust-narrow-port-boundary).

| Item | How it is set | Source |
|---|---|---|
| One user per app | Each container runs as its own Linux user's uid and gid on a data folder that user owns (`hermes` starts via `s6-overlay` with five capabilities and drops to `HERMES_UID`/`HERMES_GID`, and `caddy` runs as `caddy` with no capability). Under a Podman rollback, each app runs as a rootless Quadlet unit under `hosts/vps-apps/<app>/`. | D-0046 rule 2 |
| Tailnet and loopback only | Nothing listens on `0.0.0.0` or the public address, and every apply checks it and verifies the `DOCKER-USER` drop guard. Caddy binds `<vps-tailnet-ip>:443` only (serving `omniroute.<zone>`, `openclaw.<zone>`, `hermes.<zone>`, and `paperclip.<zone>` to `100.64.0.0/10` only). OmniRoute's 20128, OpenClaw's 18789, and Paperclip's 3100 bind both `127.0.0.1` and `<vps-tailnet-ip>`. Valkey's 6379 and `paperclip-db`'s 5432 bind `127.0.0.1` only. Hermes Agent publishes no host port; its authenticated dashboard on container port 9119 is reached only through Caddy over internal network `edge-hermes`. | D-0046 rule 3, spec 0011, spec 0023 |
| Memory caps | Each container has a memory cap (`valkey` 0.5 GiB, `omniroute` 2.5 GiB, `openclaw` 3 GiB, `hermes` 4 GiB, `paperclip-db` 0.5 GiB, `paperclip` 1.5 GiB, `caddy` 256 MiB), staying inside the VPS's memory with room for the system. | D-0046 rules 1, 2, and 17 |
| Models | OmniRoute fronts the model providers for all the apps over dedicated internal networks (`llm-openclaw`, `llm-hermes`, `llm-paperclip`, alias `omniroute-llm`); no local model runs on the VPS. | D-0046 rules 1 and 6 |
| Secrets | Made on the VPS by its own `vps-apply secrets` wrapper, each in a mode 600 file (`~<app>/.config/vps-apps/secrets.env`) of its app user (including `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` for Hermes), after SSH logins are narrowed and never before. A provider key comes from OpenBao through a job on the agent box, because the VPS can't reach OpenBao. | D-0046 rule 4 |
| Images | Every pulled image is pinned by digest (STD-0003), and Caddy's image is built locally on the VPS from two digest-pinned stages. | D-0046 rule 18, spec 0011 |
| Backups | `vps-backup backup` (root only, invoked automatically before cutover or from the owner's root login) writes Paperclip's dump, Valkey's RDB, the data and secrets files as tar files, and a manifest of sizes and sha256 into a root-only folder on the VPS. Valkey runs with `appendonly no`, so its RDB is its whole store. | spec 0011, spec 0023 |

Setup: [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md), [Set up OpenClaw on the VPS](../runbooks/set-up-openclaw-on-the-vps.md) and [Set up Hermes Agent on the VPS](../runbooks/set-up-hermes-agent-on-the-vps.md).

### Before and after the Docker cutover (live)

```mermaid
flowchart LR
  subgraph PREV["Before (Podman rollback target): one Linux user per app, no proxy"]
    direction TB
    N1["user omniroute<br/>OmniRoute 127.0.0.1:20128"]
    N2["user openclaw<br/>OpenClaw 127.0.0.1:18789"]
    N3["user hermes<br/>Hermes Agent, no port"]
    N4["user paperclip<br/>Paperclip 127.0.0.1:3100<br/>paperclip-db 127.0.0.1:5432"]
    N5["Valkey, a host service<br/>127.0.0.1:6379"]
    N1 --> N5
  end
  ST["owner's SSH tunnel<br/>over the tailnet"] --> N4
  subgraph LIVE["Live (5206ec2d): Docker Engine and Compose, project vps-apps"]
    direction TB
    C["Caddy<br/>tailnet address :443"]
    O["omniroute<br/>tailnet address and 127.0.0.1 :20128"]
    W["openclaw<br/>tailnet address and 127.0.0.1 :18789"]
    H["hermes<br/>dashboard :9119, no host port"]
    P["paperclip<br/>tailnet address and 127.0.0.1 :3100"]
    V["valkey container<br/>internal network valkey"]
    D["paperclip-db<br/>internal network paperclip-db"]
    C -->|"edge-omniroute :20128"| O
    C -->|"edge-openclaw :18789"| W
    C -->|"edge-hermes :9119"| H
    C -->|"edge-paperclip :3100"| P
    O -->|"valkey"| V
    P -->|"paperclip-db"| D
    W -->|"llm-openclaw"| O
    H -->|"llm-hermes"| O
    P -->|"llm-paperclip"| O
  end
  TD["owner's tailnet devices"] -->|"443"| C
  X["c1 vps-egress<br/>D-0046 rule 16"] -->|"20128"| O
  X -->|"18789"| W
  X -->|"3100"| P
```

*In words:* before the cutover, each app ran in rootless Podman under its own Linux user with every port on 127.0.0.1 only, Valkey as a host service, and no reverse proxy, requiring an SSH tunnel over the tailnet to open Paperclip. That Podman layout stays available as the rollback path. Live on `5206ec2d` (verified 2026-12-09), all seven services (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip`, and `caddy`) run in one Docker Compose project (`hosts/vps-apps/compose.yaml`) and report `active` with `proof: pass`. Each pair of containers that talks shares its own internal network using internal-only aliases (`omniroute-llm`, `omniroute-edge`, `openclaw-edge`, `hermes-edge`, `paperclip-edge`, and `paperclip-db-internal`). Caddy listens on `<vps-tailnet-ip>:443` only, rejects non-tailnet clients with `403`, and proxies `omniroute.<zone>`, `openclaw.<zone>`, `hermes.<zone>` (authenticated web dashboard on `hermes-edge:9119`), and `paperclip.<zone>`. OmniRoute's 20128, OpenClaw's 18789, and Paperclip's 3100 are also published on `<vps-tailnet-ip>` alongside 127.0.0.1 for c1's `vps-egress` proxy (D-0046 rule 16) and local proofs. The cutover decision record is [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) (see also [the proxy comparison](vps-proxy-caddy-vs-traefik-draft.md)).

## Paperclip's loopback layout (Podman rollback)

Paperclip never runs an agent in its own container; its remote workers fetch work from it (D-0046 rule 14). Under the live Docker Compose runtime, Paperclip runs in project `vps-apps` alongside `paperclip-db` (see below). Under a Podman rollback (`vps_app_host_runtime: podman`), it returns to its loopback-only Quadlet layout (D-0046 rule 15):

```mermaid
flowchart LR
  subgraph U[Linux user paperclip, rootless Podman]
    P[paperclip.container<br/>127.0.0.1:3100]
    D[paperclip-db.container<br/>PostgreSQL, 127.0.0.1:5432]
  end
  P -->|loopback 5432| D
  P -->|loopback 20128| O[OmniRoute]
  T[Owner's SSH tunnel<br/>over the tailnet] --> P
```

- Its own Linux user `paperclip`, with rootless Podman, no password, no login shell, no sudo, no Podman socket in any container and no host networking.
- Two Quadlet units of that user, `hosts/vps-apps/paperclip/paperclip-db.container` and `hosts/vps-apps/paperclip/paperclip.container`, started in that order.
- Ports on the host's 127.0.0.1 only: Paperclip 3100, its database 5432. Paperclip's container forwards only its database's port and OmniRoute's port to the host's loopback, so the other apps' ports stay out of its reach.
- Data in two Podman named volumes of that user, `paperclip-db` and `paperclip-data`.
- Its secrets are made on the VPS in a mode 600 file of the `paperclip` user, never in git, never printed, and never leave the VPS (D-0046 rule 20).
- **Way off.** central-hub-app talks to Paperclip only through its own API contract, through one adapter, so Paperclip can be replaced without touching the callers (D-0046 rule 19).

## The Docker runtime (live)

With `vps_app_host_runtime: docker`, the role's default since [spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) and the live runtime on the VPS (verified at `5206ec2d` on 2026-12-09, all seven containers `active` with `proof: pass`), the apps run as one Docker Compose project, `vps-apps`, from `hosts/vps-apps/compose.yaml`, behind tailnet-only Caddy ([spec 0011](../specs/0011-vps-docker-compose-caddy.md)).

```mermaid
flowchart LR
  T[tailnet device<br/>100.64.0.0/10] -->|443| C[caddy]
  X[c1 vps-egress] -->|20128, 18789<br/>tailnet address| O
  X -->|3100<br/>tailnet address| P
  C -->|edge-omniroute :20128| O[omniroute]
  C -->|edge-openclaw :18789| W[openclaw]
  C -->|edge-hermes :9119| H[hermes]
  C -->|edge-paperclip :3100| P[paperclip]
  O -->|valkey| V[valkey]
  W -->|llm-openclaw| O
  H -->|llm-hermes| O
  P -->|llm-paperclip| O
  P -->|paperclip-db| D[paperclip-db]
  C -->|egress| I((internet))
  O -->|egress| I
  W -->|egress| I
  H -->|egress| I
  P -->|egress| I
```

*In words:* each pair of containers that talks shares one internal network of its own using internal-only aliases (`omniroute-llm`, `omniroute-edge`, `openclaw-edge`, `hermes-edge`, `paperclip-edge`, and `paperclip-db-internal`). `caddy`, `omniroute`, `openclaw`, `hermes`, and `paperclip` join `egress` (`vps-egress`, `enable_icc: false`, so no inter-container traffic crosses it), while `valkey` and `paperclip-db` stay on `vps-loop` with zero internet egress. Caddy answers only addresses in `100.64.0.0/10` and closes any other connection with `403`.

| Item | How it is set |
|---|---|
| Caddy's private values | `CF_DNS_API_TOKEN` (one zone, DNS edit) and `VPS_DOMAIN` in `/etc/vps-apps/caddy.env` on the VPS (root, mode 600), placed by the owner and later by OpenBao (`kv/vps/*`). Caddy reads the token at run time only, its admin API is off, and it stays off until that file exists. |
| Certificate and DNS | One wildcard certificate for `*.<zone>` by Cloudflare's DNS-01 challenge, so public certificate logs name no app (D-0045, spec 0011). Private app names (`omniroute.<zone>`, `openclaw.<zone>`, `hermes.<zone>`, `paperclip.<zone>`) resolve to `<vps-tailnet-ip>` via Tailscale Split DNS to OPNsense Unbound host overrides, with zero public Cloudflare A records. |
| Ports | `<vps-tailnet-ip>`: Caddy 443, OmniRoute 20128, OpenClaw 18789, Paperclip 3100 (spec 0023). Loopback (`127.0.0.1`): Valkey 6379, `paperclip-db` 5432, and 20128, 18789, and 3100 for local proofs. Hermes Agent publishes no host port; Caddy proxies `hermes.<zone>` to `hermes-edge:9119` over `edge-hermes`. None on `0.0.0.0`. |
| The guard | `vps-apps-docker-user.service` fills Docker's `DOCKER-USER` chain so no published port takes a new connection from the public interface; every Docker apply checks the chain ends in its drop. |
| App secrets | The mode 600 files `vps-apply secrets` writes (`~<app>/.config/vps-apps/secrets.env`), including `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD`, read by each container as its `env_file`. Valkey's password stays in `/etc/valkey/vps-secret.conf`, mounted read-only. |
| Cutover and rollback | `vps-backup switch`. The cutover's apply first runs `vps-backup backup` and stops before any change unless it passes; the switch then checks that backup is from the last six hours. In both directions the writers stop, a final backup is taken, and Valkey's RDB (sha256), PostgreSQL (row counts), and Paperclip's data are restored from it before any writer starts. |

Steps: [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md#the-docker-runtime).

## Sources

- In this repository: D-0033, D-0038, D-0045, D-0046, D-0051 and D-0064 in [decisions/](../decisions/README.md), the [VPS Docker Compose and Caddy spec](../specs/0011-vps-docker-compose-caddy.md), [STD-0003](../standards/0003-version-choice.md), [STD-0006](../standards/0006-free-and-open-source-components.md), the files under `hosts/vps-apps/`, and the runbooks linked above.
- Upstream: [OpenBao](https://openbao.org/docs/), [SOPS](https://getsops.io/docs/), [External Secrets Operator](https://external-secrets.io/latest/), [Podman Quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html), [Docker's packet filtering](https://docs.docker.com/engine/network/packet-filtering-firewalls/), [Caddy](https://caddyserver.com/docs/).
