---
id: D-0008
title: Keep one decision-record standard across both repositories by keeping every decision record in central-hub's register only, accepted by the owner only
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0001, D-0003]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0008 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: a third repository wants decision records; the agents get GitHub identities of their own and an approval GitHub enforces (the Activation gate); a decision-record tool is adopted that brings its own format or IDs; central-hub-app moves out of the owner's account or becomes a product with its own decision makers; or the two repositories merge
---

# Keep one decision-record standard across both repositories by keeping every decision record in central-hub's register only, accepted by the owner only

## Context and Problem Statement

Two repositories keep decision records: this one (`docs/decisions/`, D-0001) and `jonhill90/central-hub-app` (`docs/decisions/`, its own D-0001 to D-0009, unchanged since 2026-12-04 and read at `b60a265`). They started from the same MADR 4 template and have drifted.

- **The same ID means two things.** central-hub D-0001 to D-0009 and central-hub-app D-0001 to D-0009 are different records: nine collisions, not the seven an earlier draft of this record counted, because D-0008 and D-0009 here were reused on 2026-12-06 (CORRECTIONS.md "Folded and reused numbers"). STD-0001 and STD-0002 collide too (here: names and the IP address plan; there: the component register and the slate theme). A bare "D-0009" in a chat, a spec or a page that both repositories read points at two records.
- **Front matter differs.** central-hub-app records carry `kind`, `created` and `updated`, and this repository's schema (`.github/docs-check/schemas/decision.schema.json`) refuses any field it does not list.
- **Who accepts differs.** This repository's D-0001 says agents write only `proposed` records. Three central-hub-app records (its D-0005, D-0006 and D-0007) are `accepted` with `decision-makers: [agents]`.
- **Status words differ.** A standard here is `active` once accepted (`docs/standards/README.md`); central-hub-app's two standards say `accepted`.
- **The index and corrections differ.** This repository generates `ID | Title | Status | Waits on | Date` with `.github/docs-check/gen_index.py` and logs in-place edits in `CORRECTIONS.md`; central-hub-app generates `ID | Title | Status | Updated` with its own script and logs corrections inside its README.
- **Records are stale.** No record in either repository was written for the architecture that central-hub-app specs 0039 to 0050 shipped from 2026-12-04 to 2026-12-06. D-0009, D-0010, D-0014, D-0020 and D-0032, proposed with this record, and the records proposed with spec [0017](../specs/0017-docs-contradictions-adr-guards-and-repo-boundaries.md), start to close that gap.
- **D-0001's own text still names a retired record** as a way an agent may accept a record. That record was retired on 2026-11-30 (CORRECTIONS.md), and the approval rule of 2026-12-01 (owner decision A1, `AGENTS.md` rule 1) does not let an agent accept a decision.

On 2026-12-06 the owner directed that architecture decisions do not belong in central-hub-app: every decision record lives in this repository's `docs/decisions/` only. An earlier draft of this record proposed two registers with one standard and a `HUB-`/`APP-` prefix on citations that cross them (option 1 below). This draft follows the owner's direction and proposes one register (option 5). It decides nothing in central-hub-app by itself: that repository retires its folder by its own pull request.

## Decision Drivers

- **One meaning per citation:** a reader in either repository or a chat can tell which record an ID names.
- **One place to look:** a decision about any part of Central Hub is found in one register, with one index and one corrections log.
- **Only the owner accepts** (D-0001): an agent drafts `proposed` records and never moves one to `accepted`.
- **Each record says how to leave it:** an exit path in every record (REQ-0002, AGENTS.md rule 6).
- **History keeps its meaning:** a citation written before the move still says what it meant when it was written.
- **Checked, not remembered:** each rule below that a script can check is a CI check.

## Considered Options

1. **Two registers, one standard, with a repository prefix only where a citation crosses repositories** (`HUB-D-0009`, `APP-D-0009`); IDs in files stay `D-NNNN`.
2. **Renumber central-hub-app's records into a range of their own** (for example D-1001 onward), with no prefix.
3. **Put the prefix into every ID**, in files and index (`id: HUB-D-0009`).
4. **Keep two standards** and write the repository name in prose when it matters, as central-hub-app's README asks today.
5. **One register, in central-hub only.** central-hub-app's records move here as new records with this repository's next free numbers, its `docs/decisions/` folder is retired, and a check there refuses new files under it.

## Decision Outcome

Proposed option: **5**, the owner's direction of 2026-12-06.

```mermaid
flowchart LR
  subgraph app["central-hub-app"]
    AD["docs/decisions/<br/>its D-0001 to D-0009"]
    AS["docs/specs/<br/>specs stay here"]
  end
  subgraph hub["central-hub"]
    HD["docs/decisions/<br/>the one register"]
    CL["CORRECTIONS.md<br/>one line per moved record"]
  end
  AD -->|"each record: new number here,<br/>status proposed unless the owner accepted it"| HD
  HD --> CL
  AS -->|"a spec cites the record here"| HD
  AD -. "folder retired; CI refuses new files" .-> X["no decisions in the app"]
```

*In words:* each of central-hub-app's records moves to this repository's `docs/decisions/` with the next free number here, and stays `proposed` unless the owner accepted it. Each move is one line in `CORRECTIONS.md`, so the old ID still reads. central-hub-app keeps its specs, which cite the record here. Its `docs/decisions/` folder is then retired, and a CI check there refuses any new file under it.

### Rules

1. **One register.** Every decision record for Central Hub, whichever repository it governs, is a file in this repository's `docs/decisions/`, indexed by `.github/docs-check/gen_index.py` and checked by `.github/docs-check/check_docs.py`. central-hub-app writes no new decision record; a decision one of its specs needs is drafted here, `proposed`, and its spec names it.
2. **How central-hub-app's records move.** Each of its records D-0001 to D-0009 is either imported here as a new record with the next free number at the time of the import pull request, or retired as stale, per the migration map that spec 0017 drafted. All nine were imported as D-0075 to D-0083, and the owner accepted them on 2026-12-07 ([CORRECTIONS.md](CORRECTIONS.md), "ID changes"). An imported record takes this repository's front matter and sections (rules 4 and 5) and names its old ID in More Information. The import pull request adds one line per record under "ID changes" in `CORRECTIONS.md` (D-0003 rule 5): `central-hub-app D-000N` → `D-NNNN`. Nothing is renumbered in central-hub-app's git history.
3. **Only the owner accepts.** Agents write `proposed` only. `accepted`, `rejected`, `parked`, `superseded` and `deprecated` are set only on the owner's typed message naming the record and the head commit, recorded in `accepted-evidence` (D-0001, D-0016). `decision-makers` of an accepted record is `[owner]`. central-hub-app's three records accepted by `[agents]` (its D-0005, D-0006 and D-0007) are imported as `proposed` and listed for the owner in [OWNER-REVIEW-DRAFTS.md](OWNER-REVIEW-DRAFTS.md). Its D-0009, which the owner accepted, keeps `accepted` only if the import pull request carries its acceptance facts in this repository's shape (D-0016 rule 6) and the owner accepts the import by name; otherwise it is imported as `proposed`.
4. **One template:** D-0001's field contract and this repository's schema. Optional `related-specs` (the specs the decision governs, written `central-hub-app spec NNNN` or `spec NNNN`) is added to the schema in the pull request that accepts this record.
5. **The same sections, all required, in this order:** Context and Problem Statement; Decision Drivers; Considered Options; Decision Outcome, with Rules, Consequences, Confirmation and Exit path (an exit path of "not applicable" says why); Pros and Cons of the Options; More Information. A record with two or more parts and their links, three or more steps, or an order has a Mermaid diagram and the same content in words (D-0001).
6. **Standards have one home too.** A standard is a file in this repository's `docs/standards/`, `active` once the owner accepts it. central-hub-app's STD-0001 (component register) and STD-0002 (slate theme) move here the same way as its records, as new `STD-NNNN` numbers, `proposed`.
7. **Citations until the move is done.** Until central-hub-app's folder is retired, a citation that crosses repositories writes the repository name: `central-hub-app D-0009`, `central-hub-app STD-0001`. A bare ID in this repository means this repository's record. Specs stay in their own repository and are cited as `central-hub-app spec 0044`; a spec number is a file name, not an ID family (D-0007 rule 8).
8. **No live citation of a retired or folded ID.** Outside `CORRECTIONS.md`, dated history lines and a line that itself says the ID is retired or folded, a citation of a retired or folded decision names the record and rule that now hold it.
9. **The filename follows the decision.** When a decision change makes the title disagree with the filename's words (D-0046's filename still says rootless Podman while its title says Docker Compose), the file is renamed in the same pull request.
10. **D-0001 is corrected in place** to drop its retired-record wording, so it reads as rule 3 here. The correction was applied on 2026-12-07 with the owner's approval ([CORRECTIONS.md](CORRECTIONS.md), D-0006).

### Consequences

- Good: an ID read anywhere names one record, and every decision is in one index.
- Good: one checker, one template and one corrections log, all of which this repository already has.
- Good: citations written before the move keep their meaning through the "ID changes" lines.
- Bad: a decision about app code lives in another repository from the code, so an app pull request that needs a decision is paired with a pull request here.
- Bad: central-hub-app needs its own pull request to retire its folder and add the check, and three of its records lose `accepted` until the owner accepts them again.

### Confirmation

- `check_docs.py` checks rules 3 (an `accepted` record has complete `accepted-evidence`), 4 and 5's front matter, as it checks the schema today.
- `.github/docs-check/check_adr_guards.py` (spec 0017) fails on a live citation of a retired or folded ID (rule 8) and on a decision record whose filename and title disagree (rule 9).
- central-hub-app's CI fails on a new file under its `docs/decisions/` once its folder is retired (rule 1).
- The reviewing agent reads each import's "ID changes" line against the old record (rule 2).

### Exit path

The records stay plain Markdown with YAML front matter. Splitting the register again is a move of files to another repository's `docs/decisions/` with one "ID changes" line each, the reverse of rule 2. A decision-record tool that brings its own format imports the front matter through a field map.

## Pros and Cons of the Options

### 1. Two registers with a prefix on cross-repository citations

- Good: no file moves; existing links keep working.
- Bad: two indexes and two corrections logs to keep in step, and two written forms of each ID; the owner directed against it on 2026-12-06.

### 2. Renumber central-hub-app's records

- Good: every bare ID is unique, with no prefix to remember.
- Bad: every central-hub-app filename, link and citation changes, two registers stay, and the next new record in either repository has to check the other's range.

### 3. The prefix in every ID

- Good: an ID is unique wherever it is read.
- Bad: rewrites the `id` field, the filename rule and `check_docs.py`'s ID check in both repositories, and every in-repository citation, for a clash that only exists across repositories. D-0003 considered namespaced IDs as its option 3 and did not choose them.

### 4. Two standards

- Good: no change.
- Bad: the clash and the drift above stay, and nothing checks either.

### 5. One register here

- Good: one index, one log, one checker; the collision ends once the move is done.
- Bad: the app's decisions sit away from its code, and the move is a pair of pull requests across two repositories.

## More Information

- Sources: this repository's D-0001, D-0003, D-0004, D-0006, D-0016 and `.github/docs-check/`; central-hub-app's `docs/decisions/` (D-0001 to D-0009 and its README) and `docs/standards/` at `b60a265`; the owner's direction of 2026-12-06 on one decision register.
- The migration map and the drafted corrections, applied on 2026-12-07: [CORRECTIONS.md](CORRECTIONS.md); the owner choices still open: [OWNER-REVIEW-DRAFTS.md](OWNER-REVIEW-DRAFTS.md).
- Diagram: above.
