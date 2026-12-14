---
id: D-0009
title: Run loop-engine's subscription harness jobs through acpx on the agent box, pulled over a worker route that admits only the worker's paths, and narrow D-0046 rule 8 to match
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0021, D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0009 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "pending: the PR for spec 0021; its number and merge commit are added after it merges (D-0006 step 6)"
revisit-when: a provider's terms change for its own command-line client signed in with a personal plan; the owner wants to pay per token instead; the agents get identities of their own (the Activation gate); a second machine runs the worker; or the Gateway gets a source-address rule that should replace the name-only reach of the route
---

# Run loop-engine's subscription harness jobs through acpx on the agent box, pulled over a worker route that admits only the worker's paths, and narrow D-0046 rule 8 to match

## Context and Problem Statement

On 2026-12-06 the owner approved central-hub-app's Decisions #1A and #7A as that repository's spec 0044 (`docs/specs/0044-acpx-meta-harness-leases-and-context-injection.md`, status `done`, read at `b08a60c4`). Before it, loop-engine reached a model only through a pay-per-token API with its own key, which the owner does not want to pay for yet, while the owner's Claude Max and Codex subscriptions sat unused on the agent box.

Spec 0044 adds a pull queue: a worker on the agent box, signed in to those subscriptions, pulls jobs from loop-engine and runs each through `acpx`, so loop-engine holds no key and needs no path into the box. This repository already carries the parts:

- the worker unit, `hosts/ansible/roles/agent_box/templates/central-hub-harness-worker.service.j2`, off until `agent_box_harness_worker_enabled` is true;
- loop-engine's `workerToken` and `workerRoute` switches, `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml`, both `false` on c1;
- the steps, [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 4.

No record covers it, and one record says the opposite. D-0046 rule 8 previously prohibited using the owner's Claude subscription and allowed only API keys, and its decision driver gives the reason: Anthropic does not let third-party products route requests through Free, Pro or Max plan credentials. Rule 8 was written for OmniRoute on the VPS; its driver reads as general.

`workerRoute` is also a new way in: an HTTPRoute on the shared Gateway (D-0021) that admits two paths only. D-0021 does not describe a route limited by path.

## Decision Drivers

- **Cost 0 now:** the owner's paid subscriptions, not a per-token bill.
- **No subscription credential leaves the provider's own client:** no proxy, gateway or third-party product holds or replays a plan's login.
- **No key in the cluster for this lane:** loop-engine never holds the subscription login.
- **Every connection starts at the worker:** nothing on c1 opens a connection into the agent box.
- **Least reach for the worker's token:** it reaches the worker's routes only, never the admin API.
- **Replaceable:** turning the lane off leaves loop-engine's API-key lanes as they are.

## Considered Options

1. **acpx on the agent box, pulling over a path-restricted route** (spec 0044 as built), and narrow D-0046 rule 8.
2. **Pay-per-token API keys only**, as D-0046 rule 8 reads today.
3. **A subscription proxy** (for example CLIProxyAPI or a subscription login inside OmniRoute) that loop-engine calls like an API.
4. **The worker inside c1**, signed in from a pod.

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  W[harness worker<br/>agent box, session user] -->|HTTPS, worker token<br/>POST /workbench/harness/*| G[c1 Gateway<br/>https listener]
  G -->|HTTPRoute loop-engine-worker| L[loop-engine :8090]
  W -->|acpx| C[provider's own CLI<br/>owner's subscription login]
```

*In words:* the worker runs on the agent box as the session user. It calls c1's Gateway over HTTPS with the worker token, on the `loop-engine-worker` route, which admits `POST` under `/workbench/harness` and `GET /healthz` only, and pulls its jobs. It runs each job through `acpx`, which drives the provider's own command-line client, signed in with the owner's subscription. loop-engine never holds the login, and nothing on c1 connects to the box.

### Rules

1. **The subscription login stays in the provider's own client, on the agent box.** Only that client, run through `acpx` by the session user, uses it. No proxy, gateway, sidecar or other product holds or replays it. OmniRoute keeps official provider APIs only.
2. **D-0046 rule 8 is narrowed in place on acceptance** (D-0006): no subscription login is allowed in OmniRoute, in a proxy, or in any gateway; a subscription is used only by the provider's own command-line client on the agent box, through `acpx` (D-0009). Its decision driver is narrowed the same way. Until then, rule 8 and this lane disagree, and this record says so.
3. **The worker pulls.** The worker starts every connection; loop-engine queues jobs and answers the worker's calls. The worker token is its own Secret, never the API token (the chart refuses one of its own Secrets).
4. **The route admits only the worker.** `workerRoute` makes HTTPRoute `loop-engine-worker` on the Gateway's `https` listener for `loop-worker.apps.c1.prod.<zone>`: `POST` under `/workbench/harness` and `GET /healthz` exactly. Every other path, `/workbench/secrets`, `/workbench/boxes` and `/runs` among them, finds no route. No http route and no redirect. The chart refuses the route without the worker token.
5. **Reach by name, not by address.** The name resolves only through the lab's DNS and the tailnet's split DNS, and the Gateway's address is a lab address. That is a convention, not a source-address rule: anything that can reach the Gateway's address can call the route, and the bearer token is the control. A source-address rule is a later change.
6. **Off until the owner turns it on.** The owner makes the worker token (a secret, the owner's go). `workerToken.enabled` and `workerRoute.enabled` stay `false` on c1 until then.

### Consequences

- Good: loop-engine's graphs run live at no per-token cost.
- Good: c1 holds no subscription login, and the worker's token reaches only the worker's routes.
- Bad: a lane that depends on the owner's personal plans, their limits and their terms. Whether a provider's terms allow its own client, signed in with a personal plan, to be driven by `acpx` for the owner's own work has not been checked against the current terms here. The owner confirms it before rule 6's switches go on.
- Bad: the route is a new kind of way in beside D-0021's, and a misconfigured route could expose more than the worker's paths. The chart test pins the two matches.
- Bad: one agent box is a single point of failure for the lane.

### Confirmation

- `test_loop_engine_chart.sh` renders the route over the baseline and over c1's live values, and fails on any match beyond the two, on an http route, and on the route without the worker token.
- After the owner's go, the runbook's Part 4 step 3 checks: `/healthz` answers through the route, and `/runs` answers 404 from the Gateway.

### Exit path

Set `workerRoute.enabled` and `workerToken.enabled` to `false` and `agent_box_harness_worker_enabled` to `false`; loop-engine keeps its API-key lanes. Replacing `acpx` with another runner changes only the worker's `--harnesses`.

## Pros and Cons of the Options

### 2. API keys only

- Good: matches D-0046 rule 8 as written, with official APIs only.
- Bad: a per-token bill the owner does not want yet, and the subscriptions stay unused.

### 3. A subscription proxy

- Good: loop-engine would call it like any API.
- Bad: a third-party product holds and replays the plan's login, which D-0046's driver rules out.

### 4. The worker inside c1

- Good: no route from outside the cluster.
- Bad: puts the subscription login in a pod on c1, with its token in a Secret, and widens what a c1 compromise reaches.

## More Information

- Sources: central-hub-app spec 0044 at `b08a60c4`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/` (values, `templates/app.yaml`, `templates/_helpers.tpl`), `hosts/ansible/roles/agent_box/templates/central-hub-harness-worker.service.j2`, [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 4, D-0021 and D-0046.
- Diagram: above.
