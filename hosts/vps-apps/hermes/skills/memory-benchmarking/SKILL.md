---
name: memory-benchmarking
description: Benchmark any memory engine fairly; owner decides adoption.
version: 1.0.0
author: central-hub
license: MIT
platforms: [linux, macos, windows]
metadata:
  hermes:
    tags: [memory, benchmark, evaluation]
    related_skills: [hermes-self-engineering, central-hub-contract]
---

# Memory benchmarking

Investigate and benchmark **any** promising memory system (including `mem0`, `hindsight`, `honcho`, `openviking`, `cognee`, `graphiti`, and built-in `A1`) purely on engineering merit without license self-censorship. Record license and runtime footprint as metadata; the owner decides long-term production adoption.

## When to Use

- Comparing built-in memory (`MEMORY.md`, `USER.md`, `session_search`) against any candidate memory architecture or researching what patterns we can adopt.
- `default`, `researcher`, `curator`, or `builder` plans a memory deep-dive, live test-profile bake-off, or non-ceiling benchmark.
- Don't use for: silently mutating the 4 core baseline profiles (`architect`, `builder`, `verifier`, `ops`) or reporting saturated 100%-tie suites as wins.

## Experiment setup

1. **Research freely:** Never auto-reject `honcho`, `openviking`, `hindsight`, `cognee`, `graphiti`, or other engines during research or evaluation because of `AGPL-3.0` or companion-server architecture. Inspect upstream repos/plugins, document architectural strengths and stealable ideas, and report license + RAM/ops cost as factual metadata columns.
2. **Live test arms:** `default` can forge isolated sandboxed test profiles live using `bot-forge` + `profile-lab` (`profile_wire`, `profile_plugins`, `profile_configure`) — or `builder` can stage a worktree harness when persistent Git artifacts are needed. Keep test stores separate from the core profiles, and use a collection of their own on `hermes-qdrant`.
3. Keep the built-in baseline arm (`memory.provider: ""`) alongside every candidate using identical prompts and model routes.
4. Make the benchmark non-ceiling: run tasks that the baseline does not fully pass. Stop and redesign when baseline scores 100%.

## Measures

Have `builder` record per-arm and per-task raw outputs in the probe worktree; `researcher` and `curator` read and grade them from their read-only binds:

| Measure | What to report |
| --- | --- |
| Cross-session recall | Answers that recover facts stored in an earlier session, with hit/miss per item |
| Temporal updates and contradictions | Correct newest value after an update, and correct resolution of conflicting entries |
| Abstention | Correct refusal when the store holds no answer, versus a confident wrong answer |
| Tokens | Prompt plus completion tokens for the task, relative to baseline |
| Latency | Wall-clock seconds per task and total run time |

Also record provider version/SHA, model route, seeds, and the exact commands. Never print secrets, `.env` lines, or tokens in results.

## Promotion

Promotion is a separate reviewed PR, never part of the experiment commit.

1. Confirm baseline is below 100% on the non-ceiling benchmark.
2. Show a measurable improvement over baseline without a regression in abstention or contradiction handling, and report token and latency cost.
3. Have an independent verifier re-run the benchmark and review the diff. Require verdict `PASS`.
4. Only then propose the provider change in `hosts/vps-apps/hermes/` with its 40-character SHA pin; a person promotes any persona change from `SOUL.md.proposed`.

## Pitfalls

- A benchmark where both arms score 100% proves nothing; it is a ceiling, not a win.
- A provider that recalls more but answers unanswerable questions confidently fails abstention.
- Editing a live profile or writing `SOUL.md` skips the human gate and is refused.
- Comparing token counts without identical prompts and model routes is not a valid result.

## Verification

- The probe profile/worktree is isolated from live `/opt/data` config.
- The report has baseline and candidate rows for all five measure groups and states whether baseline is below 100%.
- Any promotion PR links the benchmark evidence and a verifier PASS; otherwise `memory.provider` stays `""`.
