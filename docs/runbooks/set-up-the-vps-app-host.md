---
title: Set up the VPS apps host
status: draft
kind: automated
trigger: once for the VPS, after D-0046's record and the agent box's vps-host wrapper are installed; apply again after each change to role vps_app_host
runner: the pipeline job .github/workflows/lab-vps-host.yml on the agent box's runner, through the box's `vps-host` wrapper
outcome: the VPS has one Linux user per app with rootless Podman (or, once the owner moves it, the Docker Compose project behind a tailnet-only Caddy), user deploy whose sudo allows vps-apply only, Valkey on loopback with a password made on the host, and nothing new listening on a public address
needs: D-0046; for the Docker runtime, docs/specs/2026-12-vps-docker-compose-caddy.md; the agent box with the vps-host wrapper installed (a box limit, D-0036 rule 3); the tailnet steps S1 and S4 of D-0046 rule 4; the private inventory value below
private-values: [vps-name]
files: [hosts/ansible/roles/vps_app_host/, hosts/vps-apps/, hosts/ansible/playbooks/vps-app-host.yml, hosts/ansible/roles/agent_box/files/vps-host.sh, .github/workflows/lab-vps-host.yml]
last-tested: not yet run
superseded-by:
---

# Set up the VPS apps host

**Status:** draft, not run. Written on 2026-11-14 from the code in this PR, the AlmaLinux 10 package lists measured on the VPS, and the docs named in D-0046's evidence. The record is [D-0046](../decisions/README.md), merged with status proposed. Updated on 2026-12-01 for the Docker runtime ([its spec](../specs/2026-12-vps-docker-compose-caddy.md)). The VPS runs the rootless Podman units today; the Docker runtime is code on `main` behind `vps_app_host_runtime`, checked only by the unit tests named under Proofs, and not run on any host, not even the rehearsal VM.

## What it builds

- **Packages** from AlmaLinux 10's own repositories: Podman, catatonit, Valkey, git and ansible-core.
- **One Linux user per app**: `omniroute`, `openclaw`, `hermes` and `paperclip` (D-0066). Each has no password and no login shell, subordinate IDs for rootless Podman, and linger, so its own services run with no one signed in.
- **User `deploy`**, the box's only way in after the narrowing. Its sudo allows `/usr/local/sbin/vps-apply` with the first arguments `host`, `secrets`, `secrets rotate` and `status`, and nothing else.
- **`vps-apply`**, which lets the VPS apply this role to itself from reviewed `main`, as the agent box does (D-0036). `vps-apply host <commit>` refuses a commit that is not on `main`.
- **Valkey** bound to 127.0.0.1 and ::1, with protected mode on, and its password read from a file that only `vps-apply secrets` writes. Valkey stays off until that file exists.
- **A check** that fails the run if any port other than 22 listens on an address that is not loopback or the tailnet's. Port 22 is the owner's own sshd, which this runbook does not change.
- **The runtime**, role variable `vps_app_host_runtime`: `podman` (the default, and what the VPS runs) applies the Quadlet units below; `docker` applies the Docker Compose project instead (see [The Docker runtime](#the-docker-runtime-coded-not-run)). `vps-apply host` passes the role no variables, so the VPS runs whatever the role's defaults on `main` say.
- **`vps-backup`**, root only, installed under either runtime: the backup the owner takes before a cutover, and the switch between the runtimes.

No secret is made by the role. `vps-apply secrets` makes Valkey's password, OmniRoute's own secrets and Paperclip's, after the narrowing (D-0046 rule 4, S5).

## Before you start

- D-0046 is accepted.
- The agent box has the `vps-host` wrapper and its sudo rule. Both are box limits, so they are installed on the agents' pass of their digest, with no owner card (D-0042 rule 4), by an apply from the controller, because the VPS's name below is a new inventory value (D-0046 rule 5). Until then, steps 1 and 2 wait. That keeps the agents' tailnet access to the VPS as it is until the box can do the work (D-0046 rule 5).
- The box's inventory sets `agent_box_vps_host: {name: <vps-name>}`, the VPS's name on the tailnet. It is private, so it is never written here.

## Steps

1. **The owner's go and tailnet step S1.** Each of S1, S4 and S6 gets the owner's go of its own (his typed line, or his tap on a card option the card did not recommend (D-0034 rule 9)), naming that one step and its commit, one step at a time, in that order and each when its step is next (D-0046 rule 6 lets the cards come back to back). S2 (the box's wrapper and sudo rule) is installed first, with no card (D-0042 rule 4), because S1 waits until S2 is installed (D-0046 rule 5). S1 also waits for the tailnet policy job's hold to lift: no plan or apply until the policy template carries the group and `externalTailnets` entry the live policy holds ([Change the tailnet policy file through the pipeline job](run-the-tailnet-policy-as-a-pipeline-job.md)). After S1's go, the tailnet policy job applies S1 (`.github/workflows/lab-tailnet-policy.yml`, plan then apply; [Change the tailnet policy file through the pipeline job](run-the-tailnet-policy-as-a-pipeline-job.md)).
   expect: the tailnet lets the box sign in to the VPS as `root` and `deploy`, and lets agent sessions sign in as `deploy` only.
2. **Bootstrap (S3), once.** Run `vps-host bootstrap` on the agent box (a session may), or start `lab-vps-host` with action `bootstrap`.
   why: `deploy` and `vps-apply` don't exist yet, so the first apply signs in as root.
   expect: the job prints `vps-host: bootstrap ok`. The box's log holds the playbook's output.
3. **Tailnet step S4.** After S4's own card, the tailnet policy job applies S4, which drops `root` from the box's login and adds the `sshTests`.
   expect: the tailnet accepts the new policy, so its tests passed. From then on, `bootstrap` is refused by the tailnet.
4. **The host's secrets (S5).** Start `lab-vps-host` with action `secrets`.
   expect: it prints which secrets it made or kept, never their values: `valkey password` and the six names OmniRoute 3.8.53 reads, `JWT_SECRET`, `API_KEY_SECRET`, `STORAGE_ENCRYPTION_KEY`, `INITIAL_PASSWORD`, `OMNIROUTE_WS_BRIDGE_SECRET` and `REDIS_URL` (Valkey's password, as `redis://:<password>@127.0.0.1:6379`). An older file's `VPS_*` names are dropped; the value of `VPS_OMNIROUTE_WS_BRIDGE_SECRET` is kept as `OMNIROUTE_WS_BRIDGE_SECRET`. Valkey starts. If OmniRoute already runs and its file changed, it is restarted. Then Paperclip's four names (D-0066 rule 7): `POSTGRES_PASSWORD`, `DATABASE_URL` (`postgres://paperclip:<password>@127.0.0.1:5432/paperclip`), `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET`, in `~paperclip/.config/vps-apps/secrets.env`. `secrets rotate` makes the last two again and keeps `POSTGRES_PASSWORD` and `DATABASE_URL`, because PostgreSQL keeps the password of its first start. If Paperclip runs and its file changed, only `paperclip.service` is restarted, and `secrets` waits up to 120 s for its health to answer 200; a failed restart or no health exits 1 and records `FAIL: paperclip restart` or `FAIL: paperclip health`. Paperclip's units start at the next `apply` (step 6) once the file holds all four names.
5. **Check.** Start `lab-vps-host` with action `status`.
   expect: the last good host apply is named; Valkey's password file is present; Valkey is `active`; and `valkey proof: pass`, which means a client with no password was refused and one with the password got `PONG`. Then one line per unit, `omniroute`, `openclaw`, `hermes`, `paperclip-db` and `paperclip`, with its service's state. When OmniRoute is `active`: `omniroute proof: pass (health 200, unauth /v1/models 401)`, which means `GET /api/health` on 127.0.0.1:20128 answered 200 and `GET /v1/models` with no API key was refused. Not yet run on the VPS: OmniRoute's first start and this proof. When `paperclip-db` is `active`: `paperclip-db proof: pass (127.0.0.1:5432 answers PostgreSQL)`, a PostgreSQL protocol reply with no sign-in. When `paperclip` is `active`: `paperclip proof: pass (health 200, authenticated mode)`, which means `GET /api/health` on 127.0.0.1:3100 answered 200 and named `deploymentMode` `authenticated`. Not yet run on the VPS: Paperclip's first start and these proofs.
6. **Start Paperclip.** After step 4 has made its file, start `lab-vps-host` with action `apply`, then `status` (step 5).
   expect: the apply starts `paperclip-db.service`, then `paperclip.service`, and passes its public-port check. Paperclip's first start runs its database migrations: it answered its health after 23 s in the 2026-11-30 run (D-0066). Open its web UI through an SSH tunnel over the tailnet to the VPS's 127.0.0.1:3100.

**The apps' units.** Each app is a Quadlet unit in `hosts/vps-apps/<app>/<app>.container` (OmniRoute 2.5 GiB, OpenClaw 3 GiB, Hermes Agent 4 GiB, D-0046 rule 1), pinned to an image digest, with its host port on 127.0.0.1 only (OmniRoute 20128, OpenClaw 18789, Hermes none). Paperclip has two, listed in start order in the role's `vps_app_host_units`: `paperclip-db.container` (PostgreSQL 16.10, 0.5 GiB, 127.0.0.1:5432) and `paperclip.container` (1.5 GiB, 127.0.0.1:3100), which requires the database's unit and reaches it and OmniRoute through `Network=pasta:-T,5432,-T,20128` (D-0066 rules 2 and 4). Their data is in the `paperclip` user's Podman named volumes `paperclip-db` and `paperclip-data`. Every `apply` copies each file to its app user's `~/.config/containers/systemd/`, runs `systemctl --user daemon-reload` as that user, and fails if the generated service carries no `--memory` cap. Each unit skips itself until `~/.config/vps-apps/secrets.env` exists, which `vps-apply secrets` makes for OmniRoute (S5). Once that file exists, `vps-apply host` starts the unit when it is not running and restarts it when its unit file changed; with no file it leaves the unit alone. OmniRoute is started only once its file sets all six names it reads (step 4), so an apply never starts it on an older file with only `VPS_*` names; the role reads only the names, never a value, and keeps even those out of its output. If `secrets` changes the file while OmniRoute runs and the restart fails, `secrets` exits 1 and records the failure. OpenClaw and Hermes have no secrets file until the provider key step (S7) and their own config, so they are not started yet. OmniRoute's file holds the six names it reads (step 4). Its container uses `Network=pasta:-T,6379`, which forwards only the container's loopback port 6379 to Valkey on the host's 127.0.0.1:6379, with no host networking. Not yet run on the VPS: OmniRoute's first start under these names. Linger is on and each unit has `WantedBy=default.target`, so once `secrets.env` exists a unit also starts at every boot of the VPS, with no apply. Images are pinned to the newest release at least two weeks old (STD-0003 rule 1; the version is in a comment above each `Image=`). To move to a newer image, change the digest in the unit file and merge.

**Close the public SSH door.** When `vps_app_host_harden` is `true` in the inventory, the role's `harden.yml` turns off sshd password login and sets root to key only. It also turns on firewalld with the tailnet's interface trusted and Tailscale's UDP port 41641 open. Port 22 and the `ssh` service leave the public zone unless `vps_app_host_public_ssh` is `true`. It is `false` by default, after the owner's ask of 2026-11-19 04:40:35 UTC that nobody reach the VPS by SSH from the internet. So sshd answers only over the tailnet. The role refuses to start unless Tailscale SSH is on, the tailnet interface exists and root has some authorized key. Afterwards it checks `sshd -t` and the live firewall: the tailnet interface is trusted, and 22/tcp and `ssh` are in the public zone exactly when `vps_app_host_public_ssh` is `true`. Tailscale SSH does not go through sshd, so the agents' way in is untouched. If the tailnet is down, the provider's web console is the way back. Run on 2026-11-19 at 06:52 UTC from main 935d0ab, with the owner's typed go: ok=58 changed=8 failed=0. That run predates `vps_app_host_public_ssh`, so it left 22/tcp public, key-only. The next run closes it.

After a change to role `vps_app_host` merges, start `lab-vps-host` with action `apply`. The VPS checks out `main`'s commit and applies the role to itself.

## The Docker runtime (coded, not run)

With `vps_app_host_runtime: docker` the role runs the apps as the Docker Compose project `vps-apps` instead of the Quadlet units ([the spec](../specs/2026-12-vps-docker-compose-caddy.md)). None of this has run on the VPS or on a rehearsal VM.

- **What it installs.** Docker Engine, its CLI, containerd and Compose, each pinned, from Docker's signed RHEL repository; `daemon.json` with `"ip": "127.0.0.1"` and `"userland-proxy": false`; a drop-in that starts Docker once the tailnet address exists; the guard `vps-apps-docker-user.service`, which fills the `DOCKER-USER` chain (IPv4 and IPv6) so no published port takes a new connection from the public interface; Caddy's own system user `caddy`; and in `/opt/vps-apps/` the files of `hosts/vps-apps/` (`compose.yaml`, `valkey.conf`, `caddy/`) with an `.env` of each app user's uid, gid and home folder, the tailnet IPv4 address and the ACME directory. No secret, host name or domain is in any of them.
- **The containers.** `valkey`, `omniroute`, `openclaw`, `hermes`, `paperclip-db`, `paperclip` and `caddy`, each image pinned by digest except Caddy's, which the role builds on the VPS with its Cloudflare DNS-01 module. Each app runs as its own user's uid and gid on that user's data folder (Hermes Agent's init starts as root with five capabilities and drops to its user). Only Caddy and OmniRoute reach the internet; every other pair that talks has its own internal network, so Paperclip reaches only its database and OmniRoute.
- **Ports.** On the tailnet address only: Caddy's 443, OmniRoute's 20128 and OpenClaw's 18789 (D-0046 rule 16's path from c1). On 127.0.0.1 only: 6379, 5432, 18789, 20128 and 3100. Hermes Agent publishes none.
- **Caddy.** One wildcard site, `*.<domain>`, with routes for `omniroute.`, `openclaw.` and `paperclip.<domain>`. Its first rule answers 403 and closes the connection for any address outside `100.64.0.0/10`, and its admin API is off. It stays off until `/etc/vps-apps/caddy.env` (root, mode 600) holds `CF_DNS_API_TOKEN` and `VPS_DOMAIN`; placing it is the owner's secrets step, never this repository's. Paperclip's and OpenClaw's own web UIs stay on the SSH tunnel until a later change names their HTTPS addresses as allowed origins.
- **Valkey** reads `hosts/vps-apps/valkey.conf`, and the host package's config gets the same `appendonly no`, so `dump.rdb` is Valkey's whole store under either runtime. The apps' addresses for each other change from `127.0.0.1` to the container names (`valkey`, `paperclip-db`, `omniroute`), in the secrets files and in OpenClaw's and Hermes Agent's first-start configs, and back on a rollback.

**Before the cutover.** Each is the owner's step (owner decision A1).

1. **Rehearse twice (D-0046 rule 12).** The cutover and the rollback, twice, on a throwaway AlmaLinux 10 VM on the dev VNet with 8 GiB of memory and 80 GB of disk, the Podman stack, a stub provider and stub secrets, and Let's Encrypt's staging directory; never during a dev rebuild run or the Sunday GPU block. Not built yet: neither that VM nor a path that applies the role to it exists in this repository.
2. **Caddy's private values.** A Cloudflare token for the one zone with DNS edit only, and the domain, in `/etc/vps-apps/caddy.env` on the VPS, with the DNS records the owner adds.
3. **A backup.** From the owner's own root login on the VPS, `vps-backup backup` (`deploy`'s sudo does not name it, D-0046 rule 4).
   expect: one line per file with its size (`paperclip.dump`, `valkey.rdb`, a data tar per app, `secrets.tar`, `manifest.json`), then `pass (<n> tables counted)`, in a root-only folder under `/var/lib/vps-apply/backups/` whose name ends in `-owner`. The cutover refuses unless such a backup passed in the last six hours.

**The cutover.**

1. **The switch.** A PR that sets `vps_app_host_runtime: docker` in the role's defaults merges after the owner's typed go names it and its commit (it writes the `DOCKER-USER` chain, a firewall change). Then start `lab-vps-host` with action `apply`.
   expect: the role installs and writes everything with the Podman units still running, then `vps-backup switch docker` stops Paperclip, OpenClaw, Hermes Agent and OmniRoute, takes the final backup, stops `paperclip-db` and the host's Valkey, starts Docker and the guard, writes the container-name addresses, and restores before any writer starts: Valkey's `dump.rdb` (sha256 checked), PostgreSQL into an empty folder (every table's row count compared) and Paperclip's data. It then starts the project, removes the Quadlet files and passes `vps-backup proofs`. The apply also checks that both chains end in their drop.
2. **Check.** Start `lab-vps-host` with action `status`.
   expect: `runtime: docker`, each container `active`, and a `proof: pass` line for Valkey, OmniRoute, OpenClaw, Hermes Agent, `paperclip-db`, Paperclip and, once its private file exists, Caddy; otherwise `caddy: off (no /etc/vps-apps/caddy.env yet)`.
3. **Measure (D-0046 rule 17).** Each container's memory every 10 seconds for 30 minutes, idle and after one company and one agent in Paperclip. A cap changes only as rule 17 says.

**The rollback.** A PR that sets `vps_app_host_runtime` back to `podman`, after the owner's go, then `apply`. The role puts the Quadlet files back unstarted, and `vps-backup switch podman` stops the writers' containers, takes the final backup from the Docker side, stops the project and Docker, puts the addresses back, restores Valkey's RDB (sha256 checked) before the host's Valkey starts, PostgreSQL into an emptied `paperclip-db` volume and Paperclip's data into `paperclip-data`, and only then starts the writers and passes every proof. A failed check stops it with no writer started. The Podman images, volumes and data stay until a later cleanup.

## Proofs

- `vps-apply status` checks Valkey itself (step 5): no password is refused, the password gets `PONG`.
- `vps-apply status` checks OmniRoute when it runs (step 5): health answers 200 and `/v1/models` with no API key gets 401. It prints only the status codes. Not yet run on the VPS.
- `vps-apply status` checks Paperclip's database and Paperclip when they run (step 5): the database answers PostgreSQL on 127.0.0.1:5432, and Paperclip's health answers 200 in authenticated mode. It prints only the status and pass or fail. Not yet run on the VPS.
- Every apply fails if a port other than 22 listens on a public address (the role's last task).
- Under Docker, `vps-apply status` also checks Hermes Agent, which publishes no port: its gateway state file says `running` and was written since its container last started. And Caddy, once its private file exists: its own health check is healthy and the tailnet address's 443 answers TLS 1.2 or later; it prints neither the address nor the domain. Not yet run on any host.
- `vps-backup proofs`, which ends the cutover, the rollback and every Docker apply, needs a `proof: pass` line for every app (and Caddy's under Docker once its file exists); a missing proof fails like a failed one.
- Unit tests, run by CI with stand-ins for Docker, Podman, PostgreSQL, Valkey and `iptables`: `.github/hosts-check/tests/test_vps_compose.sh`, `test_vps_caddy.sh`, `test_vps_docker_user.sh`, `test_vps_valkey_conf.sh`, `test_vps_backup.sh` and `test_vps_apply.sh`.
- The sudo rule is checked with `visudo` before it is written, and lists `vps-apply` only.
- **The VPS's host key is trusted on first use, on purpose for now.** `vps-host` connects with `StrictHostKeyChecking=accept-new` and its own known-hosts file, so the first run records the key and any later run against a changed key stops. The box reaches the VPS only over the tailnet, where Tailscale's node keys already prove which node answers at that address ([Tailscale SSH](https://tailscale.com/docs/features/tailscale-ssh)). Pinning the key in the box's private inventory is a later step, not built.

## Way back

- To undo a role change, start `apply` after the revert merges. `vps-apply host` takes any commit on `main`.
- To make new secrets, run `secrets-rotate`. Services that read them restart with them. Under Docker, a container whose secrets changed is made again.
- To leave the Docker runtime, follow [the rollback](#the-docker-runtime-coded-not-run).
- To remove the setup, the owner deletes the app users and packages; that is a delete, so it is the owner's step (D-0042 rule 6). The VPS itself is never torn down (D-0035 rule 2).
