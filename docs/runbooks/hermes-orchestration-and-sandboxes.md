---
title: Operate Hermes Agent orchestration and sandboxes on the VPS
status: draft
kind: manual
trigger: after Hermes Agent is installed on the VPS apps host, or before changing Hermes profiles, plugins, skills, sandbox binds, model routing, memory, Kanban vs Paperclip task ownership, graph queries, automation schedules, or disaster-recovery procedures
runner: the owner, or an agent lane following D-0046
outcome: Hermes Agent runs exactly seven profiles built from git (default orchestrator, architect, builder, verifier, ops, researcher, curator) with the built-in memory baseline on architect, builder, verifier and ops and Mem0 OSS on default, researcher and curator (mode oss, one collection each on the internal hermes-qdrant server, OmniRoute LLM/embeddings, MEM0_TELEMETRY=false, no cloud key), the LCM-X context engine, raised autonomy limits, curated skills, pinned plugins installed by Hermes's own commands, bubblewrap home_default_deny=all on every profile, a read-write workspace on builder only, the agent-notebook read-only everywhere, and the fail-closed central_hub_guard.sh pre_tool_call hook, all applied by vps-host.sh apply from reviewed main
needs: the VPS apps host and Hermes Agent setup runbooks active on Docker Compose; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain, hub-mcp-url]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/hermes/hermes-pack.yaml, hosts/vps-apps/hermes/skill-audiences.yaml, hosts/vps-apps/hermes/plugins/profile-lab/plugin.yaml, hosts/vps-apps/hermes/plugins/profile-lab/__init__.py, hosts/vps-apps/hermes/Dockerfile, hosts/vps-apps/hermes/profiles/default/config.yaml, hosts/vps-apps/hermes/profiles/default/mem0.json, hosts/vps-apps/hermes/profiles/default/distribution.yaml, hosts/vps-apps/hermes/profiles/default/SOUL.md, hosts/vps-apps/hermes/profiles/architect/config.yaml, hosts/vps-apps/hermes/profiles/architect/distribution.yaml, hosts/vps-apps/hermes/profiles/architect/SOUL.md, hosts/vps-apps/hermes/profiles/builder/config.yaml, hosts/vps-apps/hermes/profiles/builder/distribution.yaml, hosts/vps-apps/hermes/profiles/builder/SOUL.md, hosts/vps-apps/hermes/profiles/verifier/config.yaml, hosts/vps-apps/hermes/profiles/verifier/distribution.yaml, hosts/vps-apps/hermes/profiles/verifier/SOUL.md, hosts/vps-apps/hermes/profiles/ops/config.yaml, hosts/vps-apps/hermes/profiles/ops/distribution.yaml, hosts/vps-apps/hermes/profiles/ops/SOUL.md, hosts/vps-apps/hermes/profiles/ops/cron/jobs.json, hosts/vps-apps/hermes/profiles/researcher/config.yaml, hosts/vps-apps/hermes/profiles/researcher/mem0.json, hosts/vps-apps/hermes/profiles/researcher/distribution.yaml, hosts/vps-apps/hermes/profiles/researcher/SOUL.md, hosts/vps-apps/hermes/profiles/curator/config.yaml, hosts/vps-apps/hermes/profiles/curator/mem0.json, hosts/vps-apps/hermes/profiles/curator/distribution.yaml, hosts/vps-apps/hermes/profiles/curator/SOUL.md, hosts/vps-apps/hermes/skills/central-hub-contract/SKILL.md, hosts/vps-apps/hermes/skills/hermes-self-engineering/SKILL.md, hosts/vps-apps/hermes/skills/memory-benchmarking/SKILL.md, hosts/vps-apps/hermes/skills/ops-sre-diagnostics/SKILL.md, hosts/ansible/roles/vps_app_host/defaults/main.yml, hosts/ansible/roles/vps_app_host/files/hermes-move-export.py, hosts/ansible/roles/vps_app_host/files/hermes-move-ship.py, hosts/ansible/roles/vps_app_host/files/hermes-native-build.py, hosts/ansible/roles/vps_app_host/files/hermes-credential-health.py, hosts/ansible/roles/vps_app_host/files/hermes-usage-report.py, hosts/ansible/roles/vps_app_host/files/autonomous-engineering-workflow-SKILL.md, hosts/ansible/roles/vps_app_host/files/central_hub_guard.sh, hosts/ansible/roles/vps_app_host/files/worktree-pr.sh, hosts/ansible/roles/vps_app_host/files/hermes-repo-mirror-sync.sh, hosts/ansible/roles/vps_app_host/templates/sync-agent-notebook.sh.j2, hosts/ansible/roles/vps_app_host/tasks/hermes_host.yml, hosts/ansible/roles/vps_app_host/tasks/docker.yml, hosts/ansible/roles/vps_app_host/files/vps-apply.py, hosts/ansible/roles/vps_app_host/files/vps-backup.py, hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py, .github/hosts-check/tests/test_vps_hermes_sandbox.sh, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-hermes-agent-on-the-vps.md]
last-tested: 2026-12-21, an agent, test_vps_usage_report.sh against synthetic databases and a stand-in hermes command only; a live run and the vps-alma job are not run from this sandbox. Earlier on 2026-12-20, an agent, test_vps_credential_health.sh against stand-ins only; the live provider sign-ins and quota windows are not run from this sandbox (it holds no profile logins). Earlier on 2026-12-19, test_vps_hermes_sandbox.sh (292 ok, 0 fail) and test_vps_apply.sh (104 ok, 0 fail) with the Stage 9 models, plugins, limits and hermes-qdrant, against stand-ins only; the image build, Qdrant, the new providers and the new plugins are not yet run on the VPS.
superseded-by:
---

# Operate Hermes Agent orchestration and sandboxes on the VPS

**Status:** draft. The seven-profile native build below is in the role and its tests. It is not yet applied to the VPS. Until `vps-host.sh apply` runs it and step 1 passes, the host still carries the older state. Base container deployment and mobile pairing stay in [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md). Decisions: [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md), [D-0026](../decisions/0026-tell-documentation-from-knowledge.md).

## Architecture at a glance

```mermaid
flowchart LR
  Git["central-hub main<br/>hosts/vps-apps/hermes/"] -->|vps-host.sh apply| Role["vps_app_host role<br/>hermes-native-build.py"]
  Role -->|hermes profile install --force -y| Profiles["architect + builder + verifier + ops + researcher + curator distributions"]
  Role -->|hermes config set| Default["default (orchestrator)"]
  Role -->|plugins install --ref SHA| Plugins["pinned plugins, hermes-pack.yaml"]
  Default -->|delegate_task profile_routes| Profiles
  Default & Profiles -->|terminal.backend=bubblewrap| Bwrap["bubblewrap, home_default_deny=all<br/>agent-notebook ro everywhere<br/>workspace rw on builder only"]
  Default & Profiles -->|pre_tool_call fail_closed| Guard["central_hub_guard.sh (root-owned)"]
  Role -->|validate + write 0600| Mem0["default + researcher + curator mem0.json<br/>mode oss, OmniRoute"]
  Mem0 -->|"hermes-qdrant:6333<br/>collection hermes_&lt;profile&gt;"| Qdrant["hermes-qdrant<br/>internal network, no host port"]
```

## Active profiles (7)

| Profile | Role | Model (fallbacks) | Context compression | Bubblewrap binds (`home_default_deny: all`) | Plugins (pinned, plus bundled `security-guidance`, `disk-cleanup`) |
| --- | --- | --- | --- | --- | --- |
| `default` | Orchestrator: plans, delegates to `architect`, `builder`, `verifier`, `ops`, `researcher`, `curator`, and dynamically forged Bots; builds live agents directly from chat via `bot-forge` + `profile-lab` | `google-ai-ultra/gemini-4-neon` (`claude-subscription-directsdk-experimental/sonnet`, `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214`, `xai-oauth/grok-4.7`) | OmniRoute DeepSeek, timeout 120 s | `ro`: `knowledge/agent-notebook`, `workspace/repos`, `workspace/worktrees`, `workspace/pr-bundles`, `kanban/attachments`, `knowledge/interoperable-context` | `bubblewrap`, `hermes-security`, `hermes-lcm-x`, `claude-subscription-directsdk-experimental`, `mem0`, `advanced-delegation`, `memory-wiki`, `write-gate`, `bot-forge`, local `profile-lab` |
| `architect` | Architecture, specifications, ADRs and design review; read-only, writes nothing | `google-ai-ultra/gemini-4-neon` (`claude-subscription-directsdk-experimental/sonnet`, `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214`, `xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `ro` only: the same six as `default` | `bubblewrap`, `hermes-security` |
| `builder` | Implementation worker in a git worktree; bundles with `worktree-pr.sh` | `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214` (`xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `rw`: `workspace` (the only read-write bind); `ro`: `knowledge/agent-notebook` | `bubblewrap`, `hermes-security`, `hermes-lcm-x`, `write-gate` |
| `verifier` | Independent check on another model family than `builder`; changes nothing | `claude-subscription-directsdk-experimental/sonnet` (`openai-codex/gpt-6-sol`, `xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `ro` only: the same six as `default` | `bubblewrap`, `hermes-security` |
| `ops` | Read-only SRE diagnostics. Runs the paused health routine and reports; changes nothing | `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214` (`xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `ro` only: the same six as `default`. `home_default_deny: all` | `bubblewrap`, `hermes-security` |
| `researcher` | Upstream and codebase research, strict-FOSS license vetting and isolated memory experiments; read-only | `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214` (`xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `ro` only: the same six as `default` | `bubblewrap`, `hermes-security`, `hermes-lcm-x`, `mem0` |
| `curator` | Knowledge and memory curation, `agent-notebook`/vault work and eval grading; read-only | `omniroute/openrouter/deepseek/deepseek-v4.1-flash-1214` (`xai-oauth/grok-4.7`) | OmniRoute DeepSeek | `ro` only: the same six as `default` | `bubblewrap`, `hermes-security`, `hermes-lcm-x`, `memory-wiki` (UI tab, no tools), `mem0` |

All seven: `terminal.cwd: /var/tmp/hermes-sandbox-work` (the host's `~hermes/sandbox-work`, bound by Compose), `hooks.pre_tool_call` running `/opt/data/hooks/central_hub_guard.sh` with `fail_closed: true`. `default`, `researcher` and `curator` select `memory.provider: mem0` (settings in each profile's `mem0.json`, OSS mode only, no cloud key); `architect`, `builder`, `verifier` and `ops` keep the built-in baseline `memory.provider: ""`. All seven profiles ship a promoted `SOUL.md` (`ops`, `architect`, `researcher`, `curator`, and the updated `default` persona were authored by Hermes as `SOUL.md.proposed` and promoted in review). Why separate profiles: in the 2026-12-18 bench only separate profiles enforced a read-only verifier (`touch` in the repository gave "Read-only file system"), and the verifier ran on another model family than the builder. `profile_routes` child sessions are recorded in the orchestrator's `state.db`, and run with the target profile's model and sandbox. `default` delegates to `architect`, `builder`, `verifier`, `ops`, `researcher` and `curator`.

Every profile declares the same OmniRoute provider. Canonical v12 keys are `api`, `key_env` and `transport` (`base_url` and `api_key_env` are accepted aliases, not the form this repo writes). The key value is not in git.

```yaml
providers:
  omniroute:
    api: http://omniroute-llm:20128/v1
    key_env: OPENAI_API_KEY
    transport: chat_completions
    default_model: openrouter/deepseek/deepseek-v4.1-flash-1214
    models:
      local-first: {}
      openrouter/deepseek/deepseek-v4.1-flash-1214: {}
```

Every profile has a failover chain across at least two providers, shown in the table. Automatic chains are remote only: none of them ends in `{provider: omniroute, model: local-first}`. `local-first` stays in the catalog so a person can select it explicitly; an unattended turn must not. `providers.omniroute.default_model` is the remote DeepSeek id, so a caller that names OmniRoute and no model does not resolve to the local combo. `verifier`'s fallbacks are `openai-codex/gpt-6-sol` then `xai-oauth/grok-4.7` only: OmniRoute DeepSeek is the builder's model family, so it is not a verifier fallback. `default` and `architect` think on `google-ai-ultra/gemini-4-neon`, `verifier` checks on Claude through the owner's subscription, and the four worker profiles run on DeepSeek. Each of `google-ai-ultra`, `claude-subscription-directsdk-experimental`, `openai-codex` and `xai-oauth` needs the owner's own sign-in on the host; until then Hermes moves down the chain. When every remote route has failed, the turn stops with Hermes's provider-failure text from `agent.turn_failure_copy.exhausted_copy` (it names the provider and the attempt count, and says to send `/retry`). There is no config hook in this repo that replaces that sentence. `RemoteRoutesExhausted` in profile-lab is a separate policy result for callers of `walk_remote_routes`; the turn does not raise it and it is not the chat text. The turn is not sent to a local model. Authenticated probes from inside the Hermes container on 2026-12-18 (`POST /v1/chat/completions`, key from the environment, not printed) measured `openrouter/deepseek/deepseek-v4.1-flash-1214` via OmniRoute returning HTTP 200 in 0.83 seconds (direct OpenRouter returned HTTP 401 because the OpenRouter key lives in OmniRoute, not the Hermes container), while `local-first` returned HTTP 200 on `qwen4-35b-a3b` in 49 to 67 seconds cold. That local measurement is why `local-first` is manual only. `builder`, `ops`, `researcher` and `curator` therefore use `omniroute` with `openrouter/deepseek/deepseek-v4.1-flash-1214` as primary and `xai-oauth/grok-4.7` as the only fallback.

**Claude by subscription.** `claude-subscription-directsdk` (`NousResearch/hermes-official-plugins@53b5b5b543e6`) adds the provider `claude-subscription-directsdk-experimental` on `default`, `architect` and `verifier`. It uses the official `claude` command line, which the image installs at 2.1.353 and which does not update itself. The owner signs in once, interactively, inside the container; an agent does not run that login, and no Claude key or token goes in git. Sign-in is the subscription's own, never a token copied into another client.

**Context.** Every profile sets `context.engine: lcm-x` (plugin `hermes-lcm-x`, `electricsheephq/lcm-x@7701a91e0756`). `auxiliary.compression` on OmniRoute DeepSeek writes its summaries.

**Graphify.** `/usr/local/bin/graphify` (PyPI `graphifyy` 0.9.131, in its own venv `/opt/graphify-venv`) builds a code graph of a repository. Use it on the repos a profile can already read, and write the output to the sandbox's working folder.

**Move tools.** The role also installs the Hermes move bundle tools root-only at `/usr/local/sbin/hermes-move-export` and `/usr/local/sbin/hermes-move-ship` from `hosts/ansible/roles/vps_app_host/files/`; the move procedure and its bundle workflow rules are in [Move Hermes Agent between hosts](move-hermes-between-hosts.md).

**Autonomy and loop limits.** Raised in Stage 9 from Hermes's own audit of `/opt/hermes`:

| Profiles | Setting | Value |
| --- | --- | --- |
| all seven | `goals.max_turns` | 150 |
| all seven | `agent.max_turns` | 150 |
| all seven | `loops.max_ticks` | 0 (no tick cap) |
| all seven | `compression.max_attempts` | 6 |
| all seven | `tool_output.max_bytes` | 200000 |
| all seven | `agent.gateway_timeout` | 3600 s |
| `default` | `hosted_rooms.discussion` | `max_rounds` 6, `max_messages` 30 |
| `default` | `gateway.bot_loop_guard` | `max_events` 60, `max_hops` 8 |
| `default` | `gateway.api_server.max_concurrent_runs` | 24 |
| `default` | `delegation` | `max_concurrent_children` 16, `max_spawn_depth` 2, `oneshot_max_children` 10, `max_summary_chars` 48000 |
| `default` | `kanban` | `max_in_progress` 2, `max_in_progress_per_profile` 2, `failure_limit` 3 |

hub-mcp's address is a private value (D-0013 rule 2), so `mcp_servers.hub-mcp` is not in git: the owner adds it to a profile once with `url: <hub-mcp-url>`, `auth: oauth` and its `oauth` block (`client_id: hub-mcp`), then signs in interactively: `hermes mcp login hub-mcp` (add `-p <profile>` for any named profile). The native build keeps keys it does not manage, so that entry survives each apply. An agent does not run that login. Tokens stay out of git. The native Webapp (agents, group chats, routines) is `https://hermes.<vps-domain>`.

Cloud browser backends that ship inside the image stay off: `hermes-pack.yaml` `disabled_bundled` lists `browser-browseruse`, `browser-browserbase`, and `browser-firecrawl`. The image manifest id of the first is `browser-browser-use`. The native build disables a listed plugin only when `plugins list` shows it enabled.

## Native build: declarative profiles, skills, and plugins

Everything about the profiles lives in git under `hosts/vps-apps/hermes/` and is applied only by `vps-host.sh apply` from reviewed `main`:

| File | What it holds | How the role applies it |
| --- | --- | --- |
| `profiles/<name>/distribution.yaml`, `config.yaml`, `SOUL.md` or `SOUL.md.proposed` | A native Hermes distribution: non-secret config (including `auxiliary.title_generation` on OmniRoute DeepSeek across all seven profiles so Webapp sessions auto-title instead of showing "Untitled", plus `auxiliary.group_router`, `auxiliary.triage_specifier`, `auxiliary.kanban_decomposer`, `auxiliary.memory_query_rewrite`, `kanban` dispatch settings and `hosted_rooms.profiles` seating all six named profiles for Group Chats on `default`) and the profile's instructions (new and updated personas are authored by Hermes as `SOUL.md.proposed` and promoted to `SOUL.md` in review; all seven profiles currently ship promoted `SOUL.md`). Logins stay in each profile's own `auth.json` | Named profiles: `hermes profile install <dir> --force -y` when the profile is missing or any key of `config.yaml`, `SOUL.md` when the distribution has one, or declared jobs in `cron/jobs.json` differ from the live profile. A profile with `SOUL.md.proposed` and no `SOUL.md` installs without writing `SOUL.md`; a person promotes the proposal. `default`: `hermes profile install` refuses the name `default`, so each differing key is set with `hermes config set` and `SOUL.md` is written (its `SOUL.md.proposed` is never installed). Keys not in the file (channels, `mcp_servers`) are kept |
| `profiles/default/mem0.json`, `profiles/researcher/mem0.json`, `profiles/curator/mem0.json` | The pinned Mem0 plugin's provider-specific non-secret settings: `mode: oss`, `oss.llm` and `oss.embedder` as `openai` against `http://omniroute-llm:20128/v1` (LLM model `openrouter/deepseek/deepseek-v4.1-flash-1214`; open-weight embedder `openrouter/baai/bge-m3`, 1024 dimensions, measured HTTP 200 on `/v1/embeddings` while `text-embedding-3-small` returned HTTP 400), `oss.vector_store` as `qdrant` at exactly `host: "hermes-qdrant"`, `port: 6333` (no `url`: Mem0 refuses a `url` without an `api_key`) with `collection_name: hermes_<name>` and `embedding_model_dims: 1024` (a local `path` under the profile is accepted in place of `url`; any other URL, another profile's collection, `host`, `port`, `api_key` or any other key is refused), and no `api_key` or `host`. The key comes from the profile's existing 0600 `.env` `OPENAI_API_KEY` | Hermes classifies `mem0.json` as a credential path, so `hermes profile install` never copies it (`PROFILE_CREDENTIAL_PATHS` in `hermes_cli/profiles.py`). The native build reads and validates the declared file fail-closed before changing any profile, then injects the host-side `QDRANT__SERVICE__API_KEY` from the 0600 `qdrant.env` into the runtime `mem0.json` only, rewriting `oss.vector_store.config` to `url: "http://hermes-qdrant:6333"` + `api_key` (dropping `host`/`port` so every client stays plain HTTP; the Git file keeps `host`/`port` and no key), writes it to the profile home as `0600` through FSOPS, strips any preexisting `MEM0_API_KEY`/`MEM0_HOST`/`QDRANT_API_KEY`/`QDRANT__SERVICE__API_KEY`, and sets non-secret `MEM0_TELEMETRY=false` plus per-profile `MEM0_DIR=<profile home>/.mem0` in that profile's `0600` `.env` (isolating `migrations_qdrant` and `history.db` per profile, so no two profiles share one). Missing, malformed, platform-mode, cloud-key, wrong-host, wrong-port, wrong-path or extra `oss.vector_store` key files stop the build, as do a missing, non-`0600`, symlinked or invalid `qdrant.env`; an existing `mem0.json` is rewritten when its bytes differ or its mode is not exactly `0600`, without reinstalling the profile |
| `hermes-pack.yaml` | Each catalog plugin at one 40-character commit SHA (MIT or Apache-2.0, STD-0006), which profiles get it, the bundled plugins to enable, `absent`, and `disabled_bundled`. Mem0 is pinned to `mem0ai/mem0` commit `43849c6e9d4d773b83a8144b6373aedc67241a5d`, subdir `integrations/hermes-plugin-mem0`, catalog and dir `mem0`, for `default`, `researcher` and `curator` | Per profile: `hermes -p <p> plugins install <catalog> --ref <sha> --enable --yes-deps`, skipped when `plugins/.install-metadata.json` already records that SHA and the folder is present. `absent` plugins are removed. `disabled_bundled` plugins are disabled only when they are enabled. After a plugin install or removal, `hermes pm install venv` runs once |
| `skills/<name>/SKILL.md` and `skill-audiences.yaml` | Central Hub's own skills. A skill not named in `skill-audiences.yaml` is copied to every profile. `ops-sre-diagnostics` is copied only to `ops`; `memory-benchmarking` only to `researcher` and `curator`. `hermes-self-engineering` and `central-hub-contract` are fleet-wide. The native build removes an obsolete `paperclip-bridge` skill directory | Copied into each profile's `skills/` with the curated image skills below |
| role default `vps_app_host_hermes_skills` | The curated skills from the image: `hermes-agent`, `codebase-inspection`, `systematic-debugging`, `test-driven-development`, `requesting-code-review`, `simplify-code`, `github`, `sdlc-review`, `grounded-citations`, `obsidian`, and the optional `subagent-driven-development`, `hermes-agent-skill-authoring` | Copied from `/opt/hermes/skills` and `/opt/hermes/optional-skills` inside the container when absent or different. Each profile keeps `.no-bundled-skills`, so Hermes does not seed all bundled skills (a curated set used 29.6% fewer tokens than all of them). Skills an agent writes with `skill_manage` are kept |

All of this runs inside the container as the `hermes` user (`docker exec -u hermes hermes ...`), so root never writes through a folder the `hermes` user owns. Inside, every path is opened one folder at a time without following a symlink, and new files are created under a random name and renamed into place. Any Docker or container failure (for example exit 125) stops the build; it is never read as "no data" or "nothing installed". A plugin whose record matches its pin but whose folder is missing or empty is reinstalled. After it, the role's sandbox task holds every profile, including one made outside git, in bubblewrap with the binds above. That task installs `bubblewrap` natively at its pin and removes the old hand-made plugin symlink. It refuses a profile listed as both a workspace writer and a read-only reader, and it leaves binds it does not manage alone. The gateway restarts once if anything changed.

**Self-engineering path (two-tier):**

- **Tier 1 — Live Agent Building & Tool Experiments (instant, zero CI/CD):** On `default`, `bot-forge` (`BkashJEE/hermes-bot-forge@b313916b25aa`, MIT) and local `profile-lab` (`hosts/vps-apps/hermes/plugins/profile-lab/`, MIT) let the orchestrator spawn, update, and equip live Bots ("character sheets": `SOUL.md`, skills, tools, plugins, memory providers, MCPs, models, read-only knowledge binds) directly from chat. `profile_wire` enforces `bubblewrap` (`home_default_deny: all`), `central_hub_guard.sh`, OmniRoute, auto-titles, `0600` `OPENAI_API_KEY`, Group Chat seating (`hosted_rooms.profiles`), delegation routing (`profile_routes`), and the raised `goals`, `loops` and `tool_output` limits. It takes `bot-forge` and `profile-lab` off the forged profile and stops if either stays, turns on LCM-X where `hermes-lcm-x` is installed, and puts a clone that inherited `default`'s Mem0 settings back on built-in memory, so it never writes to `default`'s collection. Live dynamically forged profiles under `/opt/data/profiles/<name>` are preserved by `hermes-native-build.py` across `vps-apply` runs (while nonexistent/deleted entries are pruned) and held in `bubblewrap` by `tasks/docker.yml`.
- **Tier 2 — Host Infra & Core Fleet Promotion (`central-hub` Git):** Host infrastructure (Docker, Caddy, Ansible, firewalls, secrets) and the 7 core Git-managed profiles flow through `central-hub` worktrees, `test_vps_hermes_sandbox.sh`, `worktree-pr.sh`, independent verification, merge, and `vps-host.sh apply`. Research and live sandbox evaluation of memory providers (`mem0`, `hindsight`, `honcho`, `openviking`, `cognee`, `graphiti`, built-in `A1`) is unrestricted — license and runtime footprint are reported as metadata so the owner decides what ships into core profiles.

## Authoritative task lifecycle (Kanban vs Paperclip)

Avoid competing task boards by maintaining one authoritative layer per scope:

| Scope | Authoritative store | Why it owns this layer | Export / recovery path |
| --- | --- | --- | --- |
| Intra-Hermes engineering (`architect -> builder -> verifier -> ops`) | Hermes native Kanban (`/opt/data/kanban.db`) | Survives Desktop chat exit, surfaces in Desktop Kanban UI, enforces `max_retries=2` circuit breaker, recovers crashed workers automatically, and dispatches cross-family `builder -> verifier` reviews without Postgres/API-key overhead | Standard SQLite export (`sqlite3 /home/hermes/data/kanban.db .dump` or JSON query) plus workspace receipts in `/home/hermes/data/kanban/workspaces/` |
| Cross-harness company governance (Hermes + OpenClaw agents, budgets, scheduled audits) | Paperclip (`paperclip-db` Postgres + `127.0.0.1:8649` bridge) | Shared multi-harness org hierarchy (`12` agents), `13/13` budget policies, Discord routing, and scheduled `TASK-WATCHDOG` subtree verification summaries | `paperclip-cliphub-sync.timer` 6-hour JSON exports under `/opt/paperclip/cliphub/` |
| Stalled-issue alerting (zero LLM tokens) | Deterministic cron `task-watchdog-deterministic` (`/opt/data/scripts/task_watchdog.py`) | Runs `:00/:30` with `0` model tokens, deduplicates alerts, enforces `168h` retention for active and `terminal_failed` entries, and never triggers recursive watchdog issues | Plain Python script in `hosts/ansible/roles/vps_app_host/files/task-watchdog.py` + `0600` state file `/home/hermes/data/task-watchdog/state.json` |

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

## Memory, knowledge, and Interoperable Context

| Layer | Store | Contract |
| --- | --- | --- |
| Built-in memory baseline (`architect`, `builder`, `verifier`, `ops`) | `MEMORY.md`, `USER.md`, `session_search` over each profile's `state.db`; declared `memory.provider: ""` | Baseline, not a freeze. The 2026-12-18 bench (5 stacks, 6 tasks, 2 runs each) scored every stack 6/6 (a ceiling result); built-in only tied for the fewest tokens with the fewest moving parts. `holographic` and `grounded-recall` are removed: they added 35-120% evaluation tokens and needed hand patches. New candidates follow the Memory Experiment and Promotion Contract: strict-FOSS 40-character SHA pins, non-ceiling benchmark (baseline below 100%), measures for cross-session recall, temporal updates and contradictions, abstention, tokens and latency, and wider promotion only with measured improvement plus verifier `PASS` |
| Mem0 OSS (`default`, `researcher`, `curator`) | `memory.provider: mem0`, plugin `mem0` from `mem0ai/mem0` commit `43849c6e9d4d773b83a8144b6373aedc67241a5d` (Apache-2.0 AND MIT; exit path: disable plugin and restore `memory.provider: ""`), settings in `$HERMES_HOME/mem0.json`: `mode: oss`, OmniRoute `http://omniroute-llm:20128/v1` for LLM (`openrouter/deepseek/deepseek-v4.1-flash-1214`) and open-weight embeddings (`openrouter/baai/bge-m3`, `1024` dims), the shared `hermes-qdrant` server (runtime `mem0.json` uses `url: "http://hermes-qdrant:6333"` plus the host-injected `api_key`), one collection per profile (`hermes_default`, `hermes_researcher`, `hermes_curator`), `OPENAI_API_KEY` from the profile `0600` `.env`, `MEM0_TELEMETRY=false`; no cloud key or `host` | `hermes-qdrant` sits on an internal network with Hermes alone: no host port, no internet, and `QDRANT__SERVICE__API_KEY` (a 64-hex key minted by `vps-apply secrets` into a dedicated `0600` `~hermes/.config/vps-apps/qdrant.env`, or SOPS tmpfs `hermes-qdrant.env`) is attached only to `hermes-qdrant` and injected host-side into each profile's `0600` `mem0.json`; the `hermes` container env and every bubblewrap sandbox hold no Qdrant credential. The collection name keeps the profiles apart; it is not an access control between them. Its data is `~hermes/qdrant`, which `vps-backup` copies as `hermes-qdrant.tar` with the container paused and includes `qdrant.env` in `secrets.tar`. `default` joined on the owner's direction in Stage 9, before any A/B. Live host probes of the earlier per-profile local stores on 2026-12-18 verified `mem0_add`, `mem0_search` (cross-session recall score `0.8162` on `researcher`, `0.9692` on `curator`), `mem0_delete`, and local Qdrant persistence on both profiles. Do not claim the provider beats baseline or promote it to the other four profiles until a non-ceiling A/B (baseline below 100%) is measured and an independent verifier returns `PASS` |
| Agent-notebook (all profiles, read-only) | `/opt/data/knowledge/agent-notebook`, rsynced by `agent-notebook-sync.timer` | Agents find notebook facts with `search_files`; the bench's notebook question passed on built-in memory alone. There is one copy: the mirror sync no longer keeps a second git clone of the notebook |
| Interoperable Context graph (read-only on `default` and `verifier`) | `/opt/data/knowledge/interoperable-context/interoperable-context.json` + `query.py` (`0555`) | Zero-token, supersession-aware multi-hop CLI (`hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py`). Excludes superseded entries, keeps `source_store`/`evidence_ref`/`graph_sha256`, and returns `"abstained": true` when nothing clears the relevance floor |
| `memory-wiki` (`default` and `curator`) | Webapp tab and audit panel | Adds no tools and no context |

## Background schedules and automation inventory

| Automation | Host / runtime | Cadence | Owner / scope |
| --- | --- | --- | --- |
| `paperclip-delegation-bridge.service` | Host systemd (`docker exec -u hermes hermes`) | Always-on (`Restart=always`) | Loopback `127.0.0.1:8649` Paperclip bridge (unchanged by the native build) |
| `hermes-repo-mirror-sync.timer` | Host systemd (`User=hermes`), role `hermes_host.yml` | Every `15` min (`*:0/15`) | Clean-tree fast-forward of read-only `/home/hermes/data/workspace/repos/{central-hub,central-hub-app}` mirrors (zero push credentials) |
| `agent-notebook-sync.timer` | Host systemd (root), role `hermes_host.yml` | Every `15` min | Read-only deploy key on the host. The mirror and its `.git` are root-only (no world-read). Each app gets its own copy of the four note folders in `knowledge/agent-notebook/`, without `.git`, owned by that app's user (folders `0750`, files `0640`); root streams the files and the app user writes them |
| `interoperable-context-sync.timer` | Host systemd | Periodic | Refreshes `/srv/interoperable-context/interoperable-context.json` and the read-only Hermes mount |
| `paperclip-cliphub-sync.timer` | Host systemd | Every `6` hours | Exports Paperclip org, routines, and issues to `/opt/paperclip/cliphub/` |
| `task-watchdog-deterministic` | Hermes `no-agent` cron | `:00,:30` hourly | Runs `python3 -I /opt/data/scripts/task_watchdog.py --json` (`0` LLM tokens) |
| `credential-health` | Hermes `no-agent` cron on the `verifier` profile | `15 */6 * * *` | Runs `python3 -I /opt/data/profiles/verifier/scripts/hermes_credential_health.py` (`0` LLM tokens); re-executes once under the image's graphify venv when that python3 lacks PyYAML. On by default (`vps_app_host_credential_health_enabled: true`) with `local` delivery (the same target the existing ops routine uses), and the distribution ships the copy paused. `local` stores output in the verifier profile's local cron output only and notifies nobody, so read fleet failures by hand with `--table`; the script prints the failure summary only when a check fails and exits 0, so a healthy run prints nothing |
| `usage-report` | Hermes `no-agent` cron on the `verifier` profile | `5 7 * * *` UTC | Runs `python3 -I /opt/data/profiles/verifier/scripts/hermes_usage_report.py` (`0` LLM tokens). On by default (`vps_app_host_usage_report_enabled: true`) with `local` delivery. The docker exec registration runs only when the runtime is Docker. Hermes-recorded rows are this install's counters, not the provider bill; provider-reported lines are a parsed percent and reset time, or the words `no usage endpoint`. Quota-wall rows are a count of rate-limit, 429 and allowance lines per provider and hour for the last 24 hours, and the log line itself is not printed |

Removed: `hermes-webapp-inspector.service` and `/home/hermes/data/scripts/hermes_webapp_inspector.py` (a read-only proxy holding the Webapp token for a self-admin pattern the native build replaces). The role stops, disables, and deletes both.

## Before you start

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md) is active and `vps-apply status` reports `hermes: active` with `hermes proof: pass`.
- The Hermes container image includes `/usr/bin/bwrap` (`bubblewrap 0.12.0`) and `/usr/bin/prlimit`, and Compose sets `security_opt: [no-new-privileges:true, seccomp=unconfined, systempaths=unconfined]` without `privileged: true`.
- **Exception note (`D-0013` rule 3):** Enabling `seccomp=unconfined` and `systempaths=unconfined` departs from the default Docker container profile so unprivileged `bwrap` can create user and PID namespaces inside the container. Compensating controls: `privileged: true` remains off, `no-new-privileges:true` stays enforced, host ports remain unpublished, `browser`/`code_execution`/`computer_use` stay disabled, and the VPS holds zero lab admin credentials and reaches the lab only through opt-in, `/32`-pinned, zero-trust narrow-port grants (`tcp:443` to local GPU inference and to c1's Gateway, plus optional `:53` Split DNS), with OpenBao `8200`, SSH, Proxmox, the Kubernetes API and broad LAN access denied (`D-0046` rule 3).
- Never run container test commands as `root` when touching `/opt/data/` state files (always pass `docker exec -u hermes hermes ...` so state files stay `hermes:hermes` `0600`).
- Never route any profile, fallback, delegation route, or MoA preset to `gemini-4-carbon`. `google-ai-ultra` is used for `gemini-4-neon` only; when its quota runs out, Hermes moves to the next model in the chain.
- Never change a profile, plugin, skill set, or `config.yaml` key by hand, in the Webapp, or with `docker exec ... hermes config set`. Change the files in `hosts/vps-apps/hermes/` instead (see [Native build](#native-build-declarative-profiles-skills-and-plugins)).

## Steps

1. **Apply from reviewed `main`, then prove the seven-profile build.** Run the sanctioned apply, then check the proof and the profile list, and probe each sandbox.
   why: the build and the sandbox exist only after the role applies them; a profile does not inherit `terminal.backend` from `default`, and only a live probe proves that `verifier` and `ops` cannot write.
   expect: the apply prints `changed:` lines from `Build Hermes's profiles, skills and plugins` on its first run and none on a second; `vps-apply status` prints `hermes sandbox proof: pass (7/7 profiles: terminal.backend bubblewrap, home_default_deny all)` and its `hermes secrets:` line has no base-URL variable; `hermes profile list` shows `default`, `architect`, `builder`, `verifier`, `ops`, `researcher`, `curator`; `memory.provider` is empty on `architect`, `builder`, `verifier` and `ops` and `mem0` on `default`, `researcher` and `curator`; `vps-apply status` prints `hermes-qdrant proof: pass (healthy, unauth /collections 401, authed /collections 200)` and `hermes-qdrant secrets: QDRANT__SERVICE__API_KEY`; each mem0 profile has a `0600` `mem0.json` carrying `url: "http://hermes-qdrant:6333"` + `api_key` (no `host`/`port`) and `MEM0_TELEMETRY=false` in its `0600` `.env`, with no `MEM0_API_KEY`, `MEM0_HOST`, `QDRANT_API_KEY` or `QDRANT__SERVICE__API_KEY`; `verifier` and `ops` `touch` fails "Read-only file system" and `builder`'s succeeds; no plugin folder is a symlink.

   ```bash
   sudo -n -u keys /usr/local/libexec/agent-box/vps-host.sh apply
   sudo vps-apply status | grep -E 'hermes (secrets|sandbox proof)'
   docker exec -u hermes hermes hermes profile list
   for p in default architect builder verifier ops researcher curator; do docker exec -u hermes hermes hermes -p "$p" config get memory.provider; done
   sudo find /home/hermes/data/plugins /home/hermes/data/profiles/*/plugins -maxdepth 1 -type l
   for p in default architect builder verifier ops researcher curator; do
     docker exec -u hermes hermes hermes -p "$p" chat --oneshot --query "Run a terminal command: count PIDs in /proc, try touch /etc/bwrap_probe, list /opt/data/knowledge/agent-notebook, and try touch /opt/data/workspace/repos/central-hub/SHOULD_FAIL; report each result."
   done
   ```

2. **Verify delegation through profile routes.** Ask `default` to delegate a one-line task to `builder` and a check to `verifier`.
   why: `profile_routes` is the only path between the orchestrator and the workers; a listed profile that does not exist is refused.
   expect: `hermes delegation config --show` prints `Profile routes` with `architect`, `builder`, `verifier`, `ops`, `researcher` and `curator`; the children answer, and each child session runs on its own profile's model.

   ```bash
   docker exec -u hermes hermes hermes delegation config --show
   ```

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

5. **Produce and hand off verified worktree PR bundles without placing GitHub write tokens on the VPS.** Let `builder` create a scoped worktree via `/opt/data/workspace/bin/worktree-pr.sh` (root-owned, installed by the role; it removes only a real child of `workspace/worktrees/`), run deterministic checks, emit a SHA-256 bundle in `/opt/data/workspace/pr-bundles/`, let `verifier` independently inspect the worktree and bundle, and run `handoff-pr-bundle.sh` from an authenticated lab workstation.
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

- **Deployment (zero click-ops):** change the files in `hosts/vps-apps/hermes/` or the role, pass CI and independent cross-family review, merge to `main`, then run `sudo -n -u keys /usr/local/libexec/agent-box/vps-host.sh apply`. It runs `vps-apply host <main's commit>`, which runs the role locally on the VPS. Secrets changes go through `vps-host.sh secrets`. Nothing persistent is changed with `docker exec ... hermes config set`, `hermes profile delete`, or the Webapp: the next apply puts a hand change back.
- **Rollback:** revert the commit on `main` and apply again. A profile deleted by mistake is rebuilt from its distribution on the next apply; its sessions and `MEMORY.md` are not in git and come back only from `vps-backup`.
- **Disaster recovery if Hermes is completely unavailable (proven exit path):**
  1. **Knowledge survives Hermes:** Query `/srv/interoperable-context/interoperable-context.json` directly from the host or another harness using `python3 -I hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py "<query>" --graph /srv/interoperable-context/interoperable-context.json` (zero Hermes dependency) and read canonical Git repos (`central-hub`, `central-hub-app`, `agent-notebook`).
  2. **Task state survives Hermes and Paperclip:** Export Kanban cards directly from `/home/hermes/data/kanban.db` with standard `sqlite3` (`SELECT id, status, assignee, title, summary FROM tasks;`) and recover Paperclip org/routines/issues from `/opt/paperclip/cliphub/` (`paperclip-cliphub-sync.timer` snapshots).
  3. **Skills and models stay portable:** Every operational skill uses plain YAML-frontmatter Markdown (`SKILL.md`), and any model or harness (Codex CLI, Claude Code, OpenClaw, or another agent) can resume work from `central-hub` runbooks, `agent-notebook` handoff notes, and `/home/hermes/data/workspace/pr-bundles/` without private Hermes memory.

## Known defects and unresolved limitations

- **The move to `hermes-qdrant` starts with empty collections:** what `researcher` and `curator` stored before Stage 9 stays in `/opt/data/profiles/<name>/mem0_qdrant` and is neither copied nor deleted.
- **Stage 9 is not yet proven on the host:** the image build, Qdrant under the `hermes` uid, Mem0 reading and writing on the server, the `google-ai-ultra` and Claude subscription sign-ins, and LCM-X have only been checked against stand-ins or as configuration. Mem0's `QdrantConfig` in Hermes's mem0 venv refuses a `url` without an `api_key` and accepts `host` and `port` (checked live, 2026-12-19); if Mem0's tools still fail, Hermes keeps running, and the way back is `path` in the three `mem0.json` files.
- **A rollback to Podman has no `hermes-qdrant`:** Mem0's tools fail there until the three `mem0.json` files use `path`.
- **Mem0 OSS awaits a non-ceiling A/B before any wider promotion:** `default`, `researcher` and `curator` run `memory.provider: mem0` with `openrouter/baai/bge-m3` (`1024` dims) (`mem0_add`, cross-session `mem0_search`, and `mem0_delete` were verified live on `researcher` and `curator` with local Qdrant on 2026-12-18). Do not promote it to the other four profiles without measured improvement over the built-in baseline (`<100%` baseline suite) and an independent verifier `PASS`. This rollout is an owner-directed exception to the isolated-probe-first rule in `hermes-self-engineering`; the built-in baseline stays on the other four profiles.
- **Not yet applied:** until the first `vps-host.sh apply` of this build, the host keeps its older state, and `hermes sandbox proof` can fail there on plugin symlinks or missing bind/deny settings. That failure is expected and is what the apply fixes. Both the sandbox proof and sandbox task preserve each profile's declared `memory.provider`, while `hermes-native-build.py` enforces each profile's declared value (`""` on `architect`, `builder`, `verifier`, `ops`; `mem0` on `default`, `researcher` and `curator`).
- **Checked in the Hermes source, not yet run on the host:** named profiles need no `model.base_url` for `openai-codex`, because Hermes falls back to its built-in Codex URL (`hermes_cli/runtime_provider.py` and `hermes_cli/auth_constants.py` in the image). `hermes plugins remove <name>` takes no flags and never prompts (`hermes_cli/plugins_cmd_remove.py`).
- **`default` loses its read-write `kanban/workspaces` bind:** the orchestrator is read-only by design. Kanban work that writes files runs on `builder`.
- **The usage report is not yet run on the host:** `hermes_usage_report.py` is tested against synthetic `state.db` files and a stand-in `hermes` command (`.github/hosts-check/tests/test_vps_usage_report.sh`). A live profile database and a real provider usage reading are not run from this sandbox, and the `vps-alma` rehearsal is not run here.
- **The credential health check is not yet run against live logins:** `hermes_credential_health.py` is tested against stand-in `hermes` and `claude` commands (`.github/hosts-check/tests/test_vps_credential_health.sh`). The sandbox that built it holds no profile `auth.json`, so `hermes auth status`, `hermes usage` and `claude auth status` were not run against a real login. A real `google-ai-ultra` `expires_at` line and a real Codex usage table are therefore untested shapes; both are parsed strictly and reported `unknown` when they do not match.
- **Plugins not in `hermes-pack.yaml` are left alone:** `google`, `obsidian`, and `hermes-mobile-app-connector` on `default` are neither pinned nor removed by this build. Add them to the pack or to `absent` in a follow-up.
- **Hermes Kanban `kanban_create` API omits explicit `max_retries` parameter:** Tasks created via `api_server` inherit the board default (`max_retries=2`, which is verified to stop at `2/2` `gave_up`), so callers cannot override per-task retry limits via tool arguments until upstream adds the field.
- **Container `python3 -I` lacks `PyYAML` compared to `/opt/hermes/.venv/bin/python3`:** Repo tests that invoke `python3 -I` with `import yaml` (for example `test_vps_task_watchdog.sh`) require either running via `/opt/hermes/.venv/bin/python3` or lab-side CI/handoff execution unless `PyYAML` is installed in the container system Python.
- **Docker image `venv` out-of-sync warning:** `hermes` CLI prints a non-fatal warning (`venv: out of sync with uv.lock`) until the custom Docker image artifact is rebuilt.
- **OpenClaw `OpenClaw Auditor` Paperclip agent status is `error`:** Observed in `/visibility` (`lastHeartbeatAt: 2026-12-17T04:06:34Z`); scoped to the follow-on OpenClaw remediation phase rather than Hermes.

## If it fails

- **Usage numbers look wrong or a provider line is missing:** read `docker exec -u hermes hermes python3 -I /opt/data/profiles/verifier/scripts/hermes_usage_report.py --table`. Rows marked hermes-recorded are Hermes counters, not the provider bill. A provider-reported line is either a parsed percent and reset time or the words `no usage endpoint`.
- **Sandbox probe fails (`bwrap` permission error or any secret file visible under `/opt/data`):** immediately add `terminal` back to `agent.disabled_toolsets` in `/home/hermes/data/config.yaml` and affected profile configs, restart `hermes`, and verify `security_opt` in `hosts/vps-apps/compose.yaml` before re-enabling.
- **Bridge unreachable on `127.0.0.1:8649` after `hermes` restart:** check `systemctl status paperclip-delegation-bridge.service` and `journalctl -u paperclip-delegation-bridge.service -n 50`; if an older unsupervised process still holds `:8649` inside the container, terminate that PID as `hermes` and restart the systemd unit.
- **`task-watchdog-deterministic` reports `Permission denied` on `/opt/data/task-watchdog/state.json`:** verify ownership (`chown -R hermes:hermes /home/hermes/data/task-watchdog`) and re-run with `docker exec -u hermes hermes python3 -I /opt/data/scripts/task_watchdog.py --json`.
- **`credential-health` reports a failure:** the job's delivery is `local`, which stores output in the verifier profile's local cron output only; read fleet failures with `docker exec -u hermes hermes python3 -I /opt/data/profiles/verifier/scripts/hermes_credential_health.py --table`, then read the fix command it prints and run that command as the owner. It never prints a token. A `credential` failure on `openai-codex`, `xai-oauth` or `google-ai-ultra` is `hermes -p <profile> auth add <provider> --type oauth`; a `claude` failure is `HOME=/opt/data/profiles/<profile>/home claude auth login --claudeai` (for `default`, `HOME=/opt/data/home`); a `quota` failure waits for the window or adds another login; a `fallback-family` failure means `verifier`'s fallback uses the model family `builder` runs, so change `hosts/vps-apps/hermes/profiles/verifier/config.yaml` and apply. An `unknown` row is a check the tool could not answer, not a pass.
- **`Build Hermes's profiles, skills and plugins` fails:** the task prints the failing step (`hermes profile install`, `plugins install <catalog> --ref <sha>`, or a profile that did not settle in 180 s). Fix the file in `hosts/vps-apps/hermes/`, merge, and apply again; do not finish the step by hand on the host.
- **`hermes sandbox proof: FAIL (...; <profile>: plugin)` or `backend`/`cwd`/`home_default_deny`:** a profile has a plugin symlink or misses a bubblewrap setting. Run `vps-host.sh apply` again; the role installs `bubblewrap` natively and restores `terminal.backend: bubblewrap`, the shared cwd and `home_default_deny: all`.
- **`Build Hermes's profiles, skills and plugins` stops on `mem0.json` or `MEM0_TELEMETRY`:** a declared `mem0.json` (`default`, `researcher` or `curator`) is missing, not valid JSON, not `mode: oss`, carries a cloud `api_key`/`host`, names a model URL other than OmniRoute or a Qdrant server other than `host: "hermes-qdrant"`, `port: 6333`, names another profile's collection, sets `url`, or both or neither of `path` and `host`/`port`, or adds any other `oss.vector_store` key such as `port`, `https` or `client`; or the mem0 plugin pin does not match those profiles. Fix the git file, merge, and apply again; do not create `mem0.json` by hand on the host.
- **`hermes-qdrant proof: FAIL`:** Hermes keeps running without Mem0 recall. Read `docker logs hermes-qdrant`; `FAIL (healthy, qdrant secrets unreadable)` means `qdrant.env` is missing/symlinked/non-regular (run `vps-apply secrets`), `FAIL (healthy, unauth /collections ...)` means the unauthenticated or authenticated `/collections` probe did not return 401/403 + 200 (key drift: run `vps-apply secrets rotate` then `vps-host.sh apply`, which re-injects the rotated key into each `mem0.json`), and a permission error means `~hermes/qdrant` is not owned by `hermes` (`0700`), which the next apply repairs.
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
