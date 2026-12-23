---
id: D-0072
title: Mark each model provider's lane and measure its speed from live calls, and add an open-weight lane through OmniRoute on the VPS, which c1's loop-engine reaches through vps-egress, or a public host
status: accepted
date: 2026-12-06
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0010, D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-07T06:32:00Z
  approved-commit: 947dd1ec5311dd3f854dcf229dd947ee6f2036bc
  approval-ref: "the owner's typed approval in the project chat of 2026-12-07 at 06:32 UTC, answering owner gate OWN-G1 (GO-ADRS)"
  approval-names: "names D-0072 among the proposed records it accepts (D-0008, D-0009, D-0010, D-0014, D-0020, D-0032 and D-0067 to D-0083, part C36 included) and the owner-review drafts it applies; the message names no PR or head, so the commit is main's head when it was typed"
  check: "read by the implementing agent against the owner-review drafts page at 947dd1e; this change sets status and accepted-evidence, applies the decision changes and corrections the same approval names (CORRECTIONS.md, spec 0021) and regenerates the index row (D-0001)"
  merged: "PR #1136 merged at 2026-12-07T07:12Z as 12aa0cd; the record has since been edited in place under D-0006, each change with its line in CORRECTIONS.md"
revisit-when: vpsEgressEnabled is turned off or vps-egress stops admitting loop-engine; the owner opens an account with an open-weight host; localLlm expands beyond embeddings and System-1 into chat inference or runs inside c1; or topology-route is asked to move agents between lanes
---

# Mark each model provider's lane and measure its speed from live calls, and add an open-weight lane through OmniRoute on the VPS, which c1's loop-engine reaches through vps-egress, or a public host

## Context and Problem Statement

This record covers the provider lane model and measured speed fields built by central-hub-app's spec 0047 and used by spec 0048's topology-route loop. It is accepted (2026-12-07).

The owner approved spec 0047's Decision 2A on 2026-12-06: a fast open-weight inference lane with OmniRoute presets. Before it, every provider looked the same on `/connect`: a subscription harness (D-0009), a metered API and a fast open-weight host were told apart only by name, and no call's speed was kept.

Spec 0047 added three things:

- **A lane on each provider:** `api`, `open_weight_fast` or `subscription`. `subscription` is used exactly when the kind is `acpx_harness`.
- **Measured speed:** `latency_ms` and `tokens_per_sec`, from a live call's wall time and output tokens only.
- **Quick-connect presets:** OmniRoute's open-weight proxy, Groq, Cerebras, Together, a local vLLM and a local Ollama. Each takes its key through the vault field (D-0010).

Spec 0048's topology-route loop scores models by reliability, provider health and measured speed. After an approval, it can move agents' primary and fallback models between lanes (D-0069).

D-0046 places OmniRoute on the VPS (official provider APIs, API keys, opt-in local GPU HTTPS endpoints, and owner-authorized OAuth under rule 8). c1 reaches it only through `apps/vps-egress` (rule 16), and that path is live:

- `vpsEgressEnabled` is `true` in `hosts/kubernetes/home/c1/root/values.yaml` (central-hub PR #1158).
- vps-egress's `allowedClients` lists central-hub-app and loop-engine, and the model calls are loop-engine's.
- loop-engine gets `LOOP_ENGINE_VPS_EGRESS_PROXY` and `LOOP_ENGINE_VPS_EGRESS_HOSTS` and one egress rule to the proxy's pods. Separately, `localLlmEnabled: true` in `hosts/kubernetes/home/c1/root/values.yaml` (paired with private `/32` `localLlmCidr`, PR #1184) enables `loop-engine`'s dedicated `/32`-pinned egress NetworkPolicy to the lab's local GPU server for embeddings (`:8080`) and System-1 (`:8082`). Its other egress allows public HTTPS and blocks all other lab addresses on purpose.
- central-hub-app spec 0075 (central-hub-app PR #81) sends the allowlisted OmniRoute providers through that proxy.

So the OmniRoute preset reaches OmniRoute from c1. A public open-weight host is reachable from loop-engine once its key is saved in the vault.

## Decision Drivers

- **Cheaper, faster calls** for work that does not need the heaviest model.
- **One path to the VPS** (D-0046 rule 16), not a new one per app.
- **No new paid account without the owner's go** (AGENTS.md rule 1).
- **Speed measured, never claimed.**
- **Routing changes only with approval** (D-0069).

## Considered Options

1. **A lane on each provider with presets, with OmniRoute reached only through D-0046's path** (as built; the path is now live).
2. **Public open-weight hosts only**, with no OmniRoute preset.
3. **No open-weight lane:** the API and subscription lanes only.

## Decision Outcome

Accepted option: **1**.

```mermaid
flowchart LR
  L[loop-engine on c1] -->|public HTTPS,<br/>key from vault| H[public open-weight host]
  L -->|allowed client,<br/>vpsEgressEnabled true| V[vps-egress<br/>D-0046 rule 16]
  V -->|tailnet| O[OmniRoute on the VPS<br/>D-0046 rule 8]
  L -->|wall time, output tokens| S[(lane and measured speed<br/>on provider and model)]
```

*In words:* loop-engine can call a public open-weight host over HTTPS with a key from the vault. It reaches OmniRoute on the VPS through vps-egress, which is on and admits loop-engine. Each live call's wall time and output tokens are kept as the model's and provider's measured speed.

### Rules

1. **A lane is a fact about a provider.** It is stored, or derived for a harness. A reader treats a missing lane as `api`.
2. **Speed comes from live calls only.** `tokens_per_sec` is output tokens over the whole call's wall time. A call without both is unmeasured, never estimated.
3. **OmniRoute is reached only through D-0046 rule 16's path.** Three changes let loop-engine use it, and all three are live on c1: `vpsEgressEnabled` turned on, loop-engine in vps-egress's `allowedClients` with its own egress rule, and the proxy wiring in loop-engine's chart. A tailnet apply on that path needs the owner's go.
4. **A new open-weight account is the owner's call.** Saving a key for Groq, Cerebras, Together or another paid host waits for the owner's go, as any new paid account does.
5. **A local model server needs its own explicit path.** No model server runs inside c1, and general lab addresses stay blocked by default. On c1, `loop-engine` reaches the lab's local GPU server for embeddings (`:8080`) and System-1 (`:8082`) only through its dedicated `/32`-pinned `localLlm` NetworkPolicy (`localLlmEnabled: true` with private `localLlmCidr` in `hosts/kubernetes/home/c1/root/values.yaml`, PR #1184), while VPS OmniRoute reaches the local GPU server only over opt-in `/32`-pinned HTTPS 443 (D-0046 rule 3). The vLLM and Ollama presets target loopback or an explicit endpoint and remain blocked against un-opted lab addresses.
6. **Moving agents between lanes needs approval.** Only topology-route does it, after an `owner_approval` ask (D-0069).

### Consequences

- Good: `/connect` and `/agents` tell the lanes apart, with real speeds.
- Good: the lane can be filled by a public host now, or by OmniRoute later, without a change to the app.
- Bad: the OmniRoute lane on c1 depends on the VPS and the tailnet path being up; when either is down, its calls fail.
- Bad: speed from non-streaming calls does not show time to first token.

### Confirmation

- central-hub-app's tests for spec 0047 check the lane rules and the measured speed against a recording transport with a fixed clock.
- In this repository, `.github/hosts-check/run.sh` renders vps-egress on and off, and `allowedClients` names the apps it admits, loop-engine among them.

### Exit path

The lane and speed columns can be ignored: every reader treats them as `api` and unmeasured. They can also be dropped. Removing a preset is one entry in `src/lib/open-weight.ts`. OmniRoute can be replaced by any OpenAI-compatible endpoint behind the same preset.

## Pros and Cons of the Options

### 2. Public open-weight hosts only

- Good: reachable from c1 today, with no VPS path.
- Bad: one key and one account per host, and OmniRoute's single gateway on the VPS goes unused.

### 3. No open-weight lane

- Good: fewer providers and keys.
- Bad: every cheap task runs on a heavy model or on the owner's subscription.

## More Information

- Sources: `central-hub-app` `docs/specs/0047-operational-loops-scheduler-and-open-weight-lane.md`, `docs/specs/0048-saga-ontology-evolve-and-topology-routing-loops.md` and `services/web/src/lib/open-weight.ts`, read at commit `b60a265`; this repository's `hosts/kubernetes/home/c1/root/values.yaml` (`vpsEgressEnabled`, `localLlmEnabled`), `hosts/kubernetes/home/c1/apps/vps-egress/values.yaml` (`allowedClients`), `hosts/kubernetes/home/c1/apps/loop-engine/values.yaml` (`vpsEgress`, `localLlm`), central-hub PRs #1158, #1159 and #1184, central-hub-app PR #81 (spec 0075), D-0046 rules 3, 8 and 16, D-0009, D-0010 and D-0069.
- Diagram: above.
