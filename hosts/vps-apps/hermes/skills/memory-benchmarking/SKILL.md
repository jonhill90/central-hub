---
name: memory-benchmarking
description: Evaluate memory providers in isolated probes, then promote.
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

Evaluate strict-FOSS memory providers against the built-in baseline without touching live profiles. A provider is promoted only on measured improvement and an independent verifier PASS.

## When to Use

- A candidate memory provider needs a fair comparison with built-in memory (`MEMORY.md`, `USER.md`, `session_search`).
- `researcher`, `curator`, or `builder` plans a memory experiment or checks whether a benchmark can still show a difference.
- Don't use for: enabling a provider on a live fleet profile, editing `SOUL.md`, or benchmarking on a saturated suite. (The Stage 7 limited Mem0 OSS rollout on `researcher` and `curator` is an owner-directed exception; wider promotion still follows this contract.)

## Experiment setup

1. Have `builder` (the only `rw` workspace profile, via `default` delegation) create the isolated probe distribution or worktree (`worktree-pr.sh create central-hub <branch>`). `researcher` and `curator` stay read-only and read the worktree/bundle binds. Probe configs and memory stores stay inside that probe path, never in live `/opt/data/profiles` or `/opt/data/plugins`.
2. Pin the candidate provider to a 40-character commit SHA and record its license (MIT or Apache-2.0 only). Reject unlicensed, open-core paywalled, or unpinned code.
3. Keep the built-in baseline arm (`memory.provider: ""`) alongside every candidate. Do not modify the fleet's declared baseline `config.yaml` for an experiment.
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
