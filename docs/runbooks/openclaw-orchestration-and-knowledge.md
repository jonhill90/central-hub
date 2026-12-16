---
title: Operate OpenClaw orchestration and knowledge on the VPS
status: tested
kind: manual
trigger: after OpenClaw is installed on the VPS apps host, or before changing code-mode-quickjs, workboard, a2a peering, active-memory, memory-wiki, knowledge.recallGate, openclaw acp, or mcp-relay
runner: the owner, or an agent lane following D-0046
outcome: OpenClaw runs hardened WASM QuickJS tool execution, Workboard tracking, A2A peering, Active Memory, live knowledge.recallGate backed by local GPU /v1/rerank, ToS-safe official CLI delegation via ACP, and default-deny mcp-relay
needs: the VPS apps host and OpenClaw setup runbooks active on Docker Compose; local GPU /v1/rerank reachable over tailnet HTTPS :443; D-0046 and D-0009 accepted
private-values: [vps-name, vps-domain, gpu-host]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-openclaw-on-the-vps.md]
last-tested: 2026-12-16, live verification on the VPS apps host (code-mode-quickjs WASM, workboard todo->done, A2A JSONRPC 1.0, active-memory, memory-wiki keyword vs raw-NL trap, live recallGate via GPU /v1/rerank, and mcp-relay status)
superseded-by:
---

# Operate OpenClaw orchestration and knowledge on the VPS

**Status:** tested. Verified live on the VPS apps host on 2026-12-16 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md), [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md), and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment stays in [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md).

## Architecture at a glance

```mermaid
flowchart LR
  Caddy["Tailnet-only Caddy<br/>https://openclaw.&lt;zone&gt;"] -->|edge-openclaw| OC["OpenClaw Gateway<br/>Node 24 / 5 specialists"]
  OC -->|tools.codeMode=quickjs| WASM["QuickJS WASM Sandbox<br/>637 KiB module"]
  OC -->|A2A JSONRPC 1.0| Peer["hermes-peer<br/>/.well-known/agent-card.json"]
  OC -->|knowledge.recallGate live| Rerank["Local RTX 3060 /v1/rerank<br/>10.25 ms server p50 ($0)"]
  OC -->|read-only mirror| Vault["/home/node/.openclaw/knowledge<br/>agent-notebook + interoperable-context"]
  OC -->|openclaw acp / D-0009| CLI["Official First-Party CLIs<br/>ToS-safe subscriptions"]
```

## Measured operating profile

| Capability | Pinned component / setting | Measured behavior |
| --- | --- | --- |
| Code sandbox | `code-mode-quickjs` (`tools.codeMode.enabled: true`, `executor: quickjs`) | Runs JS inside a `637,405 B` QuickJS WASM module; live `builder` and `main` runs executed isolated `exec` and bridge calls |
| Task tracking | `workboard` plugin | Live `create -> list -> move (todo -> done)` lifecycle persisted across runs |
| Agent peering | `a2a` channel (`exposeAgents: [main, builder, reviewer]`) | `GET /.well-known/agent-card.json` returned `200` (JSONRPC `1.0`); `SendMessage` completed live with peer `hermes-peer` |
| Active memory | `active-memory` across `main`, `builder`, `reviewer`, `planner`, `auditor` | Fast non-carbon recall model (`timeoutMs: 20000`, `logging: true`) with structured start/done telemetry |
| Knowledge wiki | `memory-wiki` (`vault_mode: isolated`, `/home/node/.openclaw/wiki`) | Scored `0/8` recall (`4,359 ms` p50) on raw natural-language queries vs `8/8` on explicit keyword queries; use keyword queries and canonical Markdown vault reads |
| Recall gate | `knowledge.recallGate: live` backed by `<gpu-host>` `/v1/rerank` | `gte-reranker-modernbert-base` FP16 (`Apache-2.0`, `$0`, `10.25–10.4 ms` server p50, `15/16` 5-way accuracy) separated positive (`0.8013`) from adversarial abstention (`0.3915`) |
| Official CLI bridge | `openclaw acp` / `acpx` (`D-0009`) | Delegates consumer subscriptions strictly through unmodified official first-party CLIs without proxying OAuth tokens |
| MCP relay & `hub-mcp` | `mcp-relay` (`grantsCount: 0` default-deny) + static `client_id="hub-mcp"` | Relay stays zero-grant until explicitly approved; `https://mcp.<zone>/mcp` uses static PKCE `client_id="hub-mcp"` |

## Before you start

- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md) is active on Docker Compose and `vps-apply status` shows `openclaw: active` (`healthz 200`).
- The local GPU host `<gpu-host>` serves `system1-server` (`gte-reranker-modernbert-base` FP16 on `127.0.0.1:8082`) behind tailnet-only Caddy HTTPS `:443`, and the tailnet ACL allows `tcp:443` from `<vps-host>`.
- The 15-minute read-only `agent-notebook-sync.timer` on `<vps-host>` mirrors authoritative vault folders into `/home/openclaw/data/knowledge/agent-notebook` with `core.symlinks=false`.

## Steps

1. **Verify `code-mode-quickjs` WASM isolation.** Check plugin status and run a bounded math/bridge probe through agent `builder` or `main`.
   why: QuickJS WASM confines dynamic script execution inside a deterministic sandbox instead of running host Node.js processes.
   expect: `code-mode-quickjs` reports `enabled`, the WASM asset exists at `/app/dist/extensions/code-mode-quickjs/assets/quickjs.wasm`, and the test run completes with `code_mode_engaged: true`.

   ```bash
   docker exec openclaw openclaw plugins list
   docker exec openclaw openclaw agent --agent builder --message "Use code-mode-quickjs to compute the sum of squares 1..10 and report the result."
   ```

2. **Exercise `workboard` and `a2a` peering.** Verify Workboard persistence and inspect the live A2A Agent Card over tailnet HTTPS.
   why: Workboard tracks local multi-step cards while A2A lets OpenClaw and Hermes exchange structured JSONRPC `1.0` tasks without shared container filesystems.
   expect: `openclaw workboard list` exits `0`, and `GET https://openclaw.<zone>/.well-known/agent-card.json` returns `HTTP 200` exposing `main`, `builder`, and `reviewer`.

   ```bash
   docker exec openclaw openclaw workboard list
   curl -fsS "https://openclaw.<zone>/.well-known/agent-card.json" | head -c 400
   ```

3. **Verify `active-memory` and live `knowledge.recallGate` on local RTX 3060 `/v1/rerank`.** Check `/system1/health` on `<gpu-host>` and confirm `knowledge.recallGate` runs in `live` mode.
   why: graduating `recallGate` from `shadow` to `live` against local FP16 `gte-reranker-modernbert-base` (`10.25 ms` server p50, `$0`) blocks irrelevant memory injection (`0.3915` adversarial score vs `0.8013` positive score).
   expect: `https://llm.<zone>/system1/health` returns `HTTP 200`, and OpenClaw logs record active-memory queries completing within `20000 ms`.

4. **Avoid the `memory-wiki` raw natural-language trap.** Use concise keyword queries when searching `memory-wiki`, and read synced Markdown notes directly under `/home/node/.openclaw/knowledge/agent-notebook/` for authoritative decisions and benchmarks.
   why: controlled 24-case testing showed `openclaw wiki search` returned `0/8` on full natural-language questions (`4,359 ms` p50) while returning `8/8` on targeted keywords.
   expect: targeted keyword queries hit expected wiki entries, and canonical Markdown reads return exact current receipts with zero stale leaks (`status: superseded` honored).

   ```bash
   docker exec openclaw openclaw wiki --agent main status
   docker exec openclaw openclaw wiki --agent main search "ASK-23"
   ```

5. **Enforce the `openclaw acp` ToS-safe official CLI pattern.** Route any consumer-subscription work (Claude Pro, Codex Plus) only through official first-party CLIs or `D-0009` `acpx` adapters, never via proxied consumer OAuth tokens in a shared router.
   why: proxying consumer OAuth tokens violates provider terms of service and risks account suspension; official CLI execution keeps billing and terms compliant.
   expect: `openclaw.json` routes OpenRouter/local requests through the gateway while consumer subscriptions remain strictly on first-party CLIs.

6. **Audit `mcp-relay` and static `hub-mcp` OAuth wiring.** Confirm `mcp-relay` holds zero unintended external grants and that any `hub-mcp` configuration uses static `client_id="hub-mcp"`.
   why: `hub-mcp` uses Keycloak PKCE with anonymous dynamic client registration disabled; keeping `mcp-relay` at `grantsCount: 0` enforces default-deny external tool exposure.
   expect: `openclaw mcp-relay status` prints `connected: true` with `grantsCount: 0` unless an explicit owner grant is active.

   ```bash
   docker exec openclaw openclaw mcp-relay status
   ```

## If it fails

- **Local `/v1/rerank` unreachable (`502` or timeout):** check `system1-server` on `<gpu-host>` and the tailnet ACL for `tcp:443`. Temporarily drop `knowledge.recallGate` to `shadow` only while restoring `<gpu-host>` so retrieval stays safe.
- **A2A `SendMessage` returns `401`:** re-sync the on-host peer bearer token through `vps-apply` without printing or logging the value.
- **Knowledge answers miss recent vault merges:** run `systemctl start agent-notebook-sync.service` on `<vps-host>` and verify file timestamps in `/home/openclaw/data/knowledge/agent-notebook/01-notes/01h-handbook/`.

## Afterwards

- Record plugin status, recall-gate metrics, and A2A proof IDs in the task receipt without logging gateway tokens or peer secrets.
- Keep `set-up-openclaw-on-the-vps.md` and this runbook updated in place as OpenClaw releases advance (`D-0006`, `STD-0003`).

## Related

- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md)
- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [D-0009: Subscription harness jobs through acpx](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md)
