---
id: D-0073
title: Let hub-mcp offer admin-gated write tools that call loop-engine with its API token and never write a database itself, and change D-0046 rule 21 in place to match
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0006, D-0046, D-0068]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0073 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: loop-engine can issue a token narrowed to hub-mcp's routes; the agents get identities of their own (the Activation gate); hub-mcp gets a write tool that does not go through loop-engine; hub-mcp gets a route beyond c1's Gateway; or a write tool is called by someone outside its admin groups
---

# Let hub-mcp offer admin-gated write tools that call loop-engine with its API token and never write a database itself, and change D-0046 rule 21 in place to match

## Context and Problem Statement

This record covers what central-hub-app's specs 0039, 0041 and 0043 built on top of its spec 0024. It is accepted, and D-0046 rule 21 is already updated in place to match.

D-0046 rule 21 previously read: "`hub-mcp` stays read-only. It holds no write token and gets no route beyond c1's Gateway with Keycloak sign-in." It has since been updated in place to match this record.

hub-mcp, at `cb886960`, has 39 tools. Twenty-five read (including ASK-25's `hub_capability_list` and `hub_capability_query`). Fourteen change state, and each needs a caller in `HUB_MCP_ADMIN_GROUPS`:

- `loop_start`, `loop_steer`, `loop_approve` and `loop_resume` (spec 0024);
- `work_create`, `work_claim`, `work_update`, `work_handoff`, `work_release` and `work_comment` (spec 0039);
- `facts_assert` (spec 0041);
- `chat_send` (spec 0051) and `approval_decide` (spec 0059);
- `gateway_invoke` (spec 0080, through hub-mcp's MCP gateway policy gate).

Each write tool is one call to loop-engine's API. hub-mcp never writes the database itself: it reads schema `loop` as `facts_reader`.

On c1, hub-mcp's `loopControl.enabled` and `loopControl.confirmed` are `true`, since the owner's go of 2026-12-03. The token is loop-engine's API token, `c1/loop-engine` property `api-token`, and the admin group is `lab-admins`. So hub-mcp holds a write token on c1, which D-0046 rule 21 now reflects.

hub-mcp's code calls only the routes its tools name. The token itself is not narrowed: it is the admin token, unlike the worker token (D-0009), which reaches only the worker's routes.

## Decision Drivers

- **Every agent front end uses the same board and loops** (D-0068), through one MCP server.
- **One writer:** writes go through loop-engine, which holds the rules.
- **Least privilege:** a viewer reads, and only an admin changes.
- **Records match what runs:** an accepted rule that c1 contradicts should be changed or enforced.

## Considered Options

1. **Admin-gated write tools through loop-engine** (as built and on c1), with D-0046 rule 21 changed in place.
2. **Enforce rule 21:** set `loopControl.enabled` to `false` on c1. Agents change the board only through the web app or loop-engine directly.
3. **Option 1 with a token narrowed to hub-mcp's routes**, as the worker token is narrowed. This is not built in loop-engine.

## Decision Outcome

Accepted option: **1** (D-0046 rule 21 is already aligned in place), with option 3 as the next change.

```mermaid
flowchart LR
  C[MCP client<br/>Keycloak sign-in] -->|c1 Gateway| H[hub-mcp<br/>39 tools]
  H -->|read tools<br/>facts_reader| D[(facts-db<br/>schema loop)]
  H -->|14 write tools<br/>admin groups only<br/>loop-engine API token| L[loop-engine]
  L -->|facts_loader| D
```

*In words:* a client signs in through Keycloak and reaches hub-mcp through c1's Gateway. Read tools read the database as `facts_reader`. The fourteen write tools answer only callers in the admin groups, and each loop-engine write makes one call to loop-engine with loop-engine's API token (`gateway_invoke` runs behind the MCP gateway policy gate). loop-engine alone writes the database.

### Rules

1. **hub-mcp writes only through loop-engine.** It never holds a database role that can write.
2. **Write tools are admin-only and off by default.** Without `HUB_MCP_LOOP_API_URL` they call nothing. A caller in no admin group is refused before any call. Arguments are checked before any call, and answers are redacted of the token and the URL.
3. **No route beyond c1's Gateway with Keycloak sign-in.** This half of rule 21 is unchanged.
4. **D-0046 rule 21 is aligned in place** (D-0006). D-0046 rule 21 already carries the updated text: "`hub-mcp` writes only through loop-engine. It holds loop-engine's API token for that, offers its write tools only to callers in its admin groups, never writes a database itself, and gets no route beyond c1's Gateway with Keycloak sign-in (D-0073)." There is no remaining conflict between D-0046 and D-0073.
5. **A narrower token comes next.** When loop-engine can issue a token that reaches only the routes hub-mcp's tools call, hub-mcp moves to it.

### Consequences

- Good: an agent in any MCP client can claim, hand off and comment on tasks, and start or steer a loop, with one sign-in.
- Good: the database has one writer, and hub-mcp's own role stays read-only.
- Bad: hub-mcp's pod holds the admin token. A compromise of the pod reaches every admin route of loop-engine, `/workbench/secrets` included, until rule 5's change.
- Bad: the actor on a write is whatever name the admin caller gives, since hub-mcp's tokens carry groups, not agent names.
- Bad: with loop control on, `rag_search` uses loop-engine's audited search, which writes the retrieval log. A read tool then causes a write.

### Confirmation

- central-hub-app's hub-mcp tests check that a viewer is refused every change, that unset control calls nothing, and that the tool count is 29.
- In this repository, `hosts/kubernetes/home/c1/apps/hub-mcp/templates/_helpers.tpl` refuses `loopControl` without a plain URL, port and admin groups.
- On c1, `hub_orient` names the mode `read+loop-control`.

### Exit path

Set `loopControl.enabled` to `false` in `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml`. No variable, volume, egress rule or ExternalSecret for the token renders, and hub-mcp is read-only again, as rule 21 first said. The write tools are separate modules (`loop_control.py`, the board's changes in `work.py`, `facts_assert` in `knowledge.py`) and can be removed without touching the read tools.

## Pros and Cons of the Options

### 2. Enforce rule 21

- Good: matches the accepted record with no change, and hub-mcp holds no write token.
- Bad: agents lose the board's writes from their MCP clients. They need the web app or a direct path to loop-engine, which they do not have.

### 3. A narrowed token

- Good: a compromise of hub-mcp reaches only its tools' routes.
- Bad: loop-engine has no such token yet, so this is a later change.

## More Information

- Sources: `central-hub-app` `docs/specs/0039-multi-agent-work-coordination-and-task-board.md`, `docs/specs/0041-knowledge-graph-engine-ontology-and-runtime-facts.md`, `docs/specs/0043-persistent-chat-threads-and-coordination-graph.md` and `docs/specs/0044-acpx-meta-harness-leases-and-context-injection.md` (the worker token), and `services/mcp/src/hub_mcp/server.py` (29 tools), read at commit `b60a265`; this repository's `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml` (`loopControl`) and `templates/_helpers.tpl`; D-0046 rule 21, D-0006, D-0009 and D-0068.
- Diagram: above.
