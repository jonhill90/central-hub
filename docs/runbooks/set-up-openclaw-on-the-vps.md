---
title: Set up OpenClaw on the VPS
status: tested
kind: automated
trigger: once, after the VPS apps host is built and D-0046 is accepted; again after a change to OpenClaw's service definition in compose.yaml or Caddy's apps.caddy
runner: the pipeline job .github/workflows/lab-vps-host.yml on the agent box's runner, through the box's `vps-host` wrapper
outcome: OpenClaw's gateway runs in Docker Compose project `vps-apps` under Linux user `openclaw` behind tailnet-only Caddy (`edge-openclaw`), reaches OmniRoute (`llm-openclaw`) and Paperclip (`paperclip-openclaw`), sends no update check or telemetry, and serves its configured agents (`main`, `builder`, `reviewer`)
needs: the VPS apps host runbook active on Docker Compose with OmniRoute and Caddy passing; D-0046 accepted; the private inventory value of that runbook
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/caddy/apps.caddy, hosts/vps-apps/openclaw/openclaw.container, hosts/ansible/roles/vps_app_host/, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md]
last-tested: 2026-12-13, vps-apply host and status on the VPS at central-hub ebedf353ded7 (openclaw active, healthz 200, agents main/builder/reviewer ready, paperclip-api:3100/api/health HTTP 200)
superseded-by:
---

# Set up OpenClaw on the VPS

**Status:** draft, not run. Written on 2026-11-28 from the unit file on `main`, [D-0046](../decisions/README.md) (still proposed), and OpenClaw's README and docs ([README](https://github.com/openclaw/openclaw), [Docker](https://docs.openclaw.ai/install/docker), [telemetry](https://docs.openclaw.ai/gateway/telemetry)). The VPS itself was measured the same day: the user, linger and unit file exist, the unit is inactive, and no `secrets.env` exists. Updated on 2026-11-30 for slice VPS-2: the route to OmniRoute, its own OmniRoute key, the first-start config and the health proof, read from OpenClaw's docs and source at tag `v2026.11.3` and OmniRoute's at `v3.8.53`, and checked only by the unit test `.github/hosts-check/tests/test_vps_apply.sh` against a stand-in OmniRoute. Anything marked *not tested* below has not been seen working on the VPS.

## What it builds

- **OpenClaw's gateway**, MIT with no paid tier, from OpenClaw's own image `ghcr.io/openclaw/openclaw`, pinned by digest in the unit file. It runs under user `openclaw` in rootless Podman with a 3 GiB memory cap (D-0046 rules 1 and 2).
- **One published port**, `127.0.0.1:18789`, on the VPS. Nothing listens on a public address (D-0046 rule 3).
- **A route to OmniRoute and nothing else on the host.** The unit sets `Network=pasta:-T,20128`: pasta forwards only the container's loopback port 20128 to the host's `127.0.0.1:20128`, where OmniRoute listens, so `http://127.0.0.1:20128/v1` inside the container is OmniRoute. Valkey's 6379 is not forwarded, so OpenClaw cannot reach it (D-0046 rule 9). *Not tested on the VPS.*
- **Its own OmniRoute API key.** `vps-apply secrets` signs in to OmniRoute's management API on the VPS's loopback with OmniRoute's `INITIAL_PASSWORD` and asks `POST /api/keys` for a key named `openclaw-vps`. The key never leaves the VPS and is never printed: it goes only into `~openclaw/.config/vps-apps/secrets.env` (mode 0600), as `OMNIROUTE_API_KEY` and as `OPENAI_API_KEY`, next to `OPENAI_BASE_URL=http://127.0.0.1:20128/v1` and a made `OPENCLAW_GATEWAY_TOKEN`. The owner's provider key stays in OmniRoute; OpenClaw never holds it.
- **A first-start config, written once.** If `~openclaw/data/openclaw.json` does not exist, `vps-apply secrets` writes it (mode 0600): gateway `mode: local`, `bind: lan`, `auth.mode: token` with no token in the file (the gateway reads `OPENCLAW_GATEWAY_TOKEN` when `gateway.auth.token` is unset), the dashboard's allowed origins `http://localhost:18789` and `http://127.0.0.1:18789`, and one provider `omniroute` (`api: openai-completions`, `apiKey: "${OMNIROUTE_API_KEY}"`, model `auto`). An existing file is never overwritten, so the owner's edits stay.
- **No update check and no telemetry.** OpenClaw checks for updates daily and reports version and platform by default. The unit sets `OPENCLAW_NO_AUTO_UPDATE=1` and `DO_NOT_TRACK=1`, the two switches its docs name. *Not tested* against a running gateway.
- **Tools off.** OpenClaw runs tools on the host unless sandboxing is set up, so they stay off until the sandbox proof of D-0046 rule 9. The first-start config sets `tools.deny: ["*"]`, `tools.elevated.enabled: false` and `agents.defaults.sandbox.mode: off`. *Not tested* against a running gateway.
- **No chat channel.** D-0046 rule 6 (J4) gives no bot token at first. Direct-message channels pair unknown senders by default, so adding one later is its own step.

## Before you start

- The [VPS apps host runbook](set-up-the-vps-app-host.md) is done through its step 5, so `vps-apply status` reports `valkey proof: pass`, `omniroute: active` and `omniroute proof: pass`.
- D-0046 is accepted. OpenClaw needs no provider key of its own: it gets an OmniRoute key, and a model answers only once OmniRoute has the owner's provider key (S6 and S7). Until `secrets.env` exists, the unit skips itself (`ConditionPathExists` on `secrets.env`).
- The image digest is at least two weeks old (STD-0003 rule 1). The digest in the file is release 2026.11.3 (built 2026-11-10, checked on ghcr.io on 2026-11-28). Check for a newer one that passes the rule before the first start and change the digest by pull request.

## Steps

1. **Check the pin.** Read the image's newest release tag and date on [GitHub Container Registry](https://github.com/openclaw/openclaw/pkgs/container/openclaw). If one is at least two weeks old, change the `Image=` digest and the version comment in `hosts/vps-apps/openclaw/openclaw.container` by pull request.
   why: the pin is the only thing that decides which code runs as `openclaw`, and the VPS never builds.
   expect: the merged file names one digest and its release date.
2. **Apply the host role.** Start `lab-vps-host` with action `apply`.
   why: every apply copies the unit file to the user's `~/.config/containers/systemd/` and fails if the generated service has no `--memory` cap.
   expect: the job's log shows the playbook with `failed=0`; the unit file on the VPS matches `main`.
3. **Make its secrets.** Start `lab-vps-host` with action `secrets` (`vps-apply secrets`, as user `deploy`).
   why: OpenClaw's OmniRoute key can only be made while OmniRoute runs, so an S5 run before OmniRoute's first start skips it.
   expect: `vps-apply: openclaw secrets: made OMNIROUTE_API_KEY, OPENAI_API_KEY, OPENAI_BASE_URL, OPENCLAW_GATEWAY_TOKEN; openclaw.json: written`. If OmniRoute is not active yet: `vps-apply: secrets: skipped openclaw, hermes (omniroute not active yet)`, and `secrets` still succeeds; start OmniRoute and run it again. If OmniRoute refuses the sign-in or the key, `secrets` exits 1 and names `openclaw key`, with no value printed. A second run keeps the key and the config. *Not yet run on the VPS.*
4. **Start the unit.** Start `lab-vps-host` with action `apply`. The role starts `openclaw.service` only once its `secrets.env` sets all four names above (only the names are read, never a value, and with `no_log`).
   expect: the job's log shows `failed=0`; `vps-apply status` prints `openclaw: active`. *Not yet run on the VPS.*
5. **Open the dashboard.** The owner opens an SSH tunnel over the tailnet to `127.0.0.1:18789` and pastes the gateway token. D-0046 rule 3 chose this over Tailscale Serve. The token is `OPENCLAW_GATEWAY_TOKEN` in `~openclaw/.config/vps-apps/secrets.env`; never print it into a log. *Not tested.*

To make the key and token again, run `secrets rotate`: it makes new values for every app, restarts OpenClaw if it runs, and fails if that restart fails. The old OmniRoute key is not revoked by it; delete it in OmniRoute's dashboard. `rotate` keeps OmniRoute's `INITIAL_PASSWORD`: OmniRoute stores the hash of the password it first started with and ignores a later change to the variable, so `secrets` keeps signing in with it. To change that password, change it in OmniRoute's dashboard first, then in its `secrets.env`.

## Proofs

- `ss -tlnH` on the VPS shows 18789 only on `127.0.0.1`, and the apply's last task still fails if any port other than 22 listens publicly.
- `vps-apply status` prints `openclaw secrets: OMNIROUTE_API_KEY, OPENAI_API_KEY, OPENAI_BASE_URL, OPENCLAW_GATEWAY_TOKEN` (names only) and, while OpenClaw runs, `openclaw proof: pass (healthz 200)`: `GET /healthz` on `127.0.0.1:18789` answered 200, read with no proxy and a 5 s timeout, the body never printed. *Not yet run on the VPS.*
- `podman inspect openclaw` as user `openclaw` shows the memory limit 3 GiB, the two `Environment` values and the pasta network with `-T,20128`. *Not tested.*
- From inside the container, `127.0.0.1:20128` answers and `127.0.0.1:6379` is refused. *Not tested.*
- The sandbox proof of D-0046 rule 9, run on the rehearsal VM first: a tool call runs in a sandbox container; from inside it, the user's env file and OmniRoute's and Valkey's loopback ports cannot be reached; root's Podman holds no container. If any check fails, OpenClaw runs with tools off. *Not run.*
- A message through the dashboard gets a reply from the provider. *Not tested.*

## Way back

- To stop it: `systemctl --user stop openclaw` as user `openclaw`; the data stays in `~/data`.
- To undo a unit change, revert the file and start `apply`.
- To remove OpenClaw, the owner deletes the user; that is a delete. The VPS itself is never torn down (D-0046 rule 10).

## Related

- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
