---
id: STD-0008
title: How to write standards
status: active
scope: every normative standard in docs/standards/ in this repository and any repository that adopts this standard
owner-system: 8 Platform
why: "D-0003 created the STD-NNNN family and docs/standards/README.md defined its register fields, but no normative standard defines when a rule belongs in a standard versus another document kind, how rules stay version-agnostic and testable, or how verification hooks are declared"
follows: ["RFC 2119 (Key words for use in RFCs to Indicate Requirement Levels)", "RFC 8174 (Ambiguity of Uppercase vs Lowercase in RFC 2119 Key Words)", "ISO/IEC Directives Part 2 (Rules for the structure and drafting of International Standards)"]
check: "`.github/docs-check/check_docs.py` checks front matter and IDs; `.github/docs-check/gen_index.py --check` checks the register table; `.github/docs-check/check_repo_standard.py` checks BCP 14 preamble and uppercase key words, required sections, version-agnostic titles, and non-empty check declarations on STD-0008 and newer; rules 7 and 8 (deduplication and hygiene/FOSS judgment) are verified by a reviewing agent"
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-24T03:43:04Z
  approved-commit: f09a668cff8dde3e009210cda54b206e79b8b9bb
  approval-ref: "the owner's typed approval of 2026-12-24 at 03:43 UTC directing promotion of STD-0008 and STD-0009 from proposed to active"
  approval-names: "names STD-0008 and STD-0009 directly for promotion from proposed to active; the message names no PR or head, so the commit is main's head when it was typed (PR #1348 merged as f09a668cff8dde3e009210cda54b206e79b8b9bb)"
  check: "read by the implementing agent against main at f09a668; this change flips status to active, records accepted-evidence, and regenerates the standards register row via gen_index.py; verified independently by a reviewing agent on this PR"
  merged: "pending: the PR activating STD-0008 and STD-0009; the proposed texts landed in PR #1348 merged as f09a668cff8dde3e009210cda54b206e79b8b9bb"
---

# STD-0008: How to write standards

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" in this document are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only when, they appear in all capitals.

## Document-kind boundary

Choose the document kind by what the reader needs before writing a standard. Do not duplicate the same rule across kinds; link to the owning document instead (D-0012, D-0026).

| Kind | Path | Lifecycle | Question answered |
|---|---|---|---|
| **Standard** | `docs/standards/NNNN-slug.md` | Living | What standing, testable rule is in force now, and how is it checked? |
| **ADR (Decision)** | `docs/decisions/NNNN-slug.md` | Frozen record | Why was one option chosen over alternatives at a point in time? |
| **Spec** | `docs/specs/NNNN-slug.md` | Frozen record | How will one bounded change be built and proved done? |
| **PRD** | `docs/PRD.md` | Living | What problem does the system solve, for whom, and what are its non-goals? |
| **Architecture** | `docs/architecture.md` | Living | How do the system's parts fit and connect today? |
| **Glossary** | `docs/glossary.md` | Living | What does each canonical term mean here? |
| **Reference** | `docs/reference/<topic>.md` | Living | How does a subsystem work, connect, or get configured? |
| **Runbook** | `docs/runbooks/<verb-noun>.md` | Living | How do you execute one operational job step by step? |
| **Postmortem** | `docs/postmortems/YYYY-MM-DD-slug.md` | Frozen record | What broke, what caused it, and what actions prevent recurrence? |
| **Diagrams** | `docs/diagrams/` | Living | Standalone source diagrams not embedded under `docs/reference/images/` (D-0012). |

Portable agent procedures shared across repositories belong in an Agent Skills repository (`SKILL.md`), not in `docs/standards/`.

## Rule

1. **One ID family, sequential and permanent.** Every standard MUST live at `docs/standards/NNNN-slug.md` with four-digit zero-padded numbering (`STD-NNNN`) matching its front matter `id` (D-0003). Slugs MUST be lowercase, hyphenated, and aligned with the front matter `title`. Numbers MUST NOT be reused, and a standard file MUST NOT be deleted; retire or supersede it in place (`status: deprecated` or `status: retired`) with a link to its replacement (D-0003 rule 6).
2. **Version-agnostic titles and rules.** A standard title, filename, or rule heading MUST NOT embed a version number (such as `v1`, `v2`, or a dotted release number like `3.12`). Standards are living documents edited in place (`docs/standards/README.md`); git history tracks revisions, and consumers cite the stable ID (`STD-NNNN`).
3. **Complete single-line register front matter.** Every standard MUST open with YAML front matter satisfying `.github/docs-check/schemas/standard.schema.json` (`id`, `title`, `status`, `scope`, `owner-system`, `why`, `follows`, `check`, plus `accepted-evidence` once `status: active`). Fields read by the register generator (`id`, `title`, `status`, `scope`, `owner-system`) MUST be single-line scalars without `|` characters or backslash escapes, and `docs/standards/README.md` MUST stay synchronized via `gen_index.py`.
4. **Honest lifecycle status.** Agents MUST open new standards with `status: proposed`. A standard MUST NOT be marked `active` without valid `accepted-evidence` recording explicit owner approval (D-0001). Substantive rule changes to an `active` standard require owner approval and are edited in place.
5. **BCP 14 normative structure.** Every standard numbered `STD-0008` and newer MUST include:
   - the BCP 14 interpretation sentence immediately beneath the H1 heading (before the first `##` section);
   - `## Rule` containing numbered, atomic, testable requirements using uppercase `MUST`, `MUST NOT`, `SHOULD`, `SHOULD NOT`, or `MAY`;
   - `## Example that passes` showing a concrete compliant artifact, layout, or configuration;
   - `## Exit and revisit criteria` stating when the standard should be reconsidered and how to replace or drop it (REQ-0011);
   - `## Not covered here` drawing explicit scope boundaries so readers know what belongs in other standards or decisions.
6. **Explicit verification hook.** Every standard MUST declare a non-empty `check:` field in front matter naming a script, a named review step, or `none yet` (matching `docs/standards/README.md`). For `STD-0008` and newer, mechanical rules (paths, schemas, links, syntax, prohibited patterns) SHOULD be enforced by a deterministic offline check script with automated tests in CI, and rules without a script MUST name their review step or state `none yet`.
7. **Single source of truth and anti-bloat.** Each normative rule MUST live in exactly one standard. Entrypoint files (`README.md`, `AGENTS.md`), other standards, and runbooks MUST link to the owning standard ID rather than repeating rule text. Remove obsolete requirements in place instead of appending historical changelogs to the rule body.
8. **Public hygiene, neutrality, and FOSS alignment.** Standards in public repositories MUST follow `D-0013` (zero secrets, private addresses, internal hostnames, or personal paths), `D-0016` rule 5 (zero owner first names or direct owner quotes in `docs/`), `D-0026` rule 4 (zero links into a private knowledge store), and `STD-0006` (no proprietary lock-in). Any companion data file (such as `components.yaml`) MUST be listed in `docs/standards/README.md`.

## Example that passes

`docs/standards/0009-repository-organization-and-progressive-disclosure.md` (`STD-0009`) conforms to this meta-standard:

- its filename `0009-repository-organization-and-progressive-disclosure.md` matches `id: STD-0009` and `title: Repository organization and progressive disclosure` with no version stamp;
- its front matter declares `status: proposed`, single-line register fields, outside references in `follows`, and its deterministic checker plus manual-review gaps in `check`;
- its body opens with the BCP 14 clause immediately beneath the H1, states numbered atomic rules with uppercase BCP 14 key words under `## Rule`, includes `## Example that passes`, `## Exit and revisit criteria`, and `## Not covered here`, and passes `.github/docs-check/check_repo_standard.py`.

## Exit and revisit criteria

- **Revisit when:** the repository adopts a cross-repo schema registry that changes required standard front matter fields, the total number of standards exceeds 30, or standards move into a standalone shared governance repository.
- **Exit path:** standards are plain Markdown files with flat YAML front matter; moving, merging, or replacing this meta-standard requires only updating `check_repo_standard.py` and the affected Markdown files with zero external service dependency.

## Not covered here

- Architecture decision record formatting, MADR 4 sections, and in-place correction rules (covered by `D-0001`, `D-0006`, and `docs/decisions/README.md`).
- Per-change specification authoring and acceptance criteria structure (covered by `D-0007` and `STD-0005`).
- Standalone knowledge-store organizing rules (outside code repositories per `D-0026` rule 1).
- Repository directory layout and progressive-disclosure tiers (covered by `STD-0009`).
