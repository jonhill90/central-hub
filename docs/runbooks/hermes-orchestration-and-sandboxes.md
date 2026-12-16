---
title: Operate Hermes Agent orchestration and sandboxes on the VPS
status: tested
kind: manual
trigger: after Hermes Agent is installed on the VPS apps host, or before changing sandbox backends, profile distributions, delegation routes, MoA presets, recall plugins, or worktree PR handoff
runner: the owner, or an agent lane following D-0046
outcome: Hermes Agent runs tool execution inside the bubblewrap@1.5.5 namespace sandbox with verified PID, rootfs, and HERMES_HOME isolation; profile distributions, advanced-delegation, MoA synthesis, non-interactive CLI automation, worktree PR bundle handoff, and skills are verified live
needs: the VPS apps host and Hermes Agent setup runbooks active on Docker Compose; D-0046 accepted; Tailscale SSH access to <vps-host>
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md, docs/runbooks/set-up-hermes-agent-on-the-vps.md]
last-tested: 2026-12-16, live verification on the VPS apps host (bubblewrap@1.5.5 PID/rootfs/HERMES_HOME isolation, sandbox-auditor@1.0.0, advanced-delegation@1.2.1, central-hub MoA preset, worktree PR bundle handoff, and recall bake-off)
superseded-by:
---

# Operate Hermes Agent orchestration and sandboxes on the VPS

**Status:** tested. Verified live on the VPS apps host on 2026-12-16 under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) and [D-0026](../decisions/0026-tell-documentation-from-knowledge.md). Base container deployment and mobile pairing stay in [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md).

## Architecture at a glance

```mermaid
flowchart LR
  Caddy["Tailnet-only Caddy<br/>https://hermes.&lt;zone&gt;"] -->|edge-hermes :9119 / :8642| Gateway["Hermes Gateway<br/>Python 3.14 / canary-v1.0.0"]
  Gateway -->|terminal.backend=bubblewrap| Bwrap["bubblewrap@1.5.5<br/>PID ns + RO rootfs + hidden HERMES_HOME"]
  Gateway -->|profile_routes| Deleg["advanced-delegation@1.2.1<br/>builder / verifier / researcher / architect / ops"]
  Gateway -->|/moa central-hub| MoA["Cross-family MoA<br/>fanout + aggregator"]
  Gateway -->|skill_view references/ + grounded-recall| Vault["Synced Playbook References<br/>&amp; /opt/data/skills (HERMES_HOME masked in bwrap)"]
  Gateway -->|worktree-pr.sh| Bundle["SHA-256 Git Bundle<br/>pulled by lab handoff script"]
```

## Measured operating profile

| Capability | Pinned component / setting | Measured behavior |
| --- | --- | --- |
| Terminal sandbox | `bubblewrap@1.5.5` (`bwrap 0.12.0`), `terminal.backend: bubblewrap`, `terminal.cwd: /var/tmp/hermes-sandbox-work` | Live turn confirmed `PID_COUNT=5`, read-only `/etc`, `HERMES_HOME_ENTRIES=0` without `privileged: true` |
| Profile distribution | `sandbox-auditor@1.0.0` installed under `/opt/data/profiles/sandbox-auditor` | Installed via `hermes profile install`, verified via `hermes profile info` and live turn |
| Role delegation | `advanced-delegation@1.2.1` (`backend: profile_routes`) | Routes `builder`, `verifier`, `researcher`, `architect`, and `ops` cleanly across distinct role profiles |
| Multi-model synthesis | `/moa` preset `central-hub` (`fanout: user_turn`) | Fans out across independent model families and aggregates into a single concise verdict |
| Recall plugins | `grounded-recall` and `holographic` | Both scored `8/8` recall (`2.35 ms` p50 for `holographic`, `384.3 ms` for `grounded-recall`), but both scored `0/8` abstention (`grounded-recall` leaked stale facts on `5/8` partial + `3/8` miss); pair with calibrated abstention gating |
| Non-interactive CLI | `hermes --usage-file ... chat --query-file ... --oneshot --format stream-json` | Reliable automation; parse final `result.text` and `result.tokens` rather than concatenating raw stream chunks |
| Worktree PR handoff | `/opt/data/workspace/bin/worktree-pr.sh` + local read-only mirror | Emits SHA-256 checksummed `git bundle`, `git format-patch`, and `pr-manifest.json` with zero GitHub write token on the VPS (`D-0046` rule 3) |
| Skills and voice | `/opt/data/skills/` + Caddy `/gateway` route on port `8642` | Serves authenticated mobile and voice sessions behind `100.64.0.0/10` |

## Before you start

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md) is active and `vps-apply status` reports `hermes: active` with `hermes proof: pass`.
- The Hermes container image includes `/usr/bin/bwrap` (`bubblewrap 0.12.0`) and `/usr/bin/prlimit`, and Compose sets `security_opt: [no-new-privileges:true, seccomp=unconfined, systempaths=unconfined]` without `privileged: true`.
- **Exception note (`D-0013` rule 3):** Enabling `seccomp=unconfined` and `systempaths=unconfined` departs from the default Docker container profile so unprivileged `bwrap` can create user and PID namespaces inside the container. Compensating controls: `privileged: true` remains off, `no-new-privileges:true` stays enforced, host ports remain unpublished, `browser`/`code_execution`/`computer_use` stay disabled, and the VPS stays lab-blind (`D-0046` rule 3).
- Never route any profile, delegation route, or MoA preset to `gemini-4-carbon`.

## Steps

1. **Verify the `bubblewrap@1.5.5` sandbox boundary.** Run a live Hermes terminal probe inside the container to confirm namespace, rootfs, and `HERMES_HOME` isolation.
   why: D-0046 rule 9 requires a live sandbox proof before keeping `terminal` enabled on the VPS.
   expect: `PID_COUNT` is small (5 inside the fresh PID namespace), `touch /etc/bwrap_probe` fails with `Read-only file system`, `HERMES_HOME_ENTRIES=0`, and working directory is `/var/tmp/hermes-sandbox-work`.

   ```bash
   docker exec hermes hermes plugins list
   docker exec hermes hermes chat --oneshot --query "Run a terminal command to check PID count in /proc, attempt touch /etc/bwrap_probe, count entries in /opt/data, and print pwd."
   ```

2. **Manage profile distributions (`sandbox-auditor`) and `advanced-delegation`.** Inspect installed profiles and delegation routes after any model or role update.
   why: separating `builder`, `verifier`, `researcher`, `architect`, `ops`, and `sandbox-auditor` prevents homogeneous single-model failure modes.
   expect: `hermes profile list` shows `sandbox-auditor`, and `hermes delegation config --show` lists `profile_routes` with all five specialist routes active.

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

4. **Guard against the `grounded-recall` and `holographic` `0/8` abstention trap.** Treat both plugins as fast recall candidates rather than sole sources of truth, and read canonical synced playbook notes through `skill_view` (`references/2026121602192705.md`) rather than attempting to open `/opt/data/knowledge/agent-notebook` inside the `bubblewrap` sandbox (which intentionally masks `HERMES_HOME` `/opt/data` with `HERMES_HOME_ENTRIES=0`).
   why: head-to-head recall testing measured `8/8` positive recall for both plugins (`2.35 ms` p50 on `holographic`, `384.3 ms` on `grounded-recall`) but `0/8` adversarial abstention, and `grounded-recall` leaked superseded V1 values on `5/8` update cases. Syncing authoritative playbook references into `/opt/data/skills/<skill>/references/` via `agent-notebook-sync.service` lets Hermes read the exact canonical file outside `bubblewrap` without weakening `/opt/data` isolation.
   expect: answers to unknown or superseded queries abstain cleanly instead of returning low-relevance chunks, `skill_view` returns the synced canonical playbook verbatim, and `ls -A /opt/data` inside `bubblewrap` stays `0`.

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

- **Sandbox probe fails (`bwrap` permission error or `HERMES_HOME_ENTRIES > 0`):** immediately add `terminal` back to `agent.disabled_toolsets` in `~hermes/data/config.yaml`, restart `hermes`, and verify `security_opt` in `hosts/vps-apps/compose.yaml` before re-enabling.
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
