---
id: D-0008
title: Keep one decision-record standard in central-hub and central-hub-app, accepted by the owner only, and cite a record across the two repositories with a repository prefix
status: proposed
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0001, D-0003]
supersedes: []
superseded-by:
revisit-when: a third repository starts keeping decision records; the agents get GitHub identities of their own and an approval GitHub enforces (the Activation gate); a decision-record tool is adopted that brings its own format or IDs; or the two repositories merge
---

# Keep one decision-record standard in central-hub and central-hub-app, accepted by the owner only, and cite a record across the two repositories with a repository prefix

## Context and Problem Statement

Two repositories keep decision records: this one (`docs/decisions/`, D-0001) and `jonhill90/central-hub-app` (`docs/decisions/`, its own D-0001 to D-0009, read at `b08a60c4`). They started from the same MADR 4 template and have drifted.

- **The same ID means two things.** central-hub D-0001 to D-0007 and central-hub-app D-0001 to D-0009 are different records, and so are STD-0001 and STD-0002. A bare "D-0009" in a chat, a notebook page or a spec that both repositories read points at two records.
- **Front matter differs.** central-hub-app records carry `kind`, `created` and `updated`, and this repository's schema (`.github/docs-check/schemas/decision.schema.json`) refuses any field it does not list.
- **Who accepts differs.** This repository's D-0001 says agents write only `proposed` records. Three central-hub-app records (its D-0005, D-0006 and D-0007) are `accepted` with `decision-makers: [agents]`.
- **The index and corrections differ.** This repository generates `ID | Title | Status | Waits on | Date` with `.github/docs-check/gen_index.py` and logs in-place edits in `CORRECTIONS.md`; central-hub-app generates `ID | Title | Status | Updated` with its own script and logs corrections inside its README.
- **Records are stale.** No record in either repository was written for the architecture that shipped from 2026-12-04 to 2026-12-06 (central-hub-app specs 0039 to 0048; this repository's #1113 to #1120). D-0009, D-0010, D-0014, D-0020 and D-0032, proposed with this record, start to close that gap.
- **D-0001's own text still names retired D-0042** as a way an agent may accept a record. D-0042 was retired on 2026-11-30 (CORRECTIONS.md), and the approval rule of 2026-12-01 (owner decision A1, `AGENTS.md` rule 1) does not let an agent accept a decision.

This record proposes one standard for both repositories. It decides nothing in central-hub-app by itself: that repository adopts it by its own pull request.

## Decision Drivers

- **One meaning per citation:** a reader in either repository, the notebook or a chat can tell which record an ID names.
- **Only the owner accepts** (D-0001): an agent drafts `proposed` records and never moves one to `accepted`.
- **Each record says how to leave it:** an exit path in every record (REQ-0002, CLAUDE.md rule 6).
- **Small change:** existing files, links and filenames keep working.
- **Checked, not remembered:** each rule below that a script can check is a CI check.

## Considered Options

1. **One standard, with a repository prefix only where a citation crosses repositories** (`HUB-D-0009`, `APP-D-0009`); IDs in files stay `D-NNNN`.
2. **Renumber central-hub-app's records into a range of their own** (for example D-1001 onward), with no prefix.
3. **Put the prefix into every ID**, in files and index (`id: HUB-D-0009`).
4. **Keep two standards** and write the repository name in prose when it matters, as central-hub-app's README asks today.

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  D[Drafting agent] -->|writes| P[proposed record<br/>D-NNNN]
  P --> R[Reviewing agent<br/>checks sources]
  R --> O{the owner}
  O -->|typed acceptance<br/>naming record and head| A[accepted]
  O -->|no| X[rejected or parked]
  A -->|later change in place| C[CORRECTIONS.md line]
```

*In words:* a drafting agent writes a record as `proposed`; a reviewing agent checks its sources; only the owner moves it to `accepted`, `rejected` or `parked`, by a typed message that names the record and the head commit. A later change to an accepted record is made in place with one line in `CORRECTIONS.md`.

### Rules

1. **Same template in both repositories.** Required front matter: `id`, `title`, `status`, `date`, `decision-makers`, `proposed-by`, `waits-on`, `supersedes`, `superseded-by`, `revisit-when`, and `accepted-evidence` when the status is `accepted`, `superseded` or `deprecated` (D-0001's field contract). Optional: `consulted`, `informed`, `kind: adr`, `created`, `updated` (bumped on every in-place change) and `related-specs` (the specs the decision governs, written `SPEC-NNNN` or `APP-SPEC-NNNN`). The optional fields are added to this repository's schema in the pull request that accepts this record.
2. **Same sections, all required, in this order:** Context and Problem Statement; Decision Drivers; Considered Options; Decision Outcome, with Rules, Consequences, Confirmation and Exit path (an exit path of "not applicable" says why); Pros and Cons of the Options; More Information. A record with two or more parts and their links, three or more steps, or an order has a Mermaid diagram and the same content in words (D-0001).
3. **Only the owner accepts.** Agents write `proposed` only. `accepted`, `rejected`, `parked`, `superseded` and `deprecated` are set only on the owner's typed message naming the record and the head commit, recorded in `accepted-evidence` (D-0001, D-0016). `decision-makers` of an accepted record is `[owner]`. central-hub-app's three records accepted by `[agents]` go back to `proposed` until the owner accepts them, by that repository's own pull request.
4. **Cross-repository citations carry a prefix.** Inside its own repository a record is still `D-NNNN`. Anywhere that crosses repositories (one repository citing the other, the notebook, chats, specs read by both), write `HUB-D-NNNN` for this repository and `APP-D-NNNN` for central-hub-app, and the same for standards (`HUB-STD-NNNN`, `APP-STD-NNNN`). The prefix names the repository and nothing else (D-0003 rule 7). Accepting this rule amends D-0003's family registry in place (D-0006).
5. **One corrections log per repository**, `docs/decisions/CORRECTIONS.md`, one line per in-place change: the date, the record and its sections, the reason and the approval.
6. **One index format**, generated by one script: `ID | Title | Status | Waits on | Date`.
7. **No live citation of a retired ID.** Outside `CORRECTIONS.md` and frozen history, a citation of a retired or folded decision names the record and rule that now hold it.
8. **The filename follows the decision.** When a decision change makes the title disagree with the filename's words (D-0046's filename still says rootless Podman while its title says Docker Compose), the file is renamed in the same pull request.
9. **D-0001 is corrected in place** to drop its D-0042 wording, so it reads as rule 3 here.

### Consequences

- Good: an ID read anywhere names one record.
- Good: both repositories can share one checker, and an agent learns one template.
- Good: no existing filename, link or in-repository citation changes.
- Bad: two written forms of the same ID (bare inside a repository, prefixed outside), which a reviewer or a check has to watch.
- Bad: central-hub-app needs its own pull request to adopt it, and three of its records lose `accepted` until the owner accepts them again.

### Confirmation

- `check_docs.py` checks rules 1, 3 (an `accepted` record has owner `decision-makers` and a complete `accepted-evidence`) and 6, as it checks the schema today.
- A new check fails on a bare `D-NNNN` in a central-hub-app citation of this repository, and on a live citation of a retired or folded ID (rule 7); both are added after acceptance.
- The reviewing agent reads the filename against the title (rule 8).

### Exit path

The records stay plain Markdown with YAML front matter. Dropping the prefix is a search and replace of `HUB-D-` and `APP-D-` in the files that cross repositories. A decision-record tool that brings its own format imports the front matter through a field map.

## Pros and Cons of the Options

### 2. Renumber central-hub-app's records

- Good: every bare ID is unique, with no prefix to remember.
- Bad: every central-hub-app filename, link and citation changes, and the next new record in either repository has to check the other's range.

### 3. The prefix in every ID

- Good: an ID is unique wherever it is read.
- Bad: rewrites the `id` field, the filename rule and `check_docs.py`'s ID check in both repositories, and every in-repository citation, for a clash that only exists across repositories. D-0003 considered namespaced IDs as its option 3 and did not choose them.

### 4. Two standards

- Good: no change.
- Bad: the clash and the drift above stay, and nothing checks either.

## More Information

- Sources: this repository's D-0001, D-0003, D-0004, D-0006, D-0016 and `.github/docs-check/`; central-hub-app's `docs/decisions/` at `b08a60c4` (D-0001 to D-0009 and its README).
- Diagram: above.
