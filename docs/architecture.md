# Architecture

How the parts fit today. This file is living: it changes with each PR that changes how the parts fit (D-0012). It holds no "why" (see `docs/decisions/`) and no steps (see `docs/runbooks/`). Deeper drawings and how each part works are in [`docs/reference/`](reference/README.md), starting with [Lab overview](reference/lab-overview.md).

Status: the live system as of 2026-12-29. It describes the code in `hosts/`: a home lab on one Proxmox host with cluster c1 (including the portable `hermes-agent` pilot/restore target and scoped `hermes-c1-ops` write lane), an optional local GPU inference host behind tailnet-only HTTPS, an agent box with opt-in remote coding-agent control planes (`T3 Code`, `Rex`, `Orca` behind opt-in tailnet-only Caddy HTTPS per proposed STD-0007, plus Unix-socket-only `Herdr`), a rented VPS outside the home running Docker Compose behind tailnet-only Caddy under a zero-trust narrow-port boundary, and live GCP OpenTofu stacks (`gke-autopilot`, `billing-guard`, and non-inference `agent-platform` audit sink).

```text
 owner's devices ── tailnet ──▶ remote-access container: subnet router into the lab
                                                                             │
 ┌──────────────────────── Proxmox host (one node, home) ────────────────────▼───────┐
 │  SDN zone "lab", VNets per VLAN (STD-0002): 10 prod · 20 qa/stage · 30 dev · 50 mgmt │
 │                                                                                    │
 │  firewall VM (OPNsense): routes and filters between VLANs, lab DNS (Unbound)       │
 │  remote-access container: tailnet subnet router                                    │
 │  agent box (dev VLAN): one fixed wrapper per job applies this repository's code    │
 │       │   OPS-01..05: DR watchdog/drill · budget watcher · quarantine · GH App     │
 │       │   OpenTofu ──▶ Proxmox API     Ansible ──▶ host, firewall, c1, VPS         │
 │       ▼                                                                            │
 │  c1 node VMs, VLAN 10: one control plane + one worker                              │
 │     └─ Kubernetes (kubeadm), Cilium (CNI, LB IPAM, Gateway API)                     │
 │        Argo CD ── reads main, read-only ──▶ hosts/kubernetes/home/c1/              │
 │        Keycloak · OpenBao · Vaultwarden · External Secrets · cert-manager          │
 │        Prometheus · Loki · Grafana · Alloy · ntfy · Jellyfin · Mealie · HA         │
 │        vps-egress (live, one-way to VPS granted ports)                             │
 │        Central Hub: central-hub-app · hub-mcp · loop-engine · facts-db             │
 └──────────────────────────────┬────────────────────────────────────▲────────────────┘
                                │ c1 vps-egress → VPS                │ opt-in /32 tcp:443
                                │ (ports 3100, 20128, 18789)         │ (c1 Gateway & local GPU
                                ▼                                    │  HTTPS; zero SSH/mgmt)
 ┌──────────── VPS (rented, outside the home; tailnet-only Caddy) ───┴──┐
 │  Docker Compose (vps-apps, 12 services, 13,312 MiB total caps):      │
 │  caddy · valkey · omniroute · manifest-db · manifest-gateway         │
 │  openclaw · hermes · hermes-qdrant · hermes-memory-facade (opt-in) · │
 │  paperclip-db · paperclip · matrix (Tuwunel)                         │
 │  localhost ops & guards (OPS-02/03/04/06): Paperclip bridge ·        │
 │  capability-prober · context sync (Podman stays as rollback runtime) │
 └──────────────────────────────────────────────────────────────────────┘
```

![The Central Hub shared runtime on c1: front ends that hold no state reach central-hub-app and hub-mcp through the Cilium Gateway, sign in at Keycloak, and both call loop-engine; all three keep their data in facts-db, and Argo CD and OpenBao feed them](reference/images/central-hub-runtime.svg)

*The Central Hub shared runtime on c1. The front ends hold no state; `central-hub-app` (including `/systems?view=capabilities` and `/signals` Execution Graph UI), `hub-mcp` (39 default MCP tools plus opt-in Spec 0082 synergy and read-only `code_graph_query`/`code_graph_neighbors` and `memory_search`/`memory_stats` tools, read-only `connector_list`/`connector_catalog`/`connector_read`, with verified OIDC actor attribution), and `loop-engine` (19 loop definitions, live runs, Paperclip with optional `paperclip.companyId`, and opt-in `localLlm` embeddings/System-1) run from pinned commit `25965c40` of `jonhill90/central-hub-app` and keep their data in `facts-db` ([run the app](runbooks/run-the-central-hub-app-on-c1.md), [spec 0013](specs/0013-c1-facts-graph-postgres-and-delivery.md)).*

## Parts

| Part | Made by | Code | Replaceable by |
|---|---|---|---|
| Terraform account, role, token and pools | a script run once on the Proxmox host | `hosts/terraform/home/bootstrap/` | the same steps by hand (`docs/runbooks/set-up-proxmox-host.md`) |
| Lab network (SDN zone, VNets) | OpenTofu, bpg/proxmox | `hosts/terraform/home/network/` | any provider that manages Proxmox SDN; VLANs stay in one data file |
| Firewall VM (OPNsense) | OpenTofu (VM), Ansible oxlorg.opnsense (config, including opt-in `/32` `tcp:443` `opnsense_lab_local_llm` rule and agent-box short DNS aliases per STD-0007) | `hosts/terraform/home/firewall/`, `hosts/ansible/roles/` | another router appliance; addresses stay per STD-0002 |
| Remote-access container | OpenTofu | `hosts/terraform/home/remote-access/` | any subnet router |
| Agent box | OpenTofu (VM), Ansible role `agent_box` (fixed wrappers including `hermes-c1-ops`, `OPS-01` off-site DR watchdog/restore drill, `OPS-02` budget kill-switch watcher, `OPS-03` supply-chain quarantine gate, `OPS-05` GitHub App token CLI, OpenRouter scoped-key rotation, opt-in user-level remote harnesses `T3 Code`/`Rex`/`Orca` behind opt-in tailnet-only Caddy HTTPS with `nftables` loopback guard per proposed STD-0007, and Unix-socket-only `Herdr`) | `hosts/terraform/home/jumpbox/`, `hosts/ansible/roles/agent_box/` | another VM that runs the same wrappers |
| c1 node VMs | OpenTofu | `hosts/terraform/home/k8s/` | bare-metal nodes later |
| c1 cluster | kubeadm, by the Ansible roles and the rebuild script | `hosts/ansible/roles/`, `docs/runbooks/build-kubeadm-cluster.md` | another distribution; upstream Kubernetes APIs stay |
| Networking in c1 | Cilium: CNI, load-balancer addresses and the shared Gateway (D-0017, D-0021) | `hosts/kubernetes/home/c1/apps/gateway/` | another Gateway API implementation; routes stay Gateway API objects |
| c1's apps and add-ons | Argo CD, from `main` (D-0023, D-0027): installs `hermes-agent` pilot, nightly SQLite backup CronJob, and namespace-scoped `hermes-c1-ops` RBAC. Throwaway move/restore drill pods run directly via `hermes-c1-ops` outside Argo CD (D-0075, spec 0025) | `hosts/kubernetes/home/c1/apps/`, `hosts/kubernetes/home/c1/root/`, `hosts/ansible/roles/agent_box/files/hermes-c1-ops.sh` | another GitOps engine reading the same folders |
| Sign-in | Keycloak in c1, one realm (`lab`) with a client per app, plus opt-in least-privilege `agent-vps` viewer user and `hub-mcp` device grant (D-0025); LLDAP as its user store is proposed (D-0039) | `hosts/ansible/roles/k8s_identity/` | another OIDC provider |
| Secrets and passwords | OpenBao in c1 (`openbao.<zone>`, with Keycloak OIDC login) and a SOPS copy of every secret; External Secrets makes Kubernetes Secrets (D-0038); Vaultwarden (`vault.<zone>`, Keycloak OIDC SSO) holds user passwords | `hosts/kubernetes/home/c1/apps/openbao/`, `hosts/kubernetes/home/c1/apps/external-secrets/`, `hosts/kubernetes/home/c1/apps/vaultwarden/` | another secrets store behind External Secrets; any Bitwarden-compatible client/export |
| Monitoring and logs | Prometheus, Grafana, Loki, Alloy and ntfy in c1 (D-0024, D-0053) | `hosts/kubernetes/home/c1/apps/kube-prometheus-stack/`, `hosts/kubernetes/home/c1/apps/loki/`, `hosts/kubernetes/home/c1/apps/alloy/`, `hosts/kubernetes/home/c1/apps/alerts/` | another metrics and log stack |
| Cloudflare token for cert-manager's DNS-01 challenge | OpenTofu, cloudflare/cloudflare, from one hand-made bootstrap token | `hosts/terraform/home/certificates/` | another DNS host's credential; the issuer's solver changes, not the certificate |
| VPS apps and operational bridges | Live Docker Compose project (`vps-apps`, `vps_app_host_runtime: docker`, cut over in #1138) behind tailnet-only Caddy (`100.64.0.0/10`, `DOCKER-USER` drop guard): `valkey`, `omniroute`, `manifest-db`, `manifest-gateway` (#1230), `openclaw`, `hermes`, `hermes-qdrant` (Mem0's vector store), `hermes-memory-facade` (opt-in profile `memory-facade`), `paperclip-db`, `paperclip`, `matrix` (Tuwunel), and `caddy` (D-0032, D-0046). Rootless Podman remains as the rollback runtime (`vps-backup switch`). Zero-snowflake VPS tooling (`OPS-02`, `OPS-03`, `OPS-04`, `OPS-06`) adds the localhost Paperclip delegation bridge (#1233), Mac-free `capability-prober` CLI (#1237), context sync with OpenClaw parity, AST-only Graphify sync (`hermes-graphify-sync.timer`), Mem0 on `default`/`architect`/`researcher`/`curator`/`ops` with Qdrant snapshot CLI (D-0077), move bundle export/ship scripts, Orchestrator fallback lock (`gemini-4-neon` to `openai-codex/gpt-6-sol`), and opt-in budget, quarantine, and OpenClaw `MEMORY.md` guards | `hosts/vps-apps/`, `hosts/ansible/roles/vps_app_host/` | another host running the same containers; Manifest and OmniRoute swap side-by-side; Apache httpd with lego in place of Caddy |
| Central Hub shared runtime | Argo CD, from `main`: `central-hub-app` (16 top-level pages including `/screens` multi-screen agent wall, `/systems?view=capabilities` grounded capability registry, `/signals` Execution Graph UI, and live VPS fleet strip), `hub-mcp` (39 default MCP tools, 17 admin-gated, plus opt-in Spec 0082 synergy and read-only `code_graph_query`/`code_graph_neighbors` and `memory_search`/`memory_stats` tools over a pluggable `MemoryProvider` (`http_facade`/`sqlite`), read-only `connector_list`/`connector_catalog`/`connector_read`/`pack_list`/`pack_inspect` tools on c1 plus opt-in `intake_submit`/`intake_list`, and verified OIDC actor attribution), and `loop-engine` (19 loop definitions, live runs, Paperclip with optional `paperclip.companyId` #1239, and opt-in `localLlm` embeddings/System-1) pinned to `jonhill90/central-hub-app` commit `25965c40` (which also ships Starter Hub, `compose.starter.yaml`, for local use; c1 does not run it); `facts-db` is PostgreSQL 16 with the bi-temporal fact graph and schema `loop` (append-only run checkpoints/events plus workbench, chat rooms, and synergy tables) | `hosts/kubernetes/home/c1/apps/central-hub-app/`, `hosts/kubernetes/home/c1/apps/hub-mcp/`, `hosts/kubernetes/home/c1/apps/loop-engine/`, `hosts/kubernetes/home/c1/apps/facts-db/` | another MCP server with the same tools; another PostgreSQL named by the apps' connection strings |
| c1-to-VPS and narrow VPS-to-lab paths | `vps-egress` pod on c1 (live since 2026-12-08) reaches the VPS's granted app ports (`3100`, `20128`, `18789`) one-way (D-0046 rule 16). In the other direction, `tailnet-policy` defaults to zero VPS-to-lab grants and supports opt-in `/32`-pinned `tcp:443` grants to c1's Gateway and a local GPU inference host (`llama-server` embeddings and `system1-server` behind tailnet-only Caddy HTTPS), plus optional Split DNS (`53`) (D-0046 rule 3) | `hosts/kubernetes/home/c1/apps/vps-egress/`, `hosts/terraform/home/tailnet-policy/` | another egress proxy with its own tailnet identity; Headscale in place of Tailscale (D-0043) |
| Cloud foundation and GKE portability | OpenTofu GCAF foundation, `gke-autopilot` (`hermes-autopilot` via keyless GitHub WIF at zero steady-state replicas), `billing-guard` GCF v2 kill-switch subscriber (`dry_run=true` default; billing detachment untested) + BigQuery `billing_export` (empty pending Console toggle), and non-inference `agent-platform` Cloud Audit Logs sink (D-0076) | `hosts/terraform/gcp/` | standard OpenTofu modules on another cloud provider |

## What reads what

- Terraform and Ansible both read the VLAN data file for this place (one file, two readers). It is the copy in code of STD-0002's Home VLANs table, and the docs check fails when they differ.
- Only the cluster c1 reads this repository, through Argo CD and read-only (D-0027). No other cluster reads it until the Activation gate passes (AGENTS.md).
- Everything else is applied from the agent box, not by hand: one wrapper per job runs the repository's code, among them the dev and prod rebuilds, the dev VMs, the CI runner, the tailnet stack, the VPS host (`vps-host`), and the secrets store in c1 ([set-up-the-agent-box.md](runbooks/set-up-the-agent-box.md)). The one-time bootstrap script on the Proxmox host is still run by hand (table above).
- Under D-0046 rule 3, the VPS holds zero lab admin credentials, zero SSH into the lab, and zero access to Proxmox, OPNsense WebGUI, OpenBao, Kubernetes API, or broad lab VLANs. The tailnet policy gives c1's `vps-egress` pod a live one-way path to the VPS's granted app ports (`3100`, `20128`, `18789`), keeps VPS-to-lab grants off by default unless explicitly opted in on `/32`-pinned `tcp:443` targets for OIDC-gated c1 Gateway APIs, Bearer-gated local GPU inference HTTPS (`llama-server` / `system1-server`), and optional Split DNS (`53`), lets `autogroup:admin` reach `tag:agent-box` by Tailscale SSH as `claude` and `admin`, and tests that `tag:vps` stays denied every management plane and SSH while both `tag:agent` and `tag:vps` stay denied agent-box Caddy `443` and raw control-plane ports (`3773`, `4773`, `6768`) ([DNS and Tailscale](reference/dns-and-tailscale.md), [STD-0007](standards/0007-reverse-proxy-and-private-https.md)).
