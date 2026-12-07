---
id: D-0079
title: Sign in to central-hub-app with OpenID Connect on node:crypto, no auth library
status: accepted
date: 2026-11-20
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008, D-0025]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0079 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the hand-written flow gets an outside review that finds a fault, or a move to an auth library is wanted (the record calls that cheap and acceptable); the owner can change this agent pick
---

# Sign in to central-hub-app with OpenID Connect on node:crypto, no auth library

## Context and Problem Statement

This record is central-hub-app's D-0005, moved into this register under D-0008 with a new number. There it was `accepted` with `decision-makers: [agents]`. Under D-0001 and D-0008 rule 3 an agent never accepts a record, so it comes here `proposed`, and accepting it is the owner's call. "The app" below is central-hub-app.

The app must sign visitors in through the platform's Keycloak (D-0025). The decider is an agent pick; the owner can change it. Should the flow use an auth library or be written on the standard library?

## Decision Drivers

- **Few parts:** central-hub-app's AGENTS.md rule 6 wants each part listed, pinned and at least 14 days old, and each library would pull its own transitive tree.
- **A light build:** the build at pod start runs `npm ci` on a small node, so a smaller tree is also a faster, lighter build.
- **Testable in the app's own tests:** the flow is small (one redirect, one token call, one signature check).
- **Hold down the risk of hand-written crypto.**

## Considered Options

1. The authorization code flow written on `node:crypto`.
2. Auth.js.
3. openid-client.
4. A proxy in front (oauth2-proxy).

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. The app signs visitors in through the platform's Keycloak with the authorization code flow, written on `node:crypto` (central-hub-app [spec 0007](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0007-sign-in-with-openid-connect.md)). No auth library is added.

The flow is small (one redirect, one token call, one signature check) and fully testable in the app. A library (Auth.js, openid-client, jose) would add a dependency to a repository whose rule 6 wants each part listed, pinned and at least 14 days old, and each would pull its own transitive tree; the build at pod start runs `npm ci` on a small node, so a smaller tree is also a faster, lighter build. The risk of hand-written crypto is held down by using only primitives from the standard library (RS256 verify, HMAC, HKDF, SHA-256), refusing everything but RS256, and testing each rejection (spec 0007 requirement 1).

Diagram: central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows the sign-in path.

### Consequences

- Good: no new dependency and no transitive tree.
- Bad: the code has had no outside review; the reviewer thread's pass and the tests are the review.

### Confirmation

- Each rejection in central-hub-app spec 0007 requirement 1 has a test (`services/web/tests/auth.test.ts`), and CI's `app` job checks that the built app enforces sign-in.

### Exit path

Delete `src/proxy.ts`, `src/lib/auth/`, `src/app/auth/`; or swap the files in `src/lib/auth/` for a library behind the same `decide()` guard.

## Pros and Cons of the Options

| Option | Why not |
|---|---|
| Auth.js | Large tree, its own session and database ideas, moves fast |
| openid-client | Good, but one more pin, and the flow is two HTTP calls here |
| A proxy in front (oauth2-proxy) | A second part to run per app; the app would still need to know the user. Reasonable later if more apps want the same front |

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0005-sign-in-without-an-auth-library.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0005, created 2026-11-20, dated 2026-11-21 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0005-sign-in-without-an-auth-library.md).
- Status there, as history: `accepted` by agents on 2026-11-21 (no time, approving commit, approval reference or names recorded; the record said a reviewer pass was required), first on central-hub-app's `main` in commit `304d0d4` (2026-11-21T01:43Z). Those facts are not carried as `accepted-evidence` here, because an agent's acceptance does not count under D-0008 rule 3.
- Not proven: the code has had no outside review; the reviewer thread's pass and the tests are the review. A later move to a library is cheap and acceptable.
- Related: central-hub-app [spec 0007](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0007-sign-in-with-openid-connect.md); D-0025 (Keycloak over OIDC for lab apps on c1).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
