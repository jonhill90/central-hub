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
- **Permanent repo docs and code (read-only on `architect`, `ops`, `verifier`; read-write on `builder`):**
  - `/opt/data/workspace/repos/central-hub/`
  - `/opt/data/workspace/repos/central-hub-app/`
  - `/opt/data/workspace/repos/agent-notebook/`
- **Unified 4-store knowledge graph (zero LLM tokens):**
  - `python3 -I /opt/data/knowledge/interoperable-context/query.py "<query>" --hops 2 --limit 8`
- **Contain an allowlisted failing Paperclip routine (audited):**
  - `curl -fsS -X POST http://127.0.0.1:8649/routines/<ROUTINE_UUID>/pause -H "Content-Type: application/json" -d '{"callerProfile":"architect","reason":"..."}'`

## 2. Create a Durable, Visible Task (`kanban_create`)

- Call `kanban_create` with:
  - Clear `title` and `body` containing exact acceptance criteria, files to inspect or edit, and verification commands.
  - `assignee`: `builder` (code/config/worktree changes), `ops` (service/visibility diagnostics), `researcher` (external research), or `verifier` (independent audit).
- The task persists in `/opt/data/kanban.db`, appears in Hermes Desktop Kanban, and is dispatched automatically by `gateway-default` even after the originating chat ends (board default retry cap `max_retries=2`).

## 3. Isolated Execution (`builder`) to Cross-Family Review (`verifier`)

- `builder` (`xai-oauth/grok-4.7`) writes scratch/worktree outputs inside `/opt/data/kanban/workspaces/<task_id>` or `/opt/data/workspace/` (`worktree-pr.sh` for SHA-256 Git PR bundles), runs deterministic checks, attaches proof via `kanban_attach`, and calls `kanban_request_review` (`reviewer="verifier"`).
- `gateway-default` automatically dispatches `verifier` (`openai-codex/gpt-6-sol`, distinct model family) with read-only access to `/opt/data/workspace/repos`, `/opt/data/workspace/worktrees`, `/opt/data/workspace/pr-bundles`, and `/opt/data/kanban/attachments` to independently inspect evidence and call `kanban_complete` (`PASS`) or `kanban_request_changes` (`FAIL`).
- Because the VPS holds zero GitHub write tokens (`D-0046` rule 3), GitHub PR publication runs from an authenticated lab/jumpbox session via `handoff-pr-bundle.sh` (`--mode push-pr`). Follow `AGENTS.md` A2 verbatim: "Merge when every check on the head passed and the verifier's receipt for that exact head or diff says `status: done`. Directly squash-merge (`gh pr merge --squash --delete-branch`), never pass `--admin` or enable GitHub `--auto` auto-merge. Keep unfinished PRs as drafts." For A1 owner-gated actions (secrets and credentials, deletes or teardowns in prod, firewall, tailnet or DNS applies, money or new paid accounts, and `tofu apply` or host changes on Jon's Mac), mark the Kanban task `blocked` with exact approval requirements and bundle path.

## 4. Work Visibility

To report what is running, who owns it, what is blocked, and where the evidence lives:

- Call `kanban_list` / `kanban_show` for Hermes engineering tasks.
- Call `curl -fsS http://127.0.0.1:8649/visibility` for Paperclip cross-harness issues, agents, and routines.
