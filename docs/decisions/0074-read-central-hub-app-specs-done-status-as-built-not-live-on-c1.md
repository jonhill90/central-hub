---
id: D-0074
title: Read a central-hub-app spec's done status as built and merged, not as live on c1, name the commit that built it, and record live proof and the owner's manual checks in this repository
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0007]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0074 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: central-hub-app adopts D-0007's spec status rules; a spec's done status is read as proof that something runs on c1; central-hub-app gets a status for live proof; or the owner starts ticking the manual checks in the specs themselves
---

# Read a central-hub-app spec's done status as built and merged, not as live on c1, name the commit that built it, and record live proof and the owner's manual checks in this repository

## Context and Problem Statement

This record covers a choice that central-hub-app's spec 0045 already made. Accepting it is the owner's call. Until then, central-hub-app's spec statuses follow that spec alone.

The owner approved spec 0045's Audit item 20 on 2026-12-06. Every spec from 0001 to 0044 had shipped but still read `proposed`. Spec 0045 set each to `done`, with `accepted-evidence` naming the commit that put the spec on `main` and `done-evidence` naming the commit that built it. Its decision log says that a spec's evidence names the commit that built it, read from `main`'s history.

Three facts at `b60a265` show that `done` there means built and merged, not proven:

- **Unticked manual checks.** Specs 0039 to 0050 are all `done`, and every item in each one's list of manual checks for the owner is unticked.
- **Not tested on a real system.** Each spec lists `[not tested]` items, such as a deployed facts-db, a real Kubernetes API server or a real provider.
- **No commit named.** Specs 0045 to 0050 give their `done-evidence` as "This spec's pull request" and a branch name, not a commit.

For this repository's own specs, D-0007 rule 11 says `done` means the change is finished and its acceptance criteria pass. Rule 12 says only the owner's accepted pull request moves a status past `proposed`. D-0007 does not govern central-hub-app's specs, and D-0008, which covered decision records only, was rejected on 2026-12-07. A reader of a `done` spec on c1 cannot tell whether it runs there.

## Decision Drivers

- **A status means one thing** to a reader in either repository.
- **Live proof is about c1,** which this repository runs.
- **No rewrite of history:** spec bodies stay frozen.
- **Evidence a reader can check:** a commit, not a branch that may be deleted.

## Considered Options

1. **`done` means built and merged with its commit named.** Live proof and the owner's manual checks are recorded in this repository's runbooks and records.
2. **Apply D-0007 rules 11 and 12 to central-hub-app's specs.** `done` waits until every acceptance criterion passes, manual ones included, and the owner moves each status.
3. **Add a status for live proof** in central-hub-app, such as `live`.

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  S[central-hub-app spec<br/>status done] -->|names| C[commit that built it]
  C -->|pin roll PR here| V[c1 values pin]
  V -->|owner's go, runbook step| P[live proof and manual checks<br/>recorded in this repository]
```

*In words:* a `done` spec names the commit that built it. That commit reaches c1 through a pin change in this repository. Proof that it runs, and the owner's manual checks, are recorded here, in the runbook step that turned it on or in the record that covers it.

### Rules

1. **`done` in central-hub-app means built and merged.** It is never read as live on c1.
2. **`done-evidence` names a commit.** Specs 0045 to 0050, which name a branch, are given the commit from `main`'s history in a correction to central-hub-app. That correction does not change a spec's body.
3. **Live proof lives here.** When a feature is turned on for c1, the runbook step that turns it on says what was checked and when, as `run-loop-engine-on-c1.md` does for each switch.
4. **The owner's manual checks are recorded where they are done.** A check the owner makes on c1 is recorded in this repository's runbook or record for that feature, not by ticking the frozen spec.
5. **Decisions stay out of specs.** An architecture choice that a central-hub-app spec makes gets a record in this repository, as D-0068 to D-0073 do for specs 0039 to 0050.

### Consequences

- Good: a reader knows that `done` there is a build fact, and where to look for live proof.
- Good: no frozen spec is reopened.
- Bad: two places to read for one feature: the spec for what was built, and this repository for what runs.
- Bad: central-hub-app's `done` keeps a different meaning from D-0007's `done` here.

### Confirmation

- central-hub-app's `scripts/check_docs.py` allows the spec statuses spec 0045 names.
- In this repository, each c1 switch's runbook step names the go and the check, as `run-loop-engine-on-c1.md` does.

### Exit path

Option 2 or 3 can replace this at any time: they need only a status rule in central-hub-app's checker and a pass over its specs' statuses. Nothing here depends on the meaning of `done`.

## Pros and Cons of the Options

### 2. D-0007's rules in both repositories

- Good: one meaning of `done` everywhere.
- Bad: specs 0001 to 0050 would go back from `done` until their manual checks are made, and every status change waits on the owner.

### 3. A status for live proof

- Good: the spec itself shows whether it runs.
- Bad: a frozen spec's status would follow c1's state, which changes with each pin and switch, and c1 is this repository's to describe.

## More Information

- Sources: `central-hub-app` `docs/specs/0045-ui-secret-vault-and-ontology-projection.md` and the front matter and manual check lists of `docs/specs/0039-multi-agent-work-coordination-and-task-board.md` to `docs/specs/0050-living-knowledge-graph-visual-dictionary-box-builder-and-execution.md`, read at commit `b60a265`; this repository's [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md), D-0007 rules 11 to 13.
- Diagram: above.
