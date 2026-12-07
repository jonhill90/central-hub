---
id: D-0081
title: Read the notebook in central-hub-app from a folder of files
status: accepted
date: 2026-11-22
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008, D-0026]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0081 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the platform decides how the checkout reaches the pod in a way that is not a folder of files, or the notebook stops being a folder of markdown notes
---

# Read the notebook in central-hub-app from a folder of files

## Context and Problem Statement

This record is central-hub-app's D-0007, moved into this register under D-0008 with a new number. There it was `accepted` with `decision-makers: [agents]`. Under D-0001 and D-0008 rule 3 an agent never accepts a record, so it comes here `proposed`, and accepting it is the owner's call. "The app" below is central-hub-app.

On 2026-11-23 at 00:48 UTC the owner asked for a way to view the notebook in the app itself. The app then only linked out to GitHub, and a link to GitHub is not a view.

## Decision Drivers

- **A real view, in the app.**
- **The smallest thing that is real:** files are what the notebook is.
- **No database and no call to GitHub from the app.**
- **Safe rendering** of notes written elsewhere.

## Considered Options

1. A reader of a folder of markdown notes, in one module behind the `HubApi` seam.
2. Keep linking out to GitHub.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. The app shows the agents' notebook itself. One module, `src/lib/notebook.ts`, reads a folder of markdown notes at `HUB_NOTEBOOK_DIR` and serves folders, notes, links between notes and search through the same `HubApi` seam as the catalog (local reader, or the HTTP client against `/api/v1/notebook/*`). The platform, not the app, puts the checkout there.

**Parts.** One new part, `marked` 18.1.3 (see central-hub-app's `docs/standards/0001-components.md`). The app's renderer escapes raw HTML, drops links that are not http(s), mailto or another note, and shows images as their alt text.

Diagram: central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows where the notebook checkout comes from.

### Consequences

- Good: a reader of files adds no database and no call to GitHub from the app.
- Bad: one new part, `marked`.
- Neutral: how the checkout reaches the pod is not decided here. That is a platform step in this repository, central-hub.

### Confirmation

- central-hub-app [spec 0010](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0010-notebook-viewer.md) names the tests that prove the reader and the renderer's rules.

### Exit path

Any reader that answers the same four paths of `openapi/hub-api.yaml` replaces `src/lib/notebook.ts` (set `HUB_API_MODE=http`); the pages do not change.

## Pros and Cons of the Options

### Option 1: A reader of files

- Good: files are what the notebook is, so a reader of files is the smallest thing that is real.
- Bad: needs the platform to put a checkout in the pod.

### Option 2: Link out to GitHub

- Bad: a link to GitHub is not a view.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0007-read-the-notebook-from-files-in-the-app.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0007, created 2026-11-22, dated 2026-11-23 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0007-read-the-notebook-from-files-in-the-app.md).
- Status there, as history: `accepted` by agents on 2026-11-23 (no time, approving commit, approval reference or names recorded), first on central-hub-app's `main` in commit `7241b50` (2026-11-23T01:07Z). Those facts are not carried as `accepted-evidence` here, because an agent's acceptance does not count under D-0008 rule 3.
- The earlier migration map in spec 0017's owner-review drafts proposed folding this record into D-0026, which already separates docs from working knowledge. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)).
- Not decided: how the checkout reaches the pod. That is a platform step in this repository.
- Related: central-hub-app [spec 0010](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0010-notebook-viewer.md), its [component register](https://github.com/jonhill90/central-hub-app/blob/main/docs/standards/0001-components.md) (`central-hub-app STD-0001`); D-0026.
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
