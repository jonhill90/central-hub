---
id: SPEC-0031
kind: spec
title: Opt-in VPS Hermes/OpenClaw pull worker for loop-engine /workbench/harness
status: proposed
created: 2026-12-29
updated: 2026-12-29
supersedes: []
superseded-by:
---

# Spec 0031: Opt-in VPS Hermes/OpenClaw pull worker for loop-engine /workbench/harness

## Context

`loop-engine` on c1 exposes the `/workbench/harness` pull-worker API. The VPS (`palapapps01`) already runs `hermes` and `openclaw` containers under Docker Compose. This change adds an opt-in, pure-stdlib Python pull worker and systemd unit to the `vps_app_host` Ansible role so `palapapps01` can register and execute `hermes` and `openclaw` harness jobs without adding any inbound port, lab port, or Compose RAM cap change.

## Approach

1. **Opt-in toggle.** `vps_app_host_harness_worker_enabled` defaults to `false` and `vps_app_host_harness_worker_hub_url` defaults to `""`, so existing hosts and CI rehearsals stay unchanged until explicitly enabled in private inventory.
2. **Exact wire protocol.** `vps-harness-worker.py` speaks `POST /workbench/harness/workers/register`, `POST /workbench/harness/poll`, `POST /workbench/harness/jobs/<id>/heartbeat`, and `POST /workbench/harness/jobs/<id>/complete`, reading the bearer token from a mode-`0600` `--token-file` and never logging or echoing it.
3. **Network boundary.** Polls `https://<host>` over `tcp:443` only (non-443 ports and redirects refused; plain `http` refused except loopback with explicit `--allow-loopback-http` for tests, omitted from systemd unit), honoring D-0046 rule 3.
4. **Safe execution.** Dispatches `hermes` and `openclaw` via `docker exec -i` with `shell=False`. Container names match `^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$`. Optional `model_hint` matches `^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$` (blocking leading `-` and whitespace dash-bypass). Timeout is capped at `180s`, combined stdout/stderr is streamed and bounded to `64 KiB` UTF-8 bytes without buffering excess in RAM, and credential-shaped strings (including JSON key-value pairs) are redacted before reporting back.
5. **Bounded systemd unit.** `central-hub-vps-harness-worker.service` is gated by `ConditionPathExists={{ vps_app_host_harness_worker_token_file }}`, sets `MemoryMax=256M`, `Restart=on-failure`, `RestartSec=15`, `NoNewPrivileges=yes`, `PrivateTmp=yes`, and `UMask=0077`.

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/tests/test_vps_harness_worker.sh`: PASS.
- [ ] `python3 -m py_compile hosts/ansible/roles/vps_app_host/files/vps-harness-worker.py`: exit 0.
- [ ] `python3 -I .github/foss-check/check_components.py .`: exit 0.
- [ ] `.github/docs-check/run.sh front-matter`, `links`, `markdown`, and `guards`: exit 0.

### Manual

- [ ] When enabled on `palapapps01` with a provisioned mode-`0600` token file, `systemctl status central-hub-vps-harness-worker.service` is active and `loop-engine` lists `vps-palapapps01` online for `hermes,openclaw`.

## Out of scope

- Enabling the worker on `palapapps01` or provisioning the worker token file.
- Changing any lab firewall rules, `vps_lab_gateway_targets`, or Docker Compose memory caps.
- Adding new harnesses beyond `hermes` and `openclaw`.

## Points to (read when)

- `hosts/ansible/roles/vps_app_host/files/vps-harness-worker.py`: read before changing wire payloads or argv construction.
- `hosts/ansible/roles/vps_app_host/templates/central-hub-vps-harness-worker.service.j2`: read before changing systemd hardening or resource limits.

## Decision log

- 2026-12-29: Pure Python stdlib pull worker over `tcp:443` only, gated off by default via `vps_app_host_harness_worker_enabled: false`.
