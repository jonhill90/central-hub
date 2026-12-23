---
id: D-0010
title: Keep the keys the owner saves in /connect in a write-only vault backed by one Kubernetes Secret in loop-engine's namespace until an OpenBao backend replaces it, and reconcile D-0038 and D-0051 with it
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0038, D-0051]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0010 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: the owner's go sets the loop-engine chart's secretVault.backend to openbao on c1; the owner can sign in to OpenBao's web UI and wants to save keys there; c1's etcd encryption at rest changes; a key saved in /connect is found outside its Secret; or a second app needs the vault's keys
---

# Keep the keys the owner saves in /connect in a write-only vault backed by one Kubernetes Secret in loop-engine's namespace until an OpenBao backend replaces it, and reconcile D-0038 and D-0051 with it

## Context and Problem Statement

On 2026-12-06 the owner approved central-hub-app's Decision #3A (a write-only vault behind `/connect`) as that repository's spec 0045 (`docs/specs/0045-ui-secret-vault-and-ontology-projection.md`, status `done`, read at `b08a60c4`). The same day the owner's go turned it on for c1: `secretVault.backend: k8s-secret` in `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` ([run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 3).

With it, the owner types a provider's or connector's key into the web app's `/connect`. loop-engine writes it as one entry of Secret `workbench-secrets` in its own namespace, through the API server, with its own ServiceAccount token. The page never shows a saved value again. The chart gives that account `get`, `patch` and `update` on that one Secret and nothing else, and Argo CD ignores the Secret's `/data`.

Two accepted records describe secret custody differently:

- **D-0038:** OpenBao is the lab's secrets store, with private bootstrap files encrypted with SOPS and age.
- **D-0051:** External Secrets is how c1's secrets reach its apps.

A key saved in `/connect` goes into neither OpenBao nor SOPS. It is written by a pod, not read by External Secrets, and has no copy outside c1. The owner's earlier intent for these keys was to save them in OpenBao's web UI; that route is still off (`openbaoRoute` false). No record says why the vault's custody is allowed, or for how long.

The OpenBao backend this record waits for is built. central-hub-app's loop-engine ships it: `secret_vault.py` lists `disabled`, `file`, `k8s-secret` and `openbao` as its backends, from spec 0045 on (in both `b60a2655` and `374f43ca`), and the `openbao` backend keeps each key in OpenBao's KV v2, signed in with the pod's own ServiceAccount token. This repository's loop-engine chart can turn it on since spec 0015 (`secretVault.backend: openbao`, with `secretVault.openbao.*` and the store's client and policy in `apps/openbao-store`); CI renders it and runs it against a real OpenBao container (`.github/workflows/hosts.yml`, job `openbao-smoke`). What is not done is the switch: c1 keeps `secretVault.backend: k8s-secret`, and moving the vault to OpenBao waits for the owner's go, the gate on the chart and on c1, not on the app.

## Decision Drivers

- **The owner can save a key from the web app today**, without a shell and without OpenBao's UI.
- **Write-only:** no page, API answer, log or event shows a saved value.
- **Least privilege:** one Secret, one namespace, three verbs, nothing cluster-wide.
- **One store of record in the end** (D-0038): the vault's backend can be swapped for OpenBao without changing `/connect`.
- **Honest custody:** a record says where these keys live and what they are not.

## Considered Options

1. **A Kubernetes Secret backend now, OpenBao backend next** (as built), with D-0038 and D-0051 noting the exception.
2. **OpenBao backend only**: `/connect` writes to OpenBao through a narrow policy, and External Secrets reads it back.
3. **No vault**: the owner puts every key in OpenBao by `secrets-store-prod put`, and providers read it through `providerSecrets`.

## Decision Outcome

Chosen option: **1**.

```mermaid
flowchart LR
  O["the owner: /connect"] -->|"key, write-only"| A["central-hub-app"]
  A -->|"API token"| L["loop-engine"]
  L -->|"ServiceAccount token: get, patch, update"| S[("Secret workbench-secrets, namespace loop-engine")]
  B[("OpenBao KV v2, D-0038")] -.->|"built backend, off on c1 until the owner's go"| L
```

*In words:* the owner types a key in `/connect`. The web app hands it to loop-engine, which merges it into Secret `workbench-secrets` in its own namespace with its own ServiceAccount token, allowed only `get`, `patch` and `update` on that Secret. OpenBao is the other backend, already built in the app and the chart, behind the same `/connect`; c1 does not use it until the owner's go.

### Rules

1. **One Secret, one namespace.** The vault is Secret `secretVault.secretName` in loop-engine's namespace, never one of the chart's own Secrets. The Role lists that Secret's name and the verbs `get`, `patch` and `update`: no `list`, no `create`, no other Secret, nothing cluster-wide. Argo CD neither prunes nor deletes it, and ignores its `/data`.
2. **Write-only.** No answer of loop-engine or the web app returns a saved value. A change is recorded as a `secret` row with no value.
3. **The chart allows `disabled`, `k8s-secret` and `openbao` only.** The app's `file` backend and any other are refused. `openbao` renders only with `confirmed`, an https address, a CA ConfigMap and the store's client entry (spec 0015); on c1 it stays off until the owner's go.
4. **Exception to D-0038 and D-0051, named and bounded.** A key saved in `/connect` is not in OpenBao or SOPS and is not read through External Secrets. On acceptance, D-0038 and D-0051 each gain one line in place (D-0006) naming this exception and this record. Keys that the platform itself needs (stores, tokens, certificates) stay in OpenBao, as D-0038 says.
5. **No copy outside c1.** A rebuild of c1 or a loss of etcd loses the vault's keys, and the owner saves them again. Nothing backs them up.
6. **OpenBao next.** central-hub-app has the OpenBao backend and the chart can turn it on; the owner's go to set `secretVault.backend: openbao` on c1 moves the vault, and then this record is superseded.

### Consequences

- Good: the owner saves a key from the web app, and nobody reads it back.
- Good: the reach of loop-engine's token over Secrets is one object.
- Bad: two places keys live on c1, OpenBao and this Secret, with different backup and audit.
- Bad: a Kubernetes Secret is readable by anyone with `get` on Secrets in that namespace, and by etcd's readers; whether c1's etcd encrypts Secrets at rest is not stated in this record and has not been checked for it.
- Bad: keys are lost with the cluster (rule 5).

### Confirmation

- `test_loop_engine_chart.sh` checks the Role's one Secret and three verbs, the refused backends, and that the root's `ignoreDifferences` on the Secret's data comes with the switch.
- `c1-read get role loop-engine-vault -n loop-engine -o yaml` shows the same rules on c1.

### Exit path

`secretVault.backend: disabled` stops reading the vault; the Secret and its keys stay until the owner's go deletes them. The built OpenBao backend (`secretVault.backend: openbao`, the owner's go) replaces the Secret behind the same `/connect`, and `secret_ref` values of the form `vault:` keep their meaning.

## Pros and Cons of the Options

### 2. OpenBao backend only

- Good: one store of record, as D-0038 says, with OpenBao's audit and backups.
- Bad, at the time: not built. Now built in central-hub-app (spec 0045's `openbao` backend) and in this repository's chart (spec 0015); what remains is the owner's go on c1.

### 3. No vault

- Good: no new custody at all.
- Bad: every key needs a shell on the agent box and a pull request, which the owner asked to avoid.

## More Information

- Sources: central-hub-app spec 0045 at `b08a60c4`; this repository's `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`secretVault`), `templates/app.yaml`, [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md) Part 3, `hosts/kubernetes/home/c1/root/values.yaml` (the vault's `ignoreDifferences`), D-0038 and D-0051.
- Diagram: above.
