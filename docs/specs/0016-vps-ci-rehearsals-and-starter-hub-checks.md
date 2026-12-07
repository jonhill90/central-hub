---
title: Rehearse the VPS cutover and the Starter-Hub image in CI, and draft Paperclip on the tailnet and a Caddy and Traefik comparison, with nothing live
status: proposed
date: 2026-12-06
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Rehearse the VPS cutover and the Starter-Hub image in CI, and draft Paperclip on the tailnet and a Caddy and Traefik comparison, with nothing live

## What and why

Two pieces of code wait for the owner's go before they touch a real host. They had only static tests:

- The VPS's move from rootless Podman to Docker Compose behind Caddy ([spec 0011](0011-vps-docker-compose-caddy.md)). CI read `compose.yaml`, the Caddyfile and the role as text, with stand-ins for Docker, Podman and `iptables`. Nothing rendered the project with Docker Compose, built or validated Caddy, started a container, loaded the DOCKER-USER guard into a real kernel, or ran the role on AlmaLinux 10.
- Starter-Hub ([spec 0014](0014-starter-hub-day0-bootstrap-container.md)). CI tested `server.py` against a stub script. Its image was never built in CI and never run against the real `hosts/rebuild-k8s.sh`.

This change adds those checks, on GitHub's Ubuntu runners, with no secret, no lab access and no change to any live host. It also adds two drafts for the owner's decisions. Nothing here goes live on merge: no file the VPS or c1 reads changes behaviour. It serves the PRD's goal that the lab comes back from code with proofs, and the rehearsal rule of [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) (rule 12) ([PRD](../PRD.md)).

The ten parts:

1. **Compose render.** `docker compose config` of `hosts/vps-apps/compose.yaml` with a stub `.env` in the role's shape. A checker reads Compose's own JSON, not the YAML, and fails closed. Every published port must name 127.0.0.1 or the tailnet address, and a port with no address, `0.0.0.0` or `::` fails. Off loopback, exactly Caddy's 443, OmniRoute's 20128 and OpenClaw's 18789 are published. Every pulled image is pinned by digest, every memory cap equals its swap cap, and only Caddy and OmniRoute join `egress`. Leaving any required variable out of the `.env` must fail the render.
2. **Caddy.** CI builds `hosts/vps-apps/caddy/Dockerfile` as the role builds it on the VPS. It runs `caddy validate` and `caddy adapt` inside that image, as Compose runs it: its own uid, no capability, read-only, no network. A checker reads the adapted JSON. The admin API is off, and Caddy listens on 8443 and the loopback health answer only. The site's first answering route is the 403 and close for addresses outside `100.64.0.0/10`, and each app route repeats the range. The token is read at run time as `{env.CF_DNS_API_TOKEN}`. A planted `apps.caddy` without the 403 block must fail.
3. **Network smoke test.** A stand-in project keeps the real project's networks, ports, users and limits, with BusyBox in place of each app. It runs under Docker with the role's `daemon.json` and the role's real guard script. Two network namespaces play the tailnet (on an interface named `tailscale0`) and the public side, which also hosts a stand-in for any outside server.
   - Before the guard: a container on `vps-loop` reaches the outside host, and the public side reaches a tailnet port. This proves the test can see the guard's effect.
   - After the guard: no published port answers the public side. The tailnet reaches 20128 and 18789 and none of the loopback-only ports. The host reaches every loopback port.
   - Inside: only OmniRoute reaches the outside host. Paperclip reaches its database (by the alias `paperclip-db-internal`) and OmniRoute, and neither Valkey nor OpenClaw. Caddy reaches each app it routes (OmniRoute by the alias `omniroute-edge`). `vps-loop` carries nothing between containers.
   - Every kernel DNAT rule names 127.0.0.1 or the tailnet address. A planted `0.0.0.0` port must be caught.
4. **AlmaLinux 10 apply and rollback.** A privileged container from AlmaLinux's own init image (systemd as PID 1, sshd, logind) stands in for the VPS. The real `playbooks/vps-app-host-rehearsal.yml` applies role `vps_app_host` over SSH: `podman`, then `docker` (the cutover), `docker` again, then `podman` (the rollback). The role installs Podman, Valkey, Docker Engine and Compose itself, at its pins, from AlmaLinux's and Docker's repositories. Two CI-only stand-ins:
   - the apps, as in part 3;
   - the user managers' PAM stack (`/etc/pam.d/systemd-user`). The init image's own stack fails `pam_unix`'s account check for the role's app users in the container, so each `user@<uid>.service` exits `224/PAM` and linger starts no user systemd. The stand-in's stack checks no account and makes `pam_loginuid` optional. A real AlmaLinux 10 host keeps its own stack, and the role changes no PAM file.
   - `vps-backup`, which makes the real switch's host changes in its order but moves no app data. The backup and restore keep their own test, `test_vps_backup.sh`. The role takes the stand-in through one new variable, `vps_app_host_backup_src`, whose default is the role's own `vps-backup.py`, so the VPS is unchanged.
5. **OpenTofu plan.** A real `tofu plan` of `hosts/terraform/home/vps-rehearsal`, beside the mocked `tofu test`. It uses the real provider from the folder's lock file and a stand-in endpoint under `.invalid`, so any API call would fail the plan.
   - `home.tfvars.example` as written plans no change.
   - `vps_rehearsal_enabled = true` plans exactly one create: VM 260 on VNet dev, 8 GiB, 80 GB, a full clone of template 9000, off at boot.
   - `vnet = "prod"` is refused.
6. **Tailnet draft.** `hosts/vps-apps/compose.tailnet.draft.yaml`, a Compose override marked `DRAFT, NOT ACTIVE`.
   - It publishes Paperclip's 3100 on the tailnet address too, beside OmniRoute's 20128 and OpenClaw's 18789, which `compose.yaml` already publishes there. It sets Paperclip's allowed origin to that address.
   - It adds no network, host entry, DNS server, capability or mount, so Paperclip and OpenClaw keep no way out and the VPS stays lab-blind (D-0046 rule 3).
   - The role neither copies nor names it, and a test pins both.
   - Turning it on is a later pull request after the owner's go for the cutover and for D-0046 rule 16's follow-up on 3100.
7. **Proxy comparison.** [VPS proxy: Caddy and Traefik, a draft](../reference/vps-proxy-caddy-vs-traefik-draft.md) compares this repository's Caddy layout with the owner's other VPS stack's Traefik pattern: what each does, the STD-0006 check, the operational differences and the exit path either way. It is marked a draft that awaits the owner's decision under D-0032 rule 4, and changes nothing.
8. **Starter-Hub image build.** CI builds `hosts/starter-hub/Containerfile` from the committed tree (`git archive`, as its header says) with `docker buildx build --platform linux/amd64 --no-cache --load`. It never pushes. It then checks the uid, tofu 1.13.1, the tools and the commit inside the image.
9. **Starter-Hub fit test.** The image's own entrypoint, started as its header says, with a private config mounted read-only. Three dry-runs through the page's API run the real `rebuild-k8s.sh <env-dir> --fit` against a stand-in Proxmox API on an internal Docker network:
   - with room: fit yes;
   - short, but fitting once VM 300 counts as freed: fit yes, with nothing stopped;
   - short: fit no, reported as a note while the dry-run passes.

   The stand-in logs every request and refuses anything but the preflight's reads. The test requires GET requests only, each carrying the rebuild's token.

   Building the image showed it lacked `curl`, which `rebuild-k8s.sh` uses for every Proxmox call, so `--fit` could never have run in it. The image now installs `curl` and `ca-certificates` from Debian.
10. **Starter-Hub connections and preview.** Two read-only views on the page. Neither starts the script.
    - **Connections:** one GET to the Proxmox API's version with the rebuild's own token, sent to curl on stdin, never in its arguments, and never returned. One GET to OpenBao's `sys/health` when `OPENBAO_ADDR` is set.
    - **Dry-run preview:** for the chosen stages, the command an apply would run, the stages in the script's order with their groups, the dry-run's steps, what is never offered (teardown), what an apply needs, and the last `--fit` answer.

    Unit tests cover both against stand-ins on loopback.

## Out of scope

- Any live change: no `vps-apply`, no apply to the VPS, the rehearsal VM, c1 or the Proxmox host, and no tailnet policy change. The cutover, the rehearsal VM's run and the Starter-Hub's first lab run stay the owner's, each with its typed go (CLAUDE.md rule 1).
- Turning on the tailnet draft, or choosing Traefik. Both are the owner's decisions (D-0032 rule 4, D-0046 rule 16).
- Running the real app images in CI. The smoke test and the AlmaLinux rehearsal judge the network, the ports, the guard and the role, not OmniRoute, OpenClaw, Hermes Agent or Paperclip themselves.
- The backup's data moves under real PostgreSQL and Valkey. `test_vps_backup.sh` keeps testing them with stand-ins.
- Building the Starter-Hub image for arm64 in CI.

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/run.sh vps` (job `vps`):
  - `test_vps_compose_config.sh` renders `compose.yaml` with and without profile `edge`, and with the tailnet draft. Every rule of `vps/check_compose_render.py` passes, each missing variable fails the render, and both planted ports are caught.
  - `test_vps_caddy_validate.sh` builds Caddy 2.11.9 with the Cloudflare module and no file capability. `caddy validate` passes, `vps/check_caddy_json.py` passes on `caddy adapt`, and the planted `apps.caddy` is caught.
  - `test_vps_network_smoke.sh` passes every check in part 3, preconditions included.
- [ ] `.github/hosts-check/run.sh vps-alma` (job `vps-alma`): `test_vps_alma_rollback.sh` passes its four runs.
  - The cutover calls check-recent, switch, addresses and proofs in order. It leaves Docker and the guard active, DOCKER-USER ending in its drop, every stand-in app running and every DNAT rule on 127.0.0.1 or the tailnet address.
  - A second `docker` run switches nothing.
  - The rollback leaves Docker off and disabled, with the five Quadlet units back and generated.
- [ ] `.github/hosts-check/run.sh terraform`: `test_vps_rehearsal_plan.sh` passes: no change off, exactly one create on, prod refused.
- [ ] `.github/hosts-check/run.sh ansible`: `test_vps_tailnet_draft.sh` passes, and the existing VPS tests still pass with `vps_app_host_backup_src`.
- [ ] `.github/hosts-check/run.sh starter-hub` (job `starter-hub`): `test_starter_hub_image.sh` builds the amd64 image, finds its tools and commit, signs in, and passes the connection check and the three dry-runs. The stand-in sees GET requests only.
- [ ] `.github/hosts-check/run.sh backup`: `test_starter_hub.sh` passes, including the connection, preview and last-fit cases and the Containerfile's `curl`.
- [ ] `.github/foss-check/check_components.py`: 0 errors, with the AlmaLinux row naming its init image.

### Manual (what the owner checks)

- [ ] The proxy comparison is read, and Caddy is kept or Traefik is chosen under D-0032 rule 4 (the page lists what choosing Traefik takes).
- [ ] The tailnet draft is read before the cutover's follow-up turns it on.

## Points to (read when)

- [Spec 0011](0011-vps-docker-compose-caddy.md) and [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md), "Rehearse on a dev VM": read for the cutover these checks rehearse.
- [Spec 0014](0014-starter-hub-day0-bootstrap-container.md) and [Rebuild one cluster's Kubernetes layer with one command](../runbooks/rebuild-k8s-layer-with-one-command.md), "From the Starter-Hub page": read for Starter-Hub.
- [VPS proxy: Caddy and Traefik, a draft](../reference/vps-proxy-caddy-vs-traefik-draft.md): read for the proxy decision.
- [`.github/hosts-check/README.md`](../../.github/hosts-check/README.md): read for what each job runs.
- [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) and [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md): read for why.

## Decision log

- 2026-12-06: The smoke test and the AlmaLinux rehearsal use BusyBox stand-ins for the apps. The real images take many gigabytes, need app secrets and test the apps, not the network or the role. The stand-ins keep everything Compose and the kernel judge.
- 2026-12-06: `vps-backup` gets a CI stand-in through a role variable rather than a copy of the role. The variable's default is the real file, and the role's own tasks run unchanged.
- 2026-12-06: The tailnet draft is a separate override file, not a switch in `compose.yaml`. A switch would put a live path in the file the VPS reads; an override that nothing passes with `-f` cannot reach it.
- 2026-12-06: The network smoke test refuses to run outside CI unless asked. It changes the machine's Docker settings, network namespaces and DOCKER-USER chain, which is safe on a throwaway runner only.
- 2026-12-06: Starter-Hub's connection check uses curl, the transport `rebuild-k8s.sh` uses, so both see the same certificate rules, and the token travels on stdin as in the script.
- 2026-12-06: The first CI runs found a gap in the guard, fixed in the role (spec 0011's log), and two in the stand-ins: AlmaLinux's init image masks `systemd-logind`, which the rehearsal's image now unmasks so `loginctl enable-linger` works as on the VPS, and the image test ran its tools with no writable home, which `ansible-playbook` needs, so it now gives them one as Starter-Hub does.
- 2026-12-07: Starter-Hub's image job, its unit tests and its stand-in Proxmox API moved with its code to [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub), where run 47766259595 passed them ([spec 0022](0022-remove-starter-hub-after-standalone-repo-ci-pass.md)); this spec keeps its file name (D-0067).
- 2026-12-07: [Spec 0023](0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) retired the tailnet draft after the owner's `GO-VPS`: Paperclip's 3100 and its allowed origin are now in `compose.yaml`, `compose.tailnet.draft.yaml` is deleted, and `test_vps_tailnet_draft.sh` checks the listener is live.
