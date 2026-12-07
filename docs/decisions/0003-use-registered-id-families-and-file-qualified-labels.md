---
id: D-0003
title: Use a few registered global ID families; write every other label with its file name
status: accepted
date: 2026-10-12
decision-makers: [owner]
proposed-by: drafting-agent
consulted: [research-agents]
waits-on: [D-0001]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-10-12T05:24:34Z
  approved-commit: 426ba8fe09c25d09a53d4578499374b1029bf8c2
  approval-ref: cmsg_01X43rfNYp4H1dL1V2dkfkwN1Gnn97mj1fpLXFxgZq2sb9
  approval-names: "PR #4 by context; it answers the agent's request to review PR #4 and accept again (05:21Z), sent after commit 426ba8f"
  check: "the drafting agent read the message in the project thread at 2026-10-12T05:24Z, and the recorded wording matched its opening sentences. It answers \"look at PR #4 and write accept again\" (same thread, 05:21Z), sent after the diagram commit 426ba8f. An earlier one-word acceptance at 05:19:35Z predates the diagram, so it is not counted. An independent check by a reviewing agent is still to do."
  merged: "PR #4 merged at 2026-10-12T05:25Z as aa8ac8c, with this evidence commit on top of the approved commit"
revisit-when: a family needs numbers faster than one owner can hand them out; agents start citing local labels across repos often enough that they need global IDs; a tool, knowledge system, requirements tool or task tracker is adopted that brings its own ID scheme; a second tracker is synced into the notebook; tasks get a second numbering owner; a search finds a requirement cited in another form; the standards register moves out of this repo, or a second kind of standard needs its own family; or the registry grows past about 10 families
---

# Use a few registered global ID families; write every other label with its file name

## Context and Problem Statement

On 2026-10-12, after reading a table of IDs, the owner asked what the ID system was for and why it was needed. No ID system existed. Each agent had made up labels inside the file it was writing, and those labels now clash across files.

The research batch (RB-0003, run after the owner chose to run it at 02:45 UTC) measured the problem:

- About 75 ID families. About 50 of them restart at 1 in each document.
- **21 labels clash.** `P1` has 7 meanings, and two of them are in the same file. "ADR 0001" names 3 different records.
- Every clash uses a one-letter prefix. No prefix of two or more letters clashed, for example `D-`, `SRC-`, `FD`, `WP-` and `AG`.

The owner's records already require stable IDs but never say how:
- Research `99-meta/REQUIREMENTS.md:103`
- Research `99-meta/KNOWLEDGE-CONTRACT.md:7`
- (agent-estate `contract.md:23` and `inmaps-spec.md:44` say the same, but agent-estate is back-burnered (the owner, 2026-10-12), so they are cited as ideas mined, not as grounding.)

Three families in the registry have their own history, and their rules are held here:

- **Standards.** On 2026-10-21 the owner asked whether the project needs a system for its standards, and at 02:00 UTC said yes to one standards register, a subsystem of system 2 Organization. Standards are cited across files, repos and chats, for example by AGENTS.md, by check scripts and by decision records, so rule 1 gives them a global ID. On 2026-10-22 at 02:48 UTC the owner chose `STD-NNNN` from four ID options: a number only, the topic inside the ID (`STD-NAME-01`), file labels only, or reusing `D-NNNN`.
- **Requirements.** Requirements are kept in one register in the Research repo and cited from this repo, from chats and from each other. On 2026-10-23 the owner said the requirement ID format then in use had been made up by agents and had never had the scrutiny other choices got. Research batch RB-0072 found that an agent coordinator wrote that format on 2026-10-06, before this project existed; that it had no dash and two digits, unlike the other families; and that its two-letter prefix clashed with NIST SP 800-53's Supply Chain Risk Management controls (`SR-3`) and, under rule 2, would block any future prefix starting with those letters. The owner chose `REQ-0000` style at 03:38 UTC, because a format already in use is no reason to keep it in a system that is still almost greenfield.
- **Tasks.** Tasks are one note each in the notebook's task kind, `01-notes/01t-tasks/`, and the backlog is a state (every task not `done`), not a list (ORGANIZE 1.22). On 2026-11-09 at 01:18 UTC the owner asked for a task label that says what it is, and that is ready for tasks synced in from third-party trackers such as Linear or GitHub issues. The owner accepted `TASK-NNNN` at 01:31 UTC; the prefix, keeping the numbers and the reference field's shape were agent picks.

## Decision Drivers

- **One label, one thing:** a reference must land on exactly one item (REQUIREMENTS.md:103).
- **Many agents write in parallel:** two agents must never hand out the same number.
- **The owner can read and say it:** IDs that the owner sees must be short and recognisable.
- **Nothing breaks:** an existing reference keeps landing on its item.
- **Replaceable:** everything this decision creates can be swapped out later.
- **Follow established practice** where it exists (evidence, findings 2 and 3).
- **One shape for every cited ID:** a prefix, a dash and four digits (`D-0007`, `REQ-0022`, `STD-0001`, `RB-0077`, `RM-0033`, `TASK-0012`).
- **An ID that never has to change:** a word label or another tracker's key can change when its item changes or moves; a number from one sequence does not.

## Considered Options

1. **Hybrid:** a few registered global families, and file-qualified local labels for everything else.
2. **File-name qualification only:** no global IDs at all.
3. **Namespaced types:** `platform:PRD-R001`, from the Research documentation-contract draft that was never accepted.
4. **Opaque or time-based IDs:** ULID, UUIDv7 or timestamps.

## Decision Outcome

Chosen option: **1, the hybrid.** It is the only option that meets all six drivers (evidence, "How the decision used it").

### The rules

```mermaid
flowchart LR
  subgraph G["Global IDs (say them anywhere)"]
    R["Family registry<br/>D- REQ- STD- RB- RM- TASK-"]
  end
  subgraph L["Local labels (everything else)"]
    F["FILE#LABEL<br/>e.g. LIVE-PARAMETERS#S1"]
  end
  D1["Draft<br/>no number"] -->|owner numbers it| N["D-0007<br/>proposed"]
  N --> A["accepted"] --> S["superseded<br/>kept, never reused"]
  F -. promoted .-> N
```

1. **Global IDs are only for things cited across files, repos and chats.** These are the registered families:

   | Family | Pattern | Example | Home register | Who numbers it |
   |---|---|---|---|---|
   | Decisions | `D-NNNN` | `D-0007` | central-hub `docs/decisions/` | Set by D-0001: the number is assigned when the PR opens |
   | Requirements | `REQ-NNNN` | `REQ-0022` | Research `99-meta/REQUIREMENTS.md` | The requirements register owner: the next number is assigned only after the owner says yes to the wording |
   | Standards | `STD-NNNN` | `STD-0001` | central-hub `docs/standards/` | The standards register owner: the number is assigned when the standard's PR opens |
   | Research batches | `RB-NNNN` | `RB-0077` | Research `99-meta/BATCHES.md` | The batch register owner: the number is assigned when the batch's SPEC.md is written |
   | Research methods | `RM-NNNN` | `RM-0033` | Research `01-notes/01r-research/research-methods-crawl/methods/inventory.json` | The methods catalogue owner: the number is stored with the method and assigned only after the owner says yes to adding it, never from its place in the list |
   | Tasks | `TASK-NNNN` | `TASK-0012` | Research `01-notes/01t-tasks/`, one note per task | The task owner: the number is assigned when the note is added, whatever tracker the task came from ("Family rules" below) |

   A sources family is left out on purpose. Whether sources need a global family goes to the owner later, as its own question.

2. **One family registry.** The table above is the family registry.
   - A new family, or a change to a row (its home, who numbers it, or closing the family), is made only with the owner's approval, by its own decision record. That record's PR updates the row here.
   - A new prefix must have at least two characters and must not equal or start with an existing one, ignoring case.
3. **Number late, with one owner per family.** A draft has no number and is cited by its file path (`D-TBD`, `REQ-TBD`, `STD-TBD`, `RB-TBD`, `RM-TBD`, `TASK-TBD`). Check that the number is unique before merging. Outside rule 5, a number never changes after it is assigned.
4. **Everything else is a local label.** Outside its own file, write it with the file name: `LIVE-PARAMETERS#S1`. A bare one-letter label outside its own file is a mistake that reviewers flag.
5. **An assigned ID changes only during Foundation.**
   - Until the Activation gate passes, the owner may approve changing an agent-made ID or label. The new ID is then written in every live file in central-hub, the Research repo and the project files, so the files read as if it had always been used. Records hold no note of the ID used before.
   - Each change is one line in [`CORRECTIONS.md`](CORRECTIONS.md), with the date and the owner's approval; the Research repo and the project files keep their own log for their files. Git history keeps the rest.
   - Records of what was said are never changed: the chat archive, captured transcripts and git history stay as they are.
   - Accepted decision records are corrected in place under D-0006, because a changed ID does not change any decision. Each correction PR lists every change, and the owner approves it by PR number and head SHA.
   - After the Activation gate passes, an assigned ID never changes.
6. **Never delete an ID, and reuse one only as D-0004 allows.** A superseded or withdrawn item keeps its ID, its status and a link to whatever replaced it. A decision record folded into another record frees its number. The next new decision record takes it (D-0004), and [`CORRECTIONS.md`](CORRECTIONS.md) lists it with the record it was folded into and the record that now holds it. A retired method stays in the catalogue, marked `deprecated` or `replaced by RM-NNNN`. A done task keeps its number and its note. D-0004 sets the Foundation exceptions for void IDs and folded decision numbers.
7. **Keep meaning out of the number.** The prefix names the family and nothing else. Status, topic and owner go in front matter or in the register's columns. A batch that continues another says so in its SPEC.md ("follows RB-0006"), not in its number.

### Family rules

- **Standards (`STD-NNNN`).** One standard has one ID, separate from the decision that set it: one decision can set several standards, and a standard can change while its decision stays as history. The ID carries no topic, so a standard keeps its ID when its topic, owner or wording changes.
- **Requirements (`REQ-NNNN`).**
  - Every requirement has one ID with four digits. Its number is assigned only after the owner says yes to the wording, and it is the next free number.
  - A void requirement keeps a tombstone line in the register (D-0004 rule 5).
  - The register check (`check_register.py` in the Research repo, with its tests) fails on a requirement ID that is not in `REQ-NNNN` form, in the register or in the project instructions.
- **Tasks (`TASK-NNNN`).**
  - Every task has one, wherever it came from, and the next new task takes the next free number. In prose, the title goes next to the number, for example `TASK-0057 (repo layout)`.
  - One sequence for every source: a task synced in from another tracker gets the next free `TASK-NNNN` too, and its source key never becomes its notebook ID.
  - Other trackers' keys go in `external-refs`, a list of `<system>:<key>` strings in the task's front matter, such as `github:jonhill90/central-hub#101` or `linear:CEN-123`. A task made in the notebook has `external-refs: []`. The front matter key `source` keeps its meaning (where the task was first written down).
  - Exit path: if tasks move into another tracker for good, each task moves once and takes that tracker's key. `external-refs` already holds the mapping from `TASK-NNNN` to the new key, so citations still lead somewhere, and the `TASK` family is then closed in the registry by its own record.

### Consequences

- Good: today's 21 clashes stop spreading.
- Good: parallel agents cannot collide, because each family has one owner who hands out numbers.
- Good: a family's home can move by editing one registry row.
- Bad: local references get longer (`LIVE-PARAMETERS#S1` instead of `S1`).
- Bad: the registry is one more table to keep current.
- Bad: `STD-0001`, `REQ-0022` or `TASK-0012` does not say what it is about without a lookup, so in prose the title travels with the number.
- Bad: during Foundation, a changed ID has to be written in every live file in three places, with the owner's approval each time (rule 5).
- Bad: a sync tool has to keep a task's `external-refs` current; until one exists, they are written by hand.

### Confirmation

- A reviewing agent checks each new record and Library file for:
  - bare one-letter labels outside their own file;
  - a global ID that is not unique;
  - a prefix that is missing from the registry.
- Until a script exists, this is a review step, not CI.
- A reviewing agent checks each new standard for a unique `STD-` number, and checks that no ID carries a topic.
- A search of every live file finds requirement IDs only in `REQ-NNNN` form, and the register check fails on a requirement ID in any other form.
- Every task note has a `label` that matches `TASK-\d{4}`, no two are the same, and every note has an `external-refs` list.

### Exit path

The IDs are plain text in Markdown. Dropping a family is a search and replace logged under "ID changes" (D-0003 rule 5); its tasks rule already names the way out for tasks.

## Pros and Cons of the Options

### 1. Hybrid
- Good: meets all six drivers. It matches what all 18 checked projects do: one owner numbers late, and numbers are never renumbered (evidence finding 3).
- Bad: two kinds of reference to learn, global and local.

### 2. File-name qualification only
- Good: no counter, no registry, nothing to migrate.
- Bad: file names are not unique (three `SPEC.md` files each have a `Q1`). Files move (LIBRARY.md:18 keeps an old-path column). Moving an item to another file changes its ID. The references are long to say. It also contradicts D-0001's "Permanent ID".

### 3. Namespaced types (`platform:PRD-R001`)
- Good: its lifecycle rules match practice (evidence finding 7).
- Bad: no rule for parallel minting and no registry. The parent is built into the ID, so `SPEC-001-B01` breaks if the item moves. ARK discourages project acronyms in prefixes.

### 4. Opaque or time-based IDs
- Good: no collisions, even offline.
- Bad: the owner cannot read or say them. They are fine as machine aliases underneath, but not as the IDs the owner sees.

### Options for the family formats

- **Standards.** Chosen: `STD-NNNN`, numbered by one owner. The topic inside the ID (`STD-<TOPIC>-NN`) breaks rule 7, and moving a standard to another topic would change its ID. File labels only break rule 1 once AGENTS.md or another repo cites a standard. Reusing `D-NNNN` mixes standards with decisions, though one decision can set several standards.
- **Requirements.** Chosen: `REQ-NNNN`, written the same way in every live file during Foundation (rule 5). `REQ-NNNN` for new citations only, with each row also keeping its earlier ID, changes no existing file but leaves two live names per requirement. Keeping the agent-made format changes nothing but keeps a format the owner never chose, the NIST clash and the blocked prefixes.
- **Tasks.** Chosen: `TASK-NNNN` with other trackers' keys as references. `TK-NNNN` is shorter but less readable. A note id alone (sixteen digits, such as `2026110723150058`) is hard to say or type in chat and gives no hint that it is a task. The source tracker's own key as the ID needs no mapping, but puts two ID shapes in one list, changes when the item moves in its own tracker, and lets two trackers clash. A backlog label reads wrong on a task that is done.

## More Information

- **Evidence:** research batch RB-0003, with the family batches RB-0072 (requirements) and RB-0174 (tasks): an inventory of every ID family, a practice review, 18 projects and an independent design.
- Source limit: this environment blocked several primary sites (w3.org, ietf.org, doi.org and others), so those claims are search-summary only and are labelled.
- Reported, not fixed (agent-estate is back-burnered; noted only for whoever revives it):
  - agent-estate `register.go:571-591` may reuse a deleted `SRC-` number. Inferred from the code, not tested.
  - INMAPS has two 12-digit note-ID shapes that can look identical.
- **Family evidence:** the same file, "Findings for the family formats": batch RB-0072 (requirements) and batch RB-0174 (tasks). The standards family has no batch of its own and rests on findings 1 to 7.
- Related records: D-0004 (void and folded IDs), D-0006 (corrections), and the records that add a family here: D-0015 (research batches) and D-0018 (research methods).
