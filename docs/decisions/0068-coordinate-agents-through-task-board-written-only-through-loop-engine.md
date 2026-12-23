---
id: D-0068
title: Coordinate agents through one task board in facts-db's schema loop, written only through loop-engine, with each task changed at its version and its history kept in an append-only event log
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0027, D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0068 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: Paperclip starts holding work for a worker (D-0046 rule 14) and two queues hold the same work; the agents get identities of their own (the Activation gate); a task needs deleting; a second writer to schema loop is proposed; or the board moves to a tracker outside c1
---

# Coordinate agents through one task board in facts-db's schema loop, written only through loop-engine, with each task changed at its version and its history kept in an append-only event log

## Context and Problem Statement

This record governs the coordination board built by central-hub-app's specs 0039, 0040, 0043 and 0049 on c1.

Before spec 0039, the agents that build the lab had no shared queue. `/work` showed a read-only work graph built from files, so two agents could start the same task, and a handoff was a message that could be lost.

The owner asked for one live board on 2026-12-05, and spec 0039 built it:

- `loop.work_tasks` holds each task's state, changed in place at a `version`.
- `loop.work_events` is an append-only log of what happened to each task.
- loop-engine serves both under `/workbench/tasks/*`.
- hub-mcp's `work_*` tools and the web app's `/work` page use the same board.

Later specs built on it:

- **Spec 0040:** `depends_on` edges, with a cycle check, and `loop.workbench_changes`, an append-only trail of changes to agents, providers and models.
- **Spec 0043:** chat threads in `loop.chat_threads`, with append-only `loop.chat_messages`.
- **Spec 0049:** epics and sub-tasks through `parent_task_id` on `/work`.

The tables live in schema `loop` of c1's `apps/facts-db`, beside loop-engine's run checkpoints. No record here says that this board is the agents' coordination surface, who may write it, or how it sits beside Paperclip, which D-0046 rule 14 also sets up to hold work for remote workers.

## Decision Drivers

- **One place where work is claimed**, so two agents never hold one task.
- **History that cannot be rewritten:** who claimed, handed off or closed a task stays on record.
- **One writer:** the database is changed by one service, so its rules live in one place.
- **No new part:** the board uses the PostgreSQL that c1 already runs.
- **Replaceable:** another tracker can take the same interface.

## Considered Options

1. **A board in schema loop, written only through loop-engine** (as built).
2. **GitHub issues and projects** as the board.
3. **Paperclip as the board**, as D-0046 rule 14 sets it up to hold work.
4. **Files**, as the read-only work graph was before spec 0039.

## Decision Outcome

Chosen option: **1**.

```mermaid
flowchart LR
  W[web app /work<br/>signed-in admin] -->|change, actor from session| L[loop-engine<br/>/workbench/tasks/*]
  M[hub-mcp work_* tools<br/>admin caller] -->|change, loop-engine API token| L
  L -->|facts_loader<br/>no DELETE| T[(loop.work_tasks<br/>changed at a version)]
  L -->|facts_loader<br/>INSERT only| E[(loop.work_events<br/>append-only)]
  M -.->|facts_reader, SELECT| T
  M -.->|facts_reader, SELECT| E
```

*In words:* the web app and hub-mcp send every change to loop-engine. loop-engine signs in to facts-db as `facts_loader`, changes a task only at the version it read, and appends one event for each change in the same transaction. hub-mcp reads the board straight from the database as `facts_reader`, which can only read. Nothing deletes a task or changes an event.

### Rules

1. **The board is the agents' coordination surface on c1.** A task is claimed, handed off, released and closed there.
2. **loop-engine is the only writer.** The web app and hub-mcp change the board only through loop-engine's routes. hub-mcp may read it directly as `facts_reader`.
3. **A change is made at the version read.** A change that names an old version is refused with `409`. A claim is atomic: when two agents claim at once, one holds the task. A forced takeover needs a reason, and the event keeps it.
4. **History is append-only.** Triggers refuse `UPDATE`, `DELETE` and `TRUNCATE` on `loop.work_events`, `loop.workbench_changes` and `loop.chat_messages`. A task with events is never deleted: it is closed as `done` or `cancelled`. `facts_loader` has no `DELETE` on tasks.
5. **Agents are named by slug, not by key.** An outside harness can hold a task, and deleting an agent cannot break a task's history.
6. **Credentials are never stored.** Text shaped like a credential (a key's prefix, `Bearer` and a token, a private key block) is refused. A task names where a secret is kept, never the secret.
7. **Dependencies form a DAG.** A task names at most 20 tasks it waits on. A change that would close a cycle is refused inside its own transaction.
8. **The platform grants schema access.** The schema file grants table rights only where the roles exist. `USAGE` on schema `loop` and the migration on c1 are this repository's to apply.
9. **Paperclip stays separate from c1's board.** Under D-0046 rule 14, Paperclip on the VPS holds work only for OpenClaw and Hermes Agent, while this board remains the coordination surface for `/work` and `hub-mcp` (c1's `loop-engine` reaches Paperclip through `vps-egress` with `paperclip.enabled: true`). Before one queue replaces or merges with the other, a record decides how they reconcile.

### Consequences

- Good: two agents cannot both hold one task, and every handoff is on record.
- Good: one service holds the board's rules, and the readers cannot write.
- Bad: the actor of a hub-mcp change is whatever name the admin caller gives. Only the web app takes the actor from a signed-in session.
- Bad: the board and its history live only in c1's facts-db, so they are as safe as that database's backups.
- Bad: if Paperclip ever holds work, two queues could hold the same work (rule 9).

### Confirmation

- central-hub-app's tests for spec 0039 run on PostgreSQL 16. They check the atomic claim, stale-version refusals, refused changes to events and the grants.
- Its cross-service check `scripts/e2e_loop_mcp_facts.py` covers the "task board" path through hub-mcp and loop-engine.
- On c1: `\dp loop.work_events` in facts-db shows `facts_loader` with `SELECT` and `INSERT` only.

### Exit path

The store's interface is all that loop-engine calls: list, detail, create, update, claim, release, handoff and comment. Another tracker is one class with the same rules. To remove the board, export with `pg_dump -t 'loop.work_*'`, then drop the two tables. `/work` then shows the read-only work graph again.

## Pros and Cons of the Options

### 2. GitHub issues and projects

- Good: no table of ours to keep, with a web UI and history included.
- Bad: every change needs a GitHub token with write rights, which the agents share as one identity until the Activation gate. Claims are not atomic.

### 3. Paperclip as the board

- Good: D-0046 already runs it on the VPS to hold work for VPS agents, and c1 reaches it through `vps-egress` (`vpsEgressEnabled: true` in `hosts/kubernetes/home/c1/root/values.yaml`).
- Bad: it lives off-cluster on the VPS rather than in c1's `facts-db`, so `/work` and `hub-mcp` would depend on the tailnet egress hop for every task mutation; D-0046 rule 14 keeps Paperclip scoped to OpenClaw and Hermes Agent on the VPS.

### 4. Files

- Good: no database.
- Bad: no atomic claim, and a handoff can be lost between commits.

## More Information

- Sources: `central-hub-app` `docs/specs/0039-multi-agent-work-coordination-and-task-board.md`, `docs/specs/0040-security-hardening-gated-live-loops-and-task-dag.md`, `docs/specs/0043-persistent-chat-threads-and-coordination-graph.md` and `docs/specs/0049-brand-logos-connect-workspace-custom-marketplaces-and-work-epics.md`, read at commit `b60a265`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml`, `hosts/kubernetes/home/c1/root/values.yaml` (`vpsEgressEnabled`), D-0027 and D-0046 rule 14.
- Diagram: above.
