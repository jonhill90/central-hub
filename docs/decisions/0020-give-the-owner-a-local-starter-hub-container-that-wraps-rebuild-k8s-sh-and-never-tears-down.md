---
id: D-0020
title: Give the owner a local Starter-Hub container for day 0 that only wraps hosts/rebuild-k8s.sh, binds loopback, never tears down, and keeps an apply on prod off by default
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0048]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0020 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: Starter-Hub needs to run anything other than hosts/rebuild-k8s.sh; it is reached from anywhere but the owner's own machine; the rebuild moves off the script; the agents get identities of their own and an enforced approval (the Activation gate); or a prod rebuild from it is proven
---

# Give the owner a local Starter-Hub container for day 0 that only wraps hosts/rebuild-k8s.sh, binds loopback, never tears down, and keeps an apply on prod off by default

## Context and Problem Statement

The Kubernetes layer of a cluster is rebuilt by one script, `hosts/rebuild-k8s.sh` ([its runbook](../runbooks/rebuild-k8s-layer-with-one-command.md)). It runs from the agent box's `rebuild` and `rebuild-prod` wrappers, or from a controller set up by hand. To rebuild from a fresh machine, the owner first needs the controller tools at the pinned versions and the script's arguments.

On 2026-12-06 the owner's decision 4A asked for a starting point that does this. Spec [0014](../specs/0014-starter-hub-day0-bootstrap-container.md) describes Starter-Hub, and PR #1116 (merged as `de135b0c`) built it under `hosts/starter-hub/`; since 2026-12-07 it lives in its own public repository, [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub), and these rules moved with it unchanged ([D-0067](0067-move-starter-hub-out-of-central-hub-into-its-own-repository.md)). The spec is still `proposed`, and no record says what Starter-Hub may and may not do: it is a new place from which a rebuild of prod could start.

## Decision Drivers

- **Day 0 from a fresh machine:** the controller tools at pinned versions, one page, no hand setup.
- **One rebuild, not two:** nothing that can drift from `hosts/rebuild-k8s.sh`.
- **The approval rule** (`AGENTS.md` rule 1): a delete or teardown in prod and a host change need the owner's typed go; a page's confirmation is not one.
- **Nothing private in the image or the repository** (CLAUDE.md rule 4).
- **FOSS, no new dependency** (STD-0006).

## Considered Options

1. **A local container that wraps the script** (spec 0014 as built).
2. **Keep the agent box's wrappers only** and document a controller setup.
3. **A rebuild service on c1** with a web page.

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  O[the owner's browser] -->|127.0.0.1:8088<br/>one-time token| S[Starter-Hub container]
  C[(private config<br/>mounted read-only)] --> S
  S -->|fixed argv, no shell| R[hosts/rebuild-k8s.sh]
  R --> L[the lab<br/>dev by default]
```

*In words:* the owner opens Starter-Hub on their own machine's loopback address with a one-time token. The container reads the private config folder, mounted read-only, and starts `hosts/rebuild-k8s.sh` with a fixed list of arguments and no shell. The target is dev unless the owner picks prod.

### Rules

1. **It only wraps the script.** Starter-Hub reads the stage list from `hosts/rebuild-k8s.sh` and runs only `bash hosts/rebuild-k8s.sh <env-dir>` (with `--only <stages>` when the owner leaves some out) or, as a dry run, `bash -n` and dev's `--fit`. No Ansible, OpenTofu or Helm step of its own, and no shell.
2. **Never a teardown.** `--teardown` is never passed and the `teardown` stage is never offered.
3. **Dev and dry run by default; prod apply off.** An apply on prod needs a typed `prod <first 7 characters of the commit>` on the page and Starter-Hub started with `--allow-prod-apply`; without the flag it is refused. Neither replaces the owner's typed go for a host change in prod.
4. **Loopback only.** It binds `127.0.0.1:8088`; any other bind needs a token, and the container publishes only on the host's loopback.
5. **Private files stay outside.** The image holds no secret, inventory, key, tfvars or state. The owner mounts the config folder read-only; nothing is copied out of it.
6. **Output is redacted** before it is kept: keys, tokens, passwords and addresses.
7. **One run at a time**, cancellable.

### Consequences

- Good: a rebuild can start from a fresh machine with one container and a config folder.
- Good: no second rebuild to keep in step, and no teardown from a page.
- Bad: a second place a rebuild can start, beside the agent box's wrappers.
- Bad: `hosts/rebuild-k8s.sh` has no clean prod run in its runbook, so a prod apply from Starter-Hub is unproven; rule 3 keeps it off.
- Bad: the owner's machine holds the private config the run needs, as a hand-set controller does today.

### Confirmation

- The unit tests in [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub) (moved there from `.github/hosts-check/tests/test_starter_hub.py`, D-0067) check the stage parsing, the fixed argv, the refusals (teardown, unknown stage, prod apply without the flag), the bind and token rules and the redaction; `.github/hosts-check/tests/test_rebuild_k8s_fit_contract.sh` here checks that the script still has the shape that parsing reads (D-0067 rule 6).
- Spec 0014's done evidence records a dev run from Starter-Hub.

### Exit path

Stop using the container; the agent box's `rebuild` and `rebuild-prod` wrappers and a hand-set controller still run the same script. Archiving the `jonhill90/starter-hub` repository removes it with nothing to change here: central-hub keeps only the tests of the script's stage list and `--fit` (D-0067 rule 6).

## Pros and Cons of the Options

### 2. The agent box's wrappers only

- Good: nothing new.
- Bad: no way to start from a fresh machine without the box or a hand-set controller.

### 3. A rebuild service on c1

- Good: reachable from any of the owner's devices.
- Bad: a service on the cluster that can rebuild that cluster, with the lab's private config inside it; it fails when it is most needed.

## More Information

- Sources: spec [0014](../specs/0014-starter-hub-day0-bootstrap-container.md); `hosts/starter-hub/` until 2026-12-07, then [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub) (D-0067); PR #1116; [the rebuild runbook](../runbooks/rebuild-k8s-layer-with-one-command.md); `AGENTS.md` rule 1; D-0048.
- Diagram: above.
