# central-hub

The Central Hub platform repository: the code, decisions and runbooks for the infrastructure and platform the owner's apps and agents run on.

**Status: Live Foundation (2026-12-16).** What runs from this repository today:

- **Home lab on Proxmox.** One Proxmox host runs an OPNsense firewall that splits the lab into VLANs and serves private lab DNS, a remote-access Tailscale subnet router, and the agent box (a VM on the dev VLAN that applies every change through one fixed wrapper per job, plus operational automation for off-site DR watchdogs and restore drills, budget kill-switch watching, supply-chain quarantine gating, OpenRouter scoped-key rotation, and GitHub App installation tokens — `OPS-01` through `OPS-05`). An optional local GPU inference host behind tailnet-only Caddy HTTPS serves embeddings (`llama-server`) and System-1 pre-triage/reranking (`system1-server`).
- **Cluster c1.** The prod Kubernetes cluster in the home lab. Argo CD on c1 reads this repository read-only (D-0027) and installs the apps in `hosts/kubernetes/home/c1/apps/`. Core services include Keycloak OIDC sign-in (realm `lab`), OpenBao (on `openbao.<zone>`) with External Secrets, Vaultwarden (on `vault.<zone>`, Keycloak OIDC SSO), cert-manager (Cloudflare DNS-01 wildcard TLS), Prometheus/Grafana/Loki/Alloy/ntfy, `vps-egress` (live one-way proxy to the VPS's granted app ports), and the Central Hub shared runtime (`central-hub-app` with `/systems?view=capabilities`, `hub-mcp` with 39 default MCP tools plus opt-in synergy tools, `loop-engine` with 19 loop definitions, Paperclip integration with optional `paperclip.companyId`, and opt-in `localLlm` support, all backed by `facts-db` PostgreSQL 16).
- **The VPS.** A rented server outside the home runs eleven containers in one Docker Compose project (`hosts/vps-apps/compose.yaml`, `vps_app_host_runtime: docker`, cut over from rootless Podman in #1138) behind a tailnet-only Caddy (`100.64.0.0/10`, Cloudflare DNS-01 wildcard TLS, `DOCKER-USER` drop guard): `valkey`, `omniroute`, `manifest-db`, `manifest-gateway` (side-by-side LLM router, #1230), `openclaw`, `hermes`, `hermes-qdrant` (Mem0's vector store), `paperclip-db`, `paperclip`, `matrix` (Tuwunel private Matrix homeserver), and `caddy`. Rootless Podman remains as the rollback runtime (`vps-backup switch`). Under D-0046 rule 3, the VPS holds zero lab admin credentials, zero SSH into the lab, and zero management-plane reach; `vps-egress` on c1 reaches its granted ports one-way, while opt-in `/32` `tcp:443` Tailscale ACL grants allow narrow HTTPS access to OIDC-gated c1 Gateway APIs and Bearer-gated local GPU inference. Zero-snowflake VPS operational tooling (`OPS-02`, `OPS-03`, `OPS-04`, `OPS-06`) includes the localhost Paperclip delegation bridge (#1233), Mac-free `capability-prober` CLI and skill (#1237), context sync, and opt-in budget, quarantine, and OpenClaw memory guards.
- **Cloud foundation (opt-in).** OpenTofu modules in `hosts/terraform/gcp/` codify the GCAF foundation, workload placement, and an opt-in credit-pool budget guard so cloud sites can be added without redesign.

No other cluster reads this repository until the Activation gate in [`AGENTS.md`](AGENTS.md) passes. Each change is a pull request.

## Start here

- What the platform is for: [`docs/PRD.md`](docs/PRD.md)
- How the parts fit today: [`docs/architecture.md`](docs/architecture.md)
- How each part works, with drawings: [`docs/reference/README.md`](docs/reference/README.md)
- Why things are the way they are: [`docs/decisions/README.md`](docs/decisions/README.md)
- Changes in progress or finished: [`docs/specs/README.md`](docs/specs/README.md)
- How to do one job, step by step: [`docs/runbooks/README.md`](docs/runbooks/README.md)
- Rules for agents: [`AGENTS.md`](AGENTS.md)
- Reporting a vulnerability: [`SECURITY.md`](SECURITY.md)
