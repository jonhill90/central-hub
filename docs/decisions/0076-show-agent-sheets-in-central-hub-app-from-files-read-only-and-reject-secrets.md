---
id: D-0076
title: Show agent sheets in central-hub-app from files, read-only, and reject secrets
status: proposed
date: 2026-11-19
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008]
supersedes: []
superseded-by:
revisit-when: the owner accepts or changes the sheet schema, or sheets move to another repository
---

# Show agent sheets in central-hub-app from files, read-only, and reject secrets

## Context and Problem Statement

This record is central-hub-app's D-0002, moved into this register under D-0008 with a new number. It was `proposed` there, with the owner as decider, and stays `proposed` here until the owner accepts it. "The app" below is central-hub-app.

Each agent has a sheet. The app needs to show it, and the sheet has to live somewhere. The decision rests on the owner's three answers of 2026-10-13 on the sheet; the build order is an agent pick.

## Decision Drivers

- **Every change reviewed and reversible:** files in git give both.
- **Usable without the app:** a sheet stays readable on its own.
- **No credential to start:** read-only first needs none. Saving comes later, only with a write credential the owner gives.
- **No secrets in a public repository.**

## Considered Options

1. Sheets as Markdown files with YAML on top, read-only first, through one reader module that rejects secret-looking content.

No other option is recorded.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. The app shows an agent's sheet from a Markdown file with YAML on top, read-only first. The sheet reader is one module. Sheets with secret-looking content are rejected at load.

Diagram: not applicable. One reader module.

### Consequences

- Good: files in git keep every change reviewed and reversible, and they keep the sheet usable without the app.
- Good: read-only first needs no credential.
- Bad: pickers and saving come later, saving only with a write credential the owner gives.

### Confirmation

- central-hub-app [spec 0002](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0002-read-only-agent-sheet-page.md) names the tests that prove the page and the secret check.

### Exit path

Swap `src/lib/agents.ts` for an API client; the sheet files stay valid on their own.

## Pros and Cons of the Options

### Option 1: Sheets from files

- Good: reviewed, reversible and readable without the app.
- Bad: no editing in the app until a write credential exists.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0002-show-agent-sheets-from-files-and-reject-secrets.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0002, created 2026-11-19, dated 2026-11-20 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0002-show-agent-sheets-from-files-and-reject-secrets.md).
- Not checked: whether sheet files are still read since central-hub-app spec 0035 moved agents into loop-engine's workbench store. The earlier migration map in [OWNER-REVIEW-DRAFTS.md](OWNER-REVIEW-DRAFTS.md) proposed retiring this record as stale after that check; the owner decides.
- Related: central-hub-app [spec 0002](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0002-read-only-agent-sheet-page.md).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
