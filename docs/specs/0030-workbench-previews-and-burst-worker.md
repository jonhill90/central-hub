---
id: SPEC-0030
kind: spec
title: Provision workbench-01 isolated branch previews and opt-in burst worker
status: proposed
created: 2026-12-26
updated: 2026-12-26
supersedes: []
superseded-by:
---

# Spec 0030: Provision workbench-01 isolated branch previews and opt-in burst worker

## Context

Running multiple concurrent feature branches on a single developer machine serializes ports and volumes (such as `localhost:3000`). Production cluster `c1` (`sandbox: false`) must never host unmerged preview stacks. [D-0088](../decisions/0088-provision-workbench-previews-with-cloud-init-opentofu-and-rootless-docker.md) proposes provisioning a dedicated, strict-FOSS Proxmox VM (`workbench-01`) with isolated per-branch Docker Compose previews behind Caddy wildcard TLS, a TTL auto-reaper, an ephemeral GitHub Actions runner hook, and an optional manual-wake Gaming PC burst worker.

## Approach

- **OpenTofu + Debian cloud-init (`hosts/terraform/home/workbench/`):** Provisions `workbench-01` with parameterized sizing (`8` vCPU, `24576` MiB RAM default for `24–32 GiB`, `160` GiB disk), cloud-init user setup, and zero Packer or proprietary tooling (`STD-0006`).
- **Ansible role & playbook (`hosts/ansible/roles/workbench_previews/`, `hosts/ansible/playbooks/workbench-previews.yml`):** Configures Docker Engine + rootless Docker (`dockerd-rootless-setuptool.sh`), Caddy wildcard TLS routing using a top-level `import` of per-branch `.caddy` site blocks (requiring a `caddy` binary built with `caddy-dns-cloudflare` via `xcaddy`), a zero-sudo `caddy-reload.path` watcher, `preview-deploy.sh` (ephemeral port allocation + `.last_activity` marker), a systemd timer TTL auto-reaper (`preview-reaper.sh`), and an optional ephemeral GitHub Actions runner hook.
- **Narrow bastion sudoers proposal (`hosts/ansible/roles/workbench_previews/templates/bastion-sudoers-proposal.j2`):** Documents the minimal argument-restricted 3-command rule keeping the bastion/jumpbox scoped with zero general root shell access:

```sudoers
Cmnd_Alias WORKBENCH_BASTION_CMDS = \
    /usr/local/bin/dev-vms status, \
    /usr/local/bin/dev-vms list, \
    /usr/local/bin/ci-runner status, \
    /usr/local/bin/inventory read

%agent-ops ALL=(root) NOPASSWD: WORKBENCH_BASTION_CMDS
```

- **Opt-in Gaming PC burst worker (`hosts/runners/gaming-pc-burst/`):** Provides a 1-command `burst-worker.sh` (`up|down|status`) for manual-wake burst capacity with no WOL daemon and clean ephemeral teardown.

## Acceptance criteria

- [ ] `tofu -chdir=hosts/terraform/home/workbench init -backend=false && tofu -chdir=hosts/terraform/home/workbench validate` exits `0`.
- [ ] `ansible-playbook --syntax-check hosts/ansible/playbooks/workbench-previews.yml` exits `0` (or YAML parse validation succeeds if Ansible is unavailable).
- [ ] `bash -n hosts/runners/gaming-pc-burst/burst-worker.sh` exits `0`.
- [ ] `.github/docs-check/run.sh front-matter` and `.github/docs-check/run.sh guards` exit `0`.
- [ ] Public-repo hygiene grep over `git diff origin/main...HEAD` finds zero private hostnames, private IPs, or local user paths (`D-0013`).

## Out of scope

- Live `tofu apply` against Proxmox VE (requires owner-scoped Proxmox token).
- Deploying preview workloads onto production cluster `c1`.
- Adding an automated Wake-on-LAN (WOL) daemon for the Gaming PC burst worker.
