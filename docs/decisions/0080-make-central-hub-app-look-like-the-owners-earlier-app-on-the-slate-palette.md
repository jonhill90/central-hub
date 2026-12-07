---
id: D-0080
title: Make central-hub-app look like the owner's earlier app, on the slate palette
status: accepted
date: 2026-11-21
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
  approval-names: "names D-0080 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: the owner changes this agent pick or asks for a different look
---

# Make central-hub-app look like the owner's earlier app, on the slate palette

## Context and Problem Statement

This record is central-hub-app's D-0006, moved into this register under D-0008 with a new number. There it was `accepted` with `decision-makers: [agents]`. Under D-0001 and D-0008 rule 3 an agent never accepts a record, so it comes here `proposed`, and accepting it is the owner's call. "The app" below is central-hub-app.

On 2026-11-21 the owner reported that the app no longer looked like hill90-app. The first slice followed the quiet slate rules: square corners, green on links only, and no logo. The decider is an agent pick; the owner can change it.

## Decision Drivers

- **The owner's request is the requirement.**
- **Keep the slate tokens:** hill90-app's mark already uses the slate greys, so the slate palette and the old look agree.
- **A short part list:** colours in one file, and no framework brought in to copy a look.

## Considered Options

1. Take the structure and feel of hill90-app's UI on the slate tokens, with `lucide-react` icons.
2. Keep the quiet slate rules and only restyle some pages.
3. Copy hill90's Tailwind classes and components as they are.
4. Inline SVG icons by hand.

## Decision Outcome

Proposed option: **1**, as central-hub-app chose it. The app takes the structure and feel of hill90-app's UI: the mountain mark top left, a top bar with a centred search box, an icon side menu that collapses to icons, rounded cards, stat tiles with icon boxes, and a filled green primary button, with the current menu item tinted green. Colours stay the slate tokens. The slate standard's rules 2, 3 and 5 are rewritten to allow this (square corners, green on links only and no logo came from the first slate pass and are what made the app look different).

The old look was captured by running hill90-app locally and screenshotting it (`docs/evidence/hill90-home-desktop.png`), then compared with the new one (`docs/evidence/hill-look-desktop.png`; both screenshots were removed by D-0083, central-hub-app's old D-0009, and are kept in central-hub-app's git history).

Diagram: not applicable. A look, set out in central-hub-app's [slate theme standard](https://github.com/jonhill90/central-hub-app/blob/main/docs/standards/0002-slate-theme.md).

### Consequences

- Good: the app looks like the earlier app the owner asked for, with colours still in one file.
- Bad: the bell, theme toggle and avatar of the old top bar are not here: nothing real feeds them yet (no notifications, no per-person choice, sign-in is off).

### Confirmation

- central-hub-app [spec 0008](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0008-hill90-look.md) names the tests that prove the look.

### Exit path

`lucide-react` is imported only in `src/components/` and `src/app/` page files; swapping it touches those imports. The mark is one component, `HillLogo.tsx`; delete it and its line in `Shell.tsx`. A different theme is a new set of values in `tokens.css`.

## Pros and Cons of the Options

| Option | Why not |
|---|---|
| Keep the quiet slate rules and only restyle some pages | It is the thing the owner rejected |
| Copy hill90's Tailwind classes and components as they are | Tailwind and next-auth would come with them; the plain CSS keeps tokens in one file and the part list short |
| Inline SVG icons by hand | More code to keep; `lucide-react` is the same set the old app used (ISC licence, pinned, over 14 days old) |

## More Information

- Migrated from jonhill90/central-hub-app docs/decisions/0006-look-like-the-owners-earlier-app.md (commit 893ac73) into the single canonical register under D-0008. There it was central-hub-app D-0006, created 2026-11-21, dated 2026-11-21 and last updated 2026-12-01; the original is [kept at that commit](https://github.com/jonhill90/central-hub-app/blob/893ac73/docs/decisions/0006-look-like-the-owners-earlier-app.md).
- Status there, as history: `accepted` by agents on 2026-11-21 (no time, approving commit, approval reference or names recorded; the record said a reviewer pass was required), first on central-hub-app's `main` in commit `5677a13` (2026-11-21T06:09Z). Those facts are not carried as `accepted-evidence` here, because an agent's acceptance does not count under D-0008 rule 3.
- The earlier migration map in spec 0017's owner-review drafts proposed retiring this as a record and keeping it in the slate theme standard, since it is a visual style, not architecture. On 2026-12-07 the owner accepted the import as it stands (part C36, [CORRECTIONS.md](CORRECTIONS.md)).
- Not proven: the bell, theme toggle and avatar of the old top bar are not here: nothing real feeds them yet (no notifications, no per-person choice, sign-in is off). A real phone was not tried.
- Related: central-hub-app [spec 0008](https://github.com/jonhill90/central-hub-app/blob/main/docs/specs/0008-hill90-look.md), its [slate theme standard](https://github.com/jonhill90/central-hub-app/blob/main/docs/standards/0002-slate-theme.md) (`central-hub-app STD-0002`).
- Paths in this record are as written at the time; since D-0083 (central-hub-app's old D-0009) they are under `services/web/` in central-hub-app.
