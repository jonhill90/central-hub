---
id: SPEC-0021
kind: spec
title: Accept the proposed decision records and apply the owner-review drafts, and keep CC0 and MIT brand marks in the seven platform drawings
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Accept the proposed decision records and apply the owner-review drafts, and keep CC0 and MIT brand marks in the seven platform drawings

## What and why

Spec [0017](0017-docs-contradictions-adr-guards-and-repo-boundaries.md) left every change to an accepted record as a draft in [OWNER-REVIEW-DRAFTS.md](../decisions/OWNER-REVIEW-DRAFTS.md), behind owner gate OWN-G1, and the records written for central-hub-app's specs 0039 to 0050 stayed `proposed`. On 2026-12-07 at 06:32 UTC the owner approved, in the project chat, two gates by name: `GO-ADRS` (OWN-G1) and `GO-LOGOS` (OWN-G5). This change applies both. It serves the PRD's requirement that the records read as the current truth (D-0006) and that each piece names its exit path (REQ-0002).

1. **Accept the proposed records.** D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0074 move to `accepted`, each with `accepted-evidence` that names the owner's approval of 2026-12-07 and main's head when it was typed (`947dd1e`). The other proposed records (D-0013, D-0033, D-0037, D-0039, D-0040, D-0043, D-0045, D-0053 to D-0055 and D-0064) stay `proposed`.
2. **The decision changes the owner approved.** C05 option A (D-0046 rule 14: loop-engine's harness queue feeds the `acpx` builders; D-0032 rule 7 follows), C13 (D-0046 rule 21, as D-0073 rule 4 words it), C30 (D-0001 drops the retired wording that let an agent accept a record), C35 option a (D-0046 rule 11 kept, with the review of its trigger recorded), C34 (an Exit path section in D-0003, D-0011, D-0012, D-0015, D-0018, D-0023, D-0025, D-0026 and D-0027), and the STD-0006 rule 5 line of C29.
3. **What the accepted records ask for in place.** D-0009 rule 2 narrows D-0046 rule 8 and its decision driver; D-0010 rule 4 adds one line each to D-0038 and D-0051; D-0032 rule 7 has D-0046 rule 16 say its path is not live while `vpsEgressEnabled` is `false`.
4. **The corrections.** C32 renames the eight records whose file names no longer match their titles (D-0004, D-0005, D-0006, D-0016, D-0017, D-0038, D-0046, D-0051) and updates every link; done specs are edited for the names only. C29 and C20 rewrite the citations of retired, folded and reused numbers in accepted records and STD-0003 as drafted; approval facts never change (D-0006 step 7).
5. **N1 option A.** The new records keep D-0067 to D-0074. One line under "Folded and reused numbers" says D-0058, D-0060, D-0062 and D-0066 stay unused while files under `hosts/` and `.github/` still cite them.
6. **The guard's allowlist shrinks.** Every entry these parts resolve leaves `.github/docs-check/adr_guards_allowlist.json`. Done spec 0010 stays, for good, as C29 drafted. `OWNER-REVIEW-DRAFTS.md` keeps only the open owner choices C19 and R01.
7. **D-0008 is rejected.** On 2026-12-07 the owner rejected one decision register for both repositories and confirmed that each repository keeps its own `docs/decisions/`: central-hub for platform and infrastructure decisions, central-hub-app for its app decisions. D-0008 moves to `rejected`, part C36 is withdrawn, the nine copies of central-hub-app's records (D-0075 to D-0083, imported by PR #1132) are removed and their numbers retired in [CORRECTIONS.md](../decisions/CORRECTIONS.md), and D-0032 and D-0074 stop citing D-0008. central-hub-app restores its own records in a pull request there.
8. **Brand marks (`GO-LOGOS`).** [Brand icon provenance](../reference/brand-icons-provenance.md) and the drawing rules in [docs/reference/README.md](../reference/README.md) record that the seven drawings keep vendored marks on one condition: a mark from an outside file carries CC0-1.0 or MIT terms. `docs/reference/images/build.py` fails the build on any other licence. Caddy and Podman (Simple Icons 16.37.0, CC0-1.0) join `brand_marks.json`, and the VPS blocks in `lab-overview`, `whole-lab` and `central-hub-runtime` carry the Podman mark, because the VPS runs rootless Podman until spec 0011's cutover.

## Out of scope

- C19 (one home for standards) and R01 (Starter-Hub's repository): the owner has not answered them.
- The 376 citations of retired or folded IDs under `hosts/` and `.github/`. Some are printed by scripts and checked by tests, and the tailnet policy's comments render into the live policy, so they change with their scripts and tests in later PRs, and a tailnet apply waits for the owner's typed go (AGENTS.md rule 1).
- Done spec 0010's body (D-0007 rule 5).
- Cloudflare and Prometheus marks: no CC0-1.0 or MIT copy of their paths is vendored and checked, and neither has a block in the drawings.
- Any change to what runs: no host, chart or value changes here.
- Restoring central-hub-app's `docs/decisions/`: that repository's own pull request.

## Acceptance criteria

### Automated

- [x] `python3 -I .github/docs-check/check_adr_guards.py`: 0 errors; the only warnings are done spec 0010's.
- [x] `python3 -I .github/docs-check/tests/test_check_adr_guards.py`: OK.
- [x] `.github/docs-check/run.sh front-matter`: exit 0, with the decisions index regenerated by `gen_index.py`.
- [x] `.github/docs-check/run.sh links`: exit 0.
- [x] `python3 -I docs/reference/images/build.py --check`: the seven SVGs match `build.py`, with text at 13 px or more and no text, mark or border collisions.
- [x] `python3 -I .github/foss-check/check_components.py`: 0 errors.

### Manual (what the owner checks)

- [ ] Each changed record reads as the part the owner approved (the CORRECTIONS.md lines dated 2026-12-07 list them).
- [ ] The seven drawings, in the light and the dark theme, show the marks crisply and nothing overlaps.

## Points to (read when)

- [CORRECTIONS.md](../decisions/CORRECTIONS.md), "Accepted with the PR for spec 0021": read before changing any record this spec touched.
- [OWNER-REVIEW-DRAFTS.md](../decisions/OWNER-REVIEW-DRAFTS.md): read before acting on C19 or R01.
- [brand-icons-provenance.md](../reference/brand-icons-provenance.md): read before adding a mark.

## Decision log

- 2026-12-07: this spec is `proposed`, like specs 0013 to 0020. `done` needs the owner's acceptance evidence (D-0016 rule 6), which no agent can give itself.
- 2026-12-07: the accepted records keep their dates; D-0001 lets acceptance change `date`, and leaving it keeps the date the record was written, as the migrated records already do.
- 2026-12-07: `OWNER-REVIEW-DRAFTS.md` is kept with C19 and R01, not deleted, because the owner has not answered those two parts and spec 0017 links to the page.
- 2026-12-07: D-0008 is `rejected` with no `accepted-evidence`; the schema asks for it only on `accepted`, `superseded` and `deprecated`, and the rejection is recorded in the record and in CORRECTIONS.md.
- 2026-12-07: the accepted records' `merged` field says the PR's number and merge commit are added after it merges (D-0006 step 6), as earlier acceptances did.
