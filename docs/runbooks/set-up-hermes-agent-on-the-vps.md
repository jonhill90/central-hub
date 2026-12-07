---
title: Set up Hermes Agent on the VPS
status: draft
kind: automated
trigger: once, after the VPS apps host is built and D-0046 is accepted; again after a change to Hermes Agent's unit file
runner: the pipeline job .github/workflows/lab-vps-host.yml on the agent box's runner, through the box's `vps-host` wrapper
outcome: Hermes Agent's gateway runs as a rootless Quadlet unit of Linux user `hermes` with no published port and no dashboard, and reaches only OmniRoute, with its own OmniRoute API key
needs: the VPS apps host runbook done through its step 5, with OmniRoute active; D-0046 accepted; the private inventory value of that runbook
private-values: [vps-name]
files: [hosts/vps-apps/hermes/hermes.container, hosts/ansible/roles/vps_app_host/, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md]
last-tested: not yet run
superseded-by:
---

# Set up Hermes Agent on the VPS

**Status:** draft, not run. Written on 2026-11-28 from the unit file on `main`, [D-0046](../decisions/README.md) (still proposed), and Hermes Agent's README and docs ([README](https://github.com/NousResearch/hermes-agent), [Docker](https://hermes-agent.nousresearch.com/docs/user-guide/docker), [security](https://hermes-agent.nousresearch.com/docs/user-guide/security), [providers](https://hermes-agent.nousresearch.com/docs/integrations/providers)). The VPS was measured the same day: the user, linger and unit file exist, the unit is inactive, and no `secrets.env` exists. Updated on 2026-11-30 for slice VPS-2 from Hermes Agent's source at tag `v0.23.1` (`gateway/run_bootstrap.py`, `gateway/run_startup.py`, `hermes_cli/runtime_provider_backends.py`, `toolsets.py`, `docker/stage2-hook.sh`), checked only by the unit test `.github/hosts-check/tests/test_vps_apply.sh` against a stand-in OmniRoute. Anything marked *not tested* has not been seen working on the VPS.

## What it builds

- **Hermes Agent's gateway**, MIT, from the image `docker.io/nousresearch/hermes-agent`, pinned by digest. It runs under user `hermes` in rootless Podman with a 4 GiB memory cap and browser tools off (D-0046 rules 1 and 2). Data lives in `~/data`, mounted at the image's `/opt/data`.
- **No published port and no dashboard.** The image exposes none, and `HERMES_DASHBOARD` stays unset. Hermes's own docs say its dashboard fails closed on a non-loopback bind without an auth provider and tie exposed dashboards to a June 2026 attack campaign, so a dashboard is a separate decision, not part of this runbook.
- **The long-running command.** The unit sets `Exec=gateway run --replace`, the command Hermes's Docker page runs plus `--replace`, which takes over from a gateway PID left in `/opt/data` by an earlier start instead of refusing to start. With no chat platform set up, v0.23.1's gateway logs `No messaging platforms enabled.` and keeps running for cron jobs; it does not exit, so no API server (`API_SERVER_ENABLED`) is switched on and nothing listens. *Not tested:* the first start shows whether the image's entrypoint takes it as written.
- **A route to OmniRoute and nothing else on the host.** The unit sets `Network=pasta:-T,20128`: pasta forwards only the container's loopback port 20128 to the host's `127.0.0.1:20128` (OmniRoute). Valkey's 6379 and OpenClaw's 18789 are not forwarded. *Not tested on the VPS.*
- **Its own OmniRoute API key.** `vps-apply secrets` mints a key named `hermes-vps` over OmniRoute's loopback management API, as for [OpenClaw](set-up-openclaw-on-the-vps.md), and writes only `OPENAI_API_KEY` and `OPENAI_BASE_URL=http://127.0.0.1:20128/v1` to `~hermes/.config/vps-apps/secrets.env` (mode 0600). The key never leaves the VPS and is never printed.
- **A first-start config, written once.** If `~hermes/data/config.yaml` does not exist, `vps-apply secrets` writes it (mode 0600): `model.provider: custom`, `model.base_url: http://127.0.0.1:20128/v1`, `model.default: auto` and `model.key_env: OPENAI_API_KEY`, so the key is read from the environment and is not in the file; and `agent.disabled_toolsets: [browser, terminal, code_execution, computer_use]`. An existing file is never overwritten. It must exist before the first start: the image's boot hook copies its own example config (OpenRouter) into `/opt/data` when none is there, and makes the file its in-container user's.
- **No chat channel, no Nous Portal.** D-0046 rule 1 rules out a Nous Portal subscription, and rule 6 (J4) gives no bot token at first. The model comes from an API key through OmniRoute.

## Before you start

- The [VPS apps host runbook](set-up-the-vps-app-host.md) is done through its step 5, and `vps-apply status` shows `omniroute: active` and `omniroute proof: pass`.
- D-0046 is accepted. A model answers only once OmniRoute has the owner's provider key (S6 and S7). Until `secrets.env` exists, the unit skips itself.
- The image digest is at least two weeks old (STD-0003 rule 1). The file's digest is v0.23.1 (built 2026-11-10, checked on Docker Hub on 2026-11-28); check for a newer release as in step 1.

## Steps

1. **Check the pin.** Read the image's newest tag and date on Docker Hub. If one is at least two weeks old, change `Image=` and its comment in `hosts/vps-apps/hermes/hermes.container` by pull request.
   expect: the merged file names one digest and its release date.
2. **Apply the host role.** Start `lab-vps-host` with action `apply`.
   expect: `failed=0`; the unit file on the VPS matches `main`.
3. **Give it its model.** Start `lab-vps-host` with action `secrets` (`vps-apply secrets`, as user `deploy`).
   expect: `vps-apply: hermes secrets: made OPENAI_API_KEY, OPENAI_BASE_URL; config.yaml: written`. If OmniRoute is not active yet, the line `skipped openclaw, hermes (omniroute not active yet)` and success; run it again once OmniRoute runs. A second run keeps the key and the config. *Not yet run on the VPS.*
4. **Start the unit.** Start `lab-vps-host` with action `apply`. The role starts `hermes.service` only once its `secrets.env` sets `OPENAI_API_KEY` and `OPENAI_BASE_URL` (names only, with `no_log`).
   expect: `vps-apply status` prints `hermes secrets: OPENAI_API_KEY, OPENAI_BASE_URL` and `hermes: active`. *Not yet run on the VPS.*
5. **Check what it keeps.** Hermes learns skills and memory into `~/data`. That folder is the app's whole state; include it in the VPS's backup plan before anyone relies on it. *No backup of the VPS is set up by this runbook.*

## Proofs

- `ss -tlnH` on the VPS shows no new listener, and the apply's last task fails if any port other than 22 listens publicly.
- `podman inspect hermes` as user `hermes` shows the 4 GiB limit and the pasta network with `-T,20128`. *Not tested.*
- From inside the container, `127.0.0.1:20128` answers and `127.0.0.1:6379` and `127.0.0.1:18789` are refused. *Not tested.*
- The gateway's log shows `No messaging platforms enabled.` and the unit stays `active` past a restart. *Not tested.*
- A one-shot prompt through the gateway gets a reply from the provider. *Not tested.*
- Tools: Hermes runs commands on the host unless a container backend is set, and its docs list command approval and container isolation. Which of its terminal backends is safe inside this unit is open; it gets its own proof like OpenClaw's rule 9 before any tool is switched on. *Not run.*

## Way back

- To stop it: `systemctl --user stop hermes` as user `hermes`; the data stays.
- To undo a unit change, revert the file and start `apply`.
- To remove it, the owner deletes the user (a delete). The VPS itself is never torn down (D-0046 rule 10).

## Related

- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md)
