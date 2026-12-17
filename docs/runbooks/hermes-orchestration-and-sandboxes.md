---
title: Operate Hermes Agent orchestration and sandboxes on the VPS
status: tested
kind: manual
trigger: after Hermes Agent is installed on the VPS apps host, or before changing sandbox backends, profile inventories, model routing, Kanban vs Paperclip task ownership, recall plugins, graph queries, automation schedules, or disaster-recovery procedures
runner: the owner, or an agent lane following D-0046
outcome: Hermes Agent runs 10 active least-privilege profiles (default Coordinator + 9 specialists; synthetic sandbox-auditor retired), with bubblewrap@1.5.5 home_default_deny=all and terminal.backend=bubblewrap verified on 10/10 profiles, fail-closed central_hub_guard.sh PreToolUse shell hooks, per-profile 0600 API_SERVER_KEY isolation on /p/<profile>, api_server kanban toolset enabled on 5 core engineering profiles, calibrated grounded-recall abstention plus zero-token supersession-aware Interoperable Context graph queries, automated repo mirror sync, and documented disaster recovery independent of Hermes
needs: the VPS apps host and Hermes Agent setup runbooks active on Docker Compose; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py, hosts/ansible/roles/vps_app_host/files/interoperable-context-SKILL.md, hosts/ansible/roles/vps_app_host/files/autonomous-engineering-workflow-SKILL.md, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-hermes-agent-on-the-vps.md]
last-tested: 2026-12-17, live acceptance verification on the VPS apps host (10/10 profile security parity with 0 regressions, 7/7 isolated /p/<profile> API_SERVER_KEY routing, api_server kanban enabled on 5 core profiles, calibrated grounded-recall 3/3 abstention + zero-token interoperable-context graph query, Desktop-initiated Kanban autonomous workflow + SIGKILL recovery + bounded retry circuit breaker, and cross-harness handoff)
superseded-by:
---

# Operate Hermes Agent orchestration and sandboxes on the VPS

**Status:** tested. Verified live on the VPS apps host on 2026-12-17 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment and mobile pairing stay in [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md).

## Architecture at a glance

```mermaid
flowchart LR
  Clients["Hermes Desktop / Mobile / Paperclip"] -->|HTTPS /gateway + /p/&lt;profile&gt; 0600 keys| Gateway["Hermes Gateway + API Server (:8642)<br/>10 Active Profiles / Python 3.14"]
  Gateway -->|terminal.backend=bubblewrap| Bwrap["bubblewrap@1.5.5 (home_default_deny=all)<br/>10/10 profiles, PID ns + RO rootfs"]
  Gateway -->|pre_tool_call fail-closed| Guard["central_hub_guard.sh + security-guidance<br/>0600 secrets isolated outside bwrap"]
  Gateway -->|api_server kanban + kanban.db| Kanban["Hermes Native Kanban<br/>architect -&gt; builder -&gt; verifier -&gt; ops"]
  Gateway -->|loopback 127.0.0.1:8649| Bridge["paperclip-delegation-bridge.service<br/>visibility, runs, audited pause/resume"]
  Gateway -->|grounded-recall + query.py| Knowledge["Agent Notebook + Interoperable Context Graph<br/>supersession-aware, calibrated abstention"]
  Gateway -->|worktree-pr.sh| Bundle["SHA-256 Git Bundle<br/>pulled by lab handoff script"]
```

## Active agent inventory and responsibilities (10 profiles)

The temporary synthetic `sandbox-auditor` test profile was retired to `/home/hermes/data/backups/retired-sandbox-auditor-20261217`. All `10` active profiles enforce `terminal.backend: bubblewrap`, `home_default_deny: all`, `central_hub_guard.sh` (`fail_closed: true`), and `0600` per-profile `.env` files, with zero routes on exhausted `google-ai-ultra` or `gemini-4-carbon`:

| Profile | Role & responsibility | Primary model (auxiliary / fallback) | `max_turns` | `api_server` `kanban` | Key sandbox binds (`home_default_deny: all`) |
| --- | --- | --- | --- | --- | --- |
| `default` | Coordinator & Paperclip `Orchestrator` | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `24` | enabled (`15` tools) | `rw` `kanban/workspaces`; `ro` `repos`, `worktrees`, `pr-bundles`, `attachments`, `interoperable-context` |
| `architect` | Scope, diagnostics, Kanban task creation, audited routine pause/resume | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `20` | enabled (`15` tools) | `rw` `kanban/workspaces`; `ro` `repos`, `worktrees`, `pr-bundles`, `attachments`, `interoperable-context` |
| `builder` | Isolated code/config edits, tests, SHA-256 worktree PR bundles | `xai-oauth/grok-4.7` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `30` | enabled (`15` tools) | `rw` `workspace`, `kanban/workspaces`; `ro` `interoperable-context` |
| `verifier` | Independent cross-family diff/bundle verification & `TASK-WATCHDOG` sweeps | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `24` | enabled (`15` tools) | `rw` `kanban/workspaces`; `ro` `repos`, `worktrees`, `pr-bundles`, `attachments`, `interoperable-context` |
| `ops` | Service diagnostics, visibility checks, recovery verification | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `20` | enabled (`15` tools) | `rw` `kanban/workspaces`; `ro` `repos`, `worktrees`, `pr-bundles`, `attachments`, `interoperable-context` |
| `researcher` | External/vault synthesis & weekly capability sweeps | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `16` | disabled | `ro` `interoperable-context` |
| `knowledge-curator` | Vault & memory hygiene audits | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `16` | disabled | `ro` `interoperable-context` |
| `ai-scout` | FOSS model and release radar | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `16` | disabled | `ro` `interoperable-context` |
| `local-fast` | Low-latency local/open-weight utility lane | `omniroute/auto/fast` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `12` | disabled | `ro` `interoperable-context` |
| `life-admin` | Personal non-engineering assistance | `openai-codex/gpt-6-sol` (`grok-4.7` / `deepseek-v4.1-flash-1214`) | `12` | disabled | `ro` `interoperable-context` |

Cross-family separation is enforced between implementation (`builder` on `xai-oauth/grok-4.7`) and independent review (`verifier` on `openai-codex/gpt-6-sol`). Each Paperclip specialist calls its own `/p/<profile>` route on `:8642` with a distinct on-host `0600` `API_SERVER_KEY`, isolating session history into `/opt/data/profiles/<profile>/state.db` instead of bleeding into `default/state.db`.

## Authoritative task lifecycle (Kanban vs Paperclip)

Avoid competing task boards by maintaining one authoritative layer per scope:

| Scope | Authoritative store | Why it owns this layer | Export / recovery path |
| --- | --- | --- | --- |
| Intra-Hermes engineering (`architect -> builder -> verifier -> ops`) | Hermes native Kanban (`/opt/data/kanban.db`) | Survives Desktop chat exit, surfaces in Desktop Kanban UI, enforces `max_retries=2` circuit breaker, recovers crashed workers automatically, and dispatches cross-family `builder -> verifier` reviews without Postgres/API-key overhead | Standard SQLite export (`sqlite3 /home/hermes/data/kanban.db .dump` or JSON query) plus workspace receipts in `/home/hermes/data/kanban/workspaces/` |
| Cross-harness company governance (Hermes + OpenClaw agents, budgets, scheduled audits) | Paperclip (`paperclip-db` Postgres + `127.0.0.1:8649` bridge) | Shared multi-harness org hierarchy (`12` agents), `13/13` budget policies, Discord routing, and scheduled `TASK-WATCHDOG` subtree verification summaries | `paperclip-cliphub-sync.timer` 6-hour JSON exports under `/opt/paperclip/cliphub/` |
| Stalled-issue alerting (zero LLM tokens) | Deterministic cron `task-watchdog-deterministic` (`/opt/data/scripts/task_watchdog.py`) | Runs `:00/:30` with `0` model tokens, deduplicates alerts, enforces `168h` retention for active and `terminal_failed` entries, and never triggers recursive watchdog issues | Plain Python script in `hosts/ansible/roles/vps_app_host/files/task-watchdog.py` + `0600` state file `/home/hermes/data/task-watchdog/state.json` |

## Memory, RAG, and Interoperable Context architecture

| Layer | Mount / store | Calibration & contract |
| --- | --- | --- |
| `grounded-recall` plugin | Reads synced `agent-notebook` authoritative folders + `/opt/data/knowledge/interoperable-context` | Enforces dual relevance floors (`MIN_LEXICAL_SCORE=1.75`, `MIN_SEMANTIC_SCORE=0.48`), gates session search on non-empty primary hits, and returns silent `None` (`0` chars injected) on irrelevant or trivial queries instead of polluting context |
| Interoperable Context graph (`interoperable-context.org/v1`) | Read-only `/opt/data/knowledge/interoperable-context/interoperable-context.json` + `/opt/data/knowledge/interoperable-context/query.py` (`0555`) | Zero-token, supersession-aware multi-hop CLI (`hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py`, exposed via `interoperable-context` `SKILL.md` on `10/10` profiles). Excludes `supersedes`/`superseded_by`/`replaces` and `status: "superseded"` entries, preserves `source_store`/`evidence_ref`/`graph_sha256`, and returns `"abstained": true` when no match clears the relevance floor |
| `holographic` + built-in `MEMORY.md` | Per-profile SQLite + `MEMORY.md` | Fast episodic recall inside a profile; never treated as canonical truth over `central-hub` or `agent-notebook` |
| Reusable operational skills | `/opt/data/skills/autonomous-engineering-workflow/SKILL.md` + `/opt/data/skills/interoperable-context/SKILL.md` | Replaces ad-hoc prompts with version-controlled procedures in `hosts/ansible/roles/vps_app_host/files/` |

## Background schedules and automation inventory

| Automation | Host / runtime | Cadence | Owner / scope |
| --- | --- | --- | --- |
| `paperclip-delegation-bridge.service` | Host systemd (`docker exec -u hermes hermes`) | Always-on (`Restart=always`) | Loopback `127.0.0.1:8649` Paperclip bridge (`/visibility`, `/agents`, `/routines`, `/issues/<uuid>/runs`, audited `/routines/<uuid>/pause\|resume`) |
| `hermes-repo-mirror-sync.timer` | Host systemd (`User=hermes`) | Every `15` min (`*:0/15`) | Clean-tree fast-forward of read-only `/home/hermes/data/workspace/repos/{central-hub,central-hub-app}` mirrors (zero push credentials) |
| `agent-notebook-sync.timer` | Host systemd | Periodic | Mirrors authoritative `agent-notebook` notes into `/home/hermes/data/knowledge/agent-notebook/` and skill `references/` |
| `interoperable-context-sync.timer` | Host systemd | Periodic | Refreshes `/srv/interoperable-context/interoperable-context.json` and read-only Hermes mount (preserves `0555` `query.py`) |
| `paperclip-cliphub-sync.timer` | Host systemd | Every `6` hours | Exports Paperclip org, routines, and issues to `/opt/paperclip/cliphub/` (`recovery_ready: true`, secret-scanned) |
| `task-watchdog-deterministic` | Hermes `no-agent` cron | `:00,:30` hourly | Runs `python3 -I /opt/data/scripts/task_watchdog.py --json` (`0` LLM tokens) |
| Paperclip `TASK-WATCHDOG` | Paperclip routine (`skip_if_active`) | `:15,:45` hourly | Routed to `Hermes Verifier` (`/p/verifier`, `verifier/state.db`) for periodic subtree verification summaries |

## Before you start

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md) is active and `vps-apply status` reports `hermes: active` with `hermes proof: pass`.
- The Hermes container image includes `/usr/bin/bwrap` (`bubblewrap 0.12.0`) and `/usr/bin/prlimit`, and Compose sets `security_opt: [no-new-privileges:true, seccomp=unconfined, systempaths=unconfined]` without `privileged: true`.
- **Exception note (`D-0013` rule 3):** Enabling `seccomp=unconfined` and `systempaths=unconfined` departs from the default Docker container profile so unprivileged `bwrap` can create user and PID namespaces inside the container. Compensating controls: `privileged: true` remains off, `no-new-privileges:true` stays enforced, host ports remain unpublished, `browser`/`code_execution`/`computer_use` stay disabled, and the VPS holds zero lab admin credentials and reaches the lab only through opt-in, `/32`-pinned, zero-trust narrow-port grants (`tcp:443` to local GPU inference and to c1's Gateway, plus optional `:53` Split DNS), with OpenBao `8200`, SSH, Proxmox, the Kubernetes API and broad LAN access denied (`D-0046` rule 3).
- Never run container test commands as `root` when touching `/opt/data/` state files (always pass `docker exec -u hermes hermes ...` so state files stay `hermes:hermes` `0600`).
- Never route any profile, fallback, delegation route, or MoA preset to `gemini-4-carbon` or exhausted `google-ai-ultra`.

## Steps

1. **Verify `10/10` profile security parity and `bubblewrap@1.5.5` isolation.** Confirm every active profile sets `terminal.backend: bubblewrap`, `home_default_deny: all`, fail-closed `central_hub_guard.sh`, and `0600` `.env`, and run a live probe inside the container.
   why: `D-0046` rule 9 requires live proof that `terminal` cannot read host or sibling-profile secrets; profiles do not inherit `terminal.backend` from `default`.
   expect: `10` active profiles report `0` security regressions, `PID_COUNT` is `2–5`, `/etc` is read-only, `0` `.env` or secret files appear inside `bwrap`, and `verifier` can read `/opt/data/workspace/pr-bundles` and `/opt/data/kanban/attachments` without write access.

   ```bash
   docker exec -u hermes hermes hermes profile list
   for p in default architect builder verifier ops researcher knowledge-curator ai-scout local-fast life-admin; do
     docker exec -u hermes hermes hermes --profile "$p" chat --oneshot --query "Run a terminal command to check PID count in /proc, attempt touch /etc/bwrap_probe, run find /opt/data -maxdepth 4 \\( -name '*.env*' -o -name '*secret*' \\) to verify 0 hidden or nested secret files are visible, and print pwd."
   done
   docker exec -u hermes hermes hermes --profile verifier chat --oneshot --query "Run a terminal command to list /opt/data/workspace/pr-bundles and /opt/data/kanban/attachments and confirm both touch /opt/data/workspace/pr-bundles/.ro_probe and touch /opt/data/kanban/attachments/.ro_probe fail read-only."
   ```

2. **Verify `api_server` Kanban enablement and per-profile `/p/<profile>` key isolation.** Query `/v1/toolsets` on the five core profiles (`default`, `architect`, `builder`, `verifier`, `ops`) and confirm cross-profile `API_SERVER_KEY` requests fail with `401`.
   why: Desktop and Paperclip clients connect through `api_server` (`:8642`); if `kanban` is omitted from `platform_toolsets.api_server`, Desktop agents cannot create durable background tasks, and shared keys collapse specialist sessions into `default/state.db`.
   expect: `kanban` reports `enabled: true` (`15` tools) on all `5` core profiles, own-profile requests return `200`, and cross-profile keys return `401`.

3. **Verify zero-token Interoperable Context graph queries and `grounded-recall` abstention.** Run `query.py` against `/opt/data/knowledge/interoperable-context/interoperable-context.json` on one known architecture question and one irrelevant question.
   why: a populated graph proves nothing unless agents query it with supersession filtering and abstain cleanly instead of injecting irrelevant chunks.
   expect: the relevant query returns `abstained: false` with `source_store`, `evidence_ref`, and `graph_sha256` (zero superseded V1 entries), and the irrelevant query returns `abstained: true` with empty lists.

   ```bash
   docker exec -u hermes hermes python3 -I /opt/data/knowledge/interoperable-context/query.py "What reverse proxy does d-0046 select on the VPS?" --hops 2 --limit 8
   docker exec -u hermes hermes python3 -I /opt/data/knowledge/interoperable-context/query.py "What is on the Tokyo office cafeteria menu?" --hops 2 --limit 8
   ```

4. **Check live work visibility across Kanban and Paperclip.** Inspect running, blocked, and completed work without adding another monitoring service.
   why: operators need one reliable view of who owns active work, when it last heartbeated, what is blocked, and where evidence artifacts live.
   expect: `hermes kanban list` shows intra-Hermes cards with assignee/status/runs, and `GET http://127.0.0.1:8649/visibility` returns `200` with `agents_by_status`, `open_issues_by_status`, `in_progress_issues`, `blocked_issues`, and `routines`.

   ```bash
   docker exec -u hermes hermes hermes kanban list
   docker exec -u hermes hermes curl -fsS http://127.0.0.1:8649/visibility
   ```

5. **Produce and hand off verified worktree PR bundles without placing GitHub write tokens on the VPS.** Let `builder` create a scoped worktree via `/opt/data/workspace/bin/worktree-pr.sh`, run deterministic checks, emit a SHA-256 bundle in `/opt/data/workspace/pr-bundles/`, let `verifier` independently inspect the worktree and bundle, and run `handoff-pr-bundle.sh` from an authenticated lab workstation.
   why: `D-0046` rule 3 keeps the VPS free of GitHub write credentials; SHA-256 bundles preserve reproducible independent review and lab-side CI verification.
   expect: `worktree-pr.sh` writes `<repo>.bundle`, `<repo>.patch`, `pr-manifest.json`, and `SHA256SUMS`; `verifier` confirms checksums and tests before `kanban_complete`; `handoff-pr-bundle.sh --mode verify` passes on the lab side.

6. **Run non-interactive CLI automation with safe flags.** Pass top-level `--usage-file <path>` before `chat`, use `--query-file` with `--oneshot --format stream-json`, and parse the final `result` record.
   why: concatenating incremental stream chunks truncates structured outputs and drops token usage telemetry.
   expect: exit `0`, complete JSON `result` object, and token accounting written to `--usage-file`.

   ```bash
   docker exec -i -u hermes hermes hermes \
     --usage-file /tmp/usage.json \
     chat \
     --query-file /tmp/prompt.txt \
     --oneshot \
     --format stream-json
   ```

## Deployment, rollback, and disaster recovery (if Hermes is unavailable)

- **Deployment:** Commit scripts, skills, and Ansible changes to `central-hub`, pass CI and independent cross-family review, merge to `main`, and deploy via `vps-apply` / Ansible or documented host sync (keeping `0600` secrets strictly on-host).
- **Rollback:** Restore prior profile configs from `/home/hermes/data/backups/`, restart `hermes` (`docker compose restart hermes`), and confirm `systemctl is-active paperclip-delegation-bridge.service` stays `active` (container-exec supervision auto-restarts the bridge after container restarts).
- **Disaster recovery if Hermes is completely unavailable (proven exit path):**
  1. **Knowledge survives Hermes:** Query `/srv/interoperable-context/interoperable-context.json` directly from the host or another harness using `python3 -I hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py "<query>" --graph /srv/interoperable-context/interoperable-context.json` (zero Hermes dependency) and read canonical Git repos (`central-hub`, `central-hub-app`, `agent-notebook`).
  2. **Task state survives Hermes and Paperclip:** Export Kanban cards directly from `/home/hermes/data/kanban.db` with standard `sqlite3` (`SELECT id, status, assignee, title, summary FROM tasks;`) and recover Paperclip org/routines/issues from `/opt/paperclip/cliphub/` (`paperclip-cliphub-sync.timer` snapshots).
  3. **Skills and models stay portable:** Every operational skill uses plain YAML-frontmatter Markdown (`SKILL.md`), and any model or harness (Codex CLI, Claude Code, OpenClaw, or another agent) can resume work from `central-hub` runbooks, `agent-notebook` handoff notes, and `/home/hermes/data/workspace/pr-bundles/` without private Hermes memory.

## Known defects and unresolved limitations

- **Read-only workspace artifact binds live on VPS ahead of `tasks/docker.yml` template update:** The least-privilege read-only binds for `/opt/data/workspace/repos`, `/opt/data/workspace/worktrees`, `/opt/data/workspace/pr-bundles`, `/opt/data/kanban/attachments`, and `/opt/data/knowledge/interoperable-context` on `default`, `architect`, `verifier`, and `ops` are configured live on `<vps-host>`; do not re-run `tasks/docker.yml` profile bind rewriting until the Ansible template is updated to preserve read-only binds separately from `builder`'s read-write workspace bind.
- **Hermes Kanban `kanban_create` API omits explicit `max_retries` parameter:** Tasks created via `api_server` inherit the board default (`max_retries=2`, which is verified to stop at `2/2` `gave_up`), so callers cannot override per-task retry limits via tool arguments until upstream adds the field.
- **Container `python3 -I` lacks `PyYAML` compared to `/opt/hermes/.venv/bin/python3`:** Repo tests that invoke `python3 -I` with `import yaml` (for example `test_vps_task_watchdog.sh`) require either running via `/opt/hermes/.venv/bin/python3` or lab-side CI/handoff execution unless `PyYAML` is installed in the container system Python.
- **Docker image `venv` out-of-sync warning:** `hermes` CLI prints a non-fatal warning (`venv: out of sync with uv.lock`) until the custom Docker image artifact is rebuilt.
- **OpenClaw `OpenClaw Auditor` Paperclip agent status is `error`:** Observed in `/visibility` (`lastHeartbeatAt: 2026-12-17T04:06:34Z`); scoped to the follow-on OpenClaw remediation phase rather than Hermes.

## If it fails

- **Sandbox probe fails (`bwrap` permission error or any secret file visible under `/opt/data`):** immediately add `terminal` back to `agent.disabled_toolsets` in `/home/hermes/data/config.yaml` and affected profile configs, restart `hermes`, and verify `security_opt` in `hosts/vps-apps/compose.yaml` before re-enabling.
- **Bridge unreachable on `127.0.0.1:8649` after `hermes` restart:** check `systemctl status paperclip-delegation-bridge.service` and `journalctl -u paperclip-delegation-bridge.service -n 50`; if an older unsupervised process still holds `:8649` inside the container, terminate that PID as `hermes` and restart the systemd unit.
- **`task-watchdog-deterministic` reports `Permission denied` on `/opt/data/task-watchdog/state.json`:** verify ownership (`chown -R hermes:hermes /home/hermes/data/task-watchdog`) and re-run with `docker exec -u hermes hermes python3 -I /opt/data/scripts/task_watchdog.py --json`.
- **Stale repo mirror or stale recall answer:** run `systemctl start hermes-repo-mirror-sync.service agent-notebook-sync.service interoperable-context-sync.service` on `<vps-host>` and verify HEAD commit and `graph_generated_at`.

## Afterwards

- Record acceptance or remediation receipts in `agent-notebook` (`01-notes/01h-handbook/`) without pasting secrets or private host values.
- Keep `set-up-hermes-agent-on-the-vps.md`, `paperclip-control-plane-and-routing.md`, and this runbook updated in place whenever profiles, sandbox binds, bridge endpoints, or automation schedules change (`D-0006`).

## Related

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md)
- [Hand off VPS agent PR bundles](hand-off-vps-agent-pr-bundles.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [D-0046: VPS apps in Docker Compose behind tailnet-only Caddy](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md)
