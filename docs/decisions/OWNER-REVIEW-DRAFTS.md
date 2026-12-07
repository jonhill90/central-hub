# Owner-review drafts

**Nothing on this page is in force.** It collects every change that this repository's rules leave to the owner (owner gate OWN-G1): corrections and decision changes to accepted records, active standards and done specs, the move of central-hub-app's records into this register, and the choices the new proposed records wait on. Spec [0017](../specs/0017-docs-contradictions-adr-guards-and-repo-boundaries.md) wrote it on 2026-12-06.

Each part names its kind:

- **Correction:** fixes an error without changing what was decided (D-0006 "What counts as a correction"). It ships as its own PR, branch `docs/correct-d-nnnn-<short>`, with the before and after text below, a reviewing agent's note, and the owner's approval naming the PR and its head.
- **Decision change:** changes a rule, a scope or a list. The owner accepts it by name in a PR, and the record is edited in place with one line under "Decision changes" in [CORRECTIONS.md](CORRECTIONS.md) (D-0006 "A changed decision").
- **Owner choice:** a question the proposed records leave open.

The owner can answer each part by its label (for example "C05 option A", "C30 yes", "C34 drop D-0027"). An agent then opens the PR that part names. When a part's PR merges, its entry in `.github/docs-check/adr_guards_allowlist.json` is removed in the same PR, and its section here is deleted.

## Contents

| Label | Kind | Record | What |
|---|---|---|---|
| [C05](#c05-the-dispatch-plane-d-0046-rule-14) | decision change | D-0046 rule 14 | loop-engine's harness queue, not Paperclip, hands work to the `acpx` builders |
| [C13](#c13-hub-mcps-write-token-d-0046-rule-21) | decision change | D-0046 rule 21 | hub-mcp holds loop-engine's token for its admin-gated tools |
| [C35](#c35-the-prd-exception-d-0046-rule-11) | decision change | D-0046 rule 11 and title | the "until the agents can make repos" exception's revisit |
| [C32](#c32-file-names-that-no-longer-match-their-titles) | correction | D-0046 and seven more | file names renamed to their titles |
| [C30](#c30-d-0001s-retired-record-wording) | decision change | D-0001 | drop the wording that lets agents accept a record |
| [C29](#c29-retired-and-folded-ids-in-accepted-files) | correction | D-0002, D-0012, D-0027, D-0047 to D-0052, STD-0003, STD-0006, spec 0010 | name what holds each retired rule now |
| [C20](#c20-reused-numbers-cited-with-their-old-meaning) | correction | D-0015, D-0018, D-0019 | reused D-0008, D-0009 and D-0014 cited with their old meaning |
| [C34](#c34-accepted-records-with-no-exit-path) | decision change | nine accepted records | add the Exit path section D-0001 asks for |
| [C18 to C21, C31](#c18-to-c21-and-c31-one-register-and-the-records-accepted-by-agents) | owner choice | D-0008 and central-hub-app D-0001 to D-0009 | the migration map; the three records accepted by agents |
| [C36](#c36-the-nine-migrated-central-hub-app-records-d-0075-to-d-0083) | owner choice | D-0075 to D-0083 | central-hub-app's nine records, now in this register, for one review |
| [C19](#c19-standards-and-specs-across-the-two-repositories) | owner choice | STD- in both repositories | one home for standards; `active` and `accepted` |
| [N1](#n1-numbering-of-the-new-records) | owner choice | D-0067 to D-0074 | folded numbers left unused |
| [R01](#r01-starter-hubs-repository) | owner choice | D-0067 | the new repository's name and visibility |

## C05: the dispatch plane (D-0046 rule 14)

**Kind:** decision change. **Why:** rule 14 names Paperclip as the place that holds work for "the `acpx` builders on the builder host". What was built is loop-engine's own harness queue on c1: central-hub-app spec 0044's run leases and pull queue, which an `acpx` worker on the agent box pulls over loop-engine's worker route (D-0009, proposed). No worker takes work from Paperclip today, as rule 14 itself says. D-0068 (proposed) leaves Paperclip's place beside the task board open in its rule 9.

**Option A (recommended):** loop-engine's harness queue hands work to the `acpx` builders; Paperclip holds work only for OpenClaw and Hermes Agent on the VPS. Edits to rule 14:

- Before: "Paperclip only holds work for remote workers: OpenClaw and Hermes Agent beside it on the VPS, and the `acpx` builders on the builder host."
- After: "Paperclip only holds work for remote workers on the VPS: OpenClaw and Hermes Agent beside it. The `acpx` builders take their work from loop-engine's harness queue on c1 over its worker route (D-0009), not from Paperclip."
- Before: "The pull adapters are a later change: the `acpx` builders reach Paperclip's 3100 only through an inbound path into the VPS that rule 16's follow-up adds, and OpenClaw's and Hermes Agent's need a network to Paperclip that a later change names; until then no worker takes work from Paperclip, and `delegate.sh` and `acpx` dispatch as they do today (rule 19)."
- After: "The pull adapters are a later change: OpenClaw's and Hermes Agent's need a network to Paperclip that a later change names; until then no worker takes work from Paperclip, and `delegate.sh` and `acpx` dispatch as they do today (rule 19)."
- Same PR: D-0046's More Information names D-0009, and D-0032 rule 7 drops rule 14 from the rules it tidies.

**Option B:** keep rule 14 as written, and build a Paperclip pull adapter in loop-engine (rule 19's one adapter through `openapi/hub-api.yaml`), so loop-engine's queue feeds from Paperclip. Nothing changes in the record; the work is a new central-hub-app spec.

**Option C:** keep both queues and decide later. Rule 14 and what runs stay in conflict.

## C13: hub-mcp's write token (D-0046 rule 21)

**Kind:** decision change. **Why:** rule 21 says hub-mcp "stays read-only" and "holds no write token". On c1, `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml` has `loopControl.enabled: true` and `confirmed: true`, so hub-mcp holds loop-engine's API token (OpenBao key `c1/loop-engine`) and offers 11 admin-gated write tools of its 29. D-0073 (proposed) records the choice and its options; this is the in-place edit it asks for.

- Before (rule 21): "**`hub-mcp` stays read-only.** It holds no write token and gets no route beyond c1's Gateway with Keycloak sign-in."
- After (rule 21): "**`hub-mcp` writes only through loop-engine.** It holds loop-engine's API token for that, offers its write tools only to callers in its admin groups, never writes a database itself, and gets no route beyond c1's Gateway with Keycloak sign-in (D-0073)."
- Same PR: the glossary's hub-mcp row keeps its wording (it already says an admin can start, steer, approve and resume a loop).

The other way, D-0073's option 2, keeps rule 21 and sets `loopControl.enabled: false` on c1 instead.

## C35: the PRD exception (D-0046 rule 11)

**Kind:** decision change, or "keep as is". **Why:** rule 11 keeps OpenClaw's and Hermes Agent's config in `hosts/vps-apps/` "although the PRD puts apps in their own repos", because "no route for the agents to create a repository was found". D-0046's title ends "until the agents can make repos". Since then:

- central-hub-app is its own repository, and the owner decided on 2026-12-06 that Starter-Hub gets one too (D-0067);
- the agent box carries a repository-creation wrapper, `hosts/ansible/roles/agent_box/files/repo-create.sh`.

So the revisit trigger is probably met. Not checked: whether that wrapper has created a repository on this account, and with which token.

**Draft for the owner:** either (a) keep rule 11 and record in its text that the trigger was reviewed on this date and kept, or (b) move OpenClaw's and Hermes Agent's config to a repository of their own, by a new record that names the repository and an extraction like D-0067's, and then drop "until the agents can make repos" from D-0046's title (which renames the file; see C32).

## C32: file names that no longer match their titles

**Kind:** correction (a file name, D-0006). `check_adr_guards.py` lists each one as a warning. Renaming a file updates every link to it in the same PR; nothing else changes.

| Record | File name now | Proposed file name |
|---|---|---|
| D-0046 | `0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md` (7 files link to it) | `0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md` |
| D-0004 | `0004-allow-reuse-of-void-ids-during-foundation.md` | `0004-during-foundation-allow-reuse-of-void-or-folded-ids.md` |
| D-0005 | `0005-measure-central-hub-against-eight-pillars.md` | `0005-measure-central-hub-against-six-industry-pillars-plus-two.md` |
| D-0006 | `0006-allow-corrections-to-accepted-records.md` | `0006-edit-accepted-records-in-place.md` |
| D-0016 | `0016-give-records-an-evidence-file-and-neutral-approval.md` | `0016-cite-research-batches-and-sources-inline.md` |
| D-0017 | `0017-replace-kube-proxy-and-announce-lb-addresses-with-cilium.md` | `0017-on-home-lab-clusters-let-cilium-replace-kube-proxy.md` |
| D-0038 | `0038-run-openbao-on-its-own-vm-as-the-secrets-store-with-sops-for-bootstrap-files.md` | `0038-run-openbao-as-the-labs-secrets-store.md` |
| D-0051 | `0051-use-external-secrets-and-local-path-as-c1s-secret-and-storage-add-ons.md` | `0051-use-external-secrets-and-the-local-path-provisioner-on-c1.md` |

D-0032 (proposed) was fixed in spec 0017's PR by leading its title with what its file name says.

## C30: D-0001's retired-record wording

**Kind:** decision change. D-0001's acceptance text still lets an agent accept a record under a governance record retired on 2026-11-30 (CORRECTIONS.md). The approval rule of 2026-12-01 (owner decision A1, AGENTS.md rule 1) does not let an agent accept a decision, and D-0008 (proposed) rule 3 and rule 10 ask for this edit. Four lines in D-0001's "Decision Outcome":

- Before: "The owner moves it to `accepted`, `rejected` or `parked`, or, since D-0042, an agent does with the reviewer's clearance (D-0042 rule 3; the owner's messages of 2026-11-14, 07:42 to 07:44 UTC, ending their own approval of PRs for the greenfield build-out; who approves in their place is an agent pick)."
- After: "The owner moves it to `accepted`, `rejected` or `parked`."
- Before: "Agents write only `proposed`, except under D-0042 rule 3."
- After: "Agents write only `proposed`."
- Before (in "What the owner approves"): "Since D-0042 (on the owner's messages of 2026-11-14, 07:42 to 07:44 UTC; who approves in their place is an agent pick), the reviewer's clearance approves the head in the same way, with `approved-by: agents`, except for the steps D-0042 rule 6 keeps for the owner."
- After: the sentence is removed.
- Before (in "Immutability"): "which the owner approves the same way (since D-0042, the agents' pass, D-0042 rule 3)" and "Lifecycle fields (`status`, `superseded-by`) change only when the owner approves, or, since D-0042, with the reviewer's clearance (D-0042 rule 3)."
- After: "which the owner approves the same way" and "Lifecycle fields (`status`, `superseded-by`) change only when the owner approves."
- Same PR: the `approved-by` enum's `agents` value in `.github/docs-check/schemas/common.schema.json` stays, because records accepted that way keep their approval facts (D-0006 step 7); its comment names the retired rule only as history.

## C29: retired and folded IDs in accepted files

**Kind:** correction, except where marked. Each line keeps what the file says in its own words and names what holds the rule now (CORRECTIONS.md "Folded and reused numbers"). Approval facts (`approved-by`, `approved-at`, `approved-commit`, `approval-ref`, `approval-names`) never change (D-0006 step 7), so citations there stay, and the guard skips them; a `check` field may be corrected.

| File | Where | Cites | Draft |
|---|---|---|---|
| D-0002 | "In words" under Decision Outcome | the retired merge record | "is merged once its checks pass (AGENTS.md rule 2)" |
| D-0012 | Consequences | the retired merge record | "These PRs are merged like every other PR (AGENTS.md rule 2)." |
| D-0027 | Consequences | the retired merge record | "a record is accepted only on the owner's named approval (D-0001)" |
| D-0047 | front matter `check`; rule 3 | the retired acceptance record | `check`: add "under a rule since retired (CORRECTIONS.md)"; rule 3: "because it is money (AGENTS.md rule 1)" |
| D-0048 | front matter `check`; Consequences; More Information | the retired acceptance and pipeline records | `check` as above; "The agent box's pipeline already runs every change instead."; drop the pipeline record from Related |
| D-0049 | front matter `check`; Debian rule | the retired acceptance and rebuild records | `check` as above; the rebuild record's citation is dropped, and the sentence stands without it |
| D-0050, D-0051, D-0052 | front matter `check` | the retired acceptance record | `check` as above |
| STD-0003 | front matter `check` | the retired acceptance record | as for D-0047; a change to an active standard needs the owner's approval (`docs/standards/README.md`) |
| STD-0006 | rule 5 | the retired card-tap and acceptance records | **decision change:** "a message they write (AGENTS.md rule 1)" in place of the card tap; "with the agents' pass" stays without the citation |
| spec 0010 | its choices and checks | the retired box and inventory records | **leave as is:** a done spec is history (D-0007 rule 5); allowlisted for good, or cleared by a line that says each ID is retired |

**Outside the gate:** 376 citations of retired or folded IDs under `hosts/` and `.github/` (the guard's report). Most are comments; some are printed by scripts and checked by tests (for example the secrets-store SKIP line), and the tailnet policy's comments render into the live policy, so changing them is a tailnet apply that waits for the owner's typed go (AGENTS.md rule 1). They are cleaned in later changes, script and test together.

## C20: reused numbers cited with their old meaning

**Kind:** correction (a wrong cross-reference). D-0008, D-0009 and D-0014 were reused on 2026-12-06 (CORRECTIONS.md); these accepted records cite the folded records that held those numbers before. The history keeps its meaning by naming the record that holds the old rule now.

| Record | Before | After |
|---|---|---|
| D-0015, More Information | "Related records: D-0001, D-0003, D-0004, D-0006, D-0009, D-0014." | "Related records: D-0001, D-0003 (its Standards and Requirements rows hold the folded standards and requirements records), D-0004, D-0006." |
| D-0018, Context | "not a reason to keep it in a greenfield system (D-0014)." | "not a reason to keep it in a greenfield system (the requirements family record, now folded into D-0003)." |
| D-0018, More Information | "Related records: D-0001, D-0003, D-0006, D-0014, D-0015, D-0016." | "Related records: D-0001, D-0003, D-0006, D-0015, D-0016." |
| D-0019, Context | "D-0009 and the evidence file for D-0008" | "the standards-family record (now folded into D-0003) and the evidence file for the PRD-and-root-folders record (now folded into D-0007)" |
| D-0019, Decision Drivers | "**Keep the root short** (D-0008)." | "**Keep the root short** (D-0007 rule 10)." |
| D-0019, Consequences | "in a root that D-0008 keeps for entry points" | "in a root that D-0007 rule 10 keeps for entry points" |
| D-0019, More Information | "D-0008 (short root)" | "D-0007 rule 10 (short root)" |

## C34: accepted records with no Exit path

**Kind:** decision change (it adds to what a record decides). D-0001 asks every record for an Exit path, and REQ-0002 and AGENTS.md rule 6 want each piece swappable. Nine accepted records have no Exit path section. Proposed D-0037 and D-0039 got theirs in spec 0017's PR. Each draft below is one new `### Exit path` section after Confirmation.

| Record | Draft Exit path |
|---|---|
| D-0003 (ID families) | The IDs are plain text in Markdown. Dropping a family is a search and replace logged under "ID changes" (D-0003 rule 5); its tasks rule already names the way out for tasks. |
| D-0011 (`hosts/` layout) | Each vendor product is one subfolder, so a product is swapped by replacing its folder; moving machine code out of `hosts/` is a move of folders with the runbooks repointed in the same PR. |
| D-0012 (docs by kind) | Each kind is one folder with a README index; merging or splitting kinds is a move of files with the links updated in the same PR, and the docs checks follow the folder map. |
| D-0015 (`RB-NNNN`) | The IDs are text; a new scheme is a scripted rename logged under "ID changes", as this one was. |
| D-0018 (`RM-NNNN`) | As D-0015. |
| D-0023 (Argo CD) | The repository holds plain manifests and Helm charts any GitOps engine reads; another engine is installed beside Argo CD, takes the same folders, and Argo CD is removed with no change to the manifests. |
| D-0025 (Keycloak over OIDC) | Apps speak only OIDC to the issuer named `sso`, so another OIDC provider replaces Keycloak behind the same name; its database leaves by `pg_dump` (rule 3). |
| D-0026 (docs or knowledge) | Docs here and working knowledge elsewhere are both plain Markdown; moving a page across is a copy with its sources, and nothing here links into the other store. |
| D-0027 (c1 reads central-hub early) | Pausing c1's sync (`c1Project.syncPaused: true`, break-glass path F in spec 0003) stops c1 reading this repository at once; removing c1's Argo CD Application ends it. |

## C18 to C21 and C31: one register, and the records accepted by agents

**Owner choice.** D-0008 (proposed) now records the owner's direction of 2026-12-06: every decision record lives in this repository. Until the move is done, a bare ID here means this repository's record, and the other repository's records are written `central-hub-app D-000N` (D-0008 rule 7; the decisions index says so).

**C31, accepted by agents:** central-hub-app D-0005, D-0006 and D-0007 are `accepted` with `decision-makers: [agents]`. Under D-0001 and D-0008 rule 3 an agent never accepts a record. They come into this register as `proposed`, or are folded or retired as below, and the owner decides each.

**Migration map** (central-hub-app's `docs/decisions/` at `b60a265`; the new numbers are taken when the import PR is opened). central-hub-app's PR #67 then removed its nine record files, so all nine were imported as D-0075 to D-0083 (part [C36](#c36-the-nine-migrated-central-hub-app-records-d-0075-to-d-0083)); the retire and fold proposals below stay open as the owner's options for each:

| central-hub-app record | Status there | Proposed here | Why |
|---|---|---|---|
| D-0001, start from a new repository with the catalog behind one module | proposed, owner | import as a new proposed record | it sets the app and platform repository boundary, which still holds and has no record here |
| D-0002, show agent sheets from files, read-only, and reject secrets | proposed, owner | retire as stale, after a check | since central-hub-app spec 0035 agents live in loop-engine's workbench store; whether sheet files are still read is not checked |
| D-0003, an OpenAPI contract between the pages and the data | proposed, owner | import as a new proposed record, updated | `openapi/hub-api.yaml` is still the seam, but it now has writes |
| D-0004, where the app image is stored | proposed, owner | fold into D-0054 | c1 runs a stock image pinned by digest and builds the app at pod start; D-0054 covers pulls by digest |
| D-0005, sign in with OpenID Connect on node:crypto | **accepted, agents** | import as a new proposed record, waiting on D-0025 | a real security choice, accepted by agents |
| D-0006, look like the owner's earlier app | **accepted, agents** | retire as a record; keep it in the slate-theme standard | a visual style, not architecture |
| D-0007, read the notebook from a folder of files | **accepted, agents** | fold into D-0026 | D-0026 already separates docs from working knowledge |
| D-0008, run the pickup loop in the app | proposed, owner | import as a new proposed record | it runs on c1 in dry-run mode with no record here |
| D-0009, several services and hub-mcp hosted in the app | accepted, owner | fold the hub-mcp hosting into D-0073; leave the folder layout to the app's README | where hub-mcp's code lives is architecture; the layout is the app's housekeeping |

**The two PRs:**

1. Here: one PR imports the records the owner keeps, each `proposed` (D-0009's acceptance carried only if the owner accepts the import by name, D-0008 rule 3), adds one "ID changes" line per record to CORRECTIONS.md (`central-hub-app D-000N` → `D-NNNN`), and lists them in the index.
2. In central-hub-app: one PR replaces each record file with a pointer to its new home, retires `docs/decisions/` (its README says where records live now), moves its two standards here the same way (C19), and adds a CI check that fails on any new file under `docs/decisions/`.

**C21:** D-0008's own text said only D-0001 to D-0007 collide; it now says D-0001 to D-0009, nine collisions (fixed in spec 0017's PR).

**New records waiting on the owner** for central-hub-app specs 0039 to 0050, all `proposed`: D-0068 (the task board), D-0069 (live runs, the scheduler and operational loops), D-0070 (runtime facts and the ontology), D-0071 (skills, connectors, read actions only), D-0072 (provider lanes and the open-weight lane), D-0073 (hub-mcp's write tools, C13) and D-0074 (what a spec's `done` means).

## C36: the nine migrated central-hub-app records (D-0075 to D-0083)

**Owner choice.** central-hub-app's PR #67 removed its nine decision records under the one-register rule (D-0008) without moving them here. They now live in this register, read from central-hub-app commit `893ac73`, each `proposed` with its original date and a "Migrated from" line in its More Information. Their substance is unchanged; only what the move needs was changed: "the app" names central-hub-app, old IDs are rewritten to the new numbers, links into central-hub-app point at its `main` on GitHub, and agent and owner acceptances there are kept as history, not as `accepted-evidence` (D-0008 rule 3).

| central-hub-app record | Status there | Record here | C18 map's other option |
|---|---|---|---|
| D-0001, start from a new repository with a catalog seam | proposed, owner | D-0075 | — (import) |
| D-0002, show agent sheets from files and reject secrets | proposed, owner | D-0076 | retire as stale, after checking whether sheet files are still read |
| D-0003, an OpenAPI contract between the pages and the data | proposed, owner | D-0077 | update for the writes the API now has |
| D-0004, where the app image is stored | proposed, owner | D-0078 | fold into D-0054 |
| D-0005, sign in with OpenID Connect on node:crypto | accepted, agents | D-0079 | — (import, waits on D-0025) |
| D-0006, look like the owner's earlier app | accepted, agents | D-0080 | retire as a record; keep it in the slate theme standard |
| D-0007, read the notebook from a folder of files | accepted, agents | D-0081 | fold into D-0026 |
| D-0008, run the pickup loop in the app | proposed, owner | D-0082 | — (import) |
| D-0009, several services and hub-mcp hosted in the app | accepted, owner | D-0083 | fold the hub-mcp hosting into D-0073; leave the layout to the app's README |

D-0083 is not this register's D-0009 (`acpx` harness jobs); the two only shared a number.

**Draft for the owner:** answer "C36 accept all", "C36 accept D-0075 to D-0083 except …", or name the C18 option for a record. An agent then opens the PR that moves each accepted record to `accepted` with its `accepted-evidence`, adds one "ID changes" line per record to CORRECTIONS.md (`central-hub-app D-000N` → `D-NNNN`, D-0008 rule 2), and folds or retires the others with their lines under "Folded and reused numbers".

## C19: standards and specs across the two repositories

**Owner choice.** STD-0001 and STD-0002 name different standards in each repository (here: names and the IP address plan; there: the component register and the slate theme). This repository says `active` for a standard in force (`docs/standards/README.md`); central-hub-app says `accepted`.

- **Draft:** standards have one home, this repository's `docs/standards/` (D-0008 rule 6). central-hub-app's two standards come here as new numbers, `proposed`, and become `active` on the owner's acceptance; the word `accepted` is not used for standards. Until then, write `central-hub-app STD-0001`.
- **Specs stay in their own repositories** (a spec number is a file name, not an ID family, D-0007 rule 8). Cite them as `central-hub-app spec 0044`. central-hub-app's specs 0016 to 0044 head a section "Components (STD-0006)", which is this repository's standard; from 0045 they write "(STD-0001)", which is that repository's own register. Its specs need a pull request there to write `central-hub-app STD-0001` or, after the move, the new number here.
- This repository's specs all carry the template's sections (What and why, Out of scope, Acceptance criteria, Points to, Decision log). Spec 0003 has its Decision log before "Points to", and done spec 0009 heads "Points to" without "(read when)"; both are left as they are, because spec 0009's body is frozen and the order changes nothing.

## N1: numbering of the new records

**Owner choice.** D-0006 says the next new decision record takes a folded number. D-0058, D-0060, D-0062 and D-0066 are folded and free (CORRECTIONS.md). The new records took D-0067 to D-0074 instead, because 44, 31 and 9 files under `hosts/` and `.github/` still cite D-0058, D-0062 and D-0066 with their old meaning; reusing those numbers would give those citations a new meaning silently. D-0060 has no live citation and could take D-0067's place.

- **Option A (recommended):** keep D-0067 to D-0074, and add one line under "Folded and reused numbers" saying the four folded numbers stay unused until their citations under `hosts/` are gone.
- **Option B:** renumber D-0067 as D-0060 before acceptance (one file rename and its links).

## R01: Starter-Hub's repository

**Owner choice**, from D-0067 (proposed): the new repository's exact name (proposed: `starter-hub` in the same account) and whether it is public or private. Creating it is the owner's step. D-0067's extraction checklist is parked until then; nothing moves before.
