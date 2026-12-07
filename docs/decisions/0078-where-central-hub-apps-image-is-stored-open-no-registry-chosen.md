---
id: D-0078
title: Where central-hub-app's image is stored (open; no registry chosen)
status: accepted
date: 2026-11-19
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008, D-0054]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0078 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the registry is chosen in a later record, before the first deploy; or the secrets store is proven, which the recommended option waits on
---

# Where central-hub-app's image is stored (open; no registry chosen)

## Context and Problem Statement

This record is central-hub-app's D-0004, moved into this register under D-0008 with a new number. It was `proposed` there, with the owner as decider, and stays `proposed` here until the owner accepts it. "The app" below is central-hub-app.

The app has a container image that CI builds and tests. Where should it be stored? The decider is the owner; it is an agent pick until they say otherwise. The choice is not made: the registry is chosen in a later record, before the first deploy. This record keeps the options so that choice is quick.

## Decision Drivers

- **No browser step or personal sign-in** that no agent has.
- **Pushes only from `main`**, never from a pull request.
- **No Docker Hub account** (the platform keeps none).

## Considered Options

Why not decide now: every option has a gap that is not closed today.

| Option | Gap |
|---|---|
| Public GitHub Container Registry, pushed from `main` with the built-in token | GitHub's documentation says a package first published to a personal account is private by default, and that making it public is a one-time step in the package settings that cannot be undone. The cluster's anonymous pull fails until someone does it, and that needs the owner's own sign-in, which no agent has |
| Self-hosted Zot registry in the lab | Not built yet; needs a push path from CI that holds a credential outside pull requests |
| Private registry with a read-only pull secret from the secrets store | The secrets store is not proven yet |

## Decision Outcome

Not chosen yet. For now the image is only built and tested in pull-request CI; nothing is pushed anywhere.

**Fixed whatever is chosen.** Pushes happen only from a workflow on a push to `main`, never on `pull_request`; consumers pull by digest, bumped by a reviewed pull request; no image automation; no Docker Hub account (the platform keeps none).

**Recommendation (agent pick).** Zot, once the secrets store is proven, because it is the exit path of every other option and needs no browser step. Until then the app is runnable from source and from a locally built image.

Diagram: not applicable. No registry is in use.

### Consequences

- Good: nothing is published, so nothing has to be undone.
- Bad: nothing can pull the image until a registry is chosen; until then the app runs from source or from a locally built image.

### Confirmation

- CI's `image` job builds the image, runs it read-only as a non-root user, runs the contract tests against it, and pushes nothing (central-hub-app [spec 0004](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0004-container-image-and-test.md)).

### Exit path

The image is a plain file built from `Dockerfile`; any registry takes it. Nothing in the app depends on where it lives.

## Pros and Cons of the Options

The gap of each option is in the table above.

Not proven: the GitHub visibility behaviour is read from its documentation, not tried.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0004-where-the-app-image-is-stored.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0004, created 2026-11-19, dated 2026-11-20 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0004-where-the-app-image-is-stored.md).
- Since then: c1 runs a stock image pinned by digest and builds the app at pod start, and D-0054 covers pulls by digest. The earlier migration map in spec 0017's owner-review drafts proposed folding this record into D-0054. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)).
- Related: central-hub-app [spec 0004](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0004-container-image-and-test.md); D-0054; D-0038 (the secrets store).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
