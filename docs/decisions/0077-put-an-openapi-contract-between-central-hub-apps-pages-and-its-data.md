---
id: D-0077
title: Put an OpenAPI contract between central-hub-app's pages and its data
status: accepted
date: 2026-11-19
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0077 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the API needs writes or sign-in, or a second client appears
---

# Put an OpenAPI contract between central-hub-app's pages and its data

## Context and Problem Statement

This record is central-hub-app's D-0003, moved into this register under D-0008 with a new number. It was `proposed` there, with the owner as decider, and stays `proposed` here until the owner accepts it. "The app" below is central-hub-app.

Pages read files directly today, so the seam is code, not a contract. Per the coordinator's brief of 2026-11-19, the owner wants a Rust backend later and every part swappable (the Central Hub replaceability pillar); both are recorded in the project's private agent notebook, so this public register cannot link to them. The shape of this seam is an agent pick.

## Decision Drivers

- **Swap the backend cheaply:** one URL and a passing test suite, not a rewrite.
- **Usable from Rust:** the contract is a file, not code.
- **Replaceable** (the Central Hub replaceability pillar).

## Considered Options

1. A read-only HTTP API described in OpenAPI 3.1, with a contract test suite written against the HTTP API only.
2. Reading files directly from pages (today).
3. GraphQL.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. Pages get data from one client. The client talks to a read-only HTTP API described in OpenAPI 3.1. A contract test suite, written against the HTTP API only, decides whether a backend is acceptable. The first backend is a thin TypeScript layer in the app.

Diagram: central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows the seam between the pages and the API.

### Consequences

- Good: swapping a backend then costs one URL and a passing test suite, not a rewrite.
- Good: describing the contract as a file, not as code, keeps it usable from Rust.
- Bad: one more layer and one more test suite to keep in step with the pages.

### Confirmation

- `npm run contract` against a running backend passes (central-hub-app [spec 0003](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0003-api-contract-and-contract-tests.md)); CI runs it in the `app` and `image` jobs.

### Exit path

Delete `src/app/api/v1/` and point the client at another service that passes `npm run contract`. The OpenAPI file stays valid on its own.

## Pros and Cons of the Options

### Option 1: An OpenAPI contract

- Good: a backend in any language is acceptable when it passes the contract tests.
- Bad: the contract file and the pages must change together.

### Option 2: Reading files directly from pages

- Good: fastest.
- Bad: the seam is code, not a contract.

### Option 3: GraphQL

- Bad: more machinery than two read-only lists need.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0003-put-an-openapi-contract-between-the-pages-and-the-data.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0003, created 2026-11-19, dated 2026-11-20 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0003-put-an-openapi-contract-between-the-pages-and-the-data.md).
- Since then: `openapi/hub-api.yaml` is still the seam, but it now has writes, which meets this record's revisit trigger. The earlier migration map in spec 0017's owner-review drafts proposed importing it updated for that. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)).
- Related: central-hub-app [spec 0003](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0003-api-contract-and-contract-tests.md); D-0073, whose hub-mcp write tools call loop-engine's API.
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
