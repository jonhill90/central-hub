---
name: hermes-self-engineering
description: Build live agents fast; keep host infra in reviewed git.
version: 1.0.0
author: central-hub
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [hermes, distribution, review]
    related_skills: [central-hub-contract, ops-sre-diagnostics, memory-benchmarking]
---

# Hermes self-engineering

Two-tier boundary:

1. **Live Agents & Tool Experiments (instant, zero CI/CD):** On `default`, use `bot-forge` (`create_agent`, `create_team`, `update_agent`, `teach_agent`, `delete_agent`) and `profile-lab` (`profile_wire`, `profile_plugins`, `profile_configure`, `profile_mcp`) to build, equip, wire, and test new agents ("character sheets": persona, skills, tools, MCPs, providers, memory providers, read-only knowledge binds) directly from chat. Always call `profile_wire` after creating a new Bot so bubblewrap deny-all, the fail-closed guard hook, OmniRoute, auto-titles, 0600 `OPENAI_API_KEY`, Group Chat seating, delegation routing, LCM-X (where installed) and the raised limits are active immediately. It also takes `bot-forge` and `profile-lab` off the new Bot and resets inherited Mem0 to built-in memory. `profile_configure` can set `context.engine`. Live forged profiles survive `vps-apply`.
2. **Host Infra & Core Fleet Promotion (`central-hub` Git):** Change VPS host infrastructure (Docker, Caddy, Ansible, firewall, secrets) or the 7 core Git-managed profiles only through a reviewed `central-hub` worktree and PR bundle. Do not edit Paperclip or OpenClaw compose, and do not turn off the protected-instruction gate or bubblewrap sandboxing.

## When to Use

- A profile, plugin, skill, model route, sandbox bind, or `SOUL.md` needs to change.
- Don't use for: a one-off answer, a host secret, or anything under Paperclip or OpenClaw compose.

## Lifecycle

Each step is done only after the previous one is true.

1. Create a worktree: `worktree-pr.sh create central-hub <branch>` from `main`. Done when the command prints the worktree path.
2. Edit only files under `hosts/vps-apps/hermes/` and the Hermes parts of role `vps_app_host` that this change needs. Do not edit Paperclip or OpenClaw Ansible or Compose.
3. A new profile persona is `SOUL.md.proposed` only. Done when no new `SOUL.md` was written. A person (the Coordinator) promotes the proposal to `SOUL.md` in a later reviewed change. `security.protected_instruction_files` stays on.
4. Run `bash .github/hosts-check/tests/test_vps_hermes_sandbox.sh`. Done when it exits 0.
5. Commit and `worktree-pr.sh bundle`. Done when the bundle directory contains `SHA256SUMS`.
6. An independent verifier, on another model family, re-runs the test and reviews the diff. Done when the verdict is PASS.
7. The owner merges to `main`. Done when `main` contains the commit.
8. The owner runs `vps-host.sh apply`. Done when a second apply prints no `changed:` from the native build.

## Memory and plugins

- The baseline `memory.provider` is `""` on `architect`, `builder`, `verifier` and `ops` (built-in `MEMORY.md`, `USER.md`, and `session_search`). The baseline is not a freeze: see the Memory Experiment and Promotion Contract below and Mem0 OSS on `default`, `researcher` and `curator`.
- Mem0 stores in one shared Qdrant server, `host: "hermes-qdrant"`, `port: 6333`, which only the Hermes container reaches. Each profile has its own collection, `hermes_<profile>`, 1024 dimensions. The native build refuses any other URL or collection.
- `hermes-lcm-x` is the context engine on all seven profiles (`context.engine: lcm-x`); `auxiliary.compression` on OmniRoute DeepSeek writes its summaries.
- `/usr/local/bin/graphify` is in the image, in its own venv. A change to `hosts/vps-apps/hermes/Dockerfile` needs the matching image tag in `compose.yaml`; `test_vps_compose.sh` prints it.
- Catalog plugins stay pinned to a 40-character commit in `hermes-pack.yaml`, strict-FOSS (MIT or Apache-2.0) only. The `claude` CLI in the image is proprietary and is there only for `claude-subscription-directsdk`, under an entry in `docs/standards/foss-exceptions.yaml`.
- `disabled_bundled` keeps `browser-browseruse`, `browser-browserbase`, and `browser-firecrawl` off. The image manifest id `browser-browser-use` is the same Browser Use plugin; disable it when it is enabled, and do not disable it again when it is already off.
- Do not install an unlicensed plugin.

## Memory Experiment and Promotion Contract

The built-in baseline is the starting point, not a ban on alternatives.

- **Unrestricted investigation and live sandbox evaluation:** `default`, `researcher`, `curator`, and `builder` may research, install, and benchmark **any** candidate memory provider (including `mem0`, `hindsight`, `honcho`, `openviking`, `cognee`, `graphiti`, or others) in isolated live test profiles forged with `bot-forge` + `profile-lab` or in worktrees. Never auto-reject a candidate during research or benchmarking because of license (`AGPL-3.0`, etc.) or companion-server requirements — record license, RAM/disk footprint, and exit path as metadata columns alongside engineering results so the owner decides long-term adoption.
- A candidate is only interesting while the baseline is below 100% on a non-ceiling benchmark. Measure cross-session recall, temporal updates and contradictions, abstention on unanswerable questions, token cost, and latency; a benchmark where every stack ties is a ceiling problem, not evidence of quality.
- Keep live experiments in dedicated forged test profiles (never mutate the 7 core profiles, least of all the 4 baseline ones, `architect`, `builder`, `verifier`, `ops` during an experiment).
- Core fleet promotion into `central-hub` Git is a separate reviewed PR: it requires measured improvement over baseline on the non-ceiling benchmark, an independent verifier `PASS`, and the owner's adoption decision (including `STD-0006` license review).
- Current state: `default`, `researcher` and `curator` run pinned Mem0 OSS (`mode: oss`, `hermes-qdrant`, OmniRoute `openrouter/baai/bge-m3` 1024d, `MEM0_TELEMETRY=false`, per-profile `MEM0_DIR`). The other four core profiles keep `memory.provider: ""`. `default` joined on the owner's direction, not on a measured win.
- For Git-managed core profiles, an agent writes `SOUL.md.proposed` for a person to promote; for live forged test/specialist Bots created via `bot-forge`, `default` authors their `SOUL.md` directly.

## OmniRoute

Every profile declares this provider. The key is the variable name only. Do not add a base-URL setting for Hermes, and do not write a key value.

```yaml
providers:
  omniroute:
    api: http://omniroute-llm:20128/v1
    key_env: OPENAI_API_KEY
    transport: chat_completions
    default_model: openrouter/deepseek/deepseek-v4.1-flash-1214
    models:
      local-first: {}
      openrouter/deepseek/deepseek-v4.1-flash-1214: {}
```

`default_model` is the model OmniRoute uses when the caller does not name one. It is the remote DeepSeek id. `local-first` stays in `models` so a person can select it explicitly (`/model`). It is not an automatic fallback.

Every profile has a failover chain. Automatic chains are remote only. If every remote route fails, Hermes stops with a provider failure and does not send the turn to a local model.

| Profiles | Primary | Fallbacks, in order |
| --- | --- | --- |
| `default`, `architect` | `google-ai-ultra/gemini-4-neon` | Claude by subscription (`sonnet`), OmniRoute DeepSeek, `xai-oauth/grok-4.7` |
| `verifier` | Claude by subscription (`sonnet`) | `openai-codex/gpt-6-sol`, `xai-oauth/grok-4.7` |
| `builder`, `ops`, `researcher`, `curator` | OmniRoute DeepSeek | `xai-oauth/grok-4.7` |

Claude by subscription is provider `claude-subscription-directsdk-experimental`, through the official `claude` CLI and the owner's own sign-in. Do not copy that login into another client.

`builder`, `ops`, `researcher`, and `curator` use `omniroute` / `openrouter/deepseek/deepseek-v4.1-flash-1214` as primary (verified fast through OmniRoute) with `xai-oauth/grok-4.7` as the fallback. Keep `verifier` on another model family than `builder`. Do not add `openai-codex` to those four chains without a new profile-specific health probe; Codex stays on `verifier` and on the vision pins.

## Autonomy limits

All seven profiles: `goals.max_turns: 150`, `agent.max_turns: 150`, `loops.max_ticks: 0` (no cap), `compression.max_attempts: 6`, `tool_output.max_bytes: 200000`, `agent.gateway_timeout: 3600`. `default` also raises group chat, bot-loop, API server, delegation and Kanban limits; the runbook has the table. Change them in git, not live.

## hub-mcp

hub-mcp's address is a private value (D-0013), so `mcp_servers.hub-mcp` stays out of git: the owner adds `url: <hub-mcp-url>` with `auth: oauth` to a profile and signs in, interactively, with `hermes mcp login hub-mcp`. An agent does not run that login and does not copy the address or tokens into git.

## Pitfalls

- A verifier fallback must never be the builder's model family. Do not put OmniRoute DeepSeek on `verifier`'s `fallback_model`. Do not add `omniroute/local-first` to any automatic chain, including verifier. If Claude, Codex and Grok are all down, wait or escalate. An explicit manual `/model` selection of `local-first` is still allowed; an unattended turn must not make that selection.
- A verifier worktree path must be one the read-only sandbox binds (`pr-bundles`, `worktrees`, `repos`).
- Shipping `SOUL.md` from an agent skips the human gate. Ship `SOUL.md.proposed` instead.
- HTTP 401 from OmniRoute means the process answered, not that `local-first` is healthy. `local-first` is not an automatic chat route.

## Verification

- `test_vps_hermes_sandbox.sh` exits 0.
- The diff has exactly the profiles in git (`default`, `builder`, `verifier`, `ops`, `architect`, `researcher`, `curator`) and no live profile state.
- No private address (`10.x`, `100.x`, a `ts.net` name), no hostname of the owner's DNS zone, and no secret value was added.
