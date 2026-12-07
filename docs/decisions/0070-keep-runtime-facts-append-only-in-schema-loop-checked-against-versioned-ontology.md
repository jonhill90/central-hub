---
id: D-0070
title: Keep runtime facts append-only in schema loop beside the loader's facts, checked against one versioned ontology.json in git that the database holds only as a generated projection
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0026, D-0068]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0070 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the platform's loader stops emptying public.facts on each refill; a second writer of runtime facts is proposed; the ontology needs a removal, a rename or a new single-valued predicate; runtime facts need retiring or a cap on their chains; or the fact graph moves to a graph database
---

# Keep runtime facts append-only in schema loop beside the loader's facts, checked against one versioned ontology.json in git that the database holds only as a generated projection

## Context and Problem Statement

This record covers a decision that central-hub-app's specs 0041, 0045 and 0048 already built. Accepting it is the owner's call. Until then, the runtime facts and the ontology projection run on c1 with no decision record.

The fact graph is `public.entities`, `public.evidence` and `public.facts` in c1's `apps/facts-db`. The platform's loader refills these tables every six hours and empties them first. That works for facts the loader knows. It wipes what an agent learns while it works, and the receipt a delivered loop run proves. The graph also had no agreed list of kinds and predicates, and nothing showed two facts that disagree.

Spec 0041 added the following:

- `loop.runtime_facts`, an append-only table that no refill touches.
- An ontology, version 2.0, at `services/loop-engine/schemas/ontology.json`, with two byte-for-byte copies in hub-mcp and the web app. It names 14 entity kinds, 18 predicates (5 of them single-valued), 4 trust grades and 6 evidence kinds.
- Analysis over the merged graph: neighbours, paths, blast radius and contradictions.
- Three facts from each run that loop-engine takes to `DELIVERED`.

The owner approved spec 0045's Decision 8C on 2026-12-06: `ontology.json` stays the source, and the database holds a projection generated from it in `loop.ontology_meta`, `loop.ontology_kinds` and `loop.ontology_predicates`. Spec 0048's ontology-evolve loop proposes additive patches to the ontology.

## Decision Drivers

- **What agents learn survives a refill.**
- **One source for the vocabulary**, reviewed by pull request.
- **Trust is earned:** a fact graded measured live comes from a probe, a run receipt or a test's output.
- **Readers can tell where a fact came from:** every fact is labelled with its source.
- **History stays:** a fact is replaced by a newer one, never edited.

## Considered Options

1. **Append-only runtime facts in schema loop, checked against `ontology.json` in git, with a generated projection** (as built).
2. **Runtime facts written into `public.facts`**, beside the loader's.
3. **The ontology kept in the database as its source**, edited there.
4. **A graph database** for both.

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  J[ontology.json in git<br/>version 2.0] -->|sha256 differs:<br/>rebuild whole| P[(loop.ontology_*<br/>projection)]
  J -->|validate_fact| L[loop-engine]
  A[agents, admins,<br/>delivered runs] -->|assert| L
  L -->|INSERT only| R[(loop.runtime_facts<br/>append-only)]
  F[(public.facts<br/>refilled by the loader)] --> M[readers merge,<br/>each fact labelled]
  R --> M
```

*In words:* `ontology.json` in git is the only source of the vocabulary. loop-engine checks every runtime fact against it before appending it, and rebuilds the database's projection whenever the file's sha256 changes. Readers merge the loader's facts with the runtime facts and label each fact with its source.

### Rules

1. **Runtime facts live in schema loop only.** They never go into `public.*`, so the loader stays the only writer of its tables.
2. **Append-only.** Triggers refuse `UPDATE`, `DELETE` and `TRUNCATE` on `loop.runtime_facts`. A fact is replaced by a new fact that supersedes it, at most once, even when two writers race. `facts_loader` has `SELECT` and `INSERT` only.
3. **A runtime fact supersedes only a runtime fact** of the same subject and predicate. A contradiction with a loader's fact stays visible until the loader's source changes.
4. **Every fact is checked against the ontology** before it is kept: its kinds, predicate, domain, range, trust grade and evidence. A measured-live fact needs a probe, a run receipt or a test's output. Text shaped like a credential is refused.
5. **`ontology.json` in git is the source.** The projection in `loop.ontology_*` is rebuilt whole whenever the file's sha256 differs, and only that sync writes it. The three copies of the file are compared in central-hub-app's CI.
6. **The ontology changes by pull request only.** ontology-evolve proposes additive patches: new kinds, new many-valued predicates and wider domains. It proposes no removal, no rename and no new single-valued predicate. A person merges the change.
7. **The fact graph is working knowledge, not documentation.** D-0026 keeps the two apart, and a page in this repository carries its own sources.

### Consequences

- Good: a delivered run's receipt and an agent's finding outlive the next refill.
- Good: a SQL reader can join on the ontology's kinds and predicates and see which version it reads.
- Bad: two fact stores to merge in every reader, in three services.
- Bad: runtime facts are never retired, and a supersession chain has no cap.
- Bad: the runtime facts live only in c1's facts-db, so they are as safe as that database's backups.

### Confirmation

- central-hub-app's tests for spec 0041 run on PostgreSQL 16. They check the refused changes, the single supersession under a race, the grants, and the ontology's three copies.
- The tests for spec 0045 check that the projection is rebuilt only when it differs from the source.
- On c1, `GET /workbench/ontology` answers `in_sync` and the sha256 the database holds.

### Exit path

Stop passing the runtime facts store to loop-engine's dispatcher and server. Readers that find no table read the loader's facts alone. Export with `pg_dump -t loop.runtime_facts`, then drop the table. To drop the projection, remove the one call to sync it and drop the three `loop.ontology_*` tables. A graph database can take the same facts, since each row is self-contained.

## Pros and Cons of the Options

### 2. Runtime facts in `public.facts`

- Good: one table to read.
- Bad: the loader empties it on every refill, so the facts would be lost.

### 3. The ontology in the database as its source

- Good: no copies to compare.
- Bad: a change is no longer reviewed by pull request, and a hand edit could outlive a release.

### 4. A graph database

- Good: graph queries built in.
- Bad: a new part to run and back up on c1, for a graph that is still small.

## More Information

- Sources: `central-hub-app` `docs/specs/0041-knowledge-graph-engine-ontology-and-runtime-facts.md`, `docs/specs/0045-ui-secret-vault-and-ontology-projection.md` and `docs/specs/0048-saga-ontology-evolve-and-topology-routing-loops.md`, and `services/loop-engine/schemas/ontology.json` (version 2.0), read at commit `b60a265`; D-0026; D-0068 for schema loop's single writer.
- Diagram: above.
