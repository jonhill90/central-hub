# Live switches and costs on c1

Which switches turn loop-engine's live parts on, what each one needs first, who may flip it, and what on c1 can cost money. Every value here is read from a values file on `main`; a switch changes only when a pull request merges and Argo CD syncs (CLAUDE.md rule 7). Steps for each switch are in [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md).

> **Who flips it.** An *agent PR* is an ordinary pull request that needs no approval from the owner (AGENTS.md rule 1). *The owner's typed go* is needed for a secret or credential, a delete in prod, a firewall, tailnet or DNS apply, and money. Many switches are an agent PR that may merge only after the owner's own secrets step.

## The switches

loop-engine's switches are in `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` unless the row names another file. A value that Ansible sets from the private inventory is marked as such: the file holds the default, and the live value comes from the inventory.

| Switch | File | Value on `main` | What it turns on | What must be true first | Who flips it |
|---|---|---|---|---|---|
| `loopEngineEnabled` | `hosts/kubernetes/home/c1/root/values.yaml` | `true` | The loop-engine Application and its namespace in AppProject `c1` | Key `c1/loop-engine` holds `api-token` | Agent PR, after the owner's store write |
| `confirmed` | loop-engine's `values.yaml` | `true` | The Deployment, Service, NetworkPolicy, Certificate and both ExternalSecrets | `loopEngineEnabled`; `apps/facts-db` lists loop-engine in its `clients` | Agent PR |
| `maxConcurrentRuns` | loop-engine's `values.yaml` | `8` (the owner's go, spec 0020) | How many runs at once, `POST /runs` and the scheduler's together (1 to 64) | `confirmed` | Agent PR |
| `liveWorkbench.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, 2026-12-06) | `serve --allow-live-workbench`: a run may call a model for real, and `/healthz` says `live_enabled` true | At least one key or worker source: `providerSecrets.enabled`, `secretVault.backend: k8s-secret` or `workerToken.enabled`; the chart refuses all three off | Agent PR; the owner's go was given because a live run on a paid key spends money |
| `secretVault.backend` | loop-engine's `values.yaml` | `k8s-secret` (the owner's go, 2026-12-06) | The write-only vault: keys saved in `/connect` go into Secret `workbench-secrets`, with a Role on that one Secret and egress to the API server | The root's `ignoreDifferences` on `workbench-secrets` `/data` | Agent PR; each key saved in `/connect` is the owner's own |
| `secretVault.backend: openbao` | loop-engine's `values.yaml` | not chosen | The vault in OpenBao's KV v2 under `c1/workbench` (D-0010) | `openbaoInCluster`; the owner's policy, login role and CA ConfigMap; `apps/openbao-store` lists loop-engine in its `clients` | The owner's secrets steps, then an agent PR |
| `providerSecrets.enabled` | loop-engine's `values.yaml` | `false`, `entries: []` | ExternalSecret `loop-engine-providers`, provider keys from OpenBao mounted read-only | The owner's provider keys in the store; at least one entry | The owner's typed go for the keys, then an agent PR |
| `workerToken.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, 2026-12-08) | ExternalSecret `loop-engine-worker-token` (property `worker-token` of `c1/loop-engine`, D-0038) and `serve --worker-token-env`: the harness queue answers a pull worker (D-0009) | The owner's `worker-token` in `c1/loop-engine` in OpenBao, never the API token's value | The owner's typed go for the store write, then an agent PR |
| `workerRoute.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, 2026-12-08) | HTTPRoute `loop-engine-worker` on the Gateway, `POST /workbench/harness/...` and `GET /healthz` only, and CiliumNetworkPolicy `loop-engine-gateway-ingress` to 8090 | `workerToken.enabled`; the chart refuses it without | Agent PR (no DNS or certificate change) |
| `liveBoxes.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, 2026-12-06), image pinned by digest | `serve --allow-live-boxes`: namespace `hub-agents`, Pod Security restricted, with a Role there for Jobs and NetworkPolicies (D-0014) | `hub-agents` in the root's `c1Project.extraNamespaces`; `liveBoxes.image` pinned by digest | Agent PR to turn on; turning off deletes a namespace in prod, so the owner's typed go |
| `liveBoxes.boxTokens` | loop-engine's `values.yaml` | `true` (the owner's go, spec 0020) | `LOOP_ENGINE_BOX_TOKENS=1`: each live box gets its own short-lived token in Secret `<job>-token` in `hub-agents`, mounted read-only, deleted on stop; the box Role gets `create` and `delete` on Secrets only | `liveBoxes.enabled`; the chart refuses it without. The key is derived from `api-token`, so no new secret | Agent PR, with the owner's go: it lets loop-engine write Secrets in `hub-agents` (D-0014 rule 2) |
| `liveBoxes.tty` | loop-engine's `values.yaml` | `k8s` (the owner's go, spec 0020) | `LOOP_ENGINE_BOX_TTY=k8s`: the box terminal, through the box pod's `pods/exec`, which the Role already grants. No `pods/portforward`, so the watch relay answers unreachable | `liveBoxes.enabled`; `off` or `k8s` only, the app's `local` is refused | Agent PR |
| `paperclip.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, spec 0020) | `LOOP_ENGINE_PAPERCLIP_ENABLED=1`: the `paperclip` connector's actions answer instead of `paperclip_disabled` | `confirmed`; a call to the VPS also needs loop-engine's `vpsEgress.enabled`, which the root turns on with the proxy | Agent PR |
| `paperclip.companyId` | loop-engine's `values.yaml` | `""` in the file; optional per-cluster override (#1239) | Sets `LOOP_ENGINE_PAPERCLIP_COMPANY_ID` when non-empty so Paperclip calls target a default company without per-call repetition | `paperclip.enabled` | Agent PR or private inventory override |
| `localLlm.enabled` | loop-engine's `values.yaml` | `false` in the file; root `localLlmEnabled` is `true` while `localLlmCidr` defaults to `""` (set by Ansible from `k8s_gitops_source_local_llm_cidr`) | Wires loop-engine to a local GPU inference host for hybrid dense embeddings (`:8080/v1`) and System-1 pre-triage (`system1Port: 8082`, `system1PolicyMode: advisory`), with a scoped egress NetworkPolicy | `confirmed`; local GPU host reachable on the configured `/32` CIDR; `local-llm-api-key` in OpenBao | Agent PR, after the owner's inventory and secret step |
| `ragSync.enabled` | loop-engine's `values.yaml` | `true` (`45 */6 * * *`), switched off on dev when `hubFeed` is `false` | CronJob `loop-engine-rag-sync` that sparse-clones docs and the notebook (using `c1/hub-feed`'s read-only `notebook-token` in its `clone-corpus` init container only) and syncs the corpus to loop-engine's API using loop-engine's own `api-token` Secret | `confirmed`; `c1/hub-feed` `notebook-token` and `c1/loop-engine` `api-token` present | Agent PR |
| `hermesAgentEnabled` | `hosts/kubernetes/home/c1/root/values.yaml` | `true` (D-0075, SPEC-0025) | The `hermes-agent` pilot Application, single-writer SQLite PVC, and nightly SQLite backup CronJob (`prune: false`) | `c1/hermes-agent` provider key in OpenBao | Agent PR, after the owner's store write |
| `vpsEgress.enabled` | loop-engine's `values.yaml` | `false` in the file; the root passes `true` with `vpsEgressEnabled` on and `vpsEgressHost` set (its `switchAllParameters`), so on c1 | `LOOP_ENGINE_VPS_EGRESS_PROXY` and `LOOP_ENGINE_VPS_EGRESS_HOSTS`, and egress to the vps-egress pods on 1056: Paperclip calls go through the proxy | `vpsEgressEnabled` with the proxy running; `vpsEgressHost` set, passed as `vpsEgress.host` (a name, never an IP); vps-egress's `allowedClients` lists loop-engine (it does) | Agent PR, through the root's two values |
| `scheduler.enabled` | loop-engine's `values.yaml` | `true` (the owner's go, 2026-12-06), `tickSeconds: 30` | `serve --enable-scheduler`: each enabled trigger starts its run every interval | `confirmed`; a trigger's run is live only with `liveWorkbench` on and `"dry_run": false` in its payload | Agent PR |
| `starterSeed.enabled` | loop-engine's `values.yaml` | `true` (spec 0024) | Init container `starter-seed`: `seed-starter` writes the starter agents (drafts), providers (off, keyless), trigger (off, dry), templates, source and `/work` tasks once; later starts write nothing. A starter row an admin deletes comes back at the next start | `confirmed`; facts-db's loop schema and its grants | Agent PR |
| `loopApp.enabled` | `hosts/kubernetes/home/c1/apps/facts-db/values.yaml` | `false` | Role `loop_app` with facts_loader's rights on schema `loop` only | `loopSchema.enabled` (`true`); the owner's `loop-app-password` in `c1/facts-db` | The owner's typed go for the password, then an agent PR |
| `factsDb.user` | loop-engine's `values.yaml` | `facts_loader` | loop-engine connects as `loop_app` once set to it | `loopApp.enabled` | Agent PR |
| `loopControl.enabled`, `loopControl.confirmed` | `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml` | `true`, `true` | hub-mcp's four admin-only loop tools, with loop-engine's API token mounted read-only | `hubMcpEnabled`; `api-token` in `c1/loop-engine`; loop-engine `confirmed` and listing hub-mcp in its `clients` | Agent PR |
| `loopControl.enabled`, `loopControl.confirmed` | `hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml` | `true`, `true` | The web app's four admin-only loop routes under `/runs` | The same token; loop-engine's `clients` lists central-hub-app | Agent PR |
| `openbaoInCluster` | `hosts/kubernetes/home/c1/root/values.yaml` | `false` in the file; set by Ansible from the private inventory | OpenBao inside the cluster and its store `openbao` (D-0038) | Seal key and node, from the private inventory | Ansible, run as its runbook says |
| `openbaoRoute` | `hosts/kubernetes/home/c1/root/values.yaml` | `false` in the file; set by Ansible | The store's web UI and API names on the Gateway; the vault in OpenBao does not use it | `openbaoInCluster` | Ansible |
| `vpsEgressEnabled` | `hosts/kubernetes/home/c1/root/values.yaml` | `true` (2026-12-08) | The vps-egress Application and namespace (D-0046 rule 16), and with `vpsEgressHost` set, `vpsEgress.enabled` for loop-engine and central-hub-app | The tailnet policy's `vps_egress_enabled` applied; `c1/vps-egress-authkey` in OpenBao | Agent PR, after the owner's tailnet apply and key |
| `vpsEgressHost` | `hosts/kubernetes/home/c1/root/values.yaml` | `""`; set by Ansible (`k8s_gitops_source_vps_egress_host`) | The VPS's tailnet name (its MagicDNS name, never a `100.x` address): vps-egress's `vpsTailnetHost`, and `vpsEgress.host` for loop-engine and central-hub-app; empty (dev) passes none, switches on neither client, and vps-egress renders its namespace only | The VPS's Paperclip allows that name (`vps-apply host` reads it from `tailscale status --self --json`) | Ansible, from the private inventory |
| `authKey.confirmed` | `hosts/kubernetes/home/c1/apps/vps-egress/values.yaml` | `true` (2026-12-08) | The proxy's ExternalSecret and Deployment: a tailscaled HTTP proxy on port 1056 | The auth key read from the box as present in `c1/vps-egress-authkey` | Agent PR |
| `vpsEgress.enabled` | `hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml` | `false` in the file; the root passes `true` with `vpsEgressEnabled` on and `vpsEgressHost` set, so on c1 | The web app's egress to the proxy on 1056, toward Paperclip 3100, OmniRoute 20128 and OpenClaw 18789, and `LOOP_ENGINE_VPS_EGRESS_PROXY` and `LOOP_ENGINE_VPS_EGRESS_HOSTS`, so `/connect` saves a Paperclip connector at `http://<tailnet name>:3100` | `vpsEgressEnabled` with the proxy running; `vpsEgressHost` set, passed as `vpsEgress.host` | Agent PR, through the root's two values |
| `vps_egress_enabled` | `hosts/terraform/home/tailnet-policy/variables.tf` | default `false`; applied `true` (2026-12-08), the value in the private tfvars | `tag:c1-vps-egress`'s one grant to `tag:vps` on 3100, 20128 and 18789, and its tests | Nothing; the VPS must also listen on its tailnet address for the call to land | The owner's typed go (a tailnet apply) |

`token` (key `c1/loop-engine`, property `api-token`) is not a switch but feeds three rows: loop-engine's own check, hub-mcp's `loopControl` and the web app's `loopControl` all read the same property.

## How the switches depend on each other

```mermaid
flowchart LR
  LE["loopEngineEnabled + confirmed<br/>ON"] --> TOK["api-token in c1/loop-engine<br/>present"]
  TOK --> HM["hub-mcp loopControl<br/>ON"]
  TOK --> CHA["central-hub-app loopControl<br/>ON"]
  PS["providerSecrets<br/>OFF"] --> LW["liveWorkbench<br/>ON"]
  SV["secretVault k8s-secret<br/>ON"] --> LW
  WT["workerToken<br/>ON"] --> LW
  WT --> WR["workerRoute<br/>ON"]
  WR --> ACPX["acpx harness worker<br/>on the agent box: waits for its apply"]
  SCH["scheduler<br/>ON"] -->|"dry_run false"| LW
  LW --> RUNS["live runs<br/>maxConcurrentRuns 8"]
  OIC["openbaoInCluster<br/>OFF in the file"] -.->|"only for backend openbao"| SV
  LB["liveBoxes<br/>ON"] --> HA["namespace hub-agents<br/>D-0014"]
  HA -->|"hub-agent-box pods on 8090"| LE
  LB --> BT["liveBoxes.boxTokens<br/>ON"]
  LB --> TTY["liveBoxes.tty k8s<br/>ON"]
  PC["paperclip<br/>ON"] -->|"through the proxy"| LVE["loop-engine vpsEgress<br/>ON from the root"]
  TP["tailnet policy vps_egress_enabled<br/>applied ON"] --> VE["vpsEgressEnabled<br/>ON"]
  AK["c1/vps-egress-authkey<br/>+ authKey.confirmed ON"] --> VE
  HOST["vpsEgressHost<br/>set by Ansible on c1, empty on dev"] --> VE
  HOST -->|"vpsEgress.host"| LVE
  HOST -->|"vpsEgress.host"| CV
  VE --> CV["central-hub-app vpsEgress<br/>ON from the root"]
  VE --> LVE
  CV --> VPS["Paperclip, OmniRoute, OpenClaw<br/>on the VPS tailnet name"]
  LVE --> VPS
  L16["D-0046 rule 16 tailnet listener<br/>Docker Compose, not rootless Podman"] --> VPS
```

*In words:* `loopEngineEnabled` and the chart's `confirmed` (both on) make loop-engine, and its `api-token` feeds the loop controls of hub-mcp and central-hub-app (both on). Live workbench runs (on) need at least one key or worker source: provider keys from OpenBao (off), the vault in a Kubernetes Secret (on) or the worker token (on). The worker token is also what the worker's route needs (on), and the route is what the acpx harness worker on the agent box calls; that worker waits for its own apply from the controller. The scheduler (on) starts runs that are live only when the trigger's payload says `"dry_run": false` and live runs are on; every run counts against `maxConcurrentRuns` (8). The vault in OpenBao would need `openbaoInCluster` first. Live boxes (on) make namespace `hub-agents` (D-0014), and loop-engine's NetworkPolicy admits that namespace's `hub-agent-box` pods on 8090. Over the boxes, box tokens (on) give each box its own token in a Secret there, and the terminal (`tty` `k8s`, on) execs into a box's pod. The Paperclip adapter (on) calls the VPS through loop-engine's own `vpsEgress` (on), which is listed in the proxy's `allowedClients`. The tailnet policy's `vps_egress_enabled` (applied), the proxy's auth key and its `authKey.confirmed` (on), and the VPS's tailnet name in `vpsEgressHost` (set by Ansible on c1) all come before `vpsEgressEnabled` (on). With that name set, the root also turns on loop-engine's and central-hub-app's `vpsEgress`; on a cluster without it (dev), the proxy renders only its namespace and both clients stay off. The call lands where the VPS listens on its tailnet address (D-0046 rule 16), which its Docker Compose project does (spec 0023) and rootless Podman never did (D-0032).

## What can cost money

Each fact names the file it comes from.

| Item | Costs money? | Source |
|---|---|---|
| c1 itself | No: it runs on the Proxmox host at home, so nothing beyond the home's electricity. No switch that is on spends money by itself. | [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md#the-switches-in-plain-words-and-what-can-cost-money) |
| A live run on a metered API key | Yes, per call: a run that isn't dry, on a key billed per call saved in `/connect` (the vault) or in OpenBao (`providerSecrets`). An agent's `daily_cost_usd_limit` is optional; with none set there is no cap. | [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md#the-switches-in-plain-words-and-what-can-cost-money) |
| A scheduled run | Only when its payload says `"dry_run": false`, live runs are on and its model is on a metered key; otherwise it is dry and free. | `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`scheduler`) |
| A subscription harness through acpx | Nothing beyond the plan's own flat fee. `workerToken` and `workerRoute` are both on in c1's values; the agent box's worker still waits for its apply (D-0009). | [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md#the-switches-in-plain-words-and-what-can-cost-money) |
| The starter seed | No: its providers are off with no key, its agents are drafts and its trigger is off and dry. | `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`starterSeed`) |
| Live agent boxes and the vault | No: Jobs and a Secret on c1's own nodes. | `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` |
| Off-box backups | Today's target is the Proxmox host's backup disk, at home. Azure Blob is parked since 2026-11-18; D-0033 (proposed) makes its storage account the only billable Azure resource and models 50 GB on Hot at about $0.92 a month. | [back-up-c1-off-box.md](../runbooks/back-up-c1-off-box.md#before-you-start), D-0033 |
| Azure Key Vault for the firewall's backup key | Yes, a billable resource the owner said yes to on 2026-11-14. | [copy-opnsense-backup-off-box.md](../runbooks/copy-opnsense-backup-off-box.md) |
| The heartbeat at Healthchecks.io | No: its runbook uses the free plan Hobbyist, 20 checks, no card (D-0053, proposed). | [know-when-c1-is-down.md](../runbooks/know-when-c1-is-down.md) |
| The public zone at Cloudflare | No: its free plan, with no paid feature in use. | [DNS and Tailscale](dns-and-tailscale.md#the-public-zone-at-cloudflare), D-0045 |
| Tailscale | No: its free plan, as a stopgap (D-0043, proposed). | [DNS and Tailscale](dns-and-tailscale.md) |
| The VPS | Yes: it is a rented server with its own bill, outside c1. This repository holds no figure for it. | [Secrets and the VPS](secrets-and-vps.md#the-vps-apps), D-0046 |
| A cloud apply | Yes, billed by that cloud; nothing on c1 makes one on its own, and any new paid resource is the owner's typed go. Live GCP OpenTofu stacks (`hosts/terraform/gcp/`: `foundation`, `gke-autopilot` at zero steady-state replicas, `billing-guard` GCF v2 subscriber with `dry_run=true` default — logging alerts without detaching billing — plus BigQuery `billing_export`, non-inference `agent-platform` Cloud Audit Logs sink per D-0076, and `workload-placement`) add spend visibility and dry-run kill-switch automation, while opt-in `OPS-02` budget kill-switch watchers (`agent_box` / `vps_app_host`, #1227, #1229) provide local spend guardrails. | [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md#the-switches-in-plain-words-and-what-can-cost-money), [set-up-gcp-gcaf-foundation.md](../runbooks/set-up-gcp-gcaf-foundation.md), AGENTS.md rule 1 |

## Sources

- Values files: `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml`, `hosts/kubernetes/home/c1/root/values.yaml`, `hosts/kubernetes/home/c1/apps/vps-egress/values.yaml`, `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml`, `hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml`, `hosts/kubernetes/home/c1/apps/facts-db/values.yaml` and `hosts/terraform/home/tailnet-policy/variables.tf`.
- Runbooks: [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md), [Back up c1 off the box](../runbooks/back-up-c1-off-box.md), [Know when c1 is down](../runbooks/know-when-c1-is-down.md).
- Records: [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md), [D-0010](../decisions/0010-keep-keys-saved-in-connect-in-a-write-only-vault-backed-by-a-kubernetes-secret-until-openbao-takes-it.md), [D-0014](../decisions/0014-run-live-agent-boxes-in-their-own-restricted-hub-agents-namespace.md), [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md), [D-0033](../decisions/0033-keep-c1-off-box-backups-in-azure-blob-with-restic.md), [D-0038](../decisions/0038-run-openbao-as-the-labs-secrets-store.md), [D-0043](../decisions/0043-keep-tailscale-as-a-swappable-stopgap-for-reaching-the-lab.md), [D-0045](../decisions/0045-keep-the-public-zone-at-cloudflare-with-dns-01-for-certificates.md) and [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md).
