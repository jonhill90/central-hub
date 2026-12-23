---
id: D-0071
title: Give agents skills only from a pinned, hashed catalog changed by pull request, connectors that probe without a key and run read actions only until an approval queue exists, and skill sources kept as a registry with nothing fetched
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0010, D-0014]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0071 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: a connector write is wanted and an approval queue is built; a skill source is to be synced into the catalog; a connector needs a lab address on c1; the skills repository moves or changes licence; or a connector's key needs to reach anything but its own endpoint
---

# Give agents skills only from a pinned, hashed catalog changed by pull request, connectors that probe without a key and run read actions only until an approval queue exists, and skill sources kept as a registry with nothing fetched

## Context and Problem Statement

This record governs the pinned skills catalog, read-only connectors, and skill source registry built by central-hub-app's specs 0042, 0044, 0046 and 0049 on c1.

These specs decide what an agent may use beyond a model:

- **Skills (spec 0042):** the catalog is `jonhill90/skills` pinned at one commit, with the sha256 of each skill's `SKILL.md`. It is bundled into the services as three byte-for-byte copies, built by `scripts/sync_skills_catalog.py`. At `b60a265` the catalog pins `dc7989d`, with 44 skills and 3 plugins.
- **Context (spec 0044):** a prompt carries what each of the agent's verified skills is for. A skill that is not in the catalog is listed as unverified.
- **Connectors (spec 0042):** `loop.workbench_connectors` keeps each system with a key reference and a masked hint, never a key. Each has an access mode, `read_only` or `approval_gated`, and the result of its last keyless probe.
- **Actions (spec 0046):** the owner approved Decision 6A on 2026-12-06. Agents are bound to connectors, and GitHub and Obsidian run read actions with the vault's key. Each kind also names one write, which is refused.
- **Skill sources (spec 0049):** `loop.skill_sources` records where skills may come from: a git marketplace, a plugin repository or a custom skill. Nothing is fetched from a source.

D-0014 covers the agent boxes, and D-0010 covers the vault that holds a connector's key. Neither says where skills come from or what a connector may do.

## Decision Drivers

- **Agents load only what a person reviewed:** every skill is pinned and hashed.
- **No new network path for a catalog:** nothing is fetched at run time.
- **A key does one thing:** it goes to its connector's own endpoint and nowhere else.
- **No write through a connector without a person**, and none until an approval queue exists.
- **Honest status:** a probe says `auth_required` when it is refused, never `connected`.

## Considered Options

1. **A pinned, bundled catalog, keyless probes, read actions only, and a registry of sources** (as built).
2. **Fetch skills at run time** from each source, at its branch head.
3. **Let connectors write now**, with the access mode as the only control.

## Decision Outcome

Chosen option: **1**.

```mermaid
flowchart LR
  S[jonhill90/skills<br/>one pinned commit] -->|sync script,<br/>reviewed PR| C[skills_catalog.json<br/>3 copies, sha256 each]
  C -->|verified skills| P[agent prompt]
  R[(loop.skill_sources<br/>registry only)] -.-x|nothing fetched| C
  K[(vault or env reference)] -->|key at the call| X[connector action<br/>read only]
  X -->|Bearer, own endpoint only| E[GitHub or Obsidian]
  X -.-x|write refused| E
```

*In words:* the skills catalog comes from one pinned commit, through a script whose output is reviewed in a pull request. Agents are given only skills in that catalog. The registry of sources records where skills could come from, and nothing is fetched from it. A connector action reads its key at the call and sends it only to the connector's own endpoint. It runs read actions only.

### Rules

1. **Skills come from the pinned catalog only.** The catalog changes only when the sync script is run and its output is merged by pull request. A skill an agent names that is not in it is shown as unverified, and nothing is said for it in a prompt.
2. **A skill source is a record, not a fetch.** Adding a source clones, runs and installs nothing. Its URL must be HTTPS to a named public host. Syncing a source into the catalog is a later change with its own record.
3. **Connectors hold references, never keys.** A connector stores a reference to its key, `env:`, `openbao:` or `vault:connectors/<id>`, and a masked hint. Text shaped like a key is refused in every field, the endpoint included.
4. **Probes send no key.** A probe asks the connector kind's keyless path once, follows no redirect, and never answers with the URL.
5. **A key goes only to its connector's endpoint.** loop-engine reads the key at the call and sends it as a bearer token to that endpoint only. A public host's addresses must all be public, and the first is pinned. The answer is redacted of the key and of anything shaped like one.
6. **Read actions only.** A connector's write is named in code and refused, with `403 read_only_connector` or `409 approval_required`. Writes wait for an approval queue and a record that accepts it.
7. **Agents see their connectors, not their keys.** A prompt lists each bound connector's name, kind, access mode, status and actions, never its endpoint or key reference.
8. **On c1, connectors reach public HTTPS, plus Paperclip through `vps-egress`.** loop-engine's NetworkPolicy allows public HTTPS and blocks general lab addresses on purpose; Paperclip (`paperclip.enabled: true` in `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml`) reaches the VPS through the opt-in `vps-egress` proxy (`vpsEgressEnabled: true` in `hosts/kubernetes/home/c1/root/values.yaml`, D-0046 rule 16). A connector to any other lab system answers unreachable until a record opens that path.

### Consequences

- Good: no skill and no connector call reaches an agent that a person did not review or allow.
- Good: a stolen admin session can run a read, but not a write, through a connector.
- Bad: the catalog lags behind the skills repository until someone runs the sync.
- Bad: the connector kinds for Proxmox, OPNsense, Keycloak, OpenBao, Kubernetes and Tailscale exist in the app, but on c1 a connector at a lab address finds no way out (rule 8); only Paperclip has the dedicated `vps-egress` path to the VPS (D-0046 rule 16).
- Bad: the three plugins in the catalog are unpinned, and the catalog says so.

### Confirmation

- central-hub-app's CI compares the catalog's three copies byte for byte and checks its pin, its 44 hashes and its categories.
- Its tests for spec 0046 check that each named write is refused, that the key goes only to its endpoint, and that a key left in an answer refuses the whole answer.
- On c1, `GET /workbench/marketplace` shows the pinned ref, and each connector's probe status reads `auth_required` rather than `connected` when it is refused.

### Exit path

Each part is one module and its routes: the catalog file and its two copies, `connector_exec.py` with its `execute` route, and `skill_sources.py` with its table. Drop a part's routes, and export its table before dropping it. A different catalog of the same shape, or another sync source, replaces the bundled one.

## Pros and Cons of the Options

### 2. Fetch skills at run time

- Good: always current.
- Bad: what agents load changes with no review, and loop-engine needs a path to each source.

### 3. Connectors write now

- Good: agents can act on GitHub and Obsidian today.
- Bad: one admin session or one agent prompt could change a repository or a vault of notes with no person in the loop.

## More Information

- Sources: `central-hub-app` `docs/specs/0042-skills-marketplace-connectors-and-agent-box-builder.md`, `docs/specs/0044-acpx-meta-harness-leases-and-context-injection.md`, `docs/specs/0046-live-agent-boxes-and-authenticated-connectors.md` and `docs/specs/0049-brand-logos-connect-workspace-custom-marketplaces-and-work-epics.md`, and `services/loop-engine/schemas/skills_catalog.json`, read at commit `b60a265`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`liveWorkbench`'s note on egress); D-0010 for the vault and D-0014 for the boxes.
- Diagram: above.
