# Architecture

How the parts fit today. This file is living: it changes with each PR that changes how the parts fit (D-0012). It holds no "why" (see `docs/decisions/`) and no steps (see `docs/runbooks/`). Deeper drawings and how each part works are in [`docs/reference/`](reference/README.md), starting with [Lab overview](reference/lab-overview.md).

Status: the live system as of 2026-12-04. It describes the code in `hosts/`: a home lab on one Proxmox host with the cluster c1, and a VPS outside the home that the lab can't be reached from.

```text
 owner's devices ── tailnet ──▶ remote-access container: subnet router into the lab
                                                                             │
 ┌──────────────────────── Proxmox host (one node, home) ────────────────────▼───────┐
 │  SDN zone "lab", VNets per VLAN (STD-0002): 10 prod · 20 qa/stage · 30 dev · 50 mgmt │
 │                                                                                    │
 │  firewall VM (OPNsense): routes and filters between VLANs, lab DNS                 │
 │  remote-access container: tailnet subnet router                                    │
 │  agent box (dev VLAN): one fixed wrapper per job applies this repository's code    │
 │       │   OpenTofu ──▶ Proxmox API     Ansible ──▶ host, firewall, c1 nodes        │
 │       ▼                                                                            │
 │  c1 node VMs, VLAN 10: one control plane + one worker                              │
 │     └─ Kubernetes (kubeadm), Cilium (CNI, LB IPAM, Gateway API)                     │
 │        Argo CD ── reads main, read-only ──▶ hosts/kubernetes/home/c1/              │
 │        Keycloak · OpenBao · External Secrets · cert-manager                        │
 │        Prometheus · Loki · Grafana · Jellyfin · vps-egress                         │
 │        Central Hub: central-hub-app · hub-mcp · loop-engine · facts-db             │
 └────────────────────────────────────────────┬───────────────────────────────────────┘
                                              │ one way, c1 → VPS, named app ports only
                                              ▼
 ┌──────────── VPS (rented, outside the home, no lab reach) ────────────┐
 │  rootless Podman, one Linux user per app, loopback only:             │
 │  valkey · omniroute · openclaw · hermes · paperclip-db · paperclip   │
 │  (coded, not live: Docker Compose behind a tailnet-only Caddy)       │
 └──────────────────────────────────────────────────────────────────────┘
```

![The Central Hub shared runtime on c1: front ends that hold no state reach central-hub-app and hub-mcp through the Cilium Gateway, sign in at Keycloak, and both call loop-engine; all three keep their data in facts-db, and Argo CD and OpenBao feed them](reference/images/central-hub-runtime.svg)

*The Central Hub shared runtime on c1. The front ends hold no state; `central-hub-app`, `hub-mcp` and `loop-engine` run from pinned commits of `jonhill90/central-hub-app` and keep their data in `facts-db` ([run the app](runbooks/run-the-central-hub-app-on-c1.md), [spec 0013](specs/0013-c1-facts-graph-postgres-and-delivery.md)).*

## Parts

| Part | Made by | Code | Replaceable by |
|---|---|---|---|
| Terraform account, role, token and pools | a script run once on the Proxmox host | `hosts/terraform/home/bootstrap/` | the same steps by hand (`docs/runbooks/set-up-proxmox-host.md`) |
| Lab network (SDN zone, VNets) | OpenTofu, bpg/proxmox | `hosts/terraform/home/network/` | any provider that manages Proxmox SDN; VLANs stay in one data file |
| Firewall VM (OPNsense) | OpenTofu (VM), Ansible oxlorg.opnsense (config) | `hosts/terraform/home/firewall/`, `hosts/ansible/roles/` | another router appliance; addresses stay per STD-0002 |
| Remote-access container | OpenTofu | `hosts/terraform/home/remote-access/` | any subnet router |
| Agent box | OpenTofu (VM), Ansible role `agent_box` | `hosts/terraform/home/jumpbox/`, `hosts/ansible/roles/agent_box/` | another VM that runs the same wrappers |
| c1 node VMs | OpenTofu | `hosts/terraform/home/k8s/` | bare-metal nodes later |
| c1 cluster | kubeadm, by the Ansible roles and the rebuild script | `hosts/ansible/roles/`, `docs/runbooks/build-kubeadm-cluster.md` | another distribution; upstream Kubernetes APIs stay |
| Networking in c1 | Cilium: CNI, load-balancer addresses and the shared Gateway (D-0017, D-0021) | `hosts/kubernetes/home/c1/apps/gateway/` | another Gateway API implementation; routes stay Gateway API objects |
| c1's apps and add-ons | Argo CD, from `main` (D-0023, D-0027) | `hosts/kubernetes/home/c1/apps/`, `hosts/kubernetes/home/c1/root/` | another GitOps engine reading the same folders |
| Sign-in | Keycloak in c1, one realm with a client per app (D-0025); LLDAP as its user store is proposed (D-0039) | `hosts/ansible/roles/k8s_identity/` | another OIDC provider |
| Secrets | OpenBao in c1, with a SOPS copy of every secret; External Secrets makes the Kubernetes Secrets (D-0038) | `hosts/kubernetes/home/c1/apps/openbao/`, `hosts/kubernetes/home/c1/apps/external-secrets/` | another secrets store behind External Secrets |
| Monitoring and logs | Prometheus, Grafana, Loki and Alloy in c1 (D-0024) | `hosts/kubernetes/home/c1/apps/kube-prometheus-stack/`, `hosts/kubernetes/home/c1/apps/loki/`, `hosts/kubernetes/home/c1/apps/alloy/` | another metrics and log stack |
| Cloudflare token for cert-manager's DNS-01 challenge | OpenTofu, cloudflare/cloudflare, from one hand-made bootstrap token | `hosts/terraform/home/certificates/` | another DNS host's credential; the issuer's solver changes, not the certificate |
| VPS apps | Quadlet units in rootless Podman, one Linux user per app (D-0046); a Docker Compose project behind Caddy, with Paperclip on the tailnet address, is the default of `vps_app_host_runtime` (`docker`) since [spec 0023](specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) and not yet run on the VPS ([spec](specs/0011-vps-docker-compose-caddy.md)) | `hosts/vps-apps/`, `hosts/ansible/roles/vps_app_host/` | another host that runs the same containers; Apache httpd with lego in place of Caddy |
| Central Hub shared runtime | Argo CD, from `main`: `central-hub-app`, `hub-mcp` and `loop-engine` each from a pinned commit of `jonhill90/central-hub-app`; `facts-db` is PostgreSQL 16 with the bi-temporal fact graph and loop-engine's append-only schema `loop` | `hosts/kubernetes/home/c1/apps/central-hub-app/`, `hosts/kubernetes/home/c1/apps/hub-mcp/`, `hosts/kubernetes/home/c1/apps/loop-engine/`, `hosts/kubernetes/home/c1/apps/facts-db/` | another MCP server with the same tools; another PostgreSQL named by the apps' connection strings |
| c1 to VPS path | the `vps-egress` pod on c1, the only device with a path to the VPS (D-0046) | `hosts/kubernetes/home/c1/apps/vps-egress/` | another egress proxy with its own tailnet identity |

## What reads what

- Terraform and Ansible both read the VLAN data file for this place (one file, two readers). It is the copy in code of STD-0002's Home VLANs table, and the docs check fails when they differ.
- Only the cluster c1 reads this repository, through Argo CD and read-only (D-0027). No other cluster reads it until the Activation gate passes (AGENTS.md).
- Everything else is applied from the agent box, not by hand: one wrapper per job runs the repository's code, among them the dev and prod rebuilds, the dev VMs, the CI runner, the tailnet stack and the secrets store in c1 ([set-up-the-agent-box.md](runbooks/set-up-the-agent-box.md)). The one-time bootstrap script on the Proxmox host is still run by hand (table above).
- The VPS can't reach the lab. The tailnet policy gives one path the other way, from c1's `vps-egress` pod to the VPS apps' own ports, and the policy tests deny the VPS every lab VLAN ([DNS and Tailscale](reference/dns-and-tailscale.md)).
