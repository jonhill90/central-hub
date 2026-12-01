# central-hub

The Central Hub platform repository: the code, decisions and runbooks for the infrastructure and platform the owner's apps and agents run on.

**Status: Foundation.** What runs from this repository today:

- **Home lab on Proxmox.** One Proxmox host runs an OPNsense firewall that splits the lab into VLANs, a remote-access subnet router, and the agent box, the VM on the dev VLAN that applies every change through one fixed wrapper per job.
- **Cluster c1.** The prod Kubernetes cluster in the home lab. Argo CD on c1 reads this repository read-only (D-0027) and installs the apps in `hosts/kubernetes/home/c1/apps/`. The secrets store, OpenBao, runs inside c1.
- **The VPS.** A rented server outside the home, with no reach into the lab, runs `valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db` and `paperclip` in rootless Podman (D-0046). Only c1's egress pod has a path to it, one way. A Docker Compose layout of the same apps behind a tailnet-only Caddy is coded behind a role variable and waits for a dev-VM rehearsal and the owner's go ([spec](docs/specs/2026-12-vps-docker-compose-caddy.md)).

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
