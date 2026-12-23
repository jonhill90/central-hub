---
id: D-0007
title: Use a one-page PRD and frozen per-change specs as version 1 of Central Hub's requirement records
status: accepted
date: 2026-10-19
decision-makers: [owner]
proposed-by: drafting-agent
consulted: [reviewing-agent]
waits-on: [D-0001, D-0003]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-10-19T02:53:10Z
  approved-commit: 5a074271302bdfd7ad048432ce4790d38b40a470
  approval-ref: cmsg_01X43rfNYp4H1dL1V2dkfkwNTRAgZJF48qYp51Qbbdd9ns
  approval-names: "PR #12 and head 5a07427, in the message itself"
  check: the drafting agent read the message in the PRD and spec research thread at 2026-10-19T02:53Z, and the recorded wording matched it exactly. It names the PR and the head SHA itself. An independent check by a reviewing agent is still to do.
  merged: "PR #12 merged at 2026-10-19T02:53Z as 4f157f8, with this evidence commit on top of the approved commit"
revisit-when: a second person must agree on scope; code lands in this repo; a study measures whether a project-level PRD helps people or agents; merged specs are being read as current truth; specs pile up in accepted with no one finishing them; a check script starts reading the status field; a second repo adopts the same names or specs; a root folder's tool is replaced; Kubernetes stops being the runtime; or a reader cannot find the PRD
---

# Use a one-page PRD and frozen per-change specs as version 1 of Central Hub's requirement records

## Context and Problem Statement

The project brief, written by the coordinator agent on 2026-10-06, asks for a PRD and specifications, and for maintained, indexed documentation that shows detail step by step to people and agents (Research repo, `02-projects/central-hub/platform-startup/brief.md`, line 5). The owner also asked that a spec point to the code rather than repeat it, so code is never updated in two places (Central Hub project, 2026-10-17 21:30 UTC). They said they have to pick something for version 1, knowing it will be replaced (2026-10-17 20:36 UTC).

Three drafts exist in the Research repo and none is accepted: a platform PRD, a documentation contract and a first-slice spec. This record decides which documents hold "what and why" and "what changes", and what happens to them after a merge.

It also fixes the names and the status words. On 2026-10-18 the owner said yes to the repo layout: central-hub is system 8 Platform's repo, and its shared parts are sorted by job. The names in that layout were the drafting agent's own picks; no source chose them (evidence, finding 15). On 2026-10-22 at 06:57 UTC the owner asked for help getting the PRD and spec process ready to use, and two points stood in the way of a first spec: the status words for specs, and what happens to the earlier drafts.

## Decision Drivers

- **What the evidence shows.** Research batch RB-0057 found:
  - 81.5% of spec files in public repos have one commit, so most specs behave as frozen records.
  - Measured gains come from short, curated context and from checks, not from longer spec documents.
  - No study shows that a project-level PRD helps people or agents.
- **The owner chose a PRD.** On 2026-10-19 the owner said yes to a decision card for a one-page PRD plus frozen per-change specs. The PRD is kept on that answer, not because the evidence requires it.
- **Point to the code.** IEEE 830-1998 says the same requirement "should not appear in more than one place". The modern sources agree.
- **Fit the accepted rules.** The fit was checked in RB-0057 (evidence finding 8):
  - The owner accepts work by a message naming the PR number and head SHA (AGENTS.md rule 1, D-0001).
  - Every document kind sits under `docs/`.
  - Labels are written with the file name (D-0003).
- **Name for the job, not the vendor product.** The owner said yes to this rule, and to naming clusters by role, on 2026-10-19 during their review of the organize-repository skill.
- **Keep the root short.** The repository root holds only what a reader needs before going deeper (README, AGENTS, SECURITY).
- **One vocabulary.** Decision records already use `proposed`, `accepted` and `superseded` (D-0001). Specs reuse those words rather than add near-synonyms.
- **Replaceable** (REQ-0011).

## Considered Options

1. **Living spec:** one document per capability, kept current, with each change merged into it (Spec Kit "Living Spec", OpenSpec).
2. **Frozen spec per change, plus a one-page PRD:** one spec per change, frozen once the change is accepted (Python PEP 1, Kubernetes KEPs, Spec Kit "Flow-Forward").
3. **Throw-away plan:** a working file used while building, deleted afterwards (Pocock, agent plan modes).
4. **Tests are the spec:** acceptance criteria written as executable checks (Specification by Example).
5. **No separate document:** the PR or issue description holds the spec (GitLab, BMAD).

For the names: the names in rules 9 and 10 with the PRD under `docs/`; the same names with `PRD.md` at the root next to README; or different names picked one by one. For the spec status words: five words (`proposed`, `accepted`, `done`, `dropped`, `superseded`); three words (`proposed`, `accepted`, `done`); or the Kubernetes KEP words (`provisional`, `implementable`, `implemented`, `deferred`, `rejected`, `withdrawn`, `replaced`).

## Decision Outcome

Chosen option: **2**. The owner approved the proposed option on 2026-10-19 at 02:38 UTC via a decision card for using a one-page PRD plus frozen per-change specs in docs/specs/ as version 1. That answer chose the option, and the owner accepted this record under D-0001 on 2026-10-19 at 02:53 UTC.

```mermaid
flowchart TB
  PRD["PRD: one page<br/>names its system first,<br/>goals, non-goals, success signals"] -- links --> REQ["Requirement rows (REQ)"]
  B["Branch for a change"] --> S["Spec file in docs/specs/<br/>status: proposed"]
  S --> J{"the owner accepts:<br/>PR number + head SHA"}
  J -- yes --> M["Merge records it<br/>spec status says it is history"]
  M --> D["Lasting decisions go to<br/>docs/decisions/"]
  S -. "points to, never copies" .-> C["Code and tests"]
```

The owner said yes to the proposed names, with the PRD under `docs/`, on 2026-10-19 at 04:01 UTC, on a decision card that listed them, and accepted them under D-0001 at 04:04 UTC. The owner said yes to the five spec status words on 2026-10-22 at 07:02 UTC, on a decision card that made the PRD and spec process ready in one PR, and accepted them under D-0001 at 07:03 UTC.

*In words:* there is one short PRD. A change big enough to need it gets one spec file, written on the change's branch. The owner accepts the spec with their PR-and-SHA message, and the merge records that acceptance. After merge the spec is history, and its status field says so. Anything that has to last becomes a decision record. Specs point to code and tests and never copy them.

### Rules

1. **PRD.** One page.
   - It names its system first (system 8, Platform) and leads with a drawing.
   - It holds goals, non-goals and success signals, and links to the requirement rows.
   - It holds no "how".
   - It replaces the Research repo's platform PRD draft, so there is one PRD.
2. **When a spec is needed.** Only for work that spans several sessions or crosses systems. Smaller changes need only the PR description.
3. **Where specs live.** One file per change in `docs/specs/`, named `NNNN-<slug>.md`: the next free four-digit number, in the order the specs are written, with front-matter `id: SPEC-NNNN` and `kind: spec`, aligned with the app repository `jonhill90/central-hub-app`. The folder has an index table (`| ID | Title | Status | Updated |`) generated by `.github/docs-check/gen_index.py` and checked in CI, as `docs/decisions/` and `docs/standards/` have.
4. **What a spec holds.**
   - `## Context`: what changes, why now, and which goal in `docs/PRD.md` or decision record it serves.
   - `## Approach`: how the change works, the files or seams it touches, and the key trade-offs.
   - `## Acceptance criteria`: a non-empty list (typically `- [ ]` checklist items) naming the test or command that proves each criterion (STD-0005).
   - Optional `## Out of scope`, `## Points to (read when)` and `## Decision log` sections as needed. Historical frozen specs `0001`–`0025` keep their original `## What and why` bodies untouched (rule 5); new specs (`0026+`) are checked for `## Context`, `## Approach` and non-empty `## Acceptance criteria`.
   - Sketches of code that does not exist yet are allowed.
   - The agent that writes the code does not edit the acceptance criteria in the same step.
5. **Acceptance and freezing.**
   - A spec moves to `accepted` when approved on its PR (or by owner direction) and to `done` when the change finishes and its acceptance criteria pass; the merge records that transition.
   - A spec carries a status field, and after merge an `accepted` or `done` spec's body is not edited.
   - Agents treat a merged spec as history, not as current truth.
6. **Pointing to code.**
   - Never copy existing code, requirement rows or decision records. Link to them instead.
   - The PRD points at `main`.
   - A merged spec uses commit-pinned links.
   - Every link says when to read it.
   - Links go one level deep.
7. **Layers.** There are at most two. The PRD and the root agent file are the top layer, and everything else is one link away.
8. **Labels.** Each spec carries `id: SPEC-NNNN` matching its `NNNN-<slug>.md` file name, aligned with `jonhill90/central-hub-app`; other labels inside a spec or the PRD are written with the file name (D-0003).
9. **The PRD's name.** The PRD is `docs/PRD.md`. README and AGENTS link to it, so it stays within rule 7's two layers.
10. **Root folders.**

    ```
    central-hub/
    ├── README.md  AGENTS.md  SECURITY.md
    ├── docs/
    │   ├── PRD.md                    the one-page PRD (rule 9)
    │   ├── specs/NNNN-<slug>.md      one spec per change (rule 3)
    │   ├── decisions/
    │   └── runbooks/
    ├── private-network/              the tailnet policy, tags only
    ├── hosts/                        machines below Kubernetes, and kubernetes/<place>/<cluster>/ for what runs on them
    ├── dns/
    └── backup/
    ```

    - The root folders for platform parts are `private-network/`, `hosts/`, `dns/` and `backup/`. Each one is named for its job, never for a vendor product. Every document kind sits under `docs/`.
    - There is no root `kubernetes/` folder: what the clusters run lives in `hosts/kubernetes/` (the owner, 2026-11-08 07:51 UTC).
    - A cluster folder is named for its role, for example `hosts/kubernetes/home/main/`, never for the machine or provider it runs on.
    - A folder is created with its first real file. None is created empty.
11. **Spec status words.** A spec's `status` is one of the six words shared with `jonhill90/central-hub-app`:
    - `draft`: early work in progress, not yet ready for review;
    - `proposed`: written on the change's branch, PR open;
    - `accepted`: accepted to build; work may start;
    - `done`: the change is finished and its acceptance criteria pass;
    - `dropped`: stopped before it was done, with the reason noted in the spec;
    - `superseded`: a newer spec replaces it, named in `superseded-by`.
12. **Who moves a spec.** Agents write `draft` or `proposed`, and follow the PR review and merge discipline (or owner direction) when moving a spec to `accepted`, `done`, `dropped` or `superseded`.
13. **Front-matter fields.** A spec's front matter follows `jonhill90/central-hub-app`: required `id` (`SPEC-NNNN`), `kind: spec`, `title`, `status`, `created` (`YYYY-MM-DD`) and `updated` (`YYYY-MM-DD`), plus optional `supersedes` and `superseded-by` (required when `status: superseded`). Legacy `system` and empty evidence placeholders are omitted; optional `accepted-evidence` and `done-evidence` remain valid so historical `done` specs (`0001`, `0002`, `0004`, `0007`, `0009`, `0010`) preserve their recorded approval facts untouched (D-0006 step 7).
14. **Replaced drafts.** The three earlier Research drafts (platform PRD, documentation contract, first-slice spec) are replaced by `docs/PRD.md`, by this record, and by the first spec in `docs/specs/`.
15. **Where it is written down.** `docs/specs/README.md` holds the steps, a template and the index. This record is the source if the two differ.

### Not decided here

These are later decisions for the owner:
- which store holds one system's PRD and specs about another system;
- the names inside `hosts/kubernetes/` beyond `<place>/<cluster>/`, and any other new root folder;
- where vendor areas (labs) go;
- where per-system records live;
- the rest of the layout rules (organize-repository skill), which the owner reviews in that skill's own repo.

### Consequences

- Good: matches how specs behave in practice: most are written once and not touched again.
- Good: it fits D-0002 short-lived branches and the owner's PR-and-SHA acceptance.
- Good: code lives in one place, so nothing is updated twice.
- Bad: specs do not describe the current system. A reader must look at the code, the PRD and the decision records for that.
- Bad: the PRD rests on the owner's answer to the 2026-10-19 card, not on measured evidence. BMAD's guidance would skip it for a one-owner project.
- Neutral: the rules are prose until code lands. The evidence favours checks, so checks are the next step.
- Good: a reader or agent can tell from the name alone what a root folder holds, and replacing a vendor product leaves every root folder name unchanged.
- Good: anyone who knows the decision record words can read a spec's status.
- Bad: the PRD is one click further from the root than it would be at the top level.
- Bad: two more status words than the minimum; `dropped` and `superseded` may sit unused for a while.
- Neutral: `done` needs one more PR at the end of the work. That PR is where the acceptance criteria are shown passing.

### Confirmation

- Each merged spec has a status field and an acceptance message naming its PR and head SHA.
- No spec or PRD contains a copy of existing code, requirement rows or decision records. A reviewing agent checks each spec PR for this.
- `docs/specs/` has a generated index once its first spec exists.
- The PRD is at `docs/PRD.md`, and README links to it. A reviewing agent checks each PR that adds a root folder or moves the PRD against rules 9 and 10.
- Every spec in `docs/specs/` passes `.github/docs-check/check_docs.py` (valid `SPEC-NNNN` front matter with one of the six words of rule 11, valid `created`/`updated` dates, required sections and non-empty acceptance criteria) and `.github/docs-check/gen_index.py --check`.

## Pros and Cons of the Options

### 1. Living spec
- Good: one place says how the system works now.
- Bad: in practice, 47.4% of OpenSpec's "living" capability specs have one commit.
- Bad: someone must merge every change back into the spec.

### 3. Throw-away plan
- Good: cheapest.
- Bad: the acceptance criteria have no lasting home.
- Bad: a plan pushed to a branch of this public repo is published even after it is deleted.

### 4. Tests are the spec
- Good: has the strongest evidence. Rules turned into checks got 88.3% compliance versus 67.0%.
- Bad: there is no code yet, so nothing runs the checks.

### 5. No separate document
- Good: least to maintain.
- Bad: the record sits outside git, which D-0001 rejected for decisions.
- Bad: the owner chose to keep a PRD.

### PRD at the root
- Good: the PRD is visible on the repository's front page. Some of the owner's earlier repos kept it there, treating it as an input to the work rather than documentation of it.
- Bad: the root grows a file that is neither an entry point nor an agent rule.

### Different names
- Good: each name gets a separate look.
- Bad: no source picked different names, so the choice would have nothing new to rest on.

### Three status words
- Good: smallest.
- Bad: a stopped or replaced spec would have to stay `accepted`, which reads as live work.

### KEP status words
- Good: proven on a large project.
- Bad: seven new words that differ from the decision record words.

## More Information

- **Evidence:** research batch RB-0057, with a recall check that found 194 of 220 known items, an independent check of 150 claims (140 supported, none false) and a check of the fit with the organization research; and the repository layout batch RB-0036 behind the names (findings 11 to 16). The status words rest on findings 7 and 9.
- **Exit path:**
  - Delete the PRD; the requirement rows remain.
  - Stop writing specs; merged specs stay as history.
  - Nothing here adds a tool.
