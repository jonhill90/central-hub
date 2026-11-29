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

1. Branch per D-0002. Copy the template below to `docs/specs/YYYY-MM-<slug>.md`.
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

<!-- Kept by hand from each spec's front matter until the index generator covers specs. -->
| Spec | Status | Date |
|---|---|---|
| [Build the home lab from code and the first cluster c1](2026-10-home-lab-and-c1.md) | accepted | 2026-10-26 |
| [Let web traffic into c1's apps, with certificates browsers trust](2026-10-c1-way-in-for-web-traffic.md) | proposed | 2026-10-27 |
| [Move c1's apps and add-ons under Argo CD, with a runbook for each](2026-11-c1-apps-under-argo-cd.md) | accepted | 2026-11-08 |
| [Give the home lab its own certificate authority that survives rebuilds](2026-11-lab-pki.md) | proposed | 2026-11-08 |
| [Let c1's backups sign in to Azure with c1's own service-account tokens, so nothing has to renew a token](2026-11-c1-backups-without-a-renewed-token.md) | proposed | 2026-11-09 |
| [Pass the Activation gate, so a cluster may read central-hub](2026-10-activation-gate.md) | proposed | 2026-10-28 |
| [Rebuild c1 on its permanent choices and restore its apps from backup](2026-11-c1-rebuild.md) | accepted | 2026-11-11 |
| [Rebuild the lab's host, network and firewall layer on a test copy in dev before prod](2026-11-lab-test-copy.md) | proposed | 2026-11-18 |
| [Run the Central Hub web app on c1, built at pod start from a pinned commit](2026-11-central-hub-app-on-c1.md) | proposed | 2026-11-20 |
| [Run hill90-app on c1, built at pod start from a pinned commit](2026-11-hill90-app-on-c1.md) | proposed | 2026-11-28 |
| [Run hill90-app's knowledge manager on c1, beside its API](2026-11-hill90-knowledge-on-c1.md) | proposed | 2026-11-29 |
| [Run hill90-app's model router on c1, beside its API](2026-11-hill90-model-router-on-c1.md) | proposed | 2026-11-29 |
| [Run an S3 server (Garage) for hill90-app on c1, beside its API](2026-11-hill90-s3-on-c1.md) | proposed | 2026-11-29 |
| [Run hill90-app's MCP gateway on c1, beside its API](2026-11-hill90-mcp-gateway-on-c1.md) | proposed | 2026-11-29 |
| [Keep the lab's private inventory on the agent box, with one fixed wrapper to read and edit it](2026-11-private-values-on-the-box.md) | proposed | 2026-11-21 |
| [Tie a guarded apply's pass to the files the job reads, not to main's commit](2026-11-guarded-pass-on-job-inputs.md) | proposed | 2026-11-23 |
