# Specs

One file per change, for work that spans several sessions or crosses systems (D-0007 rule 2). Smaller changes need only the PR description.

This folder follows the same lightweight `SPEC-NNNN` spec contract as `jonhill90/central-hub-app` (`id`, `kind`, `title`, `status`, `created`, `updated`, `supersedes`, `superseded-by`, and required `## Context`, `## Approach`, and `## Acceptance criteria` sections).

## How a spec moves

```text
  draft ──▶ proposed ──▶ accepted ──▶ done
               │            │
               └──▶ dropped ◀┘        superseded: a newer spec replaces it (`superseded-by`)
```

| Status | Means | Who sets it |
|---|---|---|
| `draft` | Early work in progress; not yet ready for review | the drafting agent |
| `proposed` | Written on the change's branch; ready for review or PR open | the drafting agent |
| `accepted` | Accepted to build; work may start | the owner or approving PR |
| `done` | The change it describes is finished and its acceptance criteria pass | the PR that finishes the work |
| `dropped` | Stopped before it was done; the reason is noted in the spec | the PR that closes it |
| `superseded` | A newer spec replaces it; `superseded-by` names the replacement | the newer spec's PR |

After merge the body of an accepted or done spec is not edited (D-0007 rule 5). A merged spec is history, not a description of how things are now.

## The PR names its spec

The owner said yes to this rule on 2026-11-01 at 22:18 UTC; D-0007 rule 2 only says when a spec is needed, and that smaller changes need only the PR description. A pull request that changes a file under `hosts/` says in its description either `Spec: docs/specs/<file>.md`, naming a spec that exists in the checkout, or `No spec: <reason>` with a reason of at least 10 characters, each on a line of its own (the PR template has the `Spec:` line). The `spec-line` workflow (`.github/workflows/spec-line.yml`) fails the PR without one. Its checker is `.github/spec-check/check_spec_line.py`, taken from `main` so a PR can't edit the check that judges it; its tests are `.github/spec-check/tests/test_spec_check.sh`.

## Steps

1. Branch per D-0002. Copy the template below to `docs/specs/NNNN-<slug>.md`, where `NNNN` is one more than the highest number in this folder (D-0007 rule 3), and set `id: SPEC-NNNN` and `kind: spec`. Check that the number is still free before merging; `.github/docs-check/check_docs.py` fails on a number used twice or an ID mismatch.
2. Fill in `## Context`, `## Approach`, and `## Acceptance criteria` (each item naming the test or command that proves it, per STD-0005). Link to code, requirement rows and decision records; never copy them (D-0007 rule 6).
3. Run `python3 .github/docs-check/gen_index.py` so the generated index below stays in sync with front matter, and commit the result.
4. Open the PR and build the change.
5. The PR that finishes the work sets `status: done` and updates `updated: YYYY-MM-DD`.

## Template

```markdown
---
id: SPEC-NNNN
kind: spec
title: <what changes, in a few words>
status: proposed
created: YYYY-MM-DD
updated: YYYY-MM-DD
supersedes: []
superseded-by:
---

# Spec NNNN: <title>

## Context

<the change, the problem it solves, and the goal in docs/PRD.md or decision record it serves.>

## Approach

- <how the change works, the files or seams it touches, and the key trade-offs.>

## Acceptance criteria

- [ ] <what passing looks like> (`<test path or command that proves it>`)

## Out of scope

- <what this change does not do>
```

The agent that writes the code does not edit the acceptance criteria in the same step (D-0007 rule 4). Historical frozen specs `0001`–`0025` keep their original `## What and why` bodies unchanged per D-0007 rule 5; every new spec (`0026+`) must include `## Context`, `## Approach`, and a non-empty `## Acceptance criteria` list.

## Index

> **Status note (2026-12-23):** Every row below is generated from its spec file's front matter by `.github/docs-check/gen_index.py` and checked in CI. Historical specs `0011` through `0025` remain `proposed` in front matter as originally recorded even where their implementation has merged to `main`; historical `done` specs (`0001`, `0002`, `0004`, `0007`, `0009`, `0010`) retain their original approval evidence in front matter. For current live platform truth, read [`docs/architecture.md`](../architecture.md) and [`docs/reference/README.md`](../reference/README.md).

<!-- Generated from each spec's front matter by .github/docs-check/gen_index.py. Do not edit by hand. -->
| ID | Title | Status | Updated |
|---|---|---|---|
| SPEC-0001 | [Build the home lab from code and the first cluster c1](0001-home-lab-and-c1.md) | done | 2026-12-04 |
| SPEC-0002 | [Let web traffic into c1's apps, with certificates browsers trust](0002-c1-way-in-for-web-traffic.md) | done | 2026-12-07 |
| SPEC-0003 | [Pass the Activation gate, so a cluster may read central-hub](0003-activation-gate.md) | proposed | 2026-12-20 |
| SPEC-0004 | [Move c1's apps and add-ons under Argo CD, with a runbook for each](0004-c1-apps-under-argo-cd.md) | done | 2026-12-04 |
| SPEC-0005 | [Give the home lab its own certificate authority that survives rebuilds](0005-lab-pki.md) | proposed | 2026-12-04 |
| SPEC-0006 | [Let c1's backups sign in to Azure with c1's own service-account tokens, so nothing has to renew a token](0006-c1-backups-without-a-renewed-token.md) | proposed | 2026-12-04 |
| SPEC-0007 | [Rebuild c1 on its permanent choices and restore its apps from backup](0007-c1-rebuild.md) | done | 2026-12-04 |
| SPEC-0008 | [Rebuild the lab's host, network and firewall layer on a test copy in dev before prod](0008-lab-test-copy.md) | proposed | 2026-12-06 |
| SPEC-0009 | [Run the Central Hub web app on c1, built at pod start from a pinned commit](0009-central-hub-app-on-c1.md) | done | 2026-12-04 |
| SPEC-0010 | [Keep the lab's private inventory on the agent box, with one fixed wrapper to read and edit it](0010-private-values-on-the-box.md) | done | 2026-12-07 |
| SPEC-0011 | [Move the VPS apps from rootless Podman to Docker Engine and Docker Compose behind a tailnet-only Caddy, with a verified backup first](0011-vps-docker-compose-caddy.md) | proposed | 2026-12-20 |
| SPEC-0012 | [Let hub-mcp read the bi-temporal fact graph through two read-only tools, graph_query and graph_stats](0012-hub-mcp-bitemporal-graph-read.md) | proposed | 2026-12-07 |
| SPEC-0013 | [Read the fact graph from a read-only PostgreSQL 16 database in hub-mcp, and deliver the graph to hub-mcp and central-hub-app on c1](0013-c1-facts-graph-postgres-and-delivery.md) | proposed | 2026-12-20 |
| SPEC-0014 | [Give the owner one local Starter-Hub container that checks, dry-runs and runs the existing Kubernetes-layer rebuild](0014-starter-hub-day0-bootstrap-container.md) | proposed | 2026-12-07 |
| SPEC-0015 | [Build c1's sign-in from one Keycloak realm name, add opt-in brokered sign-in, and let loop-engine's vault and the store's web sign-in run on OpenBao, all off on c1](0015-one-keycloak-realm-name-brokered-sign-in-and-openbao-vault.md) | proposed | 2026-12-06 |
| SPEC-0016 | [Rehearse the VPS cutover and the Starter-Hub image in CI, and draft Paperclip on the tailnet and a Caddy and Traefik comparison, with nothing live](0016-vps-ci-rehearsals-and-starter-hub-checks.md) | proposed | 2026-12-17 |
| SPEC-0017 | [Clear the docs' contradictions, guard decision-record citations in CI, keep every decision in this register, and draft Starter-Hub's move to its own repository, with every owner step left as a draft](0017-docs-contradictions-adr-guards-and-repo-boundaries.md) | proposed | 2026-12-07 |
| SPEC-0018 | [Close the post-deploy audit's central-hub items, with figures at 13 px or more and live counts, the remaining doc fixes, a real OpenBao in CI, and c1's apps rolled to 374f43ca on an idempotent loop schema](0018-g9-closing-svgs-docs-openbao-ci-and-c1-roll.md) | proposed | 2026-12-16 |
| SPEC-0019 | [Test the OpenBao UI and its OIDC sign-in route in a real OpenBao, and Starter-Hub's Connections card in a real browser, in CI](0019-openbao-route-and-starter-hub-ui-ci-tests.md) | proposed | 2026-12-07 |
| SPEC-0020 | [Turn on loop-engine's box tokens, box terminal and Paperclip adapter on c1, raise its run limit to 8, and roll c1's apps to 0b0a7b98](0020-c1-switches-box-tokens-tty-paperclip-and-concurrency.md) | proposed | 2026-12-07 |
| SPEC-0021 | [Accept the proposed decision records and apply the owner-review drafts, and keep CC0 and MIT brand marks in the seven platform drawings](0021-accept-adrs-and-enable-platform-brand-logos.md) | proposed | 2026-12-07 |
| SPEC-0022 | [Remove Starter-Hub's code and CI from central-hub now that its own repository's CI passes, and keep the rebuild script's stage list and --fit tested here](0022-remove-starter-hub-after-standalone-repo-ci-pass.md) | proposed | 2026-12-07 |
| SPEC-0023 | [Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname](0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) | proposed | 2026-12-07 |
| SPEC-0024 | [Seed loop-engine's starter workbench on c1 at each pod start, with the app's idempotent, keyless seed-starter](0024-c1-loop-engine-starter-workbench-seed.md) | proposed | 2026-12-07 |
| SPEC-0025 | [Move portable Hermes across VPS, c1, and GKE with scoped c1 cutover and nightly restore drill](0025-portable-hermes-k8s-move-cutover-and-restore.md) | proposed | 2026-12-22 |
| SPEC-0026 | [Run ephemeral containerized self-hosted GitHub Actions runners with egress-only isolation](0026-ephemeral-container-self-hosted-runners.md) | proposed | 2026-12-26 |
| SPEC-0027 | [Encrypt OpenTofu state with native AES-GCM and migrate controller roots to GCS](0027-encrypted-gcs-opentofu-state.md) | proposed | 2026-12-26 |
| SPEC-0028 | [Streamline agent-box applies, wire shared-brain Split DNS, and guard tailnet SSH users](0028-box-apply-memory-split-dns-and-tailnet-ssh-guard.md) | proposed | 2026-12-26 |
| SPEC-0029 | [Author vendor-native Azure AI Landing Zone spoke OpenTofu blueprint](0029-azure-ai-landing-zone-spoke-blueprint.md) | proposed | 2026-12-26 |
| SPEC-0030 | [Provision workbench-01 isolated branch previews and opt-in burst worker](0030-workbench-previews-and-burst-worker.md) | proposed | 2026-12-26 |
| SPEC-0031 | [Opt-in VPS Hermes/OpenClaw pull worker for loop-engine /workbench/harness](0031-vps-hermes-openclaw-harness-worker.md) | proposed | 2026-12-29 |
