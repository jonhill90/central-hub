---
name: paperclip-bridge
description: Zero-secret localhost Paperclip bridge (http://127.0.0.1:8649) for listing issues, reading issue details/comments, posting allowlisted dispositions (done, blocked, in_review), and delegating specialist child issues without ever needing PAPERCLIP_API_KEY inside bubblewrap.
---

# Paperclip Localhost Bridge (`http://127.0.0.1:8649`)

`PAPERCLIP_API_KEY` is intentionally absent inside Hermes `bubblewrap` sandboxes and `/opt/data` stays masked (`HERMES_HOME_ENTRIES=0`). Never ask for `PAPERCLIP_API_KEY` or try to read `/opt/data` tokens. Instead, call the allowlisted loopback bridge at `http://127.0.0.1:8649`, which holds `0600` credentials outside the sandbox.

## Endpoints

1. **Health check:**

   ```bash
   curl -fsS http://127.0.0.1:8649/health
   ```

2. **List open/blocked issues (sanitized fields):**

   ```bash
   curl -fsS "http://127.0.0.1:8649/issues?status=blocked,in_progress,todo&limit=25"
   ```

   Allowed `status` values: `backlog`, `todo`, `in_progress`, `in_review`, `blocked`, `done`, `cancelled`. `limit`: `1..100`.

3. **Inspect a single issue and recent comments (UUID required):**

   ```bash
   curl -fsS "http://127.0.0.1:8649/issues/<ISSUE_UUID>"
   ```

4. **Post an audit comment and transition issue disposition (`done`, `blocked`, or `in_review`):**

   ```bash
   curl -fsS -X POST "http://127.0.0.1:8649/issues/<ISSUE_UUID>/disposition" \
     -H "Content-Type: application/json" \
     -d '{"status":"done","comment":"Watchdog sweep summary [measured live].","runId":"<RUN_UUID>"}'
   ```

   - `status` MUST be one of `done`, `blocked`, or `in_review`.
   - `comment` is optional (bounded to 8000 characters).
   - `runId` (or `X-Paperclip-Run-Id` header) is **required** and must match the issue's active checked-out run UUID (never exposed on `GET /issues*`).
   - Always call `/issues/<ISSUE_UUID>/disposition` on your assigned issue before finishing so Paperclip records a durable state change and does not trigger `issue_disposition_repair`.

5. **Delegate a child issue to an allowlisted specialist (`POST /delegate`):**

   ```bash
   curl -fsS -X POST "http://127.0.0.1:8649/delegate" \
     -H "Content-Type: application/json" \
     -d '{"parentId":"<PARENT_UUID>","projectId":"<PROJECT_UUID>","assigneeAgentId":"<AGENT_UUID>","title":"...","description":"..."}'
   ```

6. **Inspect company agents, routines, issue runs, and live work visibility (read-only, secrets stripped):**

   ```bash
   curl -fsS http://127.0.0.1:8649/agents
   curl -fsS http://127.0.0.1:8649/routines
   curl -fsS "http://127.0.0.1:8649/issues/<ISSUE_UUID>/runs"
   curl -fsS http://127.0.0.1:8649/visibility
   ```

   - `/agents` never returns `adapterConfig`, `apiKey`, URLs, or free-form error strings (`hasErrorReason` boolean only).
   - `/issues/<ISSUE_UUID>/runs` filters strictly to matching `contextSnapshot.issueId`, omits raw `contextSnapshot` and free-form `error` strings (`errorCode` + `hasError` only).
   - `/visibility` returns a single JSON summary of `agents_by_status`, `open_issues_by_status` (counted across all returned open issues with `issues_total`/`issues_returned`/`issues_truncated` and `covered_statuses`), `in_progress_issues`, `blocked_issues`, `todo_issues`, `routines`, and `agents`.

7. **Audited routine pause/resume (only for routines explicitly allowlisted in bridge config):**

   ```bash
   curl -fsS -X POST "http://127.0.0.1:8649/routines/<ROUTINE_UUID>/pause" \
     -H "Content-Type: application/json" \
     -d '{"callerProfile":"architect","reason":"Pausing failing watchdog routine during incident remediation."}'
   ```

   - Requires `callerProfile`, `reason`, an explicit per-assignee token entry in `agent_token_files`, and a configured `0600` regular-file `audit_log_path` (fails closed otherwise).
   - Serializes per routine, records durable `intent` before mutation and `outcome` before returning `200` on the same file descriptor (failing with `500` if outcome logging fails), pauses only currently enabled schedule triggers, and resumes only bridge-paused schedule triggers (recovered from the audit log across restarts) or explicitly requested `triggerIds`.
   - Unlisted routine UUIDs fail closed with HTTP `403`.

## Hard Boundaries

- Never call `http://paperclip-api:3100/api/issues*` directly with missing credentials (it returns `401`/`404`). Use `http://127.0.0.1:8649`.
- Never probe `/opt/data` or request secret injection into the `hermes_gateway` environment.
- Use plain `curl -fsS` directly — never pipe into `python3 -c`, `node -e`, or `bash -c` (inline `-c`/`-e` execution flags trigger Hermes's interactive approval gate, which cannot be answered on headless `api_server` runs).
