# Owner-review drafts

**Nothing on this page is in force.** It collects the changes that this repository's rules leave to the owner (owner gate OWN-G1) and that are still open. Spec [0017](../specs/0017-docs-contradictions-adr-guards-and-repo-boundaries.md) wrote it on 2026-12-06. On 2026-12-07 the owner approved parts C05 (option A), C13, C20, C29, C30, C32, C34, C35 (option a) and N1 (option A), and accepted the proposed records D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0074; spec [0021](../specs/0021-accept-adrs-and-enable-platform-brand-logos.md) applied them, and each change is one line in [CORRECTIONS.md](CORRECTIONS.md). Their sections were deleted from this page, as its rule says; the text before is in git. The same day the owner rejected D-0008's one register for both repositories: each repository keeps its own `docs/decisions/`, central-hub for platform and infrastructure decisions and central-hub-app for its app decisions, so part C36 (the migrated central-hub-app records) is withdrawn and its section deleted too.

The two parts left are owner choices: questions the records leave open. The owner can answer each by its label (for example "C19 yes" or "R01 starter-hub, private"). An agent then opens the PR that part names, and the part's section here is deleted in that PR.

## Contents

| Label | Kind | Record | What |
|---|---|---|---|
| [C19](#c19-standards-and-specs-across-the-two-repositories) | owner choice | STD- in both repositories | standards in each repository; `active` and `accepted` |
| [R01](#r01-starter-hubs-repository) | owner choice | D-0067 | the new repository's name and visibility |

## C19: standards and specs across the two repositories

**Owner choice.** STD-0001 and STD-0002 name different standards in each repository (here: names and the IP address plan; there: the component register and the slate theme). This repository says `active` for a standard in force (`docs/standards/README.md`); central-hub-app says `accepted`.

- **Draft:** as with decision records, each repository keeps its own standards in its own `docs/standards/`: platform standards here, app standards in central-hub-app. A citation that crosses repositories writes the repository name, `central-hub-app STD-0001`. Open: whether central-hub-app's standards say `active` once accepted, as this repository's do.
- **Specs stay in their own repositories** (a spec number is a file name, not an ID family, D-0007 rule 8). Cite them as `central-hub-app spec 0044`. central-hub-app's specs 0016 to 0044 head a section "Components (STD-0006)", which is this repository's standard; from 0045 they write "(STD-0001)", which is that repository's own register. Its specs need a pull request there to write `central-hub-app STD-0001`.
- This repository's specs all carry the template's sections (What and why, Out of scope, Acceptance criteria, Points to, Decision log). Spec 0003 has its Decision log before "Points to", and done spec 0009 heads "Points to" without "(read when)"; both are left as they are, because spec 0009's body is frozen and the order changes nothing.

## R01: Starter-Hub's repository

**Owner choice**, from D-0067 (proposed): the new repository's exact name (proposed: `starter-hub` in the same account) and whether it is public or private. Creating it is the owner's step. D-0067's extraction checklist is parked until then; nothing moves before.
