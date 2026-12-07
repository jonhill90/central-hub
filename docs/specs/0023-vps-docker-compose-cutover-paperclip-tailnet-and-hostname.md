---
title: Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname
status: proposed
date: 2026-12-07
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Cut the VPS over to Docker Compose behind its tailnet-only Caddy, publish Paperclip on the tailnet address, and let the host take an STD-0001 hostname

## What and why

[Spec 0011](0011-vps-docker-compose-caddy.md) built the VPS's Docker Compose runtime behind `vps_app_host_runtime`, `podman` by default, and [spec 0016](0016-vps-ci-rehearsals-and-starter-hub-checks.md) rehearses it in CI and drafted Paperclip on the tailnet as an override nothing read. [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) fixed the order of the move. On 2026-12-07 the owner gave `GO-VPS` (`OWN-G3`): cut the VPS over from rootless Podman to Docker Compose behind the tailnet-only Caddy, and expose Paperclip on the tailnet at the VPS's tailnet address, port 3100. The owner also asked that the VPS take a hostname that follows [STD-0001](../standards/0001-names.md), because it is an app machine, not a Kubernetes node.

1. **The runtime.** `hosts/ansible/roles/vps_app_host/defaults/main.yml` sets `vps_app_host_runtime: docker`. `vps-apply host` passes the role no variables, so the first `apply` after this merges is the cutover (spec 0011, "Backup, restore and cutover"). Nothing about the cutover's guards changes: it refuses before any change unless `vps-backup check-recent` finds an owner-run backup (a folder ending in `-owner`) that passed in the last six hours, and the `DOCKER-USER` guard still drops every new connection from the public interface to a published port. Setting the default back to `podman` is still the rollback.
2. **Paperclip on the tailnet.** `hosts/vps-apps/compose.yaml` publishes Paperclip's 3100 on `${TAILNET_IPV4}` as well as 127.0.0.1, beside OmniRoute's 20128 and OpenClaw's 18789, and sets `PAPERCLIP_PUBLIC_URL` to `http://${TAILNET_IPV4}:3100`, so its UI answers there instead of 403. The address is required (`:?`), so a host with no tailnet address fails the render rather than binding every address. Paperclip joins no new network, so it still has no way out and reaches only its database and OmniRoute (D-0046 rules 14 and 15). It stays in authenticated mode (rule 20). The tailnet policy, not this file, decides who reaches 3100: today c1's egress proxy (`tag:c1-vps-egress`) and the owner's devices. Spec 0016's draft override, `hosts/vps-apps/compose.tailnet.draft.yaml`, is retired: its content is now in `compose.yaml`, and the role still copies `compose.yaml` alone and passes no `-f`.
3. **An STD-0001 hostname, opt-in.** Two new role inputs: `vps_app_host_hostname` (empty) and `vps_app_host_hostname_file` (`/etc/vps-apps/hostname`). The name is private (`AGENTS.md` rule 4), so it is never in git. Because `vps-apply host` passes no variables, the VPS's own runs read the owner's root-only file; an inventory value (bootstrap, the rehearsal VM) wins over it. New `tasks/hostname.yml`, included right after the AlmaLinux 10 check, refuses a name that is not `<env>alap<what><nn>` (STD-0001's fields, with `al` for AlmaLinux and `ap` for app) or is longer than 15 characters, and only then sets it with `ansible.builtin.hostname`. With neither input, nothing changes. The role never changes Tailscale: the runbook's new section "Rename the host (STD-0001)" pins the tailnet name first with `tailscale set --hostname`, or moves it together with the agent box's private `agent_box_vps_host`.
4. **Tests and docs.** `test_vps_compose.sh`, `test_vps_compose_config.sh`, `test_vps_network_smoke.sh` and `test_vps_tailnet_draft.sh` check Paperclip's 3100 as live on 127.0.0.1 and the tailnet address only, with no port on `0.0.0.0`, `::` or with no address. `test_vps_backup.sh` and `test_vps_rehearsal.sh` check the default is `docker`. A new `test_vps_hostname.sh` checks the hostname inputs and runs the role's own check under real Ansible. [Set up the VPS apps host](../runbooks/set-up-the-vps-app-host.md) says the default is `docker`, where Paperclip is reached, and how to rename the host.

## Before the first apply

Merging changes no host: the VPS changes at the next `lab-vps-host` `apply`. D-0032's order still holds, and each of these is the owner's step:

1. **Catch up first** (D-0032 rule 1): `vps-host apply` at `main` before this merges, with the runtime still `podman`, so `vps-backup` and the guard exist on the VPS.
2. **Rehearse** (D-0046 rule 12, D-0032 rule 2): the runbook's "Rehearse on a dev VM" has not run. CI's job `vps-alma` rehearses the role's steps on a stand-in AlmaLinux 10 host; it is not the VM rule 12 names. The owner's typed go for the apply either follows the VM rehearsal or says it waives it.
3. **Back up**: `vps-backup backup` from the owner's own root login; the cutover refuses unless it passed in the last six hours. Until the cutover runs, every `apply` stops at that check, which changes nothing.

## Out of scope

- Caddy's private file and DNS records (`/etc/vps-apps/caddy.env`), placed by the owner; Caddy stays off until they exist.
- Paperclip's HTTPS name on Caddy (D-0032 rule 5). `GO-VPS` names the tailnet address and port 3100, so this spec publishes that; the Caddy route already exists, and naming `https://paperclip.<domain>` as its allowed origin is a later change.
- Any tailnet policy change: the grant to `tag:vps` on 3100 is already in the policy template behind `vps_egress_enabled`.
- The hostname itself, and the tailnet name, which are private and the owner's steps.
- The Podman Quadlet units, which stay for the rollback, Paperclip's still on loopback only.

## Acceptance criteria

### Automated

- [ ] `bash .github/hosts-check/tests/test_vps_compose.sh`: every check `ok`, with off loopback exactly Caddy's 443, OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100, each on `${TAILNET_IPV4}` only, and no port on `0.0.0.0`, `::` or with no address.
- [ ] `bash .github/hosts-check/tests/test_vps_compose_config.sh`: real `docker compose config` renders Paperclip on 127.0.0.1 and the tailnet address only, with its allowed origin there; a planted `"3100:3100"` fails the checker.
- [ ] `bash .github/hosts-check/tests/test_vps_tailnet_draft.sh`: the draft override is gone, nothing under `hosts/` names it, and Paperclip's listener is live in `compose.yaml`.
- [ ] `bash .github/hosts-check/tests/test_vps_hostname.sh`: every check `ok`, including the five real Ansible runs.
- [ ] `test_vps_backup.sh` (the backup guard: `check-recent` first, `proofs` last), `test_vps_apply.sh`, `test_vps_caddy.sh`, `test_vps_docker_user.sh`, `test_vps_valkey_conf.sh` and `test_vps_rehearsal.sh` pass; job `vps` (with `test_vps_network_smoke.sh`) and job `vps-alma` pass on the pull request's head.
- [ ] `.github/hosts-check/run.sh scripts` (ShellCheck and actionlint), the `ansible` job's syntax check and ansible-lint, `.github/docs-check/run.sh`, and the `hosts`, `docs`, `foss`, `gate`, `spec-line` and `fabrication` workflows pass on the pull request's head.

### Manual (what the owner checks)

- [ ] After the cutover apply: `vps-host status` says `runtime: docker` with every `proof: pass`, and the apply's public-port check passed.
- [ ] From a tailnet device, `http://<tailnet address>:3100` opens Paperclip's sign-in; from off the tailnet, 3100, 20128, 18789 and 443 do not answer.
- [ ] After a rename, `hostnamectl --static` on the VPS prints the new name and `vps-host status` from the box still answers.

## Points to (read when)

- [Set up the VPS apps host](../runbooks/set-up-the-vps-app-host.md), "The Docker runtime" and "Rename the host (STD-0001)": read before the cutover apply or a rename.
- [Spec 0011](0011-vps-docker-compose-caddy.md): read for the cutover's and the rollback's order and guards.
- [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md), Rules: read for the order around this change.
- [STD-0001](../standards/0001-names.md), "VM hostnames": read before picking the name.

## Decision log

- 2026-12-07: the draft override is folded into `compose.yaml` and deleted, rather than copied and passed with `-f`: one file is what CI renders and what the VPS runs, and the role's copy list and Compose commands stay as they are. `test_vps_tailnet_draft.sh` keeps its name, so CI's suites are unchanged, and now checks the draft is retired and the listener is live.
- 2026-12-07: the hostname comes from a root-only file on the host when no inventory value is given, because `vps-apply host` writes its own inventory with no variables (D-0036's self-apply). A private inventory value alone would reach only the bootstrap and the rehearsal VM, never the VPS's own applies.
- 2026-12-07: the hostname check is narrower than STD-0001 (`al` and `ap` only, and a "what" of letters), because the role refuses anything but AlmaLinux 10 and the owner named the VPS an app machine.
- 2026-12-07: the role never runs `tailscale set`. A tailnet name change is a tailnet change under owner decision A1, so the runbook gives it to the owner, with the box's inventory change beside it.
- 2026-12-07: this spec is `proposed`, like specs 0013 to 0022. Merging writes the `DOCKER-USER` chain at the next apply, a firewall change, so it needs the owner's typed go naming the pull request and its head commit (owner decision A1).
