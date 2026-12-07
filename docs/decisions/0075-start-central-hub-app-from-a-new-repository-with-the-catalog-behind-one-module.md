---
id: D-0075
title: Start central-hub-app from a new repository, with the catalog behind one module
status: proposed
date: 2026-11-19
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008]
supersedes: []
superseded-by:
revisit-when: the owner wants the app inside the platform repository
---

# Start central-hub-app from a new repository, with the catalog behind one module

## Context and Problem Statement

This record is central-hub-app's D-0001, moved into this register under D-0008 with a new number. It was `proposed` there, with the owner as decider, and stays `proposed` here until the owner accepts it. "The app" below is central-hub-app, and "the platform repository" is this one, central-hub.

The Central Hub needs a web app. The earlier platform's repository already has a UI, but it carries eight services, deploys and history with private details. Central Hub's PRD puts apps in their own repositories. Where should the app's code start, and how should it read its catalog?

The owner's answer of 2026-11-19 at 05:15 UTC accepted a new repository for now.

## Decision Drivers

- **No private history:** central-hub-app is public, and the old repository's history holds private details.
- **Apps in their own repositories** (Central Hub's PRD).
- **Keep what worked:** the earlier UI's data-driven side menu and proxy seam.

## Considered Options

1. A new public repository, written fresh with patterns taken from the earlier platform's UI, and no copied history.
2. Build on the earlier platform's repository, with its services, deploys and history.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. A new public repository, written fresh with patterns taken from the earlier platform's UI (a data-driven side menu and a proxy seam), and no copied history. The catalog is read by one module.

Diagram: not applicable. One repository and one module; central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows how the parts fit.

### Consequences

- Good: no private history comes along, and the app follows the PRD's one-repository-per-app rule.
- Good: the catalog seam is one module, so the store behind it can change without touching pages.
- Bad: the earlier UI's patterns are rewritten, not reused as code.

### Confirmation

- Only `services/web/src/lib/catalog.ts` reads the catalog; components never touch files or databases (central-hub-app [spec 0001](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0001-screen-shell-and-catalog.md), proved by `services/web/tests/seam.test.ts`).

### Exit path

Merge the code into another repository by copying `src/`, `catalog/` and `docs/`; nothing depends on central-hub-app's name.

## Pros and Cons of the Options

### Option 1: A new repository

- Good: public from the first commit, with nothing private in its history.
- Bad: starts with no code.

### Option 2: The earlier platform's repository

- Good: its UI exists already.
- Bad: eight services, deploys and history with private details come with it.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0001-start-from-a-new-repository-with-a-catalog-seam.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0001, created 2026-11-19, dated 2026-11-19 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0001-start-from-a-new-repository-with-a-catalog-seam.md).
- Related: central-hub-app [spec 0001](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0001-screen-shell-and-catalog.md); D-0083 (central-hub-app's layout, its old D-0009).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
