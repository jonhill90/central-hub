---
id: D-0082
title: Run the pickup loop in central-hub-app
status: accepted
date: 2026-11-29
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0082 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: a live run against the real routines fails or shows the app is the wrong runner, or the owner changes this pick (it is an agent pick until they say otherwise)
---

# Run the pickup loop in central-hub-app

## Context and Problem Statement

This record is central-hub-app's D-0008, moved into this register under D-0008 with a new number. It was `proposed` there, with the owner as decider, and stays `proposed` here until the owner accepts it. "The app" below is central-hub-app. It is not this register's D-0008, which holds the one-register rule.

Something has to wake the agents' pickup workers when there is work. The owner stated that the agent box is the agents' machine, not a scheduler, and that the app is what this work is for. The decider is the owner; it is an agent pick until they say otherwise.

## Decision Drivers

- **The box is not a service host.**
- **One place for the lab's view:** the app already shows the lab and reads the notebook.

## Considered Options

1. Run the loop in the app.
2. A timer on the agent box.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. The loop that wakes the agents' pickup workers runs in the app (central-hub-app [spec 0013](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0013-pickup-loop.md)), not as a timer on the agent box.

Diagram: central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows the loop's outbound call.

### Consequences

- Bad: one more thing in the app that makes an outbound call (to the Anthropic routine API, only with a mounted token).
- Bad: wake tokens must reach the cluster through the secrets store; today they exist only on the box.

### Confirmation

- central-hub-app [spec 0013](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0013-pickup-loop.md) names the tests that prove the loop's decisions. Not proven: a live run against the real routines.

### Exit path

`loop.ts` is pure and takes the board and its memory as input. Another runner (a cron job, a cloud task) can call the same decisions, or drop them: set `HUB_LOOP` off and nothing runs.

## Pros and Cons of the Options

### Option 1: The app

- Good: the app is already the place that shows the lab and reads the notebook.
- Bad: an outbound call and tokens in the cluster.

### Option 2: A box timer

- Good: it works.
- Bad: it makes the box a service host.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0008-run-the-pickup-loop-in-the-app.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0008, created 2026-11-29, dated 2026-11-29 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0008-run-the-pickup-loop-in-the-app.md).
- The earlier migration map in spec 0017's owner-review drafts noted that the loop runs on c1 in dry-run mode with no record here, and proposed importing this record. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)). D-0069 governs loop-engine's live runs and scheduler, which are a different loop.
- Not proven: a live run against the real routines.
- Related: central-hub-app [spec 0013](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0013-pickup-loop.md); D-0038 (the secrets store the wake tokens would come through).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
