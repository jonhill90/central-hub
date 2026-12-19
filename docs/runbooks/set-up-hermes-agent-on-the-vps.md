---
title: Set up Hermes Agent on the VPS
status: tested
kind: automated
trigger: once, after the VPS apps host is built and D-0046 is accepted; again after a change to Hermes Agent's service definition in compose.yaml or Caddy's apps.caddy
runner: the pipeline job .github/workflows/lab-vps-host.yml on the agent box's runner, through the box's `vps-host` wrapper
outcome: Hermes Agent's gateway runs in Docker Compose project `vps-apps` under Linux user `hermes` with no host port published, serves its authenticated web dashboard on container port 9119 behind tailnet-only Caddy over internal network `edge-hermes`, and reaches OmniRoute over internal network `llm-hermes` with its own OmniRoute API key
needs: the VPS apps host runbook active on Docker Compose with OmniRoute and Caddy passing; D-0046 accepted; private Split DNS and OPNsense Unbound override mapping hermes.<zone> to <vps-tailnet-ip>; the private inventory value of that runbook
private-values: [vps-name, vps-domain]
files: [hosts/vps-apps/compose.yaml, hosts/vps-apps/hermes/Dockerfile, hosts/vps-apps/caddy/apps.caddy, hosts/vps-apps/hermes/hermes.container, hosts/ansible/roles/vps_app_host/, hosts/ansible/roles/vps_app_host/files/vps-apply.py, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md]
last-tested: 2026-12-13, vps-apply host, secrets, and status on the VPS at central-hub 389b83142093 (all 7 Docker Compose services active with proof pass; authenticated Hermes web dashboard, /gateway mobile API, and persistent session cookies verified live behind tailnet-only Caddy)
superseded-by:
---

# Set up Hermes Agent on the VPS

**Status:** tested. Live on the VPS at `389b83142093` (2026-12-13) in Docker Compose project `vps-apps` behind tailnet-only Caddy, under accepted [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md). All seven Compose services (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip`, `caddy`) report `active` with `proof: pass`, and the authenticated Hermes web dashboard (`https://hermes.<zone>`) plus mobile `/gateway` API are verified live. Rootless Podman (`hosts/vps-apps/hermes/hermes.container`) stays in the repository only as the rollback path. Upstream references: Hermes Agent ([README](https://github.com/NousResearch/hermes-agent), [Docker](https://hermes-agent.nousresearch.com/docs/user-guide/docker), [security](https://hermes-agent.nousresearch.com/docs/user-guide/security), [providers](https://hermes-agent.nousresearch.com/docs/integrations/providers)) at pinned release `canary.20261210T022429Z-v1.0.0`.

## What it builds

- **Hermes Agent's gateway**, MIT, built on the VPS from `hosts/vps-apps/hermes/Dockerfile` (which pins `docker.io/nousresearch/hermes-agent` by digest at `canary.20261210T022429Z-v1.0.0`, built 2026-12-10, with explicit STD-0003 soak waiver, and installs `bubblewrap`, LGPL-2.1, the Claude Code CLI 2.1.353 and Graphify 0.9.131) and tagged locally in `hosts/vps-apps/compose.yaml` (`localhost/vps-apps/hermes:canary-20261210-03e7ba838879`). It runs in Docker Compose project `vps-apps` with a 4 GiB memory cap (`mem_limit: 4g`, `memswap_limit: 4g`), `pids_limit: 1024`, `security_opt: [no-new-privileges:true, seccomp=unconfined, systempaths=unconfined]` so unprivileged `bwrap` can create user/PID namespaces and mount `/proc`, all capabilities dropped except the five needed by `s6-overlay` to remap to `HERMES_UID`/`HERMES_GID` and drop privileges (`CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETUID`, `SETGID`, with no `SYS_ADMIN`), and browser tools off (D-0046 rules 1, 2, and 18). Data lives in `~hermes/data`, mounted at `/opt/data`.
- **Authenticated single-process gateway Webapp behind tailnet-only Caddy, no host port published.** `compose.yaml` publishes no host port for `hermes`. It omits legacy `HERMES_DASHBOARD=1` (so only the single gateway process runs) and sets `HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin`; `docker.yml` and first-start `config.yaml` enable `webapp.enabled: true`, `webapp.host: 0.0.0.0`, `webapp.port: 9119`, and `webapp.public_url: https://hermes.<zone>`. `vps-apply secrets` generates `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` on-host in `~hermes/.config/vps-apps/secrets.env` (mode 0600, owned by `hermes:hermes`), where it never leaves the VPS and is never printed. Caddy (`hosts/vps-apps/caddy/apps.caddy`) serves `https://hermes.<zone>` on `<vps-tailnet-ip>:443` only, enforces `remote_ip 100.64.0.0/10` (closing non-tailnet connections with `403`), and proxies over the internal network `edge-hermes` to `hermes-edge:9119`.
- **The long-running command.** `compose.yaml` runs `["gateway", "run", "--replace"]`, taking over from any stale gateway PID left in `/opt/data` by an earlier start and updating `~hermes/data/gateway_state.json` (`gateway_state: running`).
- **Isolated Docker networks.** `hermes` joins these Compose networks, among others: `llm-hermes` (`internal: true`, reaching OmniRoute via internal alias `omniroute-llm:20128`), `edge-hermes` (`internal: true`, where `hermes` holds alias `hermes-edge` for Caddy on port `9119`), and `egress` (`vps-egress`, `enable_icc: false`, for OAuth subscriptions and channels). It stays isolated from Valkey, OpenClaw, Paperclip, `paperclip-db`, and the home lab (D-0046 rules 3 and 15). Under a Podman rollback, `hosts/vps-apps/hermes/hermes.container` forwards only OmniRoute's loopback port (`Network=pasta:-T,20128`).
- **Its own OmniRoute API key and dashboard password.** `vps-apply secrets` mints a key named `hermes-vps` over OmniRoute's loopback management API, as for [OpenClaw](set-up-openclaw-on-the-vps.md), and writes `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` and `OPENAI_API_KEY` to `~hermes/.config/vps-apps/secrets.env` (mode 0600). Hermes gets no `OPENAI_BASE_URL`: in its environment it hung Hermes's context compaction, so `secrets` removes a stale one (`removed OPENAI_BASE_URL`), and Hermes reaches OmniRoute through `model.base_url` in `config.yaml` (`http://omniroute-llm:20128/v1`, or `http://127.0.0.1:20128/v1` under Podman). No secret leaves the VPS or is printed.
- **A first-start config, written once.** If `~hermes/data/config.yaml` does not exist, `vps-apply secrets` writes it (mode 0600): `model.provider: custom`, `model.base_url: http://omniroute-llm:20128/v1` (under Docker), `model.default: auto`, and `model.key_env: OPENAI_API_KEY`, so the key is read from the environment and is not in the file; plus `agent.disabled_toolsets: [browser, terminal, code_execution, computer_use]`. An existing file is never overwritten. It must exist before the first start so the image's boot hook does not seed its OpenRouter example config.
- **Private DNS, no public A record.** `hermes.<zone>` resolves to `<vps-tailnet-ip>` through Tailscale Split DNS forwarding to OPNsense Unbound host overrides. No public Cloudflare A, AAAA, or CNAME record is created; Cloudflare is used only for Caddy's wildcard `*.<zone>` DNS-01 TLS challenge.
- **No Nous Portal.** D-0046 rule 1 rules out a Nous Portal subscription; models route through OmniRoute or the owner's configured providers.

## Before you start

- The [VPS apps host runbook](set-up-the-vps-app-host.md) is active on the Docker Compose runtime (`runtime: docker`), and `vps-apply status` shows `omniroute: active` (`omniroute proof: pass`) and `caddy: active` (`caddy proof: pass`, with `/etc/vps-apps/caddy.env` present).
- D-0046 is accepted, and OmniRoute holds the owner's provider key (S6 and S7) so model requests answer.
- Tailscale Split DNS and OPNsense Unbound include `hermes.<zone>` pointing to `<vps-tailnet-ip>`.
- The image digest is at least two weeks old (STD-0003 rule 1) unless explicitly waived. `hosts/vps-apps/hermes/Dockerfile` pins `canary.20261210T022429Z-v1.0.0` (built 2026-12-10) by digest and `compose.yaml` tags the local build (`localhost/vps-apps/hermes:canary-20261210-03e7ba838879`); check for a newer release as in step 1 before upgrading.

## Steps

1. **Check the pin.** Read the image's newest tag and date on Docker Hub. If one is at least two weeks old, update the base digest in `hosts/vps-apps/hermes/Dockerfile`, set the local `image: localhost/vps-apps/hermes:<tag>` in `hosts/vps-apps/compose.yaml` to end in the first 12 hex digits of the Dockerfile's sha256, with the release-date comment (Compose builds a tag it does not have, so any Dockerfile change needs a new one; `test_vps_compose.sh` prints the tag it wants), and update `hosts/vps-apps/hermes/hermes.container` for rollback parity by pull request.
   expect: `hosts/vps-apps/hermes/Dockerfile` names one upstream digest and `hosts/vps-apps/compose.yaml` names the bumped `localhost/vps-apps/hermes:<tag>` and its release date.
2. **Apply the host role.** Start `lab-vps-host` with action `apply`.
   expect: `failed=0`; `/opt/vps-apps/compose.yaml` and Caddy's `apps.caddy` on the VPS match `main`, the `DOCKER-USER` guard ends in its drop, and no port other than 22 listens on a public address.
3. **Generate or verify its secrets.** Start `lab-vps-host` with action `secrets` (`vps-apply secrets`, as user `deploy`).
   expect: on first run, `vps-apply: hermes secrets: made API_SERVER_KEY, HERMES_DASHBOARD_BASIC_AUTH_PASSWORD, HERMES_DASHBOARD_BASIC_AUTH_SECRET, OPENAI_API_KEY; config.yaml: written`. On rotation, the mobile API key is retained; replace it separately by supplying a new key on stdin to `vps-apply secrets` when re-pairing. On an existing installation where only a new key is missing, `secrets` generates only the missing key, keeps `config.yaml`, and recreates the running `hermes` container (`vps-apply: hermes: restarted`). If OmniRoute is not active yet, `secrets` prints `skipped openclaw, hermes (omniroute not active yet)` and succeeds; run it again once OmniRoute is active. A subsequent run with no missing keys prints `made none; config.yaml: kept`. Note: ensure `~hermes/data/.env` does not contain a stale `API_SERVER_KEY` or dashboard auth override, as `/opt/data/.env` takes precedence over `secrets.env`.
4. **Verify status and proofs.** Start `lab-vps-host` with action `status`.
   expect: `vps-apply: runtime: docker`, all seven services (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip`, `caddy`) report `active` with `proof: pass`, including `vps-apply: hermes secrets: API_SERVER_KEY, HERMES_DASHBOARD_BASIC_AUTH_PASSWORD, HERMES_DASHBOARD_BASIC_AUTH_SECRET, OPENAI_API_KEY`, `vps-apply: hermes: active`, and `vps-apply: hermes proof: pass (gateway running, state written since the container started)`, followed by `vps-apply: hermes sandbox proof: pass (3/3 profiles: terminal.backend bubblewrap, home_default_deny all, built-in memory)` ([Operate Hermes Agent orchestration and sandboxes](hermes-orchestration-and-sandboxes.md), step 1).
5. **Verify the authenticated dashboard over the tailnet.** From a tailnet device, test unauthenticated requests to `https://hermes.<zone>` before signing in with username `admin` and `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD` from `~hermes/.config/vps-apps/secrets.env` (never print the password into a log).
   expect: `GET /` returns `302` redirecting to `/login`; `GET /api/config`, `GET /api/sessions`, and `GET /api/env` return `401`; `GET /api/status` returns `200`.
6. **Check what it keeps.** Hermes stores skills, memory, and `config.yaml` in `~hermes/data`. `vps-backup backup` archives `~hermes/data` and `secrets.env` into a root-only folder on the VPS; include off-site backup coverage before relying on state long term.

## Connect the Hermes iPhone app

The VPS Docker gateway listens on port 8642 inside the Hermes container. Caddy reaches it through `edge-hermes` and serves the mobile API under `https://hermes.<zone>/gateway` over the existing tailnet HTTPS listener. The route allows the app's health, capabilities, models, skills, toolsets, sessions, runs and tasks paths. The Webapp keeps its original URL, paths and password sign-in. [Hermes iPhone client API contract](https://github.com/vburojevic/hermes/blob/main/docs/connecting-and-voice.md)

1. After applying the Docker configuration, run the existing `lab-vps-host` action `secrets` for the service credentials. For phone pairing, generate a 32-byte random API key on the trusted pairing client and keep its recovery record encrypted locally. Send the key only through the existing Tailscale SSH connection's stdin to `sudo -n /usr/local/sbin/vps-apply secrets`; this uses the existing narrow sudo rule, writes the key to Hermes's mode-0600 secrets file, and runs Compose `up --force-recreate` for Hermes. The key is never an argument or logged output. If Compose returns failure, resend the same key: that reruns `up` even if the failed attempt left Hermes inactive or missing. Without supplied stdin, `secrets` generates a key on-host; normal reruns and `secrets-rotate` retain the mobile key.

**Access boundary:** D-0046 lets `deploy` sessions on the agent box invoke `vps-apply secrets`. This handoff therefore lets any such session set a key it knows and authenticate to Hermes's mobile API; `deploy` still cannot read existing app secrets. That is a privilege expansion and requires the owner's explicit approval before pairing or deployment.
2. On the iPhone connected to the tailnet, enter `https://hermes.<zone>/gateway` as the gateway URL and supply the same API key through the app's API key field, or scan a pairing code generated on the trusted pairing client. Keep the key out of URLs and logs.
3. Verify that `GET /gateway/health` succeeds and `GET /gateway/v1/capabilities` rejects a missing or incorrect key. With the correct key, verify that the app lists sessions and streams a reply. Repeat the Webapp checks above, including authenticated sign-in and the unauthenticated 401 on `/api/sessions`.

## Proofs

- **Live Compose stack status (verified 2026-12-09 at `5206ec2d`):** `vps-apply status` reports `runtime: docker` and `active` with `proof: pass` for all seven services (`valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip`, `caddy`). For Hermes, `vps-apply status` prints `hermes secrets: HERMES_DASHBOARD_BASIC_AUTH_PASSWORD, OPENAI_API_KEY, OPENAI_BASE_URL` and `hermes proof: pass (gateway running, state written since the container started)`.
- **Live authenticated dashboard gate (verified 2026-12-09 at `5206ec2d`):** Over tailnet HTTPS to `https://hermes.<zone>` via Caddy (`edge-hermes` -> `hermes-edge:9119`), unauthenticated requests return `302` -> `/login` on `/`, `401` on `/api/config`, `/api/sessions`, and `/api/env`, and `200` on `/api/status`.
- **Network and exposure checks:** Every apply checks that no port other than 22 listens publicly and that Docker's `DOCKER-USER` chain ends in its drop. `hermes` publishes no host port; Caddy listens only on `<vps-tailnet-ip>:443`, accepts only `100.64.0.0/10`, and closes other connections with `403`.
- **Automated CI checks:** `.github/hosts-check/tests/test_vps_compose.sh`, `test_vps_caddy.sh`, `test_vps_apply.sh`, and `test_vps_network_smoke.sh` check the `edge-hermes` network, tailnet-only Caddy routing, the Webapp and mobile API upstreams, and on-host credential generation.
- **Tool execution boundary:** The first-start config disables `browser`, `terminal`, `code_execution`, and `computer_use`. Enabling any execution backend requires its own sandbox proof (D-0046 rule 9).

## Way back

- To stop Hermes only: `docker compose --project-directory /opt/vps-apps stop hermes` as root on the VPS; `~hermes/data` stays intact.
- To rotate `OPENAI_API_KEY` and `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD`: run `lab-vps-host` with action `secrets-rotate`; `vps-apply` recreates the `hermes` container automatically.
- To undo a Compose or Caddy change: revert the file on `main` and start `apply`.
- To leave the Docker runtime: follow the rollback steps in [Set up the VPS apps host](set-up-the-vps-app-host.md#the-docker-runtime).
- To remove it: the owner deletes user `hermes` (a delete). The VPS itself is never torn down (D-0046 rule 10).

## Related

- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Set up the VPS apps host](set-up-the-vps-app-host.md)
- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
- [Secrets and the VPS](../reference/secrets-and-vps.md)
