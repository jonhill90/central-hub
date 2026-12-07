---
id: D-0083
title: Lay central-hub-app out as several services, host hub-mcp there, and keep no screenshots
status: accepted
date: 2026-12-01
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0008, D-0012]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0083 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: a service leaves for a repository of its own, or central-hub-app goes back to one app at the root
---

# Lay central-hub-app out as several services, host hub-mcp there, and keep no screenshots

## Context and Problem Statement

This record is central-hub-app's D-0009, moved into this register under D-0008 with a new number. There it was `accepted`, with the owner as decider. Under D-0008 rule 3 it keeps `accepted` only if the owner accepts the import by name, so it comes here `proposed`. It is not this register's D-0009, which holds loop-engine's subscription harness jobs through `acpx`; the two share only the number. "The platform repository" below is this one, central-hub.

central-hub-app held one web app at its root. `hub-mcp`, the read-only MCP server for agents, lived in the platform repository's `hosts/hub-mcp/`, although it reads the same fact graph as the web app's facts view. `docs/evidence/` held 22 screenshots, and the root README restated every setting. The decider is the owner.

## Decision Drivers

- **Two runnable units:** a lone app at the root would make the second one an exception.
- **The Central Hub's own code together,** not with the platform's infrastructure.
- **One home per fact** (the owner's `organize-repository` standard).
- **Screenshots are working material, not documentation.**

## Considered Options

1. The `Several services` profile of the owner's `organize-repository` standard (`jonhill90/skills`, `skills/organize-repository`).
2. Keep the web app at the root and leave `hub-mcp` in the platform repository.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. central-hub-app follows the `Several services` profile:

1. The web app moves, with its history, from the root to `services/web/`: its manifest and lock, `Dockerfile`, `.dockerignore`, configs, `catalog/`, `contract/`, `openapi/`, `src/` and `tests/`. It builds, tests and runs from there, and its image's build context is `services/web`.
2. `hub-mcp`, the read-only MCP server for agents, is copied from the platform repository's `hosts/hub-mcp/` to central-hub-app's `services/mcp/` (first named `hub-mcp/` there, later renamed; the package `hub_mcp`, the command `hub-mcp` and the token audience `hub-mcp` keep their names), unchanged apart from comments and README lines that named the platform's paths, and its lock: central-hub-app's rule 6 wants every pin at least 14 days old, so `pyproject.toml` sets uv's `exclude-newer` to 14 days back and the lock moved five packages one release back (recorded in central-hub-app's `docs/standards/0001-components.md`). Its tests run in CI job `hub-mcp` against PostgreSQL 16, with the platform's image digest. The platform's copy is removed in a later change here; until then the platform's chart still fetches its own copy. That change is [central-hub#1071](https://github.com/jonhill90/central-hub/pull/1071), merged 2026-12-02 UTC: it removed `hosts/hub-mcp/` and pointed the platform's chart at `services/mcp` in central-hub-app.
3. `docs/` stays sorted by kind of document, as in D-0012: `decisions/`, `specs/`, `standards/`, and now `reference/` for facts you look up, indexed by `docs/README.md`.
4. `docs/evidence/` (22 screenshots and their sha256 list) and `scripts/check-evidence.sh` are removed. The specs that named screenshots now say they were removed; git history keeps them.
5. The root keeps only entry points: `README.md` is short (services, how to run, where new things go, where to start), and its tables of settings, stores, image and API move to `docs/reference/web-app.md` unchanged in meaning.

**Why.** central-hub-app now holds two runnable units, so the standard's `services/<name>/` layout fits; a lone app at the root would make the second one an exception. `hub-mcp` reads the same fact graph as the web app's facts view and belongs with the Central Hub's own code, not with the platform's infrastructure. Screenshots are working material, not documentation: they went stale with each look change, needed a hash list to keep real notebook content out, and no test read them. A root README that restated every setting was where the docs would go stale first (the standard's "one home per fact").

**What else changes.** The check that kept real notebook folder names out of non-test files went with the evidence script: `hub-mcp` must name those folders to refuse them, so the check no longer fits. The public hygiene grep (keys, tailnet names, private addresses) stays and now covers both services. The docs job checks that every relative markdown link resolves (`scripts/check-links.py`). Paths in central-hub-app's specs 0001 to 0015 and its decisions 0001 to 0008 (here D-0075 to D-0082) are kept as written and are under `services/web/` (see central-hub-app's `docs/README.md`).

Diagram: central-hub-app's [architecture page](https://github.com/jonhill90/central-hub-app/blob/main/docs/architecture.md) shows the two services and what each reads.

### Consequences

- Good: each service builds, tests and runs from its own folder, with its own CI job.
- Bad: every build path gained a `services/web` prefix, and CI runs four jobs instead of three.
- Bad: until the platform drops its copy, `hub-mcp` exists twice; a fix made in one place must be made in the other. [central-hub#1071](https://github.com/jonhill90/central-hub/pull/1071) (merged 2026-12-02 UTC) already removed `hosts/hub-mcp/`, so `hub-mcp`'s code now lives only in central-hub-app.

### Confirmation

- central-hub-app CI's four jobs (`app`, `docs`, `hub-mcp`, `image`) each run from their own folder.
- central-hub-app's docs job link check (`scripts/check-links.py`) passes.

### Exit path

Either service can leave for a repository of its own by moving its folder and its CI job; neither reads the other's files. Going back to one app at the root is the reverse `git mv` of point 1.

## Pros and Cons of the Options

### Option 1: Several services

- Good: two runnable units, each with its own folder and job; `hub-mcp` sits with the code it shares a graph with.
- Bad: every build path changes, and for a while `hub-mcp` exists in two repositories.

### Option 2: Keep the old layout

- Good: no move.
- Bad: the second service is an exception, and `hub-mcp` stays with the platform's infrastructure.

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0009-adopt-several-services-layout-and-host-hub-mcp.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0009, created 2026-12-01, dated 2026-12-01 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0009-adopt-several-services-layout-and-host-hub-mcp.md).
- Status there, as history: `accepted`, decider the owner, on 2026-12-01 (no time, approving commit, approval reference or names recorded in central-hub-app), first on central-hub-app's `main` in commit `dc55043` (2026-12-02T02:03Z); the folder rename to `services/mcp` followed in `2d06286`. Those facts are not carried as `accepted-evidence` here: D-0008 rule 3 carries them only if the owner accepts the import by name.
- The earlier migration map in spec 0017's owner-review drafts proposed folding the hub-mcp hosting into D-0073 and leaving the folder layout to central-hub-app's README. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)).
- Related: central-hub-app's [`docs/README.md`](https://github.com/jonhill90/central-hub-app/blob/main/docs/README.md), its [web app reference](https://github.com/jonhill90/central-hub-app/blob/main/docs/reference/web-app.md) and [hub-mcp's README](https://github.com/jonhill90/central-hub-app/blob/main/services/mcp/README.md); D-0012 (docs sorted by kind); D-0073 (hub-mcp's admin-gated write tools); D-0009 here is a different record.
