---
id: D-0088
title: Provision workbench previews with cloud-init, OpenTofu, and rootless Docker
status: proposed
date: 2026-12-26
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0047, D-0048]
supersedes: []
superseded-by:
revisit-when: the lab replaces Proxmox VE, adopts a different preview orchestration plane, or retires ephemeral branch preview VMs
---

# Provision workbench previews with cloud-init, OpenTofu, and rootless Docker

## Context and Problem Statement

Parallel agent and developer branches need isolated preview environments with unique URLs, ports, and volumes without touching production cluster `c1` (`sandbox: false`). We need a strict-FOSS (`STD-0006`) Proxmox VE VM blueprint (`workbench-01`) that avoids BUSL-licensed tooling (such as Packer) and proprietary desktop wrappers (such as OrbStack).

## Decision Drivers

- **Reliability:** isolated per-branch Compose project names, volumes, and dynamic hostnames (`wt-<branch-slug>.dev.<domain>`) with a systemd TTL auto-reaper prevent disk and port exhaustion.
- **Security:** rootless Docker Engine on a dedicated VM, narrow 3-command bastion sudoers proposal (`dev-vms`, `ci-runner`, `inventory`), and zero preview access to `c1` (`D-0013`).
- **Operational Excellence:** single-command OpenTofu validation, Ansible configuration, and opt-in `burst-worker.sh` script.
- **Cost Optimization:** `$0` extra spend using strict FOSS on existing Proxmox hardware plus optional manual-wake Gaming PC burst capacity.
- **Performance Efficiency:** parallel branch stacks run concurrently without `localhost:3000` serialization.
- **Sustainability:** TTL auto-reaper automatically tears down idle branch stacks and volumes.
- **Replaceability:** standard Debian cloud-init, Docker Compose, and Caddy files provide a clean exit path to any Linux host.
- **Understandability:** documented end-to-end in [SPEC-0030](../specs/0030-workbench-previews-and-burst-worker.md) and this record.

## Considered Options

1. **Dedicated `workbench-01` VM provisioned with Debian cloud-init + OpenTofu + Ansible, running rootless Docker Compose behind Caddy wildcard TLS, plus opt-in manual-wake burst worker.**
2. **Schedule unmerged branch preview stacks directly on production cluster `c1`.**
3. **Use Packer-built images or proprietary desktop virtualization.**

## Decision Outcome

Proposed option: **1**.

### Rules

1. **Strict FOSS only (`STD-0006`).** Use Debian cloud-init, OpenTofu, Ansible, rootless Docker Engine, and Caddy. Zero Packer (BUSL) and zero OrbStack.
2. **Never place previews on `c1`.** All unmerged branch preview stacks run on `workbench-01` (or the opt-in manual-wake burst worker).
3. **Narrow bastion sudoers.** Keep the bastion/jumpbox scoped strictly to `dev-vms`, `ci-runner`, and `inventory`.
4. **Manual wake only for burst worker.** No Wake-on-LAN daemon is deployed.

### Consequences

- Good: concurrent branch previews with clean teardown and zero blast radius on `c1`.
- Good: `$0` extra licensing or cloud spend.
- Bad: adds one dedicated Proxmox VM (`8` vCPU, `24–32 GiB` RAM, `160 GiB` disk) to manage.

### Confirmation

- `tofu -chdir=hosts/terraform/home/workbench init -backend=false && tofu -chdir=hosts/terraform/home/workbench validate` passes offline.
- `ansible-playbook --syntax-check hosts/ansible/playbooks/workbench-previews.yml` passes.
- `bash -n hosts/runners/gaming-pc-burst/burst-worker.sh` passes.

### Exit path

Run `tofu -chdir=hosts/terraform/home/workbench destroy` and drain any running burst worker with `hosts/runners/gaming-pc-burst/burst-worker.sh down`.

## Pros and Cons of the Options

### 2. Run previews on `c1`

- Good: reuses existing Kubernetes cluster capacity.
- Bad: violates `c1` production isolation (`sandbox: false`).

### 3. Packer or proprietary desktop virtualization

- Good: familiar image-baking workflows.
- Bad: violates strict-FOSS policy (`STD-0006`).

## More Information

- Spec: [SPEC-0030](../specs/0030-workbench-previews-and-burst-worker.md).
- Related decisions: [D-0013](0013-keep-central-hub-public.md), [D-0047](0047-keep-proxmox-ve-as-the-lab-hypervisor-on-its-free-repositories.md), [D-0048](0048-build-the-lab-with-opentofu-and-ansible-core.md).
