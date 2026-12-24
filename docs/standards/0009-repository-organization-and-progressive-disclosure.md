---
id: STD-0009
title: Repository organization and progressive disclosure
status: active
scope: this repository and any owned code, platform, application, dotfiles, skills, or library repository that adopts this standard
owner-system: 8 Platform
why: "D-0012 and D-0026 established kind-based docs and the docs-versus-knowledge split in central-hub; this version-agnostic standard unifies progressive-disclosure tiers, repository archetypes, pruning discipline, and mechanical compliance checks for repositories that adopt it"
follows: ["Diataxis documentation framework (as contrast: kind-based folders over four-box taxonomy)", "MADR 4 (Markdown Architectural Decision Records)", "Agent Skills specification (agentskills.io)", "ISO 10241-1 (Terminological entries in standards)"]
check: "`.github/docs-check/check_repo_standard.py` (stdlib-only, run by `.github/docs-check/run.sh guards`) checks entrypoints, AGENTS.md/CLAUDE.md parity and symlinks, bloat threshold, placeholder dirs, banned docs dirs, flat kind naming, private-notebook links, relative links, pytest basenames, and STD-0008 structure, with unit tests in `tests/test_check_repo_standard.py`; unknown top-level docs files, SECURITY.md presence, and capability naming are reviewer-checked (tracked automation gap)"
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-24T03:43:04Z
  approved-commit: f09a668cff8dde3e009210cda54b206e79b8b9bb
  approval-ref: "the owner's typed approval of 2026-12-24 at 03:43 UTC directing promotion of STD-0008 and STD-0009 from proposed to active"
  approval-names: "names STD-0008 and STD-0009 directly for promotion from proposed to active; the message names no PR or head, so the commit is main's head when it was typed (PR #1348 merged as f09a668cff8dde3e009210cda54b206e79b8b9bb)"
  check: "read by the implementing agent against main at f09a668; this change flips status to active, records accepted-evidence, and regenerates the standards register row via gen_index.py; verified independently by a reviewing agent on this PR"
  merged: "pending: the PR activating STD-0008 and STD-0009; the proposed texts landed in PR #1348 merged as f09a668cff8dde3e009210cda54b206e79b8b9bb"
---

# STD-0009: Repository organization and progressive disclosure

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" in this document are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only when, they appear in all capitals.

## Progressive-disclosure model

Every adopting repository is organized into three disclosure tiers so a human or coding agent opens only what the current task requires, reaching any canonical document kind in one hop from the repository root:

```text
Tier 0 — Root Entrypoints (1-hop orientation, always slim)
  README.md                 Human scope, quickstart, architecture-at-a-glance, "Where to look"
  AGENTS.md                 Canonical agent rules, validation commands, 1-hop "Where to look"
  CLAUDE.md                 Absent, symlink -> AGENTS.md, or starts with @AGENTS.md

Tier 1 — Canonical docs/ by Document Kind (created only when real files arrive; D-0012)
  docs/PRD.md               Living   What the system is for, goals, non-goals
  docs/architecture.md      Living   How components fit today (may become docs/architecture/ per D-0012 rule 3)
  docs/glossary.md          Living   Canonical terms (may become docs/glossary/ per D-0012 rule 3)
  docs/decisions/           Frozen   MADR 4 ADRs (NNNN-slug.md + generated README.md index)
  docs/specs/               Frozen   Per-change specs (NNNN-slug.md + README.md index)
  docs/standards/           Living   Normative rules in force (NNNN-slug.md + README.md register)
  docs/runbooks/            Living   Step-by-step operational procedures (<verb-noun>.md + README.md)
  docs/reference/           Living   Deep-dive explanations + README.md carrying the 5-layer map
  docs/postmortems/         Frozen   Blameless incident records (YYYY-MM-DD-slug.md)
  docs/diagrams/            Living   Standalone diagram sources when not under docs/reference/images/

Tier 2 — Tool-Native Implementation, Tests & Automation
  src/ | services/ | hosts/ | modules/ | skills/ | tests/ | scripts/ | .github/
```

Within Tier 1, `docs/reference/README.md` (when `docs/reference/` exists) publishes the five-layer progressive-disclosure map (D-0012 rule 13):

| Layer | Question answered | Canonical home |
|---|---|---|
| 1. Definitions | What does a term mean? | `docs/glossary.md` |
| 2. Standards | What rules are in force now? | `docs/standards/` |
| 3. Relationships | How do the parts fit and work? | `docs/architecture.md` and `docs/reference/` |
| 4. Constraints | What must or must not be done, and why? | `AGENTS.md` and `docs/decisions/` |
| 5. Best practices | How do we execute one job well? | `docs/runbooks/` |

## Repository archetypes

Apply the archetype that matches the repository; small repositories MUST NOT be inflated with empty folders for symmetry with platform hubs.

| Archetype | Applies to | Tier 0 minimum | Tier 1 (`docs/`) footprint | Tier 2 native root |
|---|---|---|---|---|
| **Platform / Infra Hub** (`platform`) | Cluster, cloud, and multi-host infrastructure hubs | `README.md`, `AGENTS.md`, `CLAUDE.md` symlink, `SECURITY.md` | Kind folders created on first real file (`decisions/`, `standards/`, `specs/`, `runbooks/`, `reference/`, `diagrams/`, `architecture.md`, `glossary.md`, `PRD.md`) | Capability-named IaC, manifests, `hosts/`, `.github/` |
| **Application / Service** (`app`) | Single apps, multi-service apps, plugins, MCP servers, CLIs | `README.md`, `AGENTS.md`, optional `CLAUDE.md` symlink | `docs/` created only when real docs exist; single-service repos stay flat (`src/`, `tests/`) without a `services/` wrapper | `src/` or `services/<name>/`, mirrored `tests/`, native manifest |
| **Dotfiles / Config** (`dotfiles`) | Workstation dotfiles and cross-harness agent config repos | `README.md`, `AGENTS.md`, `CLAUDE.md` symlink | Lean `docs/` only for real decisions, standards, reference, or runbooks; zero dead historical dumps | Tool-owned root (`Brewfile`, `hooks/`, `settings/`, `scripts/`, app dirs) |
| **Skills / Plugin Collection** (`skills`) | Portable Agent Skills and harness plugin catalogs | `README.md`, `AGENTS.md`, optional `CLAUDE.md` symlink | Lean `docs/` as needed; skill docs stay inside each skill (`SKILL.md` under 500 lines, 1-level-deep `references/`) | `skills/<name>/`, `scripts/`, `tests/` |
| **Modules / Scripts Library** (`library`) | Shared Terraform/OpenTofu modules or PowerShell script/module libraries | `README.md`, `AGENTS.md`, optional `CLAUDE.md` symlink | Lean `docs/` for standards, decisions, or reference only when needed; per-module usage lives in each module's `README.md` | `modules/<provider>/<name>/` or `<ModuleName>/` (`*.psd1`/`*.psm1`), `tests/` |

## Rule

1. **Tier 0 entrypoints are mandatory and non-diverging.** Every adopting repository MUST have a root `README.md` (human scope, quickstart, and 1-hop links) and a root `AGENTS.md` (canonical agent orientation, hard rules, validation commands, and 1-hop "Where to look" table). `AGENTS.md` MUST be the real file; `CLAUDE.md`, when present, MUST be a symlink resolving to root `AGENTS.md` or begin with `@AGENTS.md` on its first non-blank line (never an independent copy). When Copilot instructions are used, `.github/copilot-instructions.md` SHOULD symlink to `../AGENTS.md`.
2. **Keep entrypoints slim and scannable.** `AGENTS.md` MUST contain only non-obvious rules, hard boundaries, validation commands, and 1-hop links an agent cannot infer from the directory tree alone. `AGENTS.md` SHOULD stay at or under 250 lines and MUST NOT duplicate full standards, runbooks, or historical worklogs; place detailed tables and procedures in Tier 1 `docs/` and link to them.
3. **One-hop kind-based `docs/` layout with zero drift folders.** Repositories that hold documentation MUST sort `docs/` by the document kinds defined in `D-0012` (`PRD.md`, `architecture.md` or `architecture/`, `glossary.md` or `glossary/`, `decisions/`, `specs/`, `standards/`, `runbooks/`, `reference/`, `postmortems/`, `diagrams/`). Repositories MUST NOT create banned drift folders under `docs/` (`adr/`, `plans/`, `playbooks/`, `how-to/`, `tutorials/`, `knowledge/`, `explanations/`, `evidence/`): plans are `specs/`, how-tos are `runbooks/`, explanations are `reference/`, and decision provenance lives inline in each ADR's `More Information` section (D-0012, D-0026). Kind folders (`decisions/`, `specs/`, `standards/`, `runbooks/`, `reference/`, `postmortems/`) MUST remain flat (documents plus a `README.md` index; optional `images/` or `img/` subfolders under `reference/` or `runbooks/` for visual assets).
4. **Create directories on demand; forbid placeholder dirs.** Directories MUST be created only when their first real file arrives (`D-0012` rule 2). Repositories MUST NOT commit empty placeholder directories kept alive solely by `.gitkeep` or `.keep` files. Omit `docs/README.md` when root `README.md` and `AGENTS.md` already route in one hop directly to each document kind.
5. **Two-store boundary (`docs/` vs knowledge store).** Code repositories hold polished, consumer-facing documentation and MUST stand alone. Code repositories MUST NOT embed a working knowledge store or link into a private knowledge store (`D-0026` rules 1 and 4). Working research, scratch notes, and task backlogs stay in the separate knowledge store, which MAY link outward to code repositories without copying their runbooks.
6. **Tool-native layouts and capability naming.** Language, build, test, GitOps, Terraform, and Agent Skills native layouts outrank generic folder templates. Directories you invent MUST use lowercase hyphenated names and SHOULD be named by capability (`dns/`, `backup/`, `networking/`) rather than by a replaceable vendor product, except where a tool mandates a specific name (`SKILL.md`, `Dockerfile`, `PRD.md`, PowerShell module casing).
7. **Pruning discipline and record preservation.** Living documents are updated in place so each fact has one home (`STD-0008` rule 7). Obsolete archives, empty tombstone stubs, and dead scripts MUST be deleted rather than kept as stale clutter (git history is the archive). Frozen records (`decisions/`, `specs/`, `postmortems/`) and standards (`standards/`, per `STD-0008` rule 1 and `D-0003` rule 6) MUST NOT be deleted; supersede, deprecate, or retire them in place.
8. **Version-agnostic adoption.** Repositories adopting this standard MUST reference `STD-0009` (or `central-hub STD-0009` from other repositories) and MUST follow `STD-0008` rule 2 by never pinning titles, rules, or adoption records to version numbers.
9. **Public hygiene and link integrity.** Public repositories MUST obey `D-0013` (zero secrets, private addresses, internal hostnames, personal paths, or private third-party identifiers). Relative Markdown links across root entrypoints and `docs/` MUST resolve cleanly inside the repository.
10. **Mechanical compliance in CI.** Active repositories SHOULD run `check_repo_standard.py` (or an equivalent deterministic checker) in CI with pinned tooling and zero network fetches during test execution. Python test suites without `__init__.py` in test folders MUST avoid duplicate test basenames or configure `--import-mode=importlib`.

## Example that passes

`jonhill90/central-hub` (`platform` archetype) passes `python3 -I .github/docs-check/check_repo_standard.py .`:

- Tier 0: root `README.md` (concise human overview), `AGENTS.md` (under 100 lines with hard rules and 1-hop "Where to look" table), and `CLAUDE.md` symlinked to `AGENTS.md`.
- Tier 1: `docs/PRD.md`, `docs/architecture.md`, `docs/glossary.md`, flat kind folders `docs/decisions/`, `docs/specs/`, `docs/standards/`, `docs/runbooks/`, `docs/reference/` (with `docs/reference/README.md` publishing the five-layer map and `docs/reference/images/` for deterministic SVG plates), zero banned drift folders, zero placeholder `.gitkeep` folders, zero private-notebook links, and zero broken relative links.
- Tier 2: tool-native `hosts/` and `.github/` checks enforced on every PR.

A small `app` repository (such as a single-purpose CLI or plugin) passes equally cleanly with just root `README.md`, `AGENTS.md`, `CLAUDE.md -> AGENTS.md`, native source/test directories, and zero `docs/` folder until its first real architecture doc, ADR, or runbook arrives.

## Exit and revisit criteria

- **Revisit when:** a new code-repository archetype emerges that does not fit the five archetypes above, a cross-repository documentation portal requires a separate published site root, or a kind folder routinely exceeds 30 active documents without an index generator.
- **Exit path:** every rule maps to plain Markdown conventions and a single stdlib-only Python checker (`check_repo_standard.py`) with zero third-party runtime dependencies; any repository can drop, fork, or customize the checker by editing one file or declaring a repository-local ADR exception.

## Not covered here

- Standalone knowledge stores and their internal organizing rules (governed by the knowledge store's own specification, outside code repositories per `D-0026` rule 1).
- Internal code module architecture, package layering, or API design inside `src/` or `services/`.
- Infrastructure-as-code file conventions inside `hosts/` (covered by `STD-0004` and `D-0011`).
- FOSS licensing rules for third-party dependencies (covered by `STD-0006`).
- Meta-rules for drafting new standards (covered by `STD-0008`).
