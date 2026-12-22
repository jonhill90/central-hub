---
name: autonomous-engineering-workflow
description: "Authorized end-to-end Central Hub engineering workflow on the VPS apps host: diagnose via loopback bridge and read-only repo/graph, create durable Kanban tasks that survive chat exit, isolate fixes in builder worktrees, auto-dispatch cross-family verifier review, and report work visibility."
---

# Autonomous Engineering Workflow (Hermes on VPS Apps Host)

Follow this authorized, least-privilege workflow whenever asked to investigate, fix, or verify an operational or engineering issue. Do not use ephemeral `delegate_task` for work that must survive the chat ending — create a durable Kanban task instead.

## 1. Diagnose and Gather Evidence (Zero Secrets)

- **Live Paperclip visibility and diagnostics:**
  - `curl -fsS http://127.0.0.1:8649/visibility`
  - `curl -fsS http://127.0.0.1:8649/routines`
  - `curl -fsS http://127.0.0.1:8649/agents`
  - `curl -fsS http://127.0.0.1:8649/issues/<ISSUE_UUID>/runs`
- **Permanent repo docs and code (read-only under `/opt/hermes-ro/` on `architect`, `ops`, `verifier`; read-write under `/opt/data/workspace/` on `builder`):**
  - `/opt/hermes-ro/repos/central-hub/`
  - `/opt/hermes-ro/repos/central-hub-app/`
  - `/opt/hermes-ro/agent-notebook/`
- **Unified 4-store knowledge graph (zero LLM tokens):**
  - `python3 -I /opt/hermes-ro/interoperable-context/query.py "<query>" --hops 2 --limit 8`
- **Contain an allowlisted failing Paperclip routine (audited):**
  - `curl -fsS -X POST http://127.0.0.1:8649/routines/<ROUTINE_UUID>/pause -H "Content-Type: application/json" -d '{"callerProfile":"architect","reason":"..."}'`

## 2. Create a Durable, Visible Task (`kanban_create`)

- Call `kanban_create` with:
  - Clear `title` and `body` containing exact acceptance criteria, files to inspect or edit, and verification commands.
  - `assignee`: `builder` (code/config/worktree changes), `ops` (service/visibility diagnostics), `researcher` (external research), or `verifier` (independent audit).
- The task persists in `/opt/data/kanban.db`, appears in Hermes Desktop Kanban, and is dispatched automatically by `gateway-default` even after the originating chat ends (board default retry cap `max_retries=2`).

## 3. Isolated Execution (`builder`) to Cross-Family Review (`verifier`)

- `builder` (`omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214`) writes scratch/worktree outputs inside `/opt/data/kanban/workspaces/<task_id>` or `/opt/data/workspace/` (`worktree-pr.sh` for SHA-256 Git PR bundles), runs deterministic checks, attaches proof via `kanban_attach`, and calls `kanban_request_review` (`reviewer="verifier"`).
- `gateway-default` automatically dispatches `verifier` (`claude-subscription-directsdk-experimental/sonnet` primary, `openai-codex/gpt-6-sol` and `xai-oauth/grok-4.7` fallbacks per `verifier/config.yaml`, distinct model family from `builder`) with read-only access to `/opt/hermes-ro/repos`, `/opt/hermes-ro/worktrees`, `/opt/hermes-ro/pr-bundles`, and `/opt/hermes-ro/kanban-attachments` to independently inspect evidence and call `kanban_complete` (`PASS`) or `kanban_request_changes` (`FAIL`). Mac/host PR verification runs read-only `codex exec -s read-only -m gpt-6.3-astra` or Claude (`sonnet`/`opus`).
- Because the VPS holds zero GitHub write tokens (`D-0046` rule 3), GitHub PR publication runs from an authenticated lab/jumpbox session via `handoff-pr-bundle.sh` (`--mode push-pr`). Follow `AGENTS.md` A2 verbatim: "Merge when every check on the head passed and the verifier's receipt for that exact head or diff says `status: done`. Directly squash-merge (`gh pr merge --squash --delete-branch`), never pass `--admin` or enable GitHub `--auto` auto-merge. Keep unfinished PRs as drafts." For A1 owner-gated actions (secrets and credentials, deletes or teardowns in prod, firewall, tailnet or DNS applies, money or new paid accounts, and `tofu apply` or host changes on Jon's Mac), mark the Kanban task `blocked` with exact approval requirements and bundle path.

## 4. Work Visibility

To report what is running, who owns it, what is blocked, and where the evidence lives:

- Call `kanban_list` / `kanban_show` for Hermes engineering tasks.
- Call `curl -fsS http://127.0.0.1:8649/visibility` for Paperclip cross-harness issues, agents, and routines.

### Enforced Workflow & Model-Seat Contract

| Seat / Rule | Enforced Setting | Guardrail / Constraint |
| --- | --- | --- |
| Orchestrator (`default`, `architect`) | Gemini Neon / Pro (`google-ai-ultra/gemini-4-neon`) | Never route Orchestrator primary to Claude; `gemini-4-carbon` and silent local GPU fallback (`#1288`) are forbidden |
| Bulk Builders / Research / Docs (`builder`, `researcher`, `curator`, `ops`) | DeepSeek V4.1 Flash (`omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214`) | `kanban.max_in_progress: 2` cap prevents container OOM |
| Verifier (`verifier`) | Deployed in-Hermes `verifier` profile (`claude-subscription-directsdk-experimental/sonnet` primary, `openai-codex/gpt-6-sol` and `xai-oauth/grok-4.7` fallbacks in `verifier/config.yaml`); Mac/host PR verification uses `codex exec -s read-only -m gpt-6.3-astra` or Claude (`sonnet`/`opus`) read-only | Must use a distinct model family from builder with read-only workspace binds |

1. **Model seats:** Keep Orchestrator on Gemini Neon / Pro (never Claude), bulk builders/research/docs on DeepSeek V4.1 Flash with `kanban.max_in_progress: 2`, deployed in-Hermes `verifier` on `sonnet` primary (`gpt-6-sol`/`grok-4.7` fallbacks per `verifier/config.yaml`), and Mac/host PR verification on read-only Codex (`codex exec -s read-only -m gpt-6.3-astra`) or Claude (`sonnet`/`opus`); `gemini-4-carbon` and silent local GPU fallback (`#1288`) are forbidden.
1. **Zero red tape / approval paralysis:** Execute pre-approved scope without pausing for redundant confirmations; directly squash-merge CI-green, cross-family-verified PRs (`gh pr merge --squash --delete-branch`, never `--auto` or `--admin`).
1. **Live pre-flight first:** Verify live targets directly (`gcloud`, `c1-read`, `vps-apply`, `gh`) before planning; never trust stale chat summaries.
1. **Zero synthetic-only "done":** Require `[measured live]` runtime proof receipts for every completion claim.
