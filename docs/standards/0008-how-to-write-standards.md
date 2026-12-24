---
id: STD-0008
title: How to write standards
status: proposed
scope: every normative standard in docs/standards/ across platform, application, tooling, and library repositories
owner-system: 8 Platform
why: "D-0003 created the STD-NNNN family and docs/standards/README.md defined its register fields, but no normative standard defines when a rule belongs in a standard versus an ADR, spec, runbook, or skill, how rules stay version-agnostic and testable, or how deterministic checks are wired"
follows: ["RFC 2119 (Key words for use in RFCs to Indicate Requirement Levels)", "RFC 8174 (Ambiguity of Uppercase vs Lowercase in RFC 2119 Key Words)", "ISO/IEC Directives Part 2 (Rules for the structure and drafting of International Standards)"]
check: "`.github/docs-check/check_docs.py` checks front matter and IDs; `.github/docs-check/gen_index.py --check` checks the register table; `.github/docs-check/check_repo_standard.py` checks BCP 14 wording, required sections, version-agnostic titles, and non-empty check declarations on STD-0008 and newer"
---

# STD-0008: How to write standards

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" in this document are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only when, they appear in all capitals.

## Document-kind boundary

Choose the document kind by what the reader needs before writing a standard. Do not duplicate the same rule across kinds; link to the owning document instead (D-0012, D-0026).

| Kind | Path | Lifecycle | Question answered | Write this instead of a standard when |
|---|---|---|---|---|
| **Standard** | `docs/standards/NNNN-slug.md` | Living | What rule is in force right now, and how is it checked? | Always use a standard for a standing, testable rule that governs ongoing work across PRs or repositories. |
| **ADR (Decision)** | `docs/decisions/NNNN-slug.md` | Frozen record | Why was one option chosen over alternatives at a point in time? | The text explains trade-offs, options considered, and why a choice was made. |
| **Spec** | `docs/specs/NNNN-slug.md` | Frozen record | How will one bounded change be built and proved done? | The text plans a single feature, migration, or slice with acceptance criteria. |
| **Runbook** | `docs/runbooks/<verb-noun>.md` | Living | How do you execute one operational job step by step? | The text gives ordered commands, expected output, failure recovery, and cleanup. |
| **Reference** | `docs/reference/<topic>.md` | Living | How does a subsystem work, connect, or get configured? | The text describes current topology or behavior rather than prescribing pass/fail rules. |
| **Skill** | `skills/<name>/SKILL.md` | Living | What reusable agent procedure applies across projects? | The text packages a portable agent workflow rather than a repository policy. |

## Rule

1. **One ID family, sequential and permanent.** Every standard MUST live at `docs/standards/NNNN-slug.md` with four-digit zero-padded numbering (`STD-NNNN`) matching its front matter `id` (D-0003). Slugs MUST be lowercase, hyphenated, and aligned with the front matter `title`. Numbers MUST NOT be reused, and a standard file MUST NOT be deleted; retire or supersede it in place (`status: deprecated` or `status: retired`) with a link to its replacement.
2. **Version-agnostic titles and rules.** A standard title, filename, or rule heading MUST NOT embed a version number (such as `v1`, `v2`, or a historical draft number like `1.38`). Standards are living documents updated in place (D-0006); git history tracks revisions, and consumers cite the stable ID (`STD-NNNN`).
3. **Complete single-line register front matter.** Every standard MUST open with YAML front matter satisfying `.github/docs-check/schemas/standard.schema.json` (`id`, `title`, `status`, `scope`, `owner-system`, `why`, `follows`, `check`, plus `accepted-evidence` once `status: active`). Fields read by the register generator (`id`, `title`, `status`, `scope`, `owner-system`) MUST be single-line scalars without `|` characters or backslash escapes, and `docs/standards/README.md` MUST stay synchronized via `gen_index.py`.
4. **Honest lifecycle status.** Agents MUST open new standards with `status: proposed`. A standard MUST NOT be marked `active` without valid `accepted-evidence` recording explicit owner approval (D-0001). Substantive rule changes to an `active` standard require owner approval and are edited in place.
5. **BCP 14 normative structure.** Every standard written under this meta-standard (`STD-0008` and newer) MUST include:
   - the BCP 14 interpretation sentence immediately beneath the H1 heading;
   - `## Rule` containing numbered, atomic, testable requirements using uppercase `MUST`, `MUST NOT`, `SHOULD`, `SHOULD NOT`, or `MAY`;
   - `## Example that passes` showing a concrete compliant artifact, layout, or configuration;
   - `## Exit and revisit criteria` stating when the standard should be reconsidered and how to replace or drop it (REQ-0011);
   - `## Not covered here` drawing explicit scope boundaries so readers know what belongs in other standards or decisions.
6. **Mandatory verification hook.** Every standard MUST state in its `check:` front matter how its rules are verified. Mechanical rules (file paths, schemas, links, syntax, prohibited patterns) MUST be enforced by a deterministic, offline-capable check script with positive and negative tests in CI. Rules that require human or reviewer judgment MUST explicitly name the review rubric and, where automation is feasible later, record the automation gap rather than leaving `check:` blank.
7. **Single source of truth and anti-bloat.** Each rule MUST live in exactly one standard. Entrypoint files (`README.md`, `AGENTS.md`), runbooks, and other repositories MUST link to the standard ID rather than copying rule text. Prose MUST stay concise and concrete; remove obsolete rules in place instead of appending historical changelogs to the rule body.
8. **Public hygiene, neutrality, and FOSS alignment.** Standards in public repositories MUST contain zero secrets, private IP addresses, internal hostnames, personal paths, private-notebook links (D-0026 rule 4), owner first names or direct owner quotes (D-0016 rule 5), or proprietary third-party lock-in that violates `STD-0006`. Any companion data file (such as `components.yaml`) MUST be listed in `docs/standards/README.md`.

## Example that passes

`docs/standards/0009-repository-organization-and-progressive-disclosure.md` (`STD-0009`) conforms to this meta-standard:

- its filename `0009-repository-organization-and-progressive-disclosure.md` matches `id: STD-0009` and `title: Repository organization and progressive disclosure` with no version stamp;
- its front matter declares `status: proposed`, single-line register fields, outside references in `follows`, and a deterministic checker in `check`;
- its body opens with the BCP 14 clause, states numbered atomic rules under `## Rule`, includes `## Example that passes`, `## Exit and revisit criteria`, and `## Not covered here`, and is verified automatically by `.github/docs-check/check_repo_standard.py` and its unit test suite.

## Exit and revisit criteria

- **Revisit when:** the repository adopts a cross-repo schema registry that changes required standard front matter fields, the total number of standards exceeds 30, or `central-hub` splits standards into a standalone shared governance repository.
- **Exit path:** standards are plain Markdown files with flat YAML front matter; moving, merging, or replacing this meta-standard requires only updating `check_repo_standard.py` and the affected Markdown files with zero external service dependency.

## Not covered here

- Architecture decision record formatting and MADR 4 sections (covered by D-0001 and `docs/decisions/README.md`).
- Per-change specification authoring and acceptance criteria structure (covered by D-0007 and `STD-0005`).
- Knowledge-store note filing and INPARA folder rules (covered by the knowledge store's own organizing rules, outside code repositories per D-0026).
- Repository directory layout and progressive-disclosure tiers (covered by `STD-0009`).
