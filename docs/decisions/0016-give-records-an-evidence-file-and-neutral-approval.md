---
id: D-0016
title: Cite each decision record's research batch and key sources inline, and record the owner's approval and reasons in neutral words
status: accepted
date: 2026-10-23
decision-makers: [owner]
proposed-by: drafting-agent
consulted: [reviewing-agent]
waits-on: [D-0001, D-0006]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-10-23T04:25:01Z
  approved-commit: 0885430a6de4cff9bc8298ce99c13c808fc5ecfd
  approval-ref: cmsg_01X43rfNYp4H1dL1V2dkfkwNYHFBd31VZNpvPgikzphyKP
  approval-names: "PR #25 and head 0885430"
  check: the drafting agent read the message in the project thread at 2026-10-23T04:25Z; it names PR jonhill90/central-hub#25 and head 0885430 itself. An independent check by a reviewing agent is still to do.
  merged: "PR #25 merged at 2026-10-23T04:26Z as c0c5b17, with this evidence commit on top of the approved commit"
revisit-when: a knowledge system is chosen that should hold research and approvals; per-agent identities make GitHub approval the proof (Activation gate item 1); a record's inline evidence is found to state something its research did not find; or a record's sources outgrow its More Information section
---

# Cite each decision record's research batch and key sources inline, and record the owner's approval and reasons in neutral words

## Context and Problem Statement

The research behind each decision record lives in a private research repository and in project files. This repository is public. Of the 14 records on `main` at 05a48ff, 13 point to research a public reader cannot open: the private repository returns "not found" to an outside request. That repository is also expected to go away once the knowledge and documentation systems exist (D-0012, "Not decided here").

The records also quoted the owner's chat messages word for word. 13 of 14 record bodies did so, and every `accepted-evidence` block held a `quote:` field.

On 2026-10-23 the owner asked for two changes. The research the records rely on should be included in this repository, with nothing invented. The records should stop quoting the owner, and should state what the owner asked or decided in a neutral, professional tone. An earlier request from 2026-10-12, to remove references to private, machine-local material from the records, points the same way. The same day the owner asked for evidence files to sit in a directory of their own, so that the decisions folder holds only records, and chose `docs/research/` at 04:33 UTC on a decision card that offered four places. On 2026-11-04 the owner chose to rename it `docs/evidence/`, so that "research" names only the knowledge store.

On 2026-11-30 the owner accepted option O4 = C (conversation://69fc0603-373b-4067-a717-b3fedf1da53d): the `evidence/` and `explanations/` folders give way to one living `docs/reference/` folder (D-0012, D-0026), and each record carries its research provenance inline instead of in a second frozen file.

This record decides what a decision record carries about its research, and how it records the owner's approval and reasons.

## Decision Drivers

- **Readable in public.** A reader of this repository can see what a decision rests on without access to anything private.
- **Nothing invented.** Every line of evidence comes from research that already exists.
- **No private material** (CLAUDE.md rule 4). Research files hold the owner's words, chat ids and other private details.
- **Neutral tone.** Published guidance asks for records that are factual and plain: Nygard's context is "value-neutral", and Azure Well-Architected asks for records that are "pithy, assertive, on-topic, and factual".
- **The decisions folder holds records only.** A reader listing `docs/decisions/` sees one file per decision and the index.
- **Each record stands alone.** Azure Well-Architected says extra material can be linked, "but the decision must be clear and stand alone without that material".
- **Replaceable** (REQ-0011).

## Considered Options

1. **One evidence file per record**, built only from the existing research, with public references.
2. **Inline evidence:** each record names its research batch, its method and checks, and its key public sources in its own More Information, with no second file.
3. **Copy the research folders** into this repository.
4. **Keep links to the private research.**

## Decision Outcome

Chosen option: **2**. On 2026-10-23 at 04:11 UTC the owner chose to write this as a decision record, on a decision card that offered options 1 to 3, and accepted it on 2026-10-23 at 04:25 UTC with option 1. On 2026-11-30 the owner accepted option O4 = C, which moves the record to option 2 and retires `docs/evidence/` (conversation://69fc0603-373b-4067-a717-b3fedf1da53d).

```mermaid
flowchart LR
  R[Research batch<br/>private archive] -->|batch ID, method, checks| D[Decision record<br/>short, neutral, no quotes]
  D -->|More Information cites| P[Public sources<br/>with fetch dates]
  A[Owner's approval message<br/>private chat archive] -.->|time, commit, what it named| D
```

*In words:* each record names the research batch it rests on, with the method, the checks and the key public sources, in its own More Information section. A reviewing agent traces each of those lines to the batch before the record is accepted. The record states the owner's request and approval as facts with dates; the owner's own words stay in the private chat archive.

### Rules

1. **Inline evidence.** A record that rests on research names it under More Information, in an `Evidence` line that gives:
   - the research batch ID (`RB-NNNN`, D-0015), with any batch behind it;
   - in one sentence, the method and the checks that were run, with their numbers where the batch has them (for example, a recall check or a claim check);
   - the key public sources the decision relied on, by name, with a locator and fetch date where the record quotes them.

   The line is written with the record, or later by a correction under D-0006. There is no separate evidence file and no `docs/evidence/` folder. Polished pages on how the system works or is run go in `docs/reference/` (D-0026), not under a record.
2. **No research, no batch.** A record that rests on no research batch says so in one line under More Information, and names what it rests on instead.
3. **Nothing invented.** Every batch ID, number, quote and source in a record comes from a file that already exists in the batch: a ledger row, the synthesis or a check. Before the record is accepted, a reviewing agent checks every such line against the batch and lists anything it could not trace. Lines it cannot trace are removed.
4. **No private material.** A record holds no owner quotes, chat ids other than `approval-ref`, machine paths, hostnames or addresses. Published sources may be quoted.
5. **The owner's words.** A record never quotes the owner. It states the owner's request, answer or reason in neutral third person, with its date, for example: "On 2026-10-22 the owner asked for a map of document kinds for every scenario." The owner's exact words stay in the private chat archive.
6. **Approval block.** In D-0001's field contract, `accepted-evidence` is:

   ```yaml
   accepted-evidence:
     approved-by: owner
     approved-at: <UTC timestamp of the approval message>
     approved-commit: <full SHA of the approved head>
     approval-ref: <message id in the owner's chat archive>
     approval-names: <what the message named, e.g. "PR #19 and head ffd8dca">
     check: <who confirmed the message names that PR and head, and when>
     merged: <who merged, and when, or "not yet">
   ```

   `approval-ref` keeps the message id because it is the one exact key into the chat archive. It opens nothing without the owner's account, so it is not a private value under CLAUDE.md rule 4. It does tie the record to one chat product's ids; when the archive moves to another store, a correction can replace the id with that store's key.

   This follows the published processes read, none of which quotes the approver. Python's PEP 1 records a date linked to the decision post, Kubernetes KEPs list approvers by handle, and AWS adds "a timestamp, version, and list of stakeholders". The block gives up one reason for a verbatim quote, that the proof would not depend on a link staying live: a public reader now sees the facts but not the message. Until the Activation gate's per-agent identities exist, neither form is proof that an agent could not write. Both rest on convention plus a reviewing agent's check, as D-0001 says.
7. **Corrections that remove the owner's words.** D-0006 step 2 quotes the text before and after each change in the PR body. When the text removed is the owner's words, the PR body names where it was and a commit that still holds it, instead of copying it. Records and `CORRECTIONS.md` hold no before-and-after text. The approval of a correction (D-0006 step 6) is recorded with rule 6's facts (time, commit, message id, what the message named), never a quote.

### Consequences

- Good: a public reader sees what each decision rests on in the record itself, and can check each named source.
- Good: one file per decision, so nothing drifts between a record and a second file, and no link crosses folders.
- Good: records read as plain, factual documents, in the tone the published guidance asks for.
- Bad: a record carries less than a full evidence file did: the findings list, the limits and the full reference lists stay in the private batch. The largest research batch cites 859 public addresses, so the record has to choose the few it relied on.
- Bad: the "every line traced" promise is checked against private files, so a public reader has to trust the reviewing agent's check. A reader can still check each named source.
- Bad: the approval proof moves from a quote in the record to a pointer into a private archive.
- Bad: the old quotes and the removed evidence files stay in git history and in past PR text. This repository is public, and a commit cannot be un-published (CLAUDE.md rule 4). Removing them changes what a reader sees on `main`, not the history.
- Neutral: MADR keeps supporting material in the record's own More Information section, which is the form this record now uses.

### Confirmation

- A reviewing agent checks every inline evidence line against its batch before the record is accepted, and lists what it could not trace.
- A search of `docs/` finds no owner quotes and no `quote:` field.
- Every record either names its research batch under More Information or says in one line that it rests on no research.
- `docs/decisions/` has no subfolders, and no Markdown link under `docs/` points into an `evidence/` folder.

## Pros and Cons of the Options

### 1. One evidence file per record

- Good: the findings, the checks and the limits are all public.
- Bad: a second frozen file per record, which has to be built and checked, and a record and its evidence file sit in two folders, so each link crosses them.
- Bad: two places to read for one decision, and a second kind of frozen file that the docs checks have to pair with its record.

### 3. Copy the research folders

- Good: nothing is summarised, so nothing is lost.
- Bad: about 4.2 MB of Markdown, and every folder quotes the owner. Every file would need a privacy scrub first.
- Bad: D-0012 rule 6 keeps learning material out of `docs/`, so this would change D-0012.

### 4. Keep links to the private research

- Good: no work.
- Bad: public readers cannot follow the links, and the links stop working when the private repository goes away.

## More Information

- **Evidence:** research batch RB-0073, a survey of this repository's decision records and a rapid review of published decision-record guidance and open-source decision processes, with a claim ledger, a known-item recall check (17 of 20) and an independent check whose 14 fixes were applied before the record was written.
- **Worked example:** D-0006's More Information, which names its batch RB-0029 and its quote check inline.
- **Layout facts:** read on 2026-10-23 from public repositories: `backstage/backstage` at d723272 (`docs/assets/architecture-decisions/catalog-core-entities.png`, linked from `docs/architecture-decisions/adr005-catalog-core-entities.md`) and `adr/madr` at ba75bb1 (`docs/decisions/0008-example-table.png` and others, flat beside the records).
- **Exit path:** the evidence lines are plain Markdown inside each record. A later store can take them by copying each More Information section. The approval fields map one to one to the earlier quote form, except the quote itself, which stays in the chat archive.
- **Related records:** D-0001, D-0006, D-0012, D-0015, D-0026.
