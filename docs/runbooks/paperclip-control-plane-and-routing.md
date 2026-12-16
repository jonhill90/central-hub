---
title: Operate Paperclip control plane and specialist routing
status: tested
kind: manual
trigger: after Paperclip is installed on the VPS apps host, or before changing agent org hierarchy, localhost delegation bridge, channel execution defaults, scheduled routines, or governance controls
runner: the owner, or an agent lane following D-0046
outcome: Paperclip coordinates all 9 live agents under Orchestrator, delegates across 8 Discord channel execution_defaults via the allowlisted localhost bridge, runs TASK-WATCHDOG and weekly audits, enforces CLIPHUB/MCP-ACCESS/UNTRUSTED-PR governance, and accounts for openclaw_gateway telemetry caveats
needs: the VPS apps host runbook active with paperclip, paperclip-db, hermes, and openclaw healthy; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-the-vps-app-host.md]
last-tested: 2026-12-16, live verification on the VPS apps host (9-agent org hierarchy, 127.0.0.1:8649 delegation bridge end-to-end across #vps-apps and #infra-c1, 8/8 execution_defaults schema validation, TASK-WATCHDOG, CLIPHUB, MCP-ACCESS-GOVERNANCE, UNTRUSTED-PR-REVIEW, and Paperclip DB run audit)
superseded-by:
---

# Operate Paperclip control plane and specialist routing

**Status:** tested. Verified live on the VPS apps host on 2026-12-16 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment stays in [Set up the VPS apps host](set-up-the-vps-app-host.md).

## Architecture at a glance

```mermaid
flowchart TD
  Discord["Chat Channels (8 rooms)<br/>execution_defaults validated 8/8"] --> Paperclip["Paperclip Control Plane<br/>paperclip-api:3100 + Postgres"]
  Paperclip --> Orch["Orchestrator<br/>hermes_gateway (Org Root)"]
  Orch -->|zero-secret CLI -> 127.0.0.1:8649| Bridge["Allowlisted Delegation Bridge<br/>8 agents + 8 projects, token outside bwrap"]
  Bridge --> Paperclip
  Paperclip --> HermesTeam["4 Hermes Specialists<br/>Architect / Ops / Researcher / Verifier"]
  Paperclip --> OpenClawTeam["4 OpenClaw Specialists<br/>Auditor / Builder / Planner / Reviewer"]
  Paperclip --> Gov["Governance & Routines<br/>TASK-WATCHDOG / CLIPHUB / MCP-ACCESS / UNTRUSTED-PR"]
```

## 9-agent organization hierarchy and channel routing

Zero dead `claude_local` agents remain in the active VPS org chart; all eight specialists report to `Orchestrator`:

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

Additional review and verification specialists reporting to `Orchestrator`: `Hermes Verifier` (`hermes_gateway`, owns `TASK-WATCHDOG` sweeps) and `OpenClaw Reviewer` (`openclaw_gateway`, owns code and diff review).

## Before you start

- [Set up the VPS apps host](set-up-the-vps-app-host.md) is active and `vps-apply status` shows `paperclip-db`, `paperclip`, `hermes`, and `openclaw` all `active` with `proof: pass`.
- `paperclip-api:3100/api/health` returns `HTTP 200` over internal Compose networks (`paperclip-hermes`, `paperclip-openclaw`).
- Consumer-subscription meta-harness adapters follow [D-0009](../decisions/0009-run-subscription-harness-jobs-through-acpx-on-the-agent-box-with-a-path-restricted-worker-route.md) (unmodified official first-party CLIs only; never proxy consumer OAuth tokens).

## Steps

1. **Verify the 9-agent org hierarchy and zero `claude_local` agents.** Query Paperclip's local API or Postgres read-only check to confirm all nine agents map to live `hermes_gateway` or `openclaw_gateway` runtimes.
   why: stale `claude_local` rows silently fail on a container host that holds no local Claude CLI binary.
   expect: 5 `hermes_gateway` agents (`Orchestrator`, `Hermes Architect`, `Hermes Ops`, `Hermes Researcher`, `Hermes Verifier`), 4 `openclaw_gateway` agents (`OpenClaw Auditor`, `OpenClaw Builder`, `OpenClaw Planner`, `OpenClaw Reviewer`), and `0` `claude_local` agents.

2. **Verify the `Orchestrator` and `Hermes Verifier` localhost Paperclip bridge (`127.0.0.1:8649`).** Confirm the bridge listens only on loopback inside the `hermes` container, enforces the strict 8-agent and 8-project delegation allowlist, serves read-only `GET /issues` and `GET /issues/<uuid>` summaries, and accepts only allowlisted dispositions (`done`, `blocked`, `in_review`) on `POST /issues/<uuid>/disposition`.
   why: isolating `0600` Paperclip agent API keys outside the `bubblewrap` sandbox (`HERMES_HOME_ENTRIES=0`) lets `Orchestrator` delegate child issues and `Hermes Verifier` complete `TASK-WATCHDOG` sweeps via `paperclip-bridge` (`SKILL.md`) without exposing `PAPERCLIP_API_KEY` to sandboxed tools.
   expect: `paperclip-delegation-bridge.py` binds `127.0.0.1:8649`, rejects unlisted agent/project UUIDs and disallowed disposition statuses, and completes live `TASK-WATCHDOG` runs to `done` with zero `HTTP 401` errors or `issue_disposition_repair` escalations.

3. **Validate all 8 channel `execution_defaults`.** Run Paperclip's strict schema check (`resolveChatExecutionDefaults()` and `chatExecutionDefaultsSchema.strict()`) whenever a channel mapping or project ID changes.
   why: silent schema drift drops channel routing back to default fallback behavior.
   expect: `8/8` channel mappings pass strict validation and the Discord connector reports `status: active` (`Connected`).

4. **Check active routines (`TASK-WATCHDOG` and weekly audit).** Confirm both scheduled routines are active and firing on cadence.
   why: `TASK-WATCHDOG` (`*/30 * * * *`, `Hermes Verifier`) catches stalled issue subtrees automatically, while the weekly audit (`0 8 * * 1`, `Orchestrator`) checks control-plane drift.
   expect: both routines show `status: active` and recent `routine_runs` linked to live `heartbeat_runs`.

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
   expect: audit queries filter `invocation_source = 'assignment'` for primary run latency and pair `openclaw_gateway` runs with OpenClaw or OmniRoute call logs for token accounting.

## If it fails

- **Delegation bridge fails to spawn child issues:** verify `paperclip-delegation-bridge.py` is listening on `127.0.0.1:8649` inside the `hermes` container and confirm `paperclip-api:3100/api/health` answers `200` over `paperclip-hermes`. Never copy the `0600` API key into `/var/tmp/hermes-sandbox-work`.
- **Discord connector drops from `active`:** inspect container logs (`docker logs --tail 50 paperclip`) without printing tokens, and confirm outbound egress on `vps-egress`.
- **Routine misses a window:** check `paperclip-db` connectivity and `TASK-WATCHDOG` last-fired timestamp before triggering a manual sweep.

## Afterwards

- Keep `CLIPHUB` 6-hour exports covered by off-site backup (`vps-backup`) so org charts, routines, and governance profiles are recoverable.
- Record any new channel routes or specialist adapters in this runbook in place (`D-0006`).

## Related

- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [D-0046: VPS apps in Docker Compose behind tailnet-only Caddy](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md)
