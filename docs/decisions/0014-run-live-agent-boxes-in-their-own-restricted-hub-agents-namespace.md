---
id: D-0014
title: Run live agent boxes as Jobs in their own namespace hub-agents, with Pod Security restricted, a default-deny NetworkPolicy each, no secret store, a digest-pinned image, and loop-engine's Role there as the only writer
status: proposed
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0023, D-0027, D-0051]
supersedes: []
superseded-by:
revisit-when: a box needs a secret, a route in, or reach beyond DNS and loop-engine; boxes run on a cluster other than c1 (the Activation gate); a real box image is built; loop-engine needs a cluster-wide permission; or a box escapes its Job or namespace
---

# Run live agent boxes as Jobs in their own namespace hub-agents, with Pod Security restricted, a default-deny NetworkPolicy each, no secret store, a digest-pinned image, and loop-engine's Role there as the only writer

## Context and Problem Statement

On 2026-12-06 the owner approved central-hub-app's Decisions #5A and #6A as that repository's spec 0046 (`docs/specs/0046-live-agent-boxes-and-authenticated-connectors.md`, status `done`, read at `b08a60c4`), and the same day the owner's go turned on `liveBoxes.enabled: true` for c1 ([run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 5).

With it, `serve --allow-live-boxes` applies an agent's box as a Kubernetes Job and a NetworkPolicy in namespace `hub-agents`, reads its pod and log, runs allowlisted commands in it through `pods/exec`, and deletes both when the box stops. It is the first time a pod on c1 can create and delete workloads. No record says where that boundary sits.

Until this record's pull request, c1's values set no box image, so the app fell back to `registry.invalid/central-hub/agent-box:unpinned`, which no node can pull. The same pull request sets `liveBoxes.image` and makes the chart refuse live boxes without an image pinned by digest.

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

Proposed option: **1**.

```mermaid
flowchart LR
  L[loop-engine<br/>namespace loop-engine] -->|Role loop-engine-boxes<br/>Jobs, NetworkPolicies, pods/log, pods/exec| N[namespace hub-agents<br/>Pod Security restricted]
  N --> J[Job per box<br/>digest-pinned image]
  J -->|egress: DNS and loop-engine only<br/>ingress: none| P[NetworkPolicy per box]
  E[ClusterSecretStores] -.-x|not listed| N
```

*In words:* loop-engine, in its own namespace, holds a Role in `hub-agents` that lets it create, read and delete Jobs and NetworkPolicies, read pods and their logs, and exec into pods. Each box is one Job from a digest-pinned image with its own NetworkPolicy, which lets nothing in and lets out only DNS and loop-engine. No ClusterSecretStore lists `hub-agents`.

### Rules

1. **A namespace of the boxes alone.** `liveBoxes.namespace` (c1: `hub-agents`) is never loop-engine's own, `default` or a `kube-` namespace (the chart refuses each). It enforces, audits and warns at Pod Security `restricted`.
2. **loop-engine's Role there, nothing cluster-wide.** `create`, `get`, `list`, `watch` and `delete` on Jobs and NetworkPolicies; `get`, `list` and `watch` on pods; `get` on `pods/log`; `create` on `pods/exec`. No Secret, no ConfigMap, no pod `create`, no ClusterRole. AppProject c1 lets the loop-engine app write to the namespace only while the switch is on (`c1Project.extraNamespaces`); the chart test refuses one without the other.
3. **No secret store.** No ClusterSecretStore lists the box namespace, so no ExternalSecret there can read OpenBao (D-0051); `test_secret_store_conditions.sh` checks it.
4. **Each box is hardened by the app.** Non-root uid 1000, read-only root filesystem, no privilege escalation, every capability dropped, `RuntimeDefault` seccomp, no ServiceAccount token, no host network, PID or IPC, `emptyDir` workspace only, a 30-minute deadline and a one-hour clean-up after it ends.
5. **Each box has its own default-deny NetworkPolicy.** No ingress; egress to cluster DNS and to loop-engine's pods on 8090 only.
6. **The image is pinned by digest.** The chart refuses `liveBoxes.enabled: true` unless `liveBoxes.image` matches `name@sha256:<64 hex>`, the same pattern the app's `box_runner` checks, and passes it as `LOOP_ENGINE_BOX_IMAGE`. On c1 it is the stock Python image loop-engine already runs, so nothing new is pulled.
7. **A delete of the namespace is a delete in prod.** Turning boxes off prunes the Role, its binding and the namespace with any box in it, so it waits for the owner's go.

### Known gaps, recorded and not fixed here

- **The box image is a placeholder.** The app's Job sets no command, and the stock Python image's default (`python3`, with no input) exits at once. A launch pulls and passes the pinned-image check, but the box does not stay up. A real box image, built and pinned, is a later change.
- **A box cannot reach loop-engine on c1.** `box_runner` at `b08a60c4` names loop-engine's namespace as `central-hub`, in both the box's `HUB_LOOP_ENGINE_URL` and its egress rule. On c1, loop-engine runs in namespace `loop-engine`, so the egress rule matches nothing and a box reaches DNS only. That fails closed. The fix belongs in central-hub-app.
- **`pods/exec` is a strong right.** The app limits it to an allowlist of single commands; the Role cannot.

### Consequences

- Good: an agent's work runs away from loop-engine, the lab and every secret.
- Good: loop-engine's reach is one namespace, with no cluster-wide right.
- Bad: a pod on c1 can create and delete workloads, a new kind of right on the cluster.
- Bad: the gaps above: until they are fixed, a live box starts and stops at once, and could not reach loop-engine if it stayed up.

### Confirmation

- `test_loop_engine_chart.sh` checks the namespace's labels, the Role's exact rules, the binding, the image's digest and refusals, and the project's namespace.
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

- Sources: central-hub-app spec 0046 and `services/loop-engine/src/loop_engine/box_runner.py` at `b08a60c4`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/` (values, `templates/app.yaml`, `templates/_helpers.tpl`), `hosts/kubernetes/home/c1/root/values.yaml` (`c1Project.extraNamespaces`), `.github/hosts-check/tests/test_loop_engine_chart.sh`, `.github/hosts-check/tests/test_secret_store_conditions.sh`, D-0027 and D-0051.
- Diagram: above.
