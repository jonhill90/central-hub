# Specs

One file per change, for work that spans several sessions or crosses systems (D-0007 rule 2). Smaller changes need only the PR description.

## How a spec moves

```text
  proposed ──(the owner: "accept PR <repo>#<n> <sha>")──▶ accepted ──(the work is finished)──▶ done
     │                                                 │
     └──────────────▶ dropped ◀────────────────────────┘        superseded: a newer spec replaces it
```

| Status | Means | Who sets it |
|---|---|---|
| `proposed` | Written on the change's branch; the PR is open | the drafting agent |
| `accepted` | The owner accepted it with a message naming the PR and its head SHA; work may start | evidence added after the owner's message, as for a decision record |
| `done` | The change it describes is finished and its acceptance criteria pass | the PR that finishes the work, which the owner accepts the same way |
| `dropped` | Stopped before it was done; the reason is in the decision log | the same way |
| `superseded` | A newer spec replaces it; `superseded-by` names it | the newer spec's PR |

After `accepted` the body is not edited (D-0007 rule 5). Only the status, the evidence and the decision log grow. A merged spec is history, not a description of how things are now.

## The PR names its spec

The owner said yes to this rule on 2026-11-01 at 22:18 UTC; D-0007 rule 2 only says when a spec is needed, and that smaller changes need only the PR description. A pull request that changes a file under `hosts/` says in its description either `Spec: docs/specs/<file>.md`, naming a spec that exists in the checkout, or `No spec: <reason>` with a reason of at least 10 characters, each on a line of its own (the PR template has the `Spec:` line). The `spec-line` workflow (`.github/workflows/spec-line.yml`) fails the PR without one. Its checker is `.github/spec-check/check_spec_line.py`, taken from `main` so a PR can't edit the check that judges it; its tests are `.github/spec-check/tests/test_spec_check.sh`.

## Steps

1. Branch per D-0002. Copy the template below to `docs/specs/NNNN-<slug>.md`, where `NNNN` is one more than the highest number in this folder (D-0007 rule 3). Check that the number is still free before merging; the docs check fails on a number used twice. The number orders the specs and means nothing else (D-0003 rule 7); the date is in the front matter.
2. Fill it in. Link to code, requirement rows and decision records; never copy them (D-0007 rule 6).
3. Open the PR. The owner accepts it with `accept PR jonhill90/central-hub#<n> <sha>`.
4. Do the work. Log choices made along the way in the decision log.
5. The PR that finishes the work sets `status: done`.

## Template

```markdown
---
title: <what changes, in a few words>
status: proposed
date: YYYY-MM-DD
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# <title>

## What and why
<the change, and the problem it solves. Link the goal in docs/PRD.md it serves.>

## Out of scope
- <what this change does not do>

## Acceptance criteria
### Automated
- [ ] `<command>`: <what passing looks like>
### Manual (what the owner checks)
- [ ] <check>

## Points to (read when)
- <link>: read when <situation>

## Decision log
- YYYY-MM-DD: <choice made during the work, and why>
```

The agent that writes the code does not edit the acceptance criteria in the same step (D-0007 rule 4).

## Index

> **Status note (2026-12-16):** Every row below mirrors its spec file's front matter (`spec.schema.json` requires recorded owner approval evidence before `status` moves to `accepted` or `done`). Specs `0011` through `0024` remain `proposed` in front matter pending formal evidence backfill even where their implementation has merged to `main` (including `facts-db`, `vps-egress`, live switches, Starter-Hub extraction, and the Docker Compose + Caddy cutover in #1138). For current live platform truth, read [`docs/architecture.md`](../architecture.md) and [`docs/reference/README.md`](../reference/README.md).

<!-- Kept by hand from each spec's front matter until the index generator covers specs. -->
| No. | Spec | Status | Date |
|---|---|---|---|
| 0001 | [Build the home lab from code and the first cluster c1](0001-home-lab-and-c1.md) | done | 2026-10-26 |
| 0002 | [Let web traffic into c1's apps, with certificates browsers trust](0002-c1-way-in-for-web-traffic.md) | done | 2026-10-27 |
| 0003 | [Pass the Activation gate, so a cluster may read central-hub](0003-activation-gate.md) | proposed | 2026-10-28 |
| 0004 | [Move c1's apps and add-ons under Argo CD, with a runbook for each](0004-c1-apps-under-argo-cd.md) | done | 2026-11-08 |
| 0005 | [Give the home lab its own certificate authority that survives rebuilds](0005-lab-pki.md) | proposed | 2026-11-08 |
| 0006 | [Let c1's backups sign in to Azure with c1's own service-account tokens, so nothing has to renew a token](0006-c1-backups-without-a-renewed-token.md) | proposed | 2026-11-09 |
| 0007 | [Rebuild c1 on its permanent choices and restore its apps from backup](0007-c1-rebuild.md) | done | 2026-11-11 |
| 0008 | [Rebuild the lab's host, network and firewall layer on a test copy in dev before prod](0008-lab-test-copy.md) | proposed | 2026-11-18 |
| 0009 | [Run the Central Hub web app on c1, built at pod start from a pinned commit](0009-central-hub-app-on-c1.md) | done | 2026-11-20 |
| 0010 | [Keep the lab's private inventory on the agent box, with one fixed wrapper to read and edit it](0010-private-values-on-the-box.md) | done | 2026-11-21 |
| 0011 | [Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first](0011-vps-docker-compose-caddy.md) | proposed | 2026-12-01 |
| 0012 | [Let hub-mcp read the bi-temporal fact graph through two read-only tools, graph_query and graph_stats](0012-hub-mcp-bitemporal-graph-read.md) | proposed | 2026-12-01 |
| 0013 | [Read the fact graph from a read-only PostgreSQL 16 database in hub-mcp, and deliver the graph to hub-mcp and central-hub-app on c1](0013-c1-facts-graph-postgres-and-delivery.md) | proposed | 2026-12-01 |
| 0014 | [Give the owner one local Starter-Hub container that checks, dry-runs and runs the existing Kubernetes-layer rebuild](0014-starter-hub-day0-bootstrap-container.md) | proposed | 2026-12-06 |
| 0015 | [Build c1's sign-in from one Keycloak realm name, add opt-in brokered sign-in, and let loop-engine's vault and the store's web sign-in run on OpenBao, all off on c1](0015-one-keycloak-realm-name-brokered-sign-in-and-openbao-vault.md) | proposed | 2026-12-06 |
| 0016 | [Rehearse the VPS cutover and the Starter-Hub image in CI, and draft Paperclip on the tailnet and a Caddy and Traefik comparison, with nothing live](0016-vps-ci-rehearsals-and-starter-hub-checks.md) | proposed | 2026-12-06 |
| 0017 | [Clear the docs' contradictions, guard decision-record citations in CI, keep every decision in this register, and draft Starter-Hub's move to its own repository, with every owner step left as a draft](0017-docs-contradictions-adr-guards-and-repo-boundaries.md) | proposed | 2026-12-06 |
| 0018 | [Close the post-deploy audit's central-hub items, with figures at 13 px or more and live counts, the remaining doc fixes, a real OpenBao in CI, and c1's apps rolled to 374f43ca on an idempotent loop schema](0018-g9-closing-svgs-docs-openbao-ci-and-c1-roll.md) | proposed | 2026-12-06 |
| 0019 | [Test the OpenBao UI and its OIDC sign-in route in a real OpenBao, and Starter-Hub's Connections card in a real browser, in CI](0019-openbao-route-and-starter-hub-ui-ci-tests.md) | proposed | 2026-12-07 |
| 0020 | [Turn on loop-engine's box tokens, box terminal and Paperclip adapter on c1, raise its run limit to 8, and roll c1's apps to 0b0a7b98](0020-c1-switches-box-tokens-tty-paperclip-and-concurrency.md) | proposed | 2026-12-07 |
| 0021 | [Accept the proposed decision records and apply the owner-review drafts, and keep CC0 and MIT brand marks in the seven platform drawings](0021-accept-adrs-and-enable-platform-brand-logos.md) | proposed | 2026-12-07 |
| 0022 | [Remove Starter-Hub's code and CI from central-hub now that its own repository's CI passes, and keep the rebuild script's stage list and --fit tested here](0022-remove-starter-hub-after-standalone-repo-ci-pass.md) | proposed | 2026-12-07 |
| 0023 | [Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname](0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) | proposed | 2026-12-07 |
| 0024 | [Seed loop-engine's starter workbench on c1 at each pod start, with the app's idempotent, keyless seed-starter](0024-c1-loop-engine-starter-workbench-seed.md) | proposed | 2026-12-07 |
| 0025 | [Move portable Hermes across VPS, c1, and GKE with scoped c1 cutover and nightly restore drill](0025-portable-hermes-k8s-move-cutover-and-restore.md) | proposed | 2026-12-22 |
