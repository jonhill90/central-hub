---
name: hermes-self-engineering
description: Change Hermes only through a reviewed git distribution.
version: 1.0.0
author: central-hub
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [hermes, distribution, review]
    related_skills: [central-hub-contract, ops-sre-diagnostics]
---

# Hermes self-engineering

Change Hermes profiles, plugins, skills, and sandbox binds only as files in `central-hub`. Do not change a live profile, and do not turn the protected-instruction gate off.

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

- `memory.provider` is `""` on every profile. Do not add holographic, grounded-recall, or inspeximus.
- Catalog plugins stay pinned to a 40-character commit in `hermes-pack.yaml`, MIT or Apache-2.0 only.
- `disabled_bundled` keeps `browser-browseruse`, `browser-browserbase`, and `browser-firecrawl` off. The image manifest id `browser-browser-use` is the same Browser Use plugin; disable it when it is enabled, and do not disable it again when it is already off.
- Do not install an unlicensed plugin.

## OmniRoute

Every profile declares this provider. The key is the variable name only. Do not add a base-URL setting for Hermes, and do not write a key value.

```yaml
providers:
  omniroute:
    api: http://omniroute-llm:20128/v1
    key_env: OPENAI_API_KEY
    transport: chat_completions
    default_model: local-first
    models:
      local-first: {}
      openrouter/deepseek/deepseek-v4.1-flash-1214: {}
```

`fallback_model` includes `{provider: omniroute, model: local-first}` on every profile. `builder` and `ops` use `omniroute` / `openrouter/deepseek/deepseek-v4.1-flash-1214` as primary (verified fast through OmniRoute) with `xai-oauth/grok-4.7` and `omniroute/local-first` fallbacks; `default` and `verifier` stay on `openai-codex/gpt-6-sol` for cross-family verification.

## hub-mcp

hub-mcp's address is a private value (D-0013), so `mcp_servers.hub-mcp` stays out of git: the owner adds `url: <hub-mcp-url>` with `auth: oauth` to a profile and signs in, interactively, with `hermes mcp login hub-mcp`. An agent does not run that login and does not copy the address or tokens into git.

## Pitfalls

- A verifier worktree path must be one the read-only sandbox binds (`pr-bundles`, `worktrees`, `repos`).
- Shipping `SOUL.md` from an agent skips the human gate. Ship `SOUL.md.proposed` instead.
- HTTP 401 from OmniRoute means the process answered, not that `local-first` is healthy.

## Verification

- `test_vps_hermes_sandbox.sh` exits 0.
- The diff has exactly the profiles in git (`default`, `builder`, `verifier`, `ops`) and no live profile state.
- No private address (`10.x`, `100.x`, a `ts.net` name), no hostname of the owner's DNS zone, and no secret value was added.
