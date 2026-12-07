---
title: Clear the docs' contradictions, guard decision-record citations in CI, keep every decision in this register, and draft Starter-Hub's move to its own repository, with every owner step left as a draft
status: proposed
date: 2026-12-06
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Clear the docs' contradictions, guard decision-record citations in CI, keep every decision in this register, and draft Starter-Hub's move to its own repository, with every owner step left as a draft

## What and why

The docs and records disagree with each other and with what runs on c1. A read-only audit on 2026-12-06 listed 36 contradictions across this repository and central-hub-app. The ones this repository can fix without the owner are fixed here; the ones that change an accepted record are drafted for the owner, never applied. The owner also directed on 2026-12-06 that every decision record lives in this repository's `docs/decisions/` only, and that Starter-Hub moves out of `hosts/` into a repository of its own. It serves the PRD's goal that a reader can trust the docs, and AGENTS.md rule 6 (each piece can be swapped).

The parts:

1. **Guards in CI.** `.github/docs-check/check_adr_guards.py`, run by `run.sh guards` and a new `guards` job in `.github/workflows/docs.yml`, with tests in `.github/docs-check/tests/test_check_adr_guards.py`. It fails on:
   - a citation of a retired or folded decision ID in `docs/` or the root Markdown files. The IDs are read from `docs/decisions/CORRECTIONS.md` "Folded and reused numbers", minus any number a record file holds again. A line that itself says the ID is retired or folded, a dated log line, an approval fact in front matter (D-0006 step 7) and `CORRECTIONS.md` pass. Citations under `hosts/` and `.github/` are counted, never gated;
   - a hub-mcp tool count or a loop-definition count that differs from the numbers in `docs/reference/images/build.py` (29 and 16), or a phrase on that file's `RETIRED` list;
   - a decision record whose file name and title disagree: the slug's first word is not the title's, or fewer than 85% of its words are in the title;
   - a file that cites an owner "Decision #N" but names no decision record and has no `No ADR:` line.
   Findings in a file on `.github/docs-check/adr_guards_allowlist.json` are warnings. Only accepted records, done specs and active standards may be listed, each with its reason; an entry with no finding fails, so the list only shrinks.
2. **Retired IDs out of the living docs.** Every runbook, the proposed records, and proposed spec 0008 cite the record and rule that hold a rule now, or say it in words, instead of a retired or folded ID. Accepted records, done spec 0010 and the two active standards that still cite one are allowlisted, and their corrections are drafted.
3. **One decision register.** Proposed D-0008 is rewritten for the owner's direction: every record lives here, central-hub-app's D-0001 to D-0009 move here with new numbers (a migration map), its three records accepted by agents come back as `proposed`, and its folder is retired by a pull request there. The decisions index says so until the move is done.
4. **Records for the app's architecture.** Proposed D-0068 to D-0074 record what central-hub-app specs 0039 to 0050 built: the task board, gated live runs and the scheduler, the ontology and runtime facts, the capability substrate and connectors, the open-weight lane, hub-mcp's write tools and what a spec's `done` means. Each stays `proposed`.
5. **Starter-Hub's own repository.** Proposed D-0067 records the move, every file it touches, and an extraction checklist parked until the owner names the repository and its visibility. Nothing moves in this change.
6. **Owner-review drafts.** [`docs/decisions/OWNER-REVIEW-DRAFTS.md`](../decisions/OWNER-REVIEW-DRAFTS.md) holds every change to an accepted record as an exact before-and-after draft: the dispatch plane (D-0046 rule 14), hub-mcp's write token (rule 21), the PRD exception's revisit (rule 11), D-0046's file name, D-0001's retired-record wording, the reused-ID citations in D-0015, D-0018 and D-0019, the missing exit paths, and the standards' status words.
7. **The hub-mcp name.** Written `hub-mcp` everywhere: the glossary row flags "hub MCP" and "central-hub-mcp", and the chart comments that said "the read-only hub MCP server" now say what it is, because it holds loop-engine's token.
8. **Drawings.** A switch dependency graph in [the loop-engine runbook](../runbooks/run-loop-engine-on-c1.md) and a new reference page, [live switches and costs](../reference/live-switches-and-costs.md), with the full switch table and what on c1 can cost money. A VPS-now-and-after diagram in D-0032 and [secrets-and-vps.md](../reference/secrets-and-vps.md). The page goes in `docs/reference/`, because D-0012 and D-0026 replaced `docs/explanations/` with it.
9. **Smaller fixes.** D-0032's title now leads with what its file name says. D-0008's own count of colliding IDs is corrected (D-0001 to D-0009, not D-0007). Proposed D-0037 and D-0039 get the Exit path section D-0001 asks for. Stale comments that said loop-engine takes nothing but dry runs are corrected.

## Out of scope

- Any change to an accepted record's body, an active standard's rule or a done spec's body: drafted only, in `OWNER-REVIEW-DRAFTS.md`, for the owner's review (D-0006).
- Accepting, rejecting or parking any record.
- Creating the Starter-Hub repository, moving its code, or the central-hub-app pull request that retires its `docs/decisions/`.
- Retired-ID citations under `hosts/` and `.github/`: counted by the guard, cleaned in later changes. Some render into live policy (the tailnet policy's comments), which needs the owner's apply.
- Any switch on c1.

## Acceptance criteria

### Automated

- [ ] `.github/docs-check/run.sh guards`: exit 0, with only allowlisted warnings, and all test cases pass.
- [ ] `.github/docs-check/run.sh front-matter`: exit 0; the decisions index matches the records.
- [ ] `.github/docs-check/run.sh links`, `markdown`, `words`, `runbooks` and `figures`: exit 0.
- [ ] `git grep -nwE 'D-00(30|31|34|35|36|41|42|44|56|57|58|59|60|61|62|63|65|66)' -- docs/runbooks docs/reference docs/glossary.md docs/PRD.md docs/architecture.md`: nothing outside lines that say the ID is retired or folded.
- [ ] Every new or edited proposed record in `docs/decisions/` has `status: proposed` and an Exit path section.

### Manual (what the owner checks)

- [ ] Each draft in `OWNER-REVIEW-DRAFTS.md` reads right; the owner accepts, edits or drops each one by name.
- [ ] The migration map for central-hub-app's records matches what the owner wants kept.
- [ ] The Starter-Hub repository's name and visibility.

## Points to (read when)

- [D-0006](../decisions/0006-allow-corrections-to-accepted-records.md): read before turning any draft into a correction PR.
- [CORRECTIONS.md](../decisions/CORRECTIONS.md) "Folded and reused numbers": read when the guard flags an ID.
- [D-0019](../decisions/0019-check-docs-on-every-pr.md): read before changing a docs check.

## Decision log

- 2026-12-06: the switches page is `docs/reference/live-switches-and-costs.md`, not `docs/explanations/`, because accepted D-0012 and D-0026 removed that folder.
- 2026-12-06: the new records take D-0067 to D-0074, not the folded numbers D-0058, D-0060, D-0062 and D-0066 that D-0006 offers to the next new record, because 44, 31 and 9 files under `hosts/` and `.github/` still cite the folded D-0058, D-0062 and D-0066 with their old meaning, and D-0060 alone would leave a gap; the choice is the owner's (`OWNER-REVIEW-DRAFTS.md`, numbering).
- 2026-12-06: the guard lets a line that says "retired" or "folded" keep the ID, the way CORRECTIONS.md's own lines of 2026-11-30 replaced links with "the plain ID and a pointer to this file".
