---
id: D-0069
title: Start live loop runs only behind loop-engine's live switch, keep each run in the mode it started in, and let an opt-in scheduler and the hub's own deterministic operational loops start runs, with a person's approval before a loop rolls work back, changes facts or reroutes agents
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0009, D-0068]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0069 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: a loop's script node is allowed to run a command in a live run; an operational loop writes outside the board, the runs, the runtime facts or the workbench's agent rows; a scheduled trigger runs live without a person starting it; the agents get identities of their own (the Activation gate); or a loop's spend passes what the owner set in the policy gate
---

# Start live loop runs only behind loop-engine's live switch, keep each run in the mode it started in, and let an opt-in scheduler and the hub's own deterministic operational loops start runs, with a person's approval before a loop rolls work back, changes facts or reroutes agents

## Context and Problem Statement

This record governs the gated live loop execution, opt-in scheduler, and deterministic operational loops built by central-hub-app's specs 0040, 0044, 0047, 0048 and 0050 on c1.

Before spec 0040, every run started from `/runs` was a dry run: stub executors, no model call. Spec 0040 added live runs through the workbench (agents, providers, keys, the policy gate and the usage ledger), behind a flag that is off by default. The flag is `serve --allow-live-workbench`. It also made each run keep the mode it started in, after an audit found that a live run could be resumed dry, with its judges passing work nobody reviewed.

The later specs built on it:

- **Spec 0044:** a lease on each run, so a crashed server frees its run, and engine judges, which compute blast radius and contradictions from the fact graph instead of asking a model.
- **Spec 0047:** an opt-in scheduler (`serve --enable-scheduler`) and three operational loops of the hub's own.
- **Spec 0048:** four more operational loops.
- **Spec 0050:** live plan delivery to the board, child runs for each ready task in a DAG wave, and a pass@k evaluation check.

Spec 0049 corrected the first two: the paper the loop graphs cite names none of these operational loops.

loop-engine now holds 19 loop definitions: twelve delivery graphs and seven operational ones (spec 0057 added the provenance, hook and zeroshot delivery loops to the sixteen before it). On c1, `liveWorkbench.enabled` and `scheduler.enabled` are both `true`, each since the owner's go of 2026-12-06, as the comments in `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` say. No record says what a live run may do, or what a loop may change without a person.

## Decision Drivers

- **No model spend and no change by default:** a fresh install starts dry and starts nothing on its own.
- **A check that did not run is never a pass.**
- **A person approves every rollback, fact change and rerouting a loop drafts**, and the write happens only if nothing moved since.
- **Reproducible:** a resumed run decides the same way in another process.
- **Cheap to turn off:** one flag each.

## Considered Options

1. **Gated live dispatch, an opt-in scheduler, and deterministic operational loops that pause for approval** (as built).
2. **Dry runs only.** Live work runs outside loop-engine, by hand or through `acpx`.
3. **Model-judged operational loops**, with no approval ask, that act on what they find.

## Decision Outcome

Chosen option: **1**.

```mermaid
flowchart LR
  P[a person<br/>/runs or loop_start] -->|POST /runs| D[dispatcher]
  S[scheduler<br/>--enable-scheduler] -->|claims trigger<br/>compare and set| D
  D -->|dry by default| R[run<br/>dry_run fixed at start]
  R -->|live only with<br/>--allow-live-workbench| G[policy gate and ledger<br/>key or harness worker]
  R -->|operational check| O[deterministic check<br/>over the stores]
  O -->|draft and its sha256| A[owner_approval ask]
  A -->|approved and unchanged| W[(board, runtime facts,<br/>agent rows)]
```

*In words:* a person or the scheduler starts a run through the same dispatcher. A run is dry unless it asks to be live and loop-engine runs with the live switch, and it keeps that mode for good. A live step goes through the policy gate and the ledger to a model key or a harness worker. An operational check is a rule over the stores, not a model. Before a loop rolls work back, changes facts or reroutes agents, it drafts its plan with a sha256 and stops at an approval ask. The write happens only when the plan, drafted again, has the same sha256.

### Rules

1. **Dry by default.** Without `--allow-live-workbench`, a request for a live run is refused with `403`. A run's `dry_run` is fixed when it starts, and a resume never changes it.
2. **A live step goes through the gate.** Each worker or judge names a workbench agent. Each live call reserves its slot in the policy gate, is priced or refused under a dollar cap, and is recorded in the ledger with the run's id. A refusal or failure is a crash or `BLOCKED`, never a pass.
3. **A key goes only to its own endpoint.** loop-engine checks a provider's key against the provider's endpoint when the provider is saved and again before the key is read. `LOOP_ENGINE_ALLOWED_PROVIDER_HOSTS` is the one escape, by host name.
4. **A live run runs no script command.** A script node in a live run is `BLOCKED`. The exceptions are the operational checks in `operational.py`, which read and write only loop-engine's own stores: the board, the runs, the runtime facts and the workbench's agents.
5. **A check that did not run is `BLOCKED`.** An engine judge or operational check without its store or its input never passes.
6. **The scheduler is opt-in and fires once.** A trigger is claimed by compare and set on its `next_run_at`, so two servers never start one firing twice. A missed firing is not repeated. A trigger's run is dry unless its payload says `dry_run: false` and the live switch is on.
7. **Some operational loops write only after approval.** saga-compensate, contradiction-resolve, ontology-evolve and topology-route (when asked to apply) stop at an `owner_approval` ask before they write. When the stores moved under the approved plan, they write nothing. Three write without that ask, within narrow bounds: task-dag-execute moves ready sub-tasks and links their runs, at most `max_parallel` at once; error-recovery resumes or restarts a failed run only for an expired lease or a policy block, and asks a person for any other cause; graph-evolve records one task on `/work`.
8. **Files change only by pull request.** ontology-evolve and graph-evolve record proposals as tasks on `/work`. A person merges any change to `ontology.json` or a graph file.
9. **The owner answers an `owner_approval` ask.** The code checks only that the caller is an admin. Until the agents have identities of their own, an agent in an admin group never answers one.
10. **A lease frees a crashed run.** A run's lease is renewed by its controller. A run whose lease ran out is failed only when its lock can be taken, so a live controller on another server is never failed under it.

### Consequences

- Good: nothing spends tokens or writes until a flag and a person allow it.
- Good: the operational loops cost nothing to run, and a test can pin each decision.
- Bad: on c1 both flags are on, so a scheduled trigger with `dry_run: false` runs live with no person at the moment it fires.
- Bad: rule 9 depends on discipline: the code admits any admin.
- Bad: topology-route can change which model every agent uses, after one approval.
- Bad: a reply longer than its reservation can still pass a dollar cap by its excess, as spec 0040 notes.

### Confirmation

- central-hub-app's tests for specs 0040, 0044, 0047, 0048 and 0050 cover the refused live start, the fixed `dry_run`, concurrent admissions, the single firing of a trigger, the stops for approval and the refused writes after a change.
- On c1, `/healthz` answers `live_enabled`, and `GET /workbench/schedules` answers `scheduler_enabled`.

### Exit path

Set `liveWorkbench.enabled` or `scheduler.enabled` to `false` in loop-engine's values. Runs are then dry, and no trigger fires on its own. To remove an operational loop, delete its graph file: `OpsExecutor` then never sees its checks. Live dispatch can move to another engine that takes the same graph files.

## Pros and Cons of the Options

### 2. Dry runs only

- Good: no model spend and no writes by loop-engine.
- Bad: every live step is a person's or an agent's work outside the record of the run, its gate and its ledger.

### 3. Model-judged operational loops, with no approval ask

- Good: less waiting on a person.
- Bad: a model's guess changes the board, the facts or the routing, with no plan a person saw and no way to pin the decision in a test.

## More Information

- Sources: `central-hub-app` `docs/specs/0040-security-hardening-gated-live-loops-and-task-dag.md`, `docs/specs/0044-acpx-meta-harness-leases-and-context-injection.md`, `docs/specs/0047-operational-loops-scheduler-and-open-weight-lane.md`, `docs/specs/0048-saga-ontology-evolve-and-topology-routing-loops.md`, `docs/specs/0049-brand-logos-connect-workspace-custom-marketplaces-and-work-epics.md` and `docs/specs/0050-living-knowledge-graph-visual-dictionary-box-builder-and-execution.md`, and `services/loop-engine/graphs/` (16 files), read at commit `b60a265`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`liveWorkbench`, `scheduler`); D-0009 for the harness worker a live step may use, and D-0068 for the board.
- Diagram: above.
