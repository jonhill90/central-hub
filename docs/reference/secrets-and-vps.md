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

A rented server outside the home runs OmniRoute, OpenClaw, Hermes Agent and Paperclip in rootless Podman, with no reach into the lab (D-0046). How it sits on the tailnet is on [DNS and Tailscale](dns-and-tailscale.md#the-vps-on-the-tailnet-one-way-only).

| Item | How it is set | Source |
|---|---|---|
| One user per app | Each app runs under its own Linux user, in that user's rootless Podman, as a Quadlet unit under `hosts/vps-apps/<app>/`. | D-0046 rule 2 |
| Loopback only | Every app binds to the host's 127.0.0.1. Nothing new listens on the public address, and every apply checks it. The owner reaches a dashboard by an SSH tunnel over the tailnet. | D-0046 rule 3 |
| Memory caps | Each app has a memory cap, and the caps together stay inside the VPS's memory with room for the system. | D-0046 rules 1 and 17 |
| Models | OmniRoute fronts the model providers for all the apps; no local model runs on the VPS. | D-0046 rules 1 and 6 |
| Secrets | Made on the VPS by its own `vps-apply` wrapper, each in a mode 600 file of its app user, after SSH logins are narrowed and never before. A provider key comes from OpenBao through a job on the agent box, because the VPS can't reach OpenBao. | D-0046 rule 4 |
| Images | Paperclip's image and its database's are release-pinned by digest (STD-0003). | D-0046 rule 18 |

Setup: [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md), [Set up OpenClaw on the VPS](../runbooks/set-up-openclaw-on-the-vps.md) and [Set up Hermes Agent on the VPS](../runbooks/set-up-hermes-agent-on-the-vps.md).

## Paperclip's loopback layout

Paperclip only hands work to remote workers; it never runs an agent in its own container (D-0046 rule 14). It runs as the others do, with its own database beside it (D-0046 rule 15):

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

## Sources

- In this repository: D-0033, D-0038, D-0046, D-0051 and D-0064 in [decisions/](../decisions/README.md), [STD-0003](../standards/0003-version-choice.md), [STD-0006](../standards/0006-free-and-open-source-components.md), the files under `hosts/vps-apps/`, and the runbooks linked above.
- Upstream: [OpenBao](https://openbao.org/docs/), [SOPS](https://getsops.io/docs/), [External Secrets Operator](https://external-secrets.io/latest/), [Podman Quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html).
