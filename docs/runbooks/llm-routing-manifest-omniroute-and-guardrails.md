---
title: Route LLM traffic across Manifest, OmniRoute, and guardrails
status: tested
kind: manual
trigger: before adding or rotating model providers, editing OpenRouter guardrails or OmniRoute combos, tuning local RTX 3060 inference, or bursting heavy batch evals to Google Colab
runner: the owner, or an agent lane following D-0009, D-0038, and D-0046
outcome: consumer subscriptions remain strictly on unmodified official CLIs, OpenRouter runs exclusively under the 14-provider Default-Deny Guardrail with $5/mo OpenBao/SOPS scoped keys, Manifest/OmniRoute routing matches measured Pareto efficiency, hybrid thinking models pass explicit thinking-disable flags, and local RTX 3060 + abliterated 9B + Colab burst lanes operate cleanly
needs: OmniRoute active on <vps-host>; OpenBao + SOPS operational on <agent-box> (D-0038); local RTX 3060 stack active on <gpu-host>; D-0009 and D-0046 accepted
private-values: [vps-name, vps-domain, gpu-host, openrouter-key-path]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md, docs/decisions/0038-run-openbao-as-the-labs-secrets-store.md, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-the-vps-app-host.md]
last-tested: 2026-12-16, live head-to-head router bake-off (Manifest vs OmniRoute vs Native Hermes), 18-run high-TPS open-weight matrix, OpenRouter 14-provider guardrail + $5/mo key 403/200 probes, local RTX 3060 + abliterated 9B staging, and Colab CLI preflight
superseded-by:
---

# Route LLM traffic across Manifest, OmniRoute, and guardrails

**Status:** tested. Grounded in live 2026-12-16 head-to-head router and throughput benchmarks under [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md), [D-0038](../decisions/0038-run-openbao-as-the-labs-secrets-store.md), [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md), and [STD-0006](../standards/0006-free-and-open-source-components.md).

## Routing topology

```mermaid
flowchart LR
  Subs["Consumer Subscriptions<br/>Claude Pro / Codex Plus / Google Ultra / Grok"] -->|Official CLIs / D-0009 acpx ONLY| Direct["First-Party Endpoints<br/>Zero OAuth proxying"]
  Workers["VPS & Lab Workers"] --> Router["LLM Gateway Layer<br/>Manifest (lowest latency) / OmniRoute (combos + cache)"]
  Router -->|local-first / local-fast ($0)| GPU["Local RTX 3060 (&lt;gpu-host&gt; :443)<br/>qwen3.5-9b + abliterated 9B + system1 /v1/rerank"]
  Router -->|$5/mo OpenBao/SOPS Scoped Key| OR["OpenRouter 14-Provider Default-Deny Guardrail<br/>Open-weight / System-1 / Embeddings ONLY (Frontier = 403)"]
  Batch["Heavy Batch Evals & Quantization"] -->|colab run (self-cleaning)| Colab["Google Colab Burst<br/>1,000 min/mo (T4 / L4 / A100 / TPU)"]
```

## Measured router bake-off (Manifest vs OmniRoute vs Native Hermes)

Identical 4-turn SHA-256 workload against local `<gpu-host>` `qwen3.5-9b` (`$0.00` actual cost, `1.0` quality score across all three paths):

| Path | License | Input tokens | Output tokens | Cache hit | Total latency | Role |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| **Manifest (`mnfst/llm-gateway` + Postgres 16)** | MIT | `4,171` | `981` | `65.36%` | **`19.0 s`** | Winner for thin HTTP latency and token efficiency |
| **OmniRoute (live VPS proxy)** | MIT | `4,287` | `1,032` | `49.48%` | `56.1 s` | Active multi-provider failover combos (`local-first`, `local-fast`, `cloud-unified`), prompt/semantic cache (`TTL 30 min`), and quota pools |
| **Native Hermes CLI direct** | MIT | `50,560` | `1,756` | `73.39%` | `106.4 s` | Full agent system prompt + tool definitions injected on turn 1; bypasses routers (`+0` router logs) |

## High-TPS open-weight routing table

Measured live across 18 runs through OmniRoute inside the OpenRouter 14-provider Default-Deny Guardrail on an identical 12-check JSON extraction + Python unit-test suite:

| Model (`mode`) | Upstream provider | Decode TPS | Avg TTFT | Accuracy | Cost (2 tasks) | License | Recommended tier |
| --- | --- | ---: | ---: | :---: | ---: | --- | --- |
| `deepseek/deepseek-v4.1-flash-1214` | Parasail / DeepInfra | **`319.7`** (453.8 peak) | `478 ms` | **`12/12`** | `$0.000271` | MIT | Primary strict-FOSS high-TPS worker |
| `qwen/qwen4-35b-a3b` | DeepInfra | **`268.1`** (395.2 code) | `530 ms` | **`12/12`** | `$0.000326` | Apache-2.0 | Strict-FOSS codegen and structured extraction |
| `qwen/qwen3.5-9b` (`reasoning.effort=none`) | Parasail | **`187.6`** | `371 ms` | **`12/12`** | `$0.000145` | Apache-2.0 | Lowest-cost 100%-accurate open-weight |
| `meta-llama/llama-3.3-70b-instruct` | Groq | `473.5` | `296 ms` | `12/12` | `$0.000665` | Llama-3.3 | Max-TPS burst when non-OSI Llama license is acceptable |
| `meta-llama/llama-3.1-8b-instruct` | Groq | `681.4` | `199 ms` | `11/12` | `$0.000068` | Llama-3.1 | Ultra-fast triage when non-OSI license is acceptable |
| `moonshotai/kimi-k3` / `kimi-k2.7-code` | Parasail / Alibaba | `182.6` / `150.5` | `589–833 ms` | `12/12` | `$0.0103` / `$0.0057` | Mod-MIT | Eligible (`HTTP 200`), `21x–38x` pricier than DeepSeek/Qwen; `kimi-k2.5` is blocked `HTTP 404` by the 14-provider guardrail |
| `local-fast` (`<gpu-host>` `qwen3.5-9b`, `enable_thinking=false`) | Local RTX 3060 | **`56.2`** | `942 ms` idle | **`12/12`** | **`$0.00`** | Apache-2.0 | Zero-cost private lab inference |

## Before you start

- **ToS-safe Official-CLI-Only policy (non-negotiable):** Consumer subscriptions (Claude Pro, Codex Plus, Google Ultra, Grok) run strictly on unmodified official first-party CLIs or [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md) `acpx`. Never proxy consumer OAuth tokens through OmniRoute, Manifest, or any third-party gateway (`0` consumer OAuth proxies permitted).
- **Zero `gemini-4-carbon` policy:** Never configure, benchmark, or fall back to `gemini-4-carbon` in any combo, profile, or script.
- **OpenRouter strict open-weight boundary:** OpenRouter keys are restricted by the upstream 14-provider Default-Deny Guardrail to open-weight models, System-1 classifiers, and embeddings, with a hard `$5/mo` monthly cap per scoped key stored in OpenBao + SOPS (`D-0038`, path `c1/openrouter/omniroute-openweight`).

## Steps

1. **Audit OmniRoute for zero consumer OAuth proxies and active failover combos.** Confirm OmniRoute holds zero proxied Claude Pro/consumer OAuth connections and that `local-first`, `local-fast`, and `cloud-unified` combos resolve cleanly.
   why: prevents Terms-of-Service violations while keeping multi-provider automatic failover verified.
   expect: `claude_pro_cc_oauth_proxies = 0`, `promptCacheEnabled = true`, `semanticCacheEnabled = true` (`maxSize = 100`, `TTL = 1800000 ms`), and `domain_budgets` intentionally omitted on local RTX 3060 connections so unpriced `$0` local models never trigger false `HTTP 429` limits.

2. **Verify the OpenRouter 14-provider Default-Deny Guardrail (`403` frontier / `200` open-weight).** Send a minimal probe against OmniRoute's loopback endpoint (`http://127.0.0.1:20128/v1/chat/completions`) on `<vps-host>` to confirm frontier proprietary models fail closed (`HTTP 403`) while open-weight and local models succeed (`HTTP 200`).
   why: enforces hard provider-side spend protection even if an agent misconfigures a model slug.
   expect: `openrouter/anthropic/*`, `openrouter/openai/*`, `openrouter/google/*`, and `openrouter/x-ai/*` return `HTTP 403`; `openrouter/deepseek/deepseek-v4.1-flash-1214` and `local-fast` return `HTTP 200`.

3. **Rotate `$5/mo` scoped OpenRouter keys through OpenBao + SOPS without printing secrets.** On `<agent-box>`, use `openrouter-key-rotate.py` (which wraps `/usr/local/bin/secrets-store-prod` with stdin-only secret transfer, atomic partial-`put` rollback, and log redaction) to rotate the `$5/mo` monthly-capped `c1/openrouter/omniroute-openweight` key and push it to OmniRoute over Tailscale SSH stdin.
   why: keeps OpenBao and SOPS in parity (`secrets-store-prod compare`) while ensuring raw API keys never enter shell history, git, or container logs (`D-0038`, `D-0046` rule 3).
   expect: `secrets-store-prod compare` passes with equal key counts, OmniRoute returns `HTTP 200` on connection update, and `GET /api/v1/auth/key` shows `limit: 5`, `limit_reset: monthly`, and `is_provisioning_key: false`.

4. **Apply the mandatory `qwen3.5-9b` thinking-budget fix on every structured-output call.** Hybrid thinking models (`qwen3.5-9b` cloud and local, `qwen3-32b`, `mistral-small-2603`) exhaust `1024–1536` `max_tokens` inside hidden `<think>` reasoning and return empty content (`0/12` accuracy) unless thinking is explicitly disabled:
   - **OpenRouter (`openrouter/qwen/qwen3.5-9b`):** pass `reasoning: {"effort": "none"}` (`0/12` -> `12/12`, `7.1x` faster, `4.8x` cheaper).
   - **Local RTX 3060 (`local-fast` on `llama-server`):** pass `chat_template_kwargs: {"enable_thinking": false}` (`0/12` -> `12/12`, `359` tokens vs `2,560` burned, `56.2 tok/s`, `$0.00`).
   why: silent `<think>` exhaustion looks like model incompetence when it is purely a parameter trap.
   expect: `12/12` schema and codegen accuracy on both local and OpenRouter `qwen3.5-9b` endpoints.

5. **Operate the local RTX 3060 (`12 GiB` VRAM) and abliterated 9B security-eval model.** Keep `llama-server` (`127.0.0.1:8080`, `ctx=32768`, `--parallel 1`) and `system1-server` (`127.0.0.1:8082`, idle-unloaded after `120 s`) behind tailnet-only Caddy HTTPS `:443` on `<gpu-host>`. Stage `Huihui-Qwen3.5-9B-abliterated.i1-Q4_K_M.gguf` (`Apache-2.0`, `5.241 GiB`) on `/mnt/models` alongside `qwen4-35b-a3b-uncensored` for authorized security, red-team, and adversarial testing.
   why: running local inference at `$0` preserves privacy and eliminates false refusals during defensive security evaluations; note that `--parallel 1` queues concurrent calls (raising TTFT from `942 ms` idle to `17.6–36.9 s` under contention).
   expect: `nvidia-smi` shows comfortable VRAM headroom under `12,288 MiB`, `https://llm.<zone>/system1/health` returns `200`, and `/v1/rerank` answers in `~10.4 ms` warm.

6. **Burst heavy batch evals and quantization to Google Colab (`1,000 min/mo`).** After the owner completes one-time ADC login (`gcloud auth application-default login` with the `colaboratory` scope), run batch sweeps with `colab --auth=adc run --gpu L4` (or `T4`, `A100`, `v5e1`, `v6e1`) so sessions self-clean on exit.
   why: offloads multi-model red-team sweeps, large corpus reranker bake-offs, and GGUF calibration without contending with local `--parallel 1` or incurring extra GCP billing.
   expect: `colab --auth=adc whoami && colab --auth=adc sessions` confirms active auth and zero lingering idle sessions after batch exit.

## If it fails

- **OpenRouter probe returns `200` on a frontier proprietary model:** disable the OmniRoute OpenRouter connection immediately, verify the OpenRouter Workspace Default Guardrail (`default-deny` allowlist) in the OpenRouter console, and rotate the key via step 3.
- **Local `qwen3.5-9b` returns empty `content` with high completion tokens:** verify the caller passes `chat_template_kwargs: {"enable_thinking": false}` (local) or `reasoning: {"effort": "none"}` (OpenRouter).
- **Local RTX 3060 latency spikes above `15 s`:** check concurrent load against `llama-server --parallel 1` or route burst workloads to `deepseek-v4.1-flash-1214` (OpenRouter) or Google Colab.

## Afterwards

- Record router probe receipts, key rotation comparisons, and throughput checks without logging key values or personal account identifiers (`D-0013`).
- Update this runbook in place (`D-0006`) whenever a new model or router beats the measured Pareto frontier under the shared eval suite.

## Related

- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md)
- [D-0009: Subscription harness jobs through acpx](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md)
- [D-0038: OpenBao as the lab's secrets store](../decisions/0038-run-openbao-as-the-labs-secrets-store.md)
- [STD-0006: Free and open source components](../standards/0006-free-and-open-source-components.md)
