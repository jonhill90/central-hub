---
id: SPEC-0023
kind: spec
title: Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname

## What and why

[Spec 0011](0011-vps-docker-compose-caddy.md) built the VPS's Docker Compose runtime behind `vps_app_host_runtime`, `podman` by default, and [spec 0016](0016-vps-ci-rehearsals-and-starter-hub-checks.md) rehearses it in CI and drafted Paperclip on the tailnet as an override nothing read. [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) fixed the order of the move. On 2026-12-07 the owner gave `GO-VPS` (`OWN-G3`): cut the VPS over from rootless Podman to Docker Compose behind the tailnet-only Caddy, and expose Paperclip on the tailnet at the VPS's tailnet address, port 3100. The owner also asked that the VPS take a hostname that follows [STD-0001](../standards/0001-names.md), because it is an app machine, not a Kubernetes node.

1. **The runtime.** `hosts/ansible/roles/vps_app_host/defaults/main.yml` sets `vps_app_host_runtime: docker`. `vps-apply host` passes the role no variables, so the first `apply` after this merges is the cutover (spec 0011, "Backup, restore and cutover"). The cutover no longer waits on a backup the owner runs by hand: while Podman still runs, the first task of `tasks/docker.yml` is `vps-backup backup` (`when: vps_app_host_runtime_now == 'podman'`), so `vps-apply host` takes the full backup itself (Paperclip's `pg_dump` checked with `pg_restore --list`, Valkey's RDB after a finished `BGSAVE`, the data and secrets tar files, and a manifest of each file's sha256 and each table's row count) and stops before any change unless it passes. It replaces the old first task, `vps-backup check-recent`. `vps-backup switch docker` still runs `check-recent` first, which that backup passes, then takes the final backup and restores from it with every sha256 and row count checked before any writer starts, and the `DOCKER-USER` guard still drops every new connection from the public interface to a published port. None of those steps changes. Setting the default back to `podman` is still the rollback.
2. **Paperclip on the tailnet.** `hosts/vps-apps/compose.yaml` publishes Paperclip's 3100 on `${TAILNET_IPV4}` as well as 127.0.0.1, beside OmniRoute's 20128 and OpenClaw's 18789, and sets `PAPERCLIP_PUBLIC_URL` to `http://${TAILNET_IPV4}:3100`, so its UI answers there instead of 403. The address is required (`:?`), so a host with no tailnet address fails the render rather than binding every address. Paperclip joins no new network, so it still has no way out and reaches only its database and OmniRoute (D-0046 rules 14 and 15). It stays in authenticated mode (rule 20). The tailnet policy, not this file, decides who reaches 3100: today c1's egress proxy (`tag:c1-vps-egress`) and the owner's devices. Spec 0016's draft override, `hosts/vps-apps/compose.tailnet.draft.yaml`, is retired: its content is now in `compose.yaml`, and the role still copies `compose.yaml` alone and passes no `-f`.
3. **An STD-0001 hostname.** Two new role inputs: `vps_app_host_hostname`, `palapapps01` by default (STD-0001: `p` prod, `al` AlmaLinux, `ap` app, `apps`, `01`), as the owner ordered on 2026-12-07, and `vps_app_host_hostname_file` (`/etc/vps-apps/hostname`). The owner chose to name it here: the name says only what STD-0001's fields say, and the old hostname and the tailnet name stay private. `vps-apply host` passes no variables, so the VPS takes the default; a name in the owner's root-only file wins over the default and over an inventory value. The rehearsal playbook sets the variable empty and its guard refuses any other value, so a rehearsal host keeps its hostname. New `tasks/hostname.yml`, included right after the AlmaLinux 10 check, refuses a name that is not `<env>alap<what><nn>` (STD-0001's fields, with `al` for AlmaLinux and `ap` for app) or is longer than 15 characters, and only then sets it with `ansible.builtin.hostname`. An empty variable with no file changes nothing. The role never changes Tailscale: the runbook's new section "Rename the host (STD-0001)" pins the tailnet name first with `tailscale set --hostname`, or moves it together with the agent box's private `agent_box_vps_host`.
4. **Tests and docs.** `test_vps_compose.sh`, `test_vps_compose_config.sh`, `test_vps_network_smoke.sh` and `test_vps_tailnet_draft.sh` check Paperclip's 3100 as live on 127.0.0.1 and the tailnet address only, with no port on `0.0.0.0`, `::` or with no address. `test_vps_backup.sh` and `test_vps_rehearsal.sh` check the default is `docker`, and `test_vps_backup.sh` that the cutover's first task is `vps-backup backup` with no way to pass a failed one. `test_vps_alma_rollback.sh` checks the cutover calls `backup`, `switch docker`, `addresses docker` and `proofs` in that order and that the rehearsal leaves the hostname alone. A new `test_vps_hostname.sh` checks the hostname inputs and runs the role's own check under real Ansible. [Set up the VPS apps host](../runbooks/set-up-the-vps-app-host.md) says the default is `docker`, that the apply takes the backup, where Paperclip is reached, and how the host is renamed.

## Before the first apply

Merging changes no host: the VPS changes at the next `lab-vps-host` `apply`. D-0032's order still holds, and each of these is the owner's step:

1. **Catch up first** (D-0032 rule 1): `vps-host apply` at `main` before this merges, with the runtime still `podman`, so `vps-backup` and the guard exist on the VPS.
2. **Rehearse** (D-0046 rule 12, D-0032 rule 2): the runbook's "Rehearse on a dev VM" has not run. CI's job `vps-alma` rehearses the role's steps on a stand-in AlmaLinux 10 host; it is not the VM rule 12 names. The owner's typed go for the apply either follows the VM rehearsal or says it waives it.
3. **Pin the tailnet name**: the same apply renames the host to `palapapps01`, and Tailscale names a machine after its OS hostname by default, so the owner first runs the runbook's "Rename the host (STD-0001)", step 1, or the box's `vps-host` may lose the VPS.
4. **The backup is the apply's**: no owner step. If the apply's own `vps-backup backup` fails, the apply stops there with Podman untouched; every later `apply` tries again.

## Out of scope

- Caddy's private file and DNS records (`/etc/vps-apps/caddy.env`), placed by the owner; Caddy stays off until they exist.
- Paperclip's HTTPS name on Caddy (D-0032 rule 5). `GO-VPS` names the tailnet address and port 3100, so this spec publishes that; the Caddy route already exists, and naming `https://paperclip.<domain>` as its allowed origin is a later change.
- Any tailnet policy change: the grant to `tag:vps` on 3100 is already in the policy template behind `vps_egress_enabled`.
- The tailnet name, which stays private and is the owner's step, and any other hostname than `palapapps01`, which the owner's file sets.
- The Podman Quadlet units, which stay for the rollback, Paperclip's still on loopback only.

## Acceptance criteria

### Automated

- [ ] `bash .github/hosts-check/tests/test_vps_compose.sh`: every check `ok`, with off loopback exactly Caddy's 443, OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100, each on `${TAILNET_IPV4}` only, and no port on `0.0.0.0`, `::` or with no address.
- [ ] `bash .github/hosts-check/tests/test_vps_compose_config.sh`: real `docker compose config` renders Paperclip on 127.0.0.1 and the tailnet address only, with its allowed origin there; a planted `"3100:3100"` fails the checker.
- [ ] `bash .github/hosts-check/tests/test_vps_tailnet_draft.sh`: the draft override is gone, nothing under `hosts/` names it, and Paperclip's listener is live in `compose.yaml`.
- [ ] `bash .github/hosts-check/tests/test_vps_hostname.sh`: every check `ok`, including the eight real Ansible runs (the default `palapapps01`, the file winning over it).
- [ ] `bash .github/hosts-check/tests/test_vps_alma_rollback.sh` (job `vps-alma`): the cutover calls `backup`, `switch docker`, `addresses docker` and `proofs`, in that order, and the hostname is left alone.
- [ ] `test_vps_backup.sh` (the cutover's first task `vps-backup backup`, no `check-recent` task, `proofs` last), `test_vps_apply.sh`, `test_vps_caddy.sh`, `test_vps_docker_user.sh`, `test_vps_valkey_conf.sh` and `test_vps_rehearsal.sh` pass; job `vps` (with `test_vps_network_smoke.sh`) and job `vps-alma` pass on the pull request's head.
- [ ] `.github/hosts-check/run.sh scripts` (ShellCheck and actionlint), the `ansible` job's syntax check and ansible-lint, `.github/docs-check/run.sh`, and the `hosts`, `docs`, `foss`, `gate`, `spec-line` and `fabrication` workflows pass on the pull request's head.

### Manual (what the owner checks)

- [ ] After the cutover apply: `vps-host status` says `runtime: docker` with every `proof: pass`, and the apply's public-port check passed.
- [ ] From a tailnet device, `http://<tailnet address>:3100` opens Paperclip's sign-in; from off the tailnet, 3100, 20128, 18789 and 443 do not answer.
- [ ] Before the cutover's apply, the apply log shows `vps-backup backup` passing (`pass (<n> tables counted)`) before Docker's first task.
- [ ] After it, `hostnamectl --static` on the VPS prints `palapapps01` and `vps-host status` from the box still answers.

## Points to (read when)

- [Set up the VPS apps host](../runbooks/set-up-the-vps-app-host.md), "The Docker runtime" and "Rename the host (STD-0001)": read before the cutover apply or a rename.
- [Spec 0011](0011-vps-docker-compose-caddy.md): read for the cutover's and the rollback's order and guards.
- [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md), Rules: read for the order around this change.
- [STD-0001](../standards/0001-names.md), "VM hostnames": read before picking the name.

## Decision log

- 2026-12-07: the draft override is folded into `compose.yaml` and deleted, rather than copied and passed with `-f`: one file is what CI renders and what the VPS runs, and the role's copy list and Compose commands stay as they are. `test_vps_tailnet_draft.sh` keeps its name, so CI's suites are unchanged, and now checks the draft is retired and the listener is live.
- 2026-12-07: the hostname comes from a root-only file on the host when no inventory value is given, because `vps-apply host` writes its own inventory with no variables (D-0036's self-apply). A private inventory value alone would reach only the bootstrap and the rehearsal VM, never the VPS's own applies.
- 2026-12-07, later the same day, by the owner's order: the role's default hostname is `palapapps01`, in git, and a name in the owner's file wins over the default and over an inventory value, so the file stays the way to pick another name on the VPS. The rehearsal playbook sets the variable empty and refuses any other, so no rehearsal host takes the VPS's name.
- 2026-12-07, by the same order: the cutover takes its own full backup (`vps-backup backup`) as its first task, in place of `check-recent`, which waited on an owner-run backup and so made every apply stop until the owner logged in to the VPS. The backup, its checks, the switch's own `check-recent`, the final backup, the sha256 and row-count checked restore and the `DOCKER-USER` guard are unchanged. `vps-backup` still names such a backup `-owner`, the label `check-recent` counts.
- 2026-12-07: the hostname check is narrower than STD-0001 (`al` and `ap` only, and a "what" of letters), because the role refuses anything but AlmaLinux 10 and the owner named the VPS an app machine.
- 2026-12-07: the role never runs `tailscale set`. A tailnet name change is a tailnet change under owner decision A1, so the runbook gives it to the owner, with the box's inventory change beside it.
- 2026-12-07: this spec is `proposed`, like specs 0013 to 0022. Merging writes the `DOCKER-USER` chain at the next apply, a firewall change, so it needs the owner's typed go naming the pull request and its head commit (owner decision A1).
