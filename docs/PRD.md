# Central Hub platform: product requirements

**System:** 8, Platform (runs Central Hub). **Status:** living; it changes when the platform's purpose changes. **Rules for this page:** D-0007 rule 1 and its name and place, `docs/PRD.md` (D-0007).

This page says what the platform is for and how we know it works. It holds no "how": how lives in decision records (`docs/decisions/`), specs (`docs/specs/`) and runbooks (`docs/runbooks/`).

```text
   people and agents ──▶ ┌──────────────────────── Central Hub (system 8) ────────────────────────┐
   (each its own         │  identity · secrets · storage · data · networking · backup · monitoring │
    identity)            │  ─────────────────────────────────────────────────────────────────────  │
                         │  upstream Kubernetes, run from this repo (GitOps)                       │
   apps in their own ──▶ │  ─────────────────────────────────────────────────────────────────────  │
   repos consume it      │  any site: Proxmox home lab + VPS now; cloud sites opt-in (GCP IaC)     │
                         └─────────────────────────── over a private network ──────────────────────┘
```

## Goals

1. **Run upstream Kubernetes on any site,** to learn Kubernetes and prove that knowledge. Today the home-lab cluster, c1, runs its control plane and worker in the home lab on Proxmox, and Argo CD on it installs its apps from this repository (including the portable `hermes-agent` pilot and nightly backup CronJob; move/restore drill pods run outside Argo CD per D-0075 and spec 0025). A rented VPS outside the home runs the authoritative agent, model-routing, messaging, and control-plane apps (OmniRoute, Manifest, OpenClaw, Hermes Agent, Paperclip, and Tuwunel Matrix) in Docker Compose behind a tailnet-only Caddy, under a zero-trust narrow-port boundary with zero lab admin credentials or management-plane reach (D-0032, D-0046); it is not a Kubernetes worker. Live GCP OpenTofu stacks (`hosts/terraform/gcp/`) run a GKE Autopilot portability target (Hermes at zero steady-state replicas), a `dry_run=true` billing kill-switch guard, and a Cloud Audit Logs BigQuery sink (D-0076) so cloud sites run cleanly without redesign.
2. **Provide shared services** to the apps and agents that use the platform: identity, secrets, storage, data, networking, backup and monitoring.
3. **The owner understands every piece.** Each one is explained before it is added: purpose, dependencies and how it fails (REQ-0001).
4. **Every piece can be replaced** without data loss, through portable formats and explicit boundaries. Each decision record names its exit path (REQ-0002, REQ-0011).
5. **Every human and agent has its own identity,** and every action is attributed to it (REQ-0003).
6. **Everything is controllable from this repo.** One-time console steps at the start are fine; after that, every change is made and kept as code here.
7. **The current state and the next step are always visible** (REQ-0006).

## Non-goals

- The apps themselves. They live in their own repos and consume the platform.
- Agent-harness governance and working knowledge. central-hub holds infrastructure and platform decisions, code and runbooks only; how the agents are run and approved, and what they learn while working, live outside it.
- Research and knowledge. That is the agent notebook's job ([jonhill90/agent-notebook](https://github.com/jonhill90/agent-notebook), named Research until 2026-11-08), not this one's.
- Depending on one vendor (REQ-0008).
- Agents running unattended on personal devices (REQ-0019).
- Running other people's workloads; for now it runs only the owner's own. It may later become a free and open-source (FOSS) platform that others run themselves. Nothing is built for that yet, but every part stays replaceable and modular (REQ-0011), so that path stays open.

## Success signals

| Signal | How it is checked |
|---|---|
| The cluster can be rebuilt from this repo and its runbooks alone | A rebuild on a fresh machine, following only `docs/runbooks/` |
| One component can be swapped with a bounded change | The swap touches only that component's folder and records, and nothing that uses it |
| Every component has a decision record that names its exit path | `docs/decisions/README.md` |
| A fresh reader finds the current state and next step from README | Ask a new agent session; it answers from README links alone |
| The Activation gate holds before any cluster reads this repo | The 7 items in `AGENTS.md`, each recorded |

## Inventory snapshot (2026-12-29)

Measured directly from this repository by `python3 scripts/check_doc_facts.py`:

| Category | Count | Details |
|---|---|---|
| Ansible roles | 35 | `hosts/ansible/roles/*/` |
| Cluster c1 apps | 32 | `hosts/kubernetes/home/c1/apps/*/` |
| VPS Compose services | 12 | `hosts/vps-apps/compose.yaml` (11 default + opt-in `hermes-memory-facade`) |
| OpenTofu roots | 24 | `hosts/terraform/home/` (17; excludes shell-only `bootstrap/`), `gcp/` (5), `azure/` (2) |
| Decision records (ADRs) | 63 | `D-0001`–`D-0088`; numbering gaps are intentional/folded (see `docs/decisions/CORRECTIONS.md`) |
| Specs | 31 | `SPEC-0001`–`SPEC-0031` (zero numbering gaps) |

## Links (read when)

- **Requirement rows REQ-0001-REQ-0026:** the requirements register in the agent notebook, `99-meta/requirements.md`. Read it when a goal above needs its exact wording. The link moves when the register moves.
- **Decisions:** `docs/decisions/README.md`. Read it when you need to know why something is the way it is.
- **Changes in progress or finished:** `docs/specs/README.md`. Read it before starting a change that spans several sessions or crosses systems.
- **Rules in force now:** `docs/standards/README.md`. Read it before naming, numbering or addressing anything.
- **How the parts fit today:** [`docs/architecture.md`](architecture.md). Read it before adding or replacing a component.
- **How each part works, with drawings:** [`docs/reference/README.md`](reference/README.md). Read it when you need more than the architecture page gives, starting from its five-layer map.
- **What our words mean:** `docs/glossary.md`. Read it when a term here is unclear.
- **How to do one job, step by step:** `docs/runbooks/`. Read the runbook before running any process by hand.
- **Where each kind of document goes:** D-0012.
- **The pillars it is measured against:** D-0005.
