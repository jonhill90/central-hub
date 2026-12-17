---
title: Operate Hermes Agent orchestration and sandboxes on the VPS
status: tested
kind: manual
trigger: after Hermes Agent is installed on the VPS apps host, or before changing sandbox backends, profile distributions, delegation routes, MoA presets, recall plugins, or worktree PR handoff
runner: the owner, or an agent lane following D-0046
outcome: Hermes Agent runs 11 profiles (default Coordinator + 9 specialists + sandbox-auditor control), with bubblewrap@1.5.5 home_default_deny=all set in every profile and terminal.backend bubblewrap required per profile (set on 2 of 11 at the 2026-12-17 read-only config check), fail-closed central_hub_guard.sh PreToolUse shell hooks, grounded-recall semantic embeddings, memory-wiki/hermes-security/write-gate strict-FOSS plugins, Discord/Matrix profile_routes, skill bundles, named projects, Kanban, and 4 active crons
needs: the VPS apps host and Hermes Agent setup runbooks active on Docker Compose; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-hermes-agent-on-the-vps.md]
last-tested: 2026-12-17, live verification on the VPS apps host (11-profile fleet, bubblewrap@1.5.5 home_default_deny=all hardening 105->4 entries, grounded-recall semantic:used 5x speedup, fail-closed central_hub_guard.sh hook 10/10, memory-wiki 1.1.4 + hermes-security + write-gate, S0/S1/S2 skill ablation, default vs cmi context engine, live delegate_task + Kanban + 4 crons)
superseded-by:
---

# Operate Hermes Agent orchestration and sandboxes on the VPS

**Status:** tested. Verified live on the VPS apps host on 2026-12-17 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment and mobile pairing stay in [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md).

## Architecture at a glance

```mermaid
flowchart LR
  Caddy["Tailnet-only Caddy<br/>https://hermes.&lt;zone&gt;"] -->|edge-hermes :9119 / :8642| Gateway["Hermes Gateway + Memory Wiki UI<br/>11 Profiles / Python 3.14 / canary-v1.0.0"]
  Gateway -->|terminal.backend=bubblewrap| Bwrap["bubblewrap@1.5.5 (home_default_deny=all)<br/>PID ns + RO rootfs<br/>backend must be set per profile"]
  Gateway -->|pre_tool_call fail-closed| Guard["central_hub_guard.sh + security-guidance<br/>10/10 block proof (~32 ms)"]
  Gateway -->|profile_routes + Kanban| Deleg["9 Specialist Profiles<br/>architect / builder / ops / researcher / verifier<br/>knowledge-curator / ai-scout / local-fast / life-admin"]
  Gateway -->|/moa central-hub| MoA["Cross-family MoA<br/>fanout + aggregator"]
  Gateway -->|holographic + grounded-recall semantic:used| Vault["Synced Vault &amp; Curated Skills<br/>S1 4-skill tier (-22.9% input tok vs bloated)"]
  Gateway -->|worktree-pr.sh| Bundle["SHA-256 Git Bundle<br/>pulled by lab handoff script"]
```

## Measured operating profile

| Capability | Pinned component / setting | Measured behavior |
| --- | --- | --- |
| Terminal sandbox | `bubblewrap@1.5.5` (`bwrap 0.12.0`), `terminal.backend: bubblewrap`, `home_default_deny: all` set in all 11 profiles | `terminal.backend: bubblewrap` must also be set in each profile: at a read-only config check on 2026-12-17 only `default` and `builder` set it, and `builder` without it saw `9` secret file names. Where it is set, a live turn confirmed `PID_COUNT=2–5`, read-only `/etc`, and **`home_default_deny: all`** reduced named-profile visible `/opt/data` entries from `105` -> `4` (`0` secret files visible) without `privileged: true` |
| Specialist fleet (`11` profiles) | `default` Coordinator + `architect`, `builder`, `ops`, `researcher`, `verifier`, `knowledge-curator`, `ai-scout`, `local-fast` (`auto/fast` `0.75 s`), `life-admin`, `sandbox-auditor@1.0.0` | All `11` profiles running under s6 supervision with `.no-bundled-skills`, tailored `USER.md`/`SOUL.md`, `0600` per-profile `.env` (`OPENAI_API_KEY` scoped for `build_profile_secret_scope()`), `4` skill bundles, and `3` named projects |
| Fail-closed shell hook & security | `/opt/data/hooks/central_hub_guard.sh` (`fail_closed: true`, allowlisted on all 10 working profiles) + `security-guidance` + `hermes-security` + `write-gate` | `central_hub_guard.sh` passed `10/10` (`~32 ms`, exit `2` blocking `.env`, `secrets.env`, SSH keys, `rm -rf /`, `hill90-app` PRs); `hermes security audit` scanned `158` components with `0` findings; `hermes approvals test` hardline-denied `rm -rf /` (`exit 3`) |
| Role delegation, Kanban & channels | `advanced-delegation@1.2.1` (`profile_routes` for all 9 specialists), `gateway.profile_routes` (7 Discord + Matrix rooms), `4` active crons, `/moa central-hub` | Live `delegate_task` (`default -> verifier`, `10.5 s`), live Kanban auto-dispatch (`done`), `hermes cron doctor: 0 issues`, and `memory-wiki 1.1.4` (MIT, `5` FastAPI dashboard routes, `0` extra tools/prompt bloat) |
| Skills & context-engine ablation | Curated `S1` (`4` skills) + `context.engine: default` (keep `cmi` off for short `<=10`-call turns) | Live ablation: `S1` (`3/3` skill-grounded, `85.5k` input tok, `100.9 s`) beat `S0` (`1/3`, `315.3k` tok) and matched `S2` with `51` skills (`3/3`) at lower cost (`S2` used `+29.6%` input tok and took `+37.5%` longer); `cmi v1.12.4` (MIT) added `+6` tools (`+7.9 KB`), folded `0` tokens on 3-turn sessions, and cost `+25.2%` tokens / `+56.2%` latency |
| Recall & memory stack | `holographic` (bi-temporal SQLite) + `grounded-recall` (`semantic: used`, `5x` search speedup `2576 ms -> 458 ms`, `semantic_candidates: 8`) | Named profiles require per-profile `0600` `.env` `OPENAI_API_KEY` for `semantic: used` (`1,470 ms`); pair with calibrated abstention gating and `skill_view` canonical playbook reads |
| Memory bake-off (`M0`–`M7`, 2026-12-17) | Eight live configurations on one model, five tasks (recall, overwrite, distractor, vault synthesis, abstention), one run each | Built-in `MEMORY.md` (`M1`) scored `4/5` with the fewest tokens of the top group (`15,064`) and the lowest latency (`8.7 s` mean); `holographic`, `chronicle`, `birkin-mnemosyne` and the full hybrid also scored `4/5` at `2.6x`–`6.0x` the tokens; only semantic `grounded-recall` passed vault synthesis (`3/5` overall), and it fell back from semantic to lexical on `7/9` turns under its `1.5 s` cap; no memory scored `1/5` |
| Per-role calibration (2026-12-17) | One role-specific prompt with fixed string checks per specialist, `9` Hermes and `8` OpenClaw | `16/17` after fixes (first run `15/17`); the one remaining failure is Hermes `builder`, whose sandbox probe exposed the unset `terminal.backend` above |
| Non-interactive CLI | `hermes --usage-file ... chat --query-file ... --oneshot --format stream-json` | Reliable automation; parse final `result.text` and `result.tokens` rather than concatenating raw stream chunks |
| Worktree PR handoff | `/opt/data/workspace/bin/worktree-pr.sh` + local read-only mirror | Emits SHA-256 checksummed `git bundle`, `git format-patch`, and `pr-manifest.json` with zero GitHub write token on the VPS (`D-0046` rule 3) |
| Skills and voice | `/opt/data/skills/` + Caddy `/gateway` route on port `8642` | Serves authenticated mobile and voice sessions behind `100.64.0.0/10` |

## Before you start

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md) is active and `vps-apply status` reports `hermes: active` with `hermes proof: pass`.
- The Hermes container image includes `/usr/bin/bwrap` (`bubblewrap 0.12.0`) and `/usr/bin/prlimit`, and Compose sets `security_opt: [no-new-privileges:true, seccomp=unconfined, systempaths=unconfined]` without `privileged: true`.
- **Exception note (`D-0013` rule 3):** Enabling `seccomp=unconfined` and `systempaths=unconfined` departs from the default Docker container profile so unprivileged `bwrap` can create user and PID namespaces inside the container. Compensating controls: `privileged: true` remains off, `no-new-privileges:true` stays enforced, host ports remain unpublished, `browser`/`code_execution`/`computer_use` stay disabled, and the VPS holds zero lab admin credentials and reaches the lab only through opt-in, `/32`-pinned, zero-trust narrow-port grants (`tcp:443` to local GPU inference and to c1's Gateway, plus optional `:53` Split DNS), with OpenBao `8200`, SSH, Proxmox, the Kubernetes API and broad LAN access denied (`D-0046` rule 3).
- Never route any profile, delegation route, or MoA preset to `gemini-4-carbon`.

## Steps

1. **Verify the `bubblewrap@1.5.5` sandbox boundary.** Run a live Hermes terminal probe inside the container to confirm namespace, rootfs, and `HERMES_HOME` isolation.
   why: D-0046 rule 9 requires a live sandbox proof before keeping `terminal` enabled on the VPS.
   expect: every profile's `config.yaml` sets `terminal.backend: bubblewrap` (a profile does not inherit it from `default`), `PID_COUNT` is small (2 to 5 inside the fresh PID namespace), `touch /etc/bwrap_probe` fails with `Read-only file system`, no secret file is visible under `/opt/data` (a named profile shows only `.local`, `installs`, `profiles` and `workspace`; the default profile shows only public overlay folders), and working directory is `/var/tmp/hermes-sandbox-work`.

   ```bash
   docker exec hermes hermes plugins list
   docker exec hermes hermes chat --oneshot --query "Run a terminal command to check PID count in /proc, attempt touch /etc/bwrap_probe, count entries in /opt/data, and print pwd."
   ```

2. **Manage profile distributions (`sandbox-auditor`) and `advanced-delegation`.** Inspect installed profiles and delegation routes after any model or role update.
   why: separating `builder`, `verifier`, `researcher`, `architect`, `ops`, and `sandbox-auditor` prevents homogeneous single-model failure modes.
   expect: `hermes profile list` shows `sandbox-auditor`, and `hermes delegation config --show` lists `profile_routes` with all nine specialist routes active.

   ```bash
   docker exec hermes hermes profile list
   docker exec hermes hermes profile info sandbox-auditor
   docker exec hermes hermes delegation config --show
   ```

3. **Verify the `/moa` synthesis preset.** Confirm the `central-hub` Mixture-of-Agents preset fans out across distinct model families before using `/moa` for architecture reviews.
   why: cross-family fanout catches single-family blind spots while keeping final synthesis concise.
   expect: `hermes moa list` displays `central-hub` with distinct reference models and an active non-carbon aggregator.

   ```bash
   docker exec hermes hermes moa list
   ```

4. **Guard against the `grounded-recall` and `holographic` `0/8` abstention trap.** Treat both plugins as fast recall candidates rather than sole sources of truth, and read canonical synced playbook notes through `skill_view` (`references/2026121602192705.md`) rather than attempting to open `/opt/data/knowledge/agent-notebook` inside the `bubblewrap` sandbox (which intentionally masks `HERMES_HOME` `/opt/data`).
   why: head-to-head recall testing measured `8/8` positive recall for both plugins (`2.35 ms` p50 on `holographic`, `384.3 ms` on `grounded-recall`) but `0/8` adversarial abstention, and `grounded-recall` leaked superseded V1 values on `5/8` update cases. Syncing authoritative playbook references into `/opt/data/skills/<skill>/references/` via `agent-notebook-sync.service` lets Hermes read the exact canonical file outside `bubblewrap` without weakening `/opt/data` isolation.
   expect: answers to unknown or superseded queries abstain cleanly instead of returning low-relevance chunks, `skill_view` returns the synced canonical playbook verbatim, and `ls -A /opt/data` inside `bubblewrap` shows no secret file and no `knowledge` folder.

5. **Run non-interactive automation with safe CLI flags.** Always pass top-level `--usage-file <path>` before `chat`, followed by `--query-file` (or stdin) with `--oneshot --format stream-json`, and parse the final `result` record.
   why: `--usage-file` is a top-level `hermes` option, and concatenating incremental `stream-json` chunks caused syntax truncation and missing token telemetry during multi-trial benchmarks; reading the final `result.text` and `result.tokens` fields eliminated truncation.
   expect: exit code `0`, complete JSON result record, and non-zero token usage written to the `--usage-file` path.

   ```bash
   docker exec -i hermes hermes \
     --usage-file /tmp/usage.json \
     chat \
     --query-file /tmp/prompt.txt \
     --oneshot \
     --format stream-json
   ```

6. **Produce a verified worktree PR bundle without placing GitHub write tokens on the VPS.** Create a scoped git worktree from the local read-only mirror, run repo checks, emit a SHA-256 bundle with `worktree-pr.sh`, and pull/verify/push from an authenticated lab workstation.
   why: `D-0046` rule 3 keeps the VPS free of GitHub write credentials; checksummed bundles preserve full reviewability and reproducible re-testing on the lab side.
   expect: `worktree-pr.sh` writes `<bundle-id>.bundle`, `*.patch`, `pr-manifest.json`, and `SHA256SUMS`, and the lab handoff script verifies every checksum and re-runs repo tests before opening the PR.

7. **Sync skills, playbook references, and mobile/voice gateway profiles.** Keep `/opt/data/skills/` readable by `hermes:hermes` (including the `central-hub-orchestration` skill pointer and auto-synced read-only `references/` playbook mirror populated by `agent-notebook-sync.service`) and confirm `/gateway/health` over tailnet HTTPS after any skill or profile update.
   why: mobile and voice clients share the container's `/opt/data/skills/` directory and authenticated `/gateway` route on port `8642`.
   expect: `GET https://hermes.<zone>/gateway/health` returns `200` over the tailnet, while unauthenticated `GET /gateway/v1/capabilities` rejects with `401`.

## If it fails

- **Sandbox probe fails (`bwrap` permission error or any secret file visible under `/opt/data`):** immediately add `terminal` back to `agent.disabled_toolsets` in `~hermes/data/config.yaml`, restart `hermes`, and verify `security_opt` in `hosts/vps-apps/compose.yaml` before re-enabling.
- **Delegation or `/moa` returns provider errors:** check [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md) to verify OmniRoute health and official-CLI auth state without printing tokens.
- **Stale recall answer appears:** trigger `systemctl start agent-notebook-sync.service` on `<vps-host>`, confirm the updated note timestamp under `/home/hermes/data/knowledge/agent-notebook/`, and bypass `grounded-recall` for superseded records.

## Afterwards

- Record sandbox, delegation, or CLI verification outputs in the relevant task evidence JSON or notebook note without pasting secrets or private host values.
- Keep `set-up-hermes-agent-on-the-vps.md` and this runbook updated in place whenever image pins, sandbox flags, or gateway ports change (`D-0006`).

## Related

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [D-0046: VPS apps in Docker Compose behind tailnet-only Caddy](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md)
