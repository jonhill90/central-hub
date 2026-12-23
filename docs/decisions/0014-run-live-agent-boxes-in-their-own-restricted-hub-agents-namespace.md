---
id: D-0014
title: Run live agent boxes as Jobs in their own namespace hub-agents, with Pod Security restricted, a default-deny NetworkPolicy each, no secret store, a digest-pinned image, and loop-engine's Role there as the only writer
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0023, D-0027, D-0051]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0014 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: a box needs a secret, a route in, or reach beyond DNS and loop-engine; boxes run on a cluster other than c1 (the Activation gate); a real box image is built; loop-engine needs a cluster-wide permission; or a box escapes its Job or namespace
---

# Run live agent boxes as Jobs in their own namespace hub-agents, with Pod Security restricted, a default-deny NetworkPolicy each, no secret store, a digest-pinned image, and loop-engine's Role there as the only writer

## Context and Problem Statement

On 2026-12-06 the owner approved central-hub-app's Decisions #5A and #6A as that repository's spec 0046 (`docs/specs/0046-live-agent-boxes-and-authenticated-connectors.md`, status `done`, read at `b08a60c4`), and the same day the owner's go turned on `liveBoxes.enabled: true` for c1 ([run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 5).

With it, `serve --allow-live-boxes` applies an agent's box as a Kubernetes Job and a NetworkPolicy in namespace `hub-agents`, reads its pod and log, runs allowlisted commands in it through `pods/exec`, and deletes both when the box stops. It is the first time a pod on c1 can create and delete workloads. No record says where that boundary sits.

On c1, `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` sets `liveBoxes.enabled: true`, pins `liveBoxes.image` by digest (the chart refuses live boxes without a digest-pinned image), enables per-box short-lived tokens (`liveBoxes.boxTokens: true`, app spec 0058), and sets `liveBoxes.tty: k8s` (`LOOP_ENGINE_BOX_TTY=k8s`, using the Role's `pods/exec` right while refusing `local` and denying `pods/portforward`).

Under central-hub-app's spec 0050, each box Job runs an argv command, `["sleep", "1800"]` by default, so a box stays up. loop-engine's namespace comes from `LOOP_ENGINE_NAMESPACE`, which the chart sets to its own release namespace. And an admin may build box templates (`loop.box_templates`) that set a box's image, command, bounds and egress.

## Decision Drivers

- **A box runs untrusted work:** an agent's commands and tools.
- **Nothing a box does reaches a secret, the lab or another namespace.**
- **loop-engine's new rights are as small as the feature allows**, and nothing cluster-wide.
- **Every image by digest** (D-0054 as proposed; STD-0003).
- **The Activation gate** (D-0027): this runs on c1 only.

## Considered Options

1. **A namespace of the boxes alone** (as built), with a namespaced Role for loop-engine.
2. **Boxes in loop-engine's own namespace.**
3. **Boxes off the cluster**, on a VM per box or on the agent box.

## Decision Outcome

Chosen option: **1**.

```mermaid
flowchart LR
  L[loop-engine<br/>namespace loop-engine] -->|Role loop-engine-boxes<br/>Jobs, NetworkPolicies, pods/log, pods/exec| N[namespace hub-agents<br/>Pod Security restricted]
  N --> J[Job per box<br/>digest-pinned image]
  J -->|egress: DNS and loop-engine by default<br/>ingress: none| P[NetworkPolicy per box]
  E[ClusterSecretStores] -.-x|not listed| N
```

*In words:* loop-engine, in its own namespace, holds a Role in `hub-agents` that lets it create, read and delete Jobs and NetworkPolicies, read pods and their logs, and exec into pods. Each box is one Job from a digest-pinned image with its own NetworkPolicy, which lets nothing in and, by default, lets out only DNS and loop-engine. A box template may narrow that to nothing or widen it to public HTTPS. No ClusterSecretStore lists `hub-agents`.

### Rules

1. **A namespace of the boxes alone.** `liveBoxes.namespace` (c1: `hub-agents`) is never loop-engine's own, `default` or a `kube-` namespace (the chart refuses each). It enforces, audits and warns at Pod Security `restricted`.
2. **loop-engine's Role there, nothing cluster-wide.** `create`, `get`, `list`, `watch` and `delete` on Jobs and NetworkPolicies; `get`, `list` and `watch` on pods; `get` on `pods/log`; `create` on `pods/exec` (also used by `liveBoxes.tty: k8s`; the app's `local` TTY mode is refused by the chart). No ConfigMap, no pod `create`, no `pods/portforward`, no ClusterRole. No Secret either, except that with `liveBoxes.boxTokens: true` (app spec 0058; on in c1's values since spec 0020) the Role also has `create` and `delete` on Secrets, for each live box's own token Secret `<job>-token`, and no `get`, `list` or `watch` on them. AppProject c1 lets the loop-engine app write to the namespace only while the switch is on (`c1Project.extraNamespaces`); the chart test refuses one without the other.
3. **No secret store.** No ClusterSecretStore lists the box namespace, so no ExternalSecret there can read OpenBao (D-0051); `test_secret_store_conditions.sh` checks it.
4. **Each box is hardened by the app.** Non-root uid 1000, read-only root filesystem, no privilege escalation, every capability dropped, `RuntimeDefault` seccomp, no ServiceAccount token, no host network, PID or IPC, `emptyDir` workspace only, a deadline (30 minutes, or a template's 60 to 7200 seconds) and a one-hour clean-up after it ends. The container runs an argv command, never a shell string: `["sleep", "1800"]`, or a template's, which the app refuses if it starts a shell or hands an interpreter `-c` or `-e`.
5. **Each box has its own default-deny NetworkPolicy.** No ingress. Egress, by the box's template: `loop_engine_only` (the default, and every box without a template) allows cluster DNS and loop-engine's pods on 8090 in the namespace `LOOP_ENGINE_NAMESPACE` names. `deny_all` allows nothing, not even DNS. `https_allowlist` adds TCP 443 to any address outside the app's private, shared, loopback, link-local and this-network ranges.
6. **The image is pinned by digest.** The chart refuses `liveBoxes.enabled: true` unless `liveBoxes.image` matches `name@sha256:<64 hex>`, the same pattern the app's `box_runner` checks, and passes it as `LOOP_ENGINE_BOX_IMAGE`. On c1 it is the stock Python image loop-engine already runs, so a box without a template pulls nothing new. A template names its own image, which the app also refuses unless it is pinned by digest.
7. **A delete of the namespace is a delete in prod.** Turning boxes off prunes the Role, its binding and the namespace with any box in it, so it waits for the owner's go.

### Known gaps, recorded and not fixed here

- **The box image is a stock image.** A box without a template runs the stock Python image with `sleep 1800`. It stays up for the terminal until its 30-minute deadline, but it holds no agent tooling. A real box image, built and pinned, is a later change.
- **loop-engine does not admit a box.** Since `1bb850b8` a box's `HUB_LOOP_ENGINE_URL` and egress rule name loop-engine's namespace from `LOOP_ENGINE_NAMESPACE`, and the chart sets it to `loop-engine`, so a box's own policy now lets it out to loop-engine. loop-engine's NetworkPolicy still admits only its `clients` (`hub-mcp` and `central-hub-app`), so the connection is refused at loop-engine's side. That fails closed. Admitting `hub-agents` is a separate change.
- **A template widens what a box may do.** An admin's template may name any image pinned by digest, which the nodes then pull from its registry, with no registry allowlist. An `https_allowlist` template lets the box reach TCP 443 on any public address. Its host list is only an annotation and `HUB_BOX_ALLOWED_HOSTS` for an egress proxy, and no proxy is built. Its excepted ranges are the app's seven, fewer than the RFC 6890 list this repository's charts except. A template may also run a box for up to two hours.
- **`pods/exec` is a strong right.** The app limits it to an allowlist of single commands; the Role cannot.

### Consequences

- Good: an agent's work runs away from loop-engine, the lab and every secret.
- Good: loop-engine's reach is one namespace, with no cluster-wide right.
- Bad: a pod on c1 can create and delete workloads, a new kind of right on the cluster.
- Bad: the gaps above: a live box stays up but can't reach loop-engine, and a template can give it public HTTPS and an image nobody here reviewed.

### Confirmation

- `test_loop_engine_chart.sh` checks the namespace's labels, the Role's exact rules, the binding, the image's digest and refusals, `LOOP_ENGINE_NAMESPACE` set to the release's namespace, and the project's namespace.
- `test_secret_store_conditions.sh` checks that no store lists `hub-agents`.
- On c1: `c1-read get ns hub-agents --show-labels`, `c1-read get role,rolebinding -n hub-agents`.

### Exit path

`liveBoxes.enabled: false`, with the owner's go for the namespace delete, then remove `hub-agents` from `c1Project.extraNamespaces`. A box runner off the cluster takes the same agent definition; only `box_runner`'s target changes.

## Pros and Cons of the Options

### 2. Boxes in loop-engine's namespace

- Good: no second namespace and no cross-namespace Role.
- Bad: a box would share a namespace with loop-engine's Secrets and its Role on them, and Pod Security, NetworkPolicy and secret-store rules could not tell them apart.

### 3. Boxes off the cluster

- Good: the strongest separation.
- Bad: a VM per box or a box per agent host is slower and costs more; nothing for it is built.

## More Information

- Sources: central-hub-app spec 0046 and `services/loop-engine/src/loop_engine/box_runner.py` at `b08a60c4`; spec 0050 and `box_runner.py`, `box_live.py` and `box_templates.py` at `1bb850b8`; spec 0058's `box_auth.py` and `box_live.py` at `0b0a7b98`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/` (values, `templates/app.yaml`, `templates/_helpers.tpl`), `hosts/kubernetes/home/c1/root/values.yaml` (`c1Project.extraNamespaces`), `.github/hosts-check/tests/test_loop_engine_chart.sh`, `.github/hosts-check/tests/test_secret_store_conditions.sh`, D-0027 and D-0051.
- Diagram: above.
