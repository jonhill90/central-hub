---
name: ops-sre-diagnostics
description: Read-only health checks for Central Hub services.
version: 1.0.0
author: central-hub
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [sre, health, read-only]
    related_skills: [hermes-self-engineering]
---

# Ops SRE diagnostics

Read-only health checks for the Central Hub VPS apps. This skill does not restart services, change config, or print secrets.

## When to Use

- The owner or `default` asks `ops` whether Hermes, OmniRoute, or the sandbox is healthy.
- The paused cron job `ops-sre-health` is resumed by a person and fires.
- Don't use for: deploys, profile edits, or reading credentials.

## Health routine

The distribution ships `cron/jobs.json` job `ops-sre-health` (`0 */6 * * *`, `deliver: local`, this skill). Profile install merges it paused. Leave it paused unless a person resumes it.

For each check below, record pass, fail, or blocked, the command, and the status text. Stop that check when it would need a secret.

1. Profile set. Expect `default`, `architect`, `builder`, `verifier`, `ops`, `researcher`, and `curator` only. Done when the count is 7.
2. Memory. The declared baseline `memory.provider` is empty on `builder` and `verifier`; `default`, `architect`, `ops`, `researcher` and `curator` select `mem0` (OSS mode only; `mem0.json` and `MEM0_TELEMETRY=false`; not yet proven at runtime on the shared `hermes-qdrant` server). A wider promotion waits for a non-ceiling A/B and verifier PASS under the Memory Experiment and Promotion Contract. Done when baseline is `""` on `builder` and `verifier` and `mem0` on the other five.
3. Sandbox. Expect `hermes sandbox proof: pass (7/7 profiles: terminal.backend bubblewrap, home_default_deny all)` and `terminal.backend` `bubblewrap` with `home_default_deny: all`. Done when the proof line says pass.
4. Guard. The pre-tool hook is `/opt/data/hooks/central_hub_guard.sh` with `fail_closed: true`. Done when the config key matches.
5. Notebook. `/opt/data/knowledge/agent-notebook` is mounted read-only. Done when a write fails and a list of the notebook root succeeds.
6. OmniRoute. A GET of `http://omniroute-llm:20128/v1/models` with no key is not proof that a route is healthy. Done when the HTTP status is recorded and no key was printed. Treat 401 as blocked, not healthy. `local-first` is a manual catalog entry, not an automatic chat fallback.
7. hub-mcp. The server entry is the owner's `mcp_servers.hub-mcp` (its address is private; do not print it). A missing token is blocked, fixed only by the owner running `hermes mcp login hub-mcp`. Do not run that login.

## Pitfalls

- Naming a private address or a tailnet name in the report breaks the public-hygiene rule. Use service names.
- Working around a read-only failure hides a real sandbox bug. Report the error text instead.
- Resuming `ops-sre-health` is a person's action. The job stays paused in git.

## Verification

- The reply is a table of checks with pass, fail, or blocked.
- No secret value, `.env` line, or token appears in the reply.
- No file outside the scratch directory was written.
