---
title: Operate Paperclip control plane and specialist routing
status: tested
kind: manual
trigger: after Paperclip is installed on the VPS apps host, or before changing agent org hierarchy, localhost delegation bridge, channel execution defaults, scheduled routines, or governance controls
runner: the owner, or an agent lane following D-0046
outcome: Paperclip coordinates all 12 live agents under Orchestrator across 12 projects, 5 goals, 8 Discord channel execution_defaults, and 5 active routines via the allowlisted localhost bridge and OpenClaw claimedApiKeyPath auth, enforces 13/13 budget policies and CLIPHUB/MCP-ACCESS/UNTRUSTED-PR governance, and accounts for openclaw_gateway telemetry caveats
needs: the VPS apps host runbook active with paperclip, paperclip-db, hermes, and openclaw healthy; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, hosts/ansible/roles/vps_app_host/files/task-watchdog.py, hosts/ansible/roles/vps_app_host/tasks/ops_bridges.yml, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-the-vps-app-host.md]
last-tested: 2026-12-17, live verification on the VPS apps host (12-agent org hierarchy with 8 Hermes + 4 OpenClaw specialists, 7/7 isolated /p/<profile> API_SERVER_KEY routing verified 200 own / 401 cross-profile, systemd-supervised container-exec paperclip-delegation-bridge.service on 127.0.0.1:8649 with /visibility and audited routine controls, OpenClaw claimedApiKeyPath auth, 12 projects, 5 goals, 5 active routines, 13/13 budget policies, deterministic zero-token task-watchdog.py at :00/:30 plus consecutive scheduled Paperclip TASK-WATCHDOG cycles at :15/:45 routing cleanly to verifier/state.db with 0 retries and 0 duplicates, and verified CLIPHUB export)
superseded-by:
---

# Operate Paperclip control plane and specialist routing

**Status:** tested. Verified live on the VPS apps host on 2026-12-17 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment stays in [Set up the VPS apps host](set-up-the-vps-app-host.md).

## Architecture at a glance

```mermaid
flowchart TD
  Discord["Chat Channels (8 rooms)<br/>execution_defaults validated 8/8"] --> Paperclip["Paperclip Control Plane<br/>paperclip-api:3100 + Postgres"]
  Paperclip --> Orch["Orchestrator<br/>hermes_gateway (Org Root)"]
  Orch -->|zero-secret CLI -> 127.0.0.1:8649| Bridge["Allowlisted Delegation Bridge<br/>12 agents + 12 projects, 0600 tokens outside bwrap"]
  Bridge --> Paperclip
  Paperclip --> HermesTeam["7 Hermes Specialists<br/>Architect / Builder / Ops / Researcher / Verifier / Knowledge Curator / AI Scout"]
  Paperclip --> OpenClawTeam["4 OpenClaw Specialists (claimedApiKeyPath)<br/>Auditor / Builder / Planner / Reviewer"]
  Paperclip --> Gov["Governance, Policies & 5 Routines<br/>13/13 Budget Policies / TASK-WATCHDOG / ASK-25 / AI Radar / Vault Hygiene"]
```

## 12-agent organization hierarchy and channel routing

Zero dead `claude_local` agents remain in the active VPS org chart; all eleven specialists report to `Orchestrator` with hardened least-privilege `permissions = {}` and `13/13` active budget policies (`1` company + `12` agents, `$0.01` hard-stop on unapproved billed spend while `unpriced_usage_policy = allow` keeps `$0` local/subscription runs unblocked):

| Channel | Project | Lead specialist | Adapter type | Workspace mode |
| --- | --- | --- | --- | --- |
| `#central-hub` | Central Hub | `Orchestrator` | `hermes_gateway` | `task_directory` |
| `#decisions` | Decisions & Architecture | `Hermes Architect` | `hermes_gateway` | `task_directory` |
| `#vps-apps` | VPS Apps | `OpenClaw Builder` | `openclaw_gateway` | `task_directory` |
| `#infra-c1` | Infra c1 | `Hermes Ops` | `hermes_gateway` | `task_directory` |
| `#alerts` | Alerts & Ops | `Hermes Ops` | `hermes_gateway` | `task_directory` |
| `#models-gpu` | Models & GPU | `OpenClaw Auditor` | `openclaw_gateway` | `task_directory` |
| `#research` | Research | `Hermes Researcher` | `hermes_gateway` | `task_directory` |
| `#tasks` | Tasks & Planning | `OpenClaw Planner` | `openclaw_gateway` | `task_directory` |

Additional specialists and projects reporting to `Orchestrator`: `Hermes Verifier` (`hermes_gateway`, owns `TASK-WATCHDOG` sweeps), `Hermes Builder` (`hermes_gateway`, project `Hermes & OpenClaw Lab`), `Hermes Knowledge Curator` (`hermes_gateway`, project `Knowledge & Vault`), `Hermes AI Scout` (`hermes_gateway`, project `AI Ecosystem & Models`), `OpenClaw Reviewer` (`openclaw_gateway`, owns code and diff review), and project `VPS & Infra Ops` (`12` projects total linked to `5` company/team goals).

## Before you start

- [Set up the VPS apps host](set-up-the-vps-app-host.md) is active and `vps-apply status` shows `paperclip-db`, `paperclip`, `hermes`, and `openclaw` all `active` with `proof: pass`.
- `paperclip-api:3100/api/health` returns `HTTP 200` over internal Compose networks (`paperclip-hermes`, `paperclip-openclaw`).
- Consumer-subscription meta-harness adapters follow [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md) (unmodified official first-party CLIs only; never proxy consumer OAuth tokens).

## Steps

1. **Verify the 12-agent org hierarchy, least-privilege permissions, and zero `claude_local` agents.** Query Paperclip's local API or Postgres read-only check to confirm all twelve agents map to live `hermes_gateway` or `openclaw_gateway` runtimes with `permissions = {}` on all eleven specialists.
   why: stale `claude_local` rows silently fail on a container host that holds no local Claude CLI binary, and default `canCreateAgents: true` on newly registered specialists should be stripped to least privilege.
   expect: 8 `hermes_gateway` agents (`Orchestrator`, `Hermes Architect`, `Hermes Builder`, `Hermes Ops`, `Hermes Researcher`, `Hermes Verifier`, `Hermes Knowledge Curator`, `Hermes AI Scout`), 4 `openclaw_gateway` agents (`OpenClaw Auditor`, `OpenClaw Builder`, `OpenClaw Planner`, `OpenClaw Reviewer` with per-agent `0600` `claimedApiKeyPath`), and `0` `claude_local` agents.

   **Know which profile runs each Hermes specialist.** Paperclip's `hermes_gateway` adapter builds each request as `${base}${path}` and ignores `adapter_config.profile`. A specialist whose `adapter_config.url` and `apiBaseUrl` are the bare `http://hermes-worker:8642` therefore runs on the `default` profile's model, whatever its `profile` says. All `7` named Hermes specialists (`ai-scout`, `architect`, `builder`, `knowledge-curator`, `ops`, `researcher`, `verifier`) are now configured with `http://hermes-worker:8642/p/<profile>` (served while `gateway.multiplex_profiles` is on, Hermes's default) and a distinct on-host `0600` `API_SERVER_KEY` in `profiles/<profile>/.env` matching their `adapterConfig.apiKey`. Only `Orchestrator` stays on the bare `:8642` `default` URL. Each `/p/<profile>` route rejects other profiles' keys with `HTTP 401` and isolates sessions into `/opt/data/profiles/<profile>/state.db` instead of `default/state.db`.

   ```sql
   SELECT name, adapter_config->>'url', adapter_config->>'apiBaseUrl', adapter_config->>'profile'
   FROM agents WHERE adapter_type = 'hermes_gateway' ORDER BY name;
   ```

   why: on 2026-12-17 every `Hermes Verifier` run went to the `default` profile, whose primary provider had used up its monthly allowance. `TASK-WATCHDOG` failed over 300 heartbeat runs across `HIL-115`..`HIL-128`. Moving the `default` profile's primary model to a working provider stopped that. A test move to `/p/verifier` then failed with the `401` above.

2. **Verify the `127.0.0.1:8649` Hermes localhost Paperclip bridge and OpenClaw `claimedApiKeyPath` parity.** Confirm the bridge listens only on loopback inside the `hermes` container, enforces the strict `12`-agent and `12`-project allowlist (`8` per-agent `0600` token files outside `bubblewrap`), serves read-only `GET /issues` and `GET /issues/<uuid>` summaries, and accepts only allowlisted dispositions (`done`, `blocked`, `in_review`) on `POST /issues/<uuid>/disposition`; confirm all 4 OpenClaw specialists hold `0600` `claimedApiKeyPath` files pointing at `http://paperclip-api:3100`.
   why: isolating `0600` Paperclip agent API keys outside the `bubblewrap` sandbox (`0` secret files visible inside it in a live turn on all `10` active profiles on 2026-12-17; it holds only while a profile's `terminal.backend` is `bubblewrap`, which `vps-apply status` checks as `hermes sandbox proof`) lets Hermes specialists delegate and disposition issues via `paperclip-bridge` (`SKILL.md`) without exposing `PAPERCLIP_API_KEY` to sandboxed tools, while `claimedApiKeyPath` lets OpenClaw specialists authenticate and close assigned issues directly (`32–38 s` end-to-end).
   expect: `paperclip-delegation-bridge.py --check-config` returns `ok: true`, `GET /health` reports `allowed_agents: 12` and `allowed_projects: 12`, and cross-harness parent-to-child runs (`Orchestrator` -> Hermes specialist + OpenClaw specialist + `Hermes Verifier`) complete to `done` with zero `HTTP 401` errors or `issue_disposition_repair` escalations.

3. **Validate all 8 channel `execution_defaults`.** Run Paperclip's strict schema check (`resolveChatExecutionDefaults()` and `chatExecutionDefaultsSchema.strict()`) whenever a channel mapping or project ID changes.
   why: silent schema drift drops channel routing back to default fallback behavior.
   expect: `8/8` channel mappings pass strict validation and the Discord connector reports `status: active` (`Connected`).

4. **Check all 5 active routines and `13/13` budget policies.** Confirm every scheduled routine holds a valid `next_run_at` timestamp and active cadence.
   why: `TASK-WATCHDOG` (`15,45 * * * *`, `skip_if_active`, `Hermes Verifier` via `/p/verifier`) runs periodic subtree verification sweeps staggered away from the `:00,:30` deterministic zero-token `task-watchdog-deterministic` cron, `Central Hub Weekly Control-Plane Audit` (`0 8 * * 1`, `Orchestrator`) checks control-plane drift, `ASK-25 Weekly Capability Registry & Skill Quarantine Sweep` (`0 9 * * 0`, `Hermes Researcher`) refreshes grounded capabilities, `AI Ecosystem & Model Radar` (`0 7 * * *`, `Hermes AI Scout`) tracks FOSS model releases, and `Vault & Memory Hygiene Audit` (`0 10 * * 0`, `Hermes Knowledge Curator`) checks vault freshness.
   expect: all `5` routines show `status: active` with populated `next_run_at`, consecutive `TASK-WATCHDOG` cycles complete to `done` in a single `assignment` heartbeat under `verifier/state.db` with `0` retries and `0` duplicates, and `13/13` `budget_policies` report `0` open `budget_incidents`.

5. **Audit governance controls (`CLIPHUB`, `MCP-ACCESS-GOVERNANCE`, `UNTRUSTED-PR-REVIEW`).** Check all three governance layers on `<vps-host>`.
   why: governance controls keep company state backed up, block unapproved MCP write tools, and isolate untrusted external PR reviews.
   expect:
   - **CLIPHUB:** `systemctl status paperclip-cliphub-sync.timer` is `active` (every 6 hours), writing `/opt/paperclip/cliphub/<company>-company-export.json` and timestamped snapshots.
   - **MCP-ACCESS-GOVERNANCE:** policy profile enforces `default_action: deny` and `quarantine_new_entries: true`, auditing allowed read calls and denied write calls.
   - **UNTRUSTED-PR-REVIEW:** `/opt/paperclip/untrusted-review/run-pr-review.sh` runs inside `paperclip-untrusted-review:latest` using `/usr/local/bin/review-checkout-pr` and records structured JSON review artifacts.

   ```bash
   systemctl is-active paperclip-cliphub-sync.timer
   ls -lt /opt/paperclip/cliphub/snapshots/ | head -n 5
   ```

6. **Account for the `openclaw_gateway` `0`-token telemetry caveat and repair runs when auditing Paperclip runs.** Inspect `invocation_source` and pull token accounting from the underlying router or harness when evaluating `openclaw_gateway` issues.
   why: live multi-trial audits measured two concrete Paperclip quirks:
   - The `openclaw_gateway` adapter currently records `inputTokens=0` and `outputTokens=0` in `usageJson` (whereas `hermes_gateway` records full `12k–13k` token counts on identical issues).
   - When an issue stays open after its initial `invocation_source=assignment` run finishes, Paperclip can trigger follow-up `issue_disposition_repair` heartbeat runs; polling newest-first without filtering on `invocation_source` can misread a follow-up repair run as the primary result.
   - A provider's quota message that `TERMINAL_PROVIDER_QUOTA_RE` (in the Hermes adapter's `terminal-failure.ts`) does not match is treated as transient and retried. "You've reached your monthly ... allowance in third-party apps" is one: each retry fails the same way, so the issue stays `in_progress` while failed runs pile up. Move the profile's primary model off an exhausted provider (keep it, if at all, as the last `fallback_model` entry), not the retry policy.
   - `findLiveExecutionIssue()` (in `server/src/services/routines.ts`) treats an open routine issue as active only while it has a `queued`, `running` or `scheduled_retry` heartbeat run. An issue left `in_progress` between failed runs does not count, so neither `coalesce_if_active` nor `skip_if_active` stops the next tick from opening another issue. Keep `TASK-WATCHDOG` on `skip_if_active` anyway, and rely on step 7's deterministic watchdog to report a stalled issue instead of a routine that opens new ones.
   expect: audit queries filter `invocation_source = 'assignment'` for primary run latency and pair `openclaw_gateway` runs with OpenClaw or OmniRoute call logs for token accounting; no routine leaves more than one open issue for the same sweep.

7. **Run the deterministic task watchdog (`task-watchdog.py`).** With `vps_app_host_task_watchdog_enabled: true` (and the bridge enabled), the role installs `files/task-watchdog.py` as `/home/hermes/data/scripts/task_watchdog.py` (`0750`, `hermes:hermes`) and registers the `no-agent` Hermes cron job `task-watchdog-deterministic` (`*/30 * * * *`) once. Its delivery target comes from the private inventory (`vps_app_host_task_watchdog_deliver`; `local` by default). Audit it by hand inside the container:

   ```bash
   docker exec -u hermes hermes python3 /opt/data/scripts/task_watchdog.py --json --dry-run
   docker exec -u hermes hermes hermes cron list
   ```

   why: the sweep needs no model. It reads `GET /issues?status=in_progress,blocked,todo&limit=100` from the loopback bridge, never writes to Paperclip, and never counts an issue titled `Task Watchdog`, `Stalled Subtree`, `[WATCHDOG]` or `Watchdog review`, so it cannot spend tokens or make watchdog work about watchdog work. An `in_progress` or `todo` issue unchanged for 120 minutes is alerted once, again after 30 and 60 minutes (at most 3 alerts), and goes `terminal_failed` when the 120-minute backoff after the third passes. It then stays quiet until the issue changes. A `blocked` issue is listed, not alerted. State lives in `/opt/data/task-watchdog/state.json` (`0600`, opened with `O_NOFOLLOW | O_NONBLOCK`, `S_ISREG` checked, replaced atomically) beside a non-blocking `flock` lock, so two runs never overlap.
   expect: `--json` prints `"status": "ok"` and `"llm_tokens": 0`, exit `0`; the cron job's mode is `no-agent`; the text output is empty when nothing is new.

8. **Supervise the loopback bridge and inspect visibility or pause routines safely.** When `vps_app_host_paperclip_bridge_container` is set (for example `hermes`), `paperclip-delegation-bridge.service` runs `docker exec -u hermes <container> ...` with `Restart=always` so container restarts automatically restore `127.0.0.1:8649`. Read-only diagnostics (`GET /agents`, `GET /routines`, `GET /issues/<uuid>/runs`, `GET /visibility`) strip secrets and free-form error text; `POST /routines/<uuid>/pause` and `/resume` remain fail-closed unless the routine UUID is listed in `vps_app_host_paperclip_bridge_allowed_routine_controls`, the routine assignee has an entry in `agent_token_files`, and `vps_app_host_paperclip_bridge_audit_log_path` points to a regular `0600` file for intent-and-outcome JSONL logging.

   ```bash
   systemctl is-active paperclip-delegation-bridge.service
   docker exec hermes curl -fsS http://127.0.0.1:8649/visibility
   ```

   why: an unsupervised process inside the `hermes` container dies on container restart and silently blinds the watchdog and specialists. Scoped read-only diagnostics and audited allowlisted routine controls let Architect and Ops triage and contain failing automations without exposing `PAPERCLIP_API_KEY` or opening Caddy.
   expect: `paperclip-delegation-bridge.service` stays `active` after `docker restart hermes`, and `/visibility` returns `200` with `agents_by_status`, `open_issues_by_status`, and `routines`.

## If it fails

- **Delegation bridge fails to spawn child issues:** verify `paperclip-delegation-bridge.py` is listening on `127.0.0.1:8649` inside the `hermes` container and confirm `paperclip-api:3100/api/health` answers `200` over `paperclip-hermes`. Never copy the `0600` API key into `/var/tmp/hermes-sandbox-work`.
- **Discord connector drops from `active`:** inspect container logs (`docker logs --tail 50 paperclip`) without printing tokens, and confirm outbound egress on `vps-egress`.
- **Routine misses a window:** check `paperclip-db` connectivity and `TASK-WATCHDOG` last-fired timestamp before triggering a manual sweep.
- **A routine's issues pile up `in_progress` with failed runs:** pause the routine (`routines.status = 'paused'`, its trigger `enabled = false`), read one failed run's `error` and check which profile and model step 1's routes send the run to. Then cancel, never mark `done`, each issue the failure stranded, with a comment that names the cause, and set its open `routine_runs` to `failed` with a `failure_reason`. Run the routine once by hand and see it reach `done` before you turn the schedule back on.
- **`task-watchdog.py` exits `1`:** its JSON `error` names the cause: the bridge is down (step 2), or the state or lock file is a symlink or not a regular file. Move that file aside; the watchdog never follows it.

## Afterwards

- Keep `CLIPHUB` 6-hour exports covered by off-site backup (`vps-backup`) so org charts, routines, and governance profiles are recoverable.
- Record any new channel routes or specialist adapters in this runbook in place (`D-0006`).

## Related

- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [D-0046: VPS apps in Docker Compose behind tailnet-only Caddy](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md)
