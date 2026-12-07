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

A rented server outside the home runs OmniRoute, OpenClaw, Hermes Agent and Paperclip in rootless Podman, with no reach into the lab (D-0046). That is the live layout on 2026-12-01. A second runtime, Docker Engine and Docker Compose behind a tailnet-only Caddy, is the default on `main` since [spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) (role variable `vps_app_host_runtime`, `docker`, after the owner's go `GO-VPS` of 2026-12-07) and has not run on the VPS or a rehearsal VM yet: the VPS moves at its next apply, which first takes and verifies a full backup itself and changes nothing if that fails (see [The Docker runtime](#the-docker-runtime-the-default-not-yet-live)). How the VPS sits on the tailnet is on [DNS and Tailscale](dns-and-tailscale.md#the-vps-on-the-tailnet-one-way-only).

| Item | How it is set | Source |
|---|---|---|
| One user per app | Each app runs under its own Linux user, in that user's rootless Podman, as a Quadlet unit under `hosts/vps-apps/<app>/`. Under Docker each container runs as that user's uid and gid, on a data folder the user owns. | D-0046 rule 2 |
| Loopback only | Every app binds to the host's 127.0.0.1. Nothing new listens on the public address, and every apply checks it. The owner reaches a dashboard by an SSH tunnel over the tailnet. Under Docker, OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100 also bind the tailnet address, and Caddy's 443 binds that address only; none binds the public one. | D-0046 rule 3, the spec |
| Memory caps | Each app has a memory cap, and the caps together stay inside the VPS's memory with room for the system. | D-0046 rules 1 and 17 |
| Models | OmniRoute fronts the model providers for all the apps; no local model runs on the VPS. | D-0046 rules 1 and 6 |
| Secrets | Made on the VPS by its own `vps-apply` wrapper, each in a mode 600 file of its app user, after SSH logins are narrowed and never before. A provider key comes from OpenBao through a job on the agent box, because the VPS can't reach OpenBao. | D-0046 rule 4 |
| Images | Paperclip's image and its database's are release-pinned by digest (STD-0003). Under Docker every pulled image is pinned by digest, and Caddy's is built on the VPS from two digest-pinned stages. | D-0046 rule 18, the spec |
| Backups | `vps-backup backup` (root only, the owner's own login) writes Paperclip's dump, Valkey's RDB, the data and secrets files as tar files and a manifest of sizes and sha256 into a root-only folder on the VPS. Valkey runs with `appendonly no`, so its RDB is its whole store. | the spec |

Setup: [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md), [Set up OpenClaw on the VPS](../runbooks/set-up-openclaw-on-the-vps.md) and [Set up Hermes Agent on the VPS](../runbooks/set-up-hermes-agent-on-the-vps.md).

### The VPS now and after the cutover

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
    C["Caddy, tailnet address :443<br/>or Traefik, the owner's pick"]
    O["omniroute<br/>tailnet address and 127.0.0.1 :20128"]
    W["openclaw<br/>tailnet address and 127.0.0.1 :18789"]
    P["paperclip, 127.0.0.1:3100<br/>tailnet address with the draft override"]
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
  X["c1 vps-egress<br/>D-0046 rule 16, off"] -->|"20128"| O
  X -->|"18789"| W
  X -.->|"3100, once the override is live"| P
```

*In words:* now (D-0032's read-only check of 2026-12-06), each app runs in rootless Podman under its own Linux user: OmniRoute, OpenClaw, Hermes Agent (no port) and Paperclip with its PostgreSQL, every port on the host's 127.0.0.1 only, Paperclip on 127.0.0.1:3100. Valkey runs as a host service, not a container, and there is no proxy at all, so the owner opens Paperclip only by an SSH tunnel over the tailnet, and c1 has no way in. After the cutover (spec 0011, `hosts/vps-apps/compose.yaml`), the same apps run as one Docker Compose project, Valkey becomes a container, and each pair that talks shares one internal network of its own. A proxy listens on the VPS's tailnet address only, on 443: Caddy as built (`hosts/vps-apps/caddy/`), or Traefik if the owner picks it (D-0032, [the draft comparison](vps-proxy-caddy-vs-traefik-draft.md)). OmniRoute's 20128 and OpenClaw's 18789 are published on the tailnet address beside 127.0.0.1. Paperclip's 3100 stays on 127.0.0.1 until the draft override `hosts/vps-apps/compose.tailnet.draft.yaml` also publishes it on the tailnet address. c1's vps-egress proxy (D-0046 rule 16, off: `vpsEgressEnabled: false`) is the only lab device the tailnet policy lets reach those ports, one way. The order of the steps to get there is in [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) (proposed).

## Paperclip's loopback layout

Paperclip never runs an agent in its own container; its remote workers fetch work from it (D-0046 rule 14). Under Podman, the live runtime, it runs as the others do, with its own database beside it (D-0046 rule 15):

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

## The Docker runtime (the default, not yet live)

With `vps_app_host_runtime: docker` the same apps run as one Docker Compose project, `vps-apps`, from `hosts/vps-apps/compose.yaml`, behind Caddy ([the spec](../specs/0011-vps-docker-compose-caddy.md)). It is the role's default since spec 0023; nothing here has run on the VPS yet.

```mermaid
flowchart LR
  T[tailnet device<br/>100.64.0.0/10] -->|443| C[caddy]
  X[c1 vps-egress] -->|20128, 18789<br/>tailnet address| O
  X -->|3100<br/>tailnet address| P
  C -->|edge-omniroute| O[omniroute]
  C -->|edge-openclaw| W[openclaw]
  C -->|edge-paperclip| P[paperclip]
  O -->|valkey| V[valkey]
  W -->|llm-openclaw| O
  H[hermes] -->|llm-hermes| O
  P -->|llm-paperclip| O
  P -->|paperclip-db| D[paperclip-db]
  O -->|egress| I((internet))
  C -->|egress| I
```

*In words:* each pair of containers that talks shares one internal network of its own, and only Caddy and OmniRoute reach the internet. Caddy answers only addresses in the tailnet's range and closes any other connection with a 403.

| Item | How it is set |
|---|---|
| Caddy's private values | `CF_DNS_API_TOKEN` (one zone, DNS edit) and `VPS_DOMAIN` in `/etc/vps-apps/caddy.env` on the VPS (root, mode 600), placed by the owner and later by OpenBao (`kv/vps/*`). Caddy reads the token at run time only, its admin API is off, and it stays off until that file exists. |
| Certificate | One wildcard certificate for `*.<domain>` by Cloudflare's DNS-01 challenge, so the public certificate logs name no app (D-0045, the spec). |
| Ports | Tailnet address: Caddy 443, OmniRoute 20128, OpenClaw 18789, Paperclip 3100 (spec 0023). Loopback: Valkey 6379, `paperclip-db` 5432, and 20128, 18789 and 3100 for the proofs. None on `0.0.0.0`. |
| The guard | `vps-apps-docker-user.service` fills Docker's `DOCKER-USER` chain so no published port takes a new connection from the public interface; every Docker apply checks the chain ends in its drop. |
| App secrets | The same mode 600 files `vps-apply secrets` writes, read by each container as its `env_file`. Valkey's password stays in `/etc/valkey/vps-secret.conf`, mounted read-only. |
| Cutover and rollback | `vps-backup switch`. The cutover's apply first runs `vps-backup backup` and stops before any change unless it passes; the switch then checks that backup is from the last six hours. In both directions the writers stop, a final backup is taken, and Valkey's RDB (sha256), PostgreSQL (row counts) and Paperclip's data are restored from it before any writer starts. |

Steps: [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md#the-docker-runtime).

## Sources

- In this repository: D-0033, D-0038, D-0045, D-0046, D-0051 and D-0064 in [decisions/](../decisions/README.md), the [VPS Docker Compose and Caddy spec](../specs/0011-vps-docker-compose-caddy.md), [STD-0003](../standards/0003-version-choice.md), [STD-0006](../standards/0006-free-and-open-source-components.md), the files under `hosts/vps-apps/`, and the runbooks linked above.
- Upstream: [OpenBao](https://openbao.org/docs/), [SOPS](https://getsops.io/docs/), [External Secrets Operator](https://external-secrets.io/latest/), [Podman Quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html), [Docker's packet filtering](https://docs.docker.com/engine/network/packet-filtering-firewalls/), [Caddy](https://caddyserver.com/docs/).
