---
title: Set up the VPS apps host
status: draft
kind: automated
trigger: once for the VPS, after D-0046's record and the agent box's vps-host wrapper are installed; apply again after each change to role vps_app_host
runner: the pipeline job .github/workflows/lab-vps-host.yml on the agent box's runner, through the box's `vps-host` wrapper
outcome: the VPS has one Linux user per app, its apps in the Docker Compose project behind a tailnet-only Caddy (rootless Podman before the cutover and after a rollback), Paperclip on the tailnet address, the STD-0001 hostname `palapapps01`, user deploy whose sudo allows vps-apply only, Valkey on loopback with a password made on the host, and nothing new listening on a public address
needs: D-0046; for the Docker runtime, docs/specs/0011-vps-docker-compose-caddy.md and docs/specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md; the agent box with the vps-host wrapper installed (a box limit); the tailnet steps S1 and S4 of D-0046 rule 4; the private inventory value below
private-values: [vps-name, vps-hostname]
files: [hosts/ansible/roles/vps_app_host/, hosts/vps-apps/, hosts/ansible/playbooks/vps-app-host.yml, hosts/ansible/playbooks/vps-app-host-rehearsal.yml, hosts/terraform/home/vps-rehearsal/, hosts/ansible/roles/agent_box/files/vps-host.sh, .github/workflows/lab-vps-host.yml]
last-tested: "2026-12-13, VPS routes to hub-mcp only. The full setup was not tested in this check."
superseded-by:
---

# Set up the VPS apps host

**Status:** draft. On 2026-12-13 the VPS reported Docker as its runtime and all seven services passed their host checks. The [route check](#check-access-from-the-vps-to-hub-mcp) ran inside the Hermes, OpenClaw and Paperclip containers. This check did not repeat the full installation, cutover or rollback. See [D-0046](../decisions/README.md), [spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md) and [Rename the host](#rename-the-host-std-0001).

## What it builds

- **Packages** from AlmaLinux 10's own repositories: Podman, catatonit, Valkey, git, ansible-core and PyYAML (python3-pyyaml, which the Hermes sandbox task and proof parse `config.yaml` with).
- **One Linux user per app**: `omniroute`, `openclaw`, `hermes` and `paperclip` (D-0046 rule 15). Each has no password and no login shell, subordinate IDs for rootless Podman, and linger, so its own services run with no one signed in.
- **User `deploy`**, the box's only way in after the narrowing. Its sudo allows `/usr/local/sbin/vps-apply` with the first arguments `host`, `secrets`, `secrets rotate` and `status`, and nothing else.
- **`vps-apply`**, which lets the VPS apply this role to itself from reviewed `main`, as the agent box does. `vps-apply host <commit>` refuses a commit that is not on `main`. When the playbook fails, its line names the task it stopped at (`at TASK [...]`), only if that title is a static task `name:` in the checked-out `hosts/ansible`, and, if `vps-backup` failed, its failure label, only if it is one of that tool's fixed labels; nothing else from the run's log is printed. Whatever `vps-apply` and `vps-backup` run as an app user runs under `env -i` with only `PATH` and that user's own `HOME`, `USER`, `LOGNAME` and `XDG_RUNTIME_DIR`, from `/`: no variable of the caller's reaches it, and rootless Podman fails on the root-only `/var/lib/vps-apply` the apply starts in.
- **Valkey** bound to 127.0.0.1 and ::1, with protected mode on, and its password read from a file that only `vps-apply secrets` writes. Valkey stays off until that file exists.
- **A check** that fails the run if any port other than 22 listens on an address that is not loopback or the tailnet's. Port 22 is the owner's own sshd, which this runbook does not change.
- **The runtime**, role variable `vps_app_host_runtime`: `docker` (the default since spec 0023) applies the Docker Compose project (see [The Docker runtime](#the-docker-runtime)); `podman` applies the Quadlet units below, and is the rollback. `vps-apply host` passes the role no variables, so the VPS runs whatever the role's defaults on `main` say.
- **The hostname** `palapapps01` (STD-0001: prod, AlmaLinux, app, `apps`, 01), the role's default `vps_app_host_hostname`. A name in STD-0001's form in the owner's root-only `/etc/vps-apps/hostname` wins over it; an empty value with no file leaves the hostname alone (the rehearsal). See [Rename the host](#rename-the-host-std-0001).
- **`vps-backup`**, root only, installed under either runtime: the backup the cutover takes and checks before it changes anything, and the switch between the runtimes.

No secret is made by the role. `vps-apply secrets` makes Valkey's password, OmniRoute's own secrets and Paperclip's, after the narrowing (D-0046 rule 4, S5).

## Before you start

- D-0046 is accepted.
- The agent box has the `vps-host` wrapper and its sudo rule. Both are box limits, so they are installed on the agents' pass of their digest, with no owner card, by an apply from the controller, because the VPS's name below is a new inventory value (D-0046 rule 5). Until then, steps 1 and 2 wait. That keeps the agents' tailnet access to the VPS as it is until the box can do the work (D-0046 rule 5).
- The box's inventory sets `agent_box_vps_host: {name: <vps-name>}`, the VPS's name on the tailnet. It is private, so it is never written here.

## Steps

1. **The owner's go and tailnet step S1.** Each of S1 and S4 gets the owner's typed go of its own under `AGENTS.md` rule 1, naming that one step and its commit, one step at a time, in order. S2 (the box's wrapper and sudo rule) is installed first, because S1 waits until S2 is installed (D-0046 rule 5). S1 also waits for the tailnet policy job's hold to lift: no plan or apply until the policy template carries the group and `externalTailnets` entry the live policy holds ([Change the tailnet policy file through the pipeline job](run-the-tailnet-policy-as-a-pipeline-job.md)). After S1's go, the tailnet policy job applies S1 (`.github/workflows/lab-tailnet-policy.yml`, plan then apply; [Change the tailnet policy file through the pipeline job](run-the-tailnet-policy-as-a-pipeline-job.md)).
   expect: the tailnet lets the box sign in to the VPS as `root` and `deploy`, and lets agent sessions sign in as `deploy` only.
2. **Bootstrap (S3), once.** Run `vps-host bootstrap` on the agent box (a session may), or start `lab-vps-host` with action `bootstrap`.
   why: `deploy` and `vps-apply` don't exist yet, so the first apply signs in as root.
   expect: the job prints `vps-host: bootstrap ok`. The box's log holds the playbook's output.
3. **Tailnet step S4.** After S4's own card, the tailnet policy job applies S4, which drops `root` from the box's login and adds the `sshTests`.
   expect: the tailnet accepts the new policy, so its tests passed. From then on, `bootstrap` is refused by the tailnet.
4. **The host's secrets (S5).** Start `lab-vps-host` with action `secrets`.
   expect: it prints which secrets it made or kept, never their values: `valkey password` and the six names OmniRoute 3.8.53 reads, `JWT_SECRET`, `API_KEY_SECRET`, `STORAGE_ENCRYPTION_KEY`, `INITIAL_PASSWORD`, `OMNIROUTE_WS_BRIDGE_SECRET` and `REDIS_URL` (Valkey's password, as `redis://:<password>@127.0.0.1:6379`). An older file's `VPS_*` names are dropped; the value of `VPS_OMNIROUTE_WS_BRIDGE_SECRET` is kept as `OMNIROUTE_WS_BRIDGE_SECRET`. Valkey starts. If OmniRoute already runs and its file changed, it is restarted. Then Paperclip's four names (D-0046 rule 20): `POSTGRES_PASSWORD`, `DATABASE_URL` (`postgres://paperclip:<password>@127.0.0.1:5432/paperclip`), `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET`, in `~paperclip/.config/vps-apps/secrets.env`. `secrets rotate` makes the last two again and keeps `POSTGRES_PASSWORD` and `DATABASE_URL`, because PostgreSQL keeps the password of its first start. If Paperclip runs and its file changed, only `paperclip.service` is restarted, and `secrets` waits up to 120 s for its health to answer 200; a failed restart or no health exits 1 and records `FAIL: paperclip restart` or `FAIL: paperclip health`. Paperclip's units start at the next `apply` (step 6) once the file holds all four names.
5. **Check.** Start `lab-vps-host` with action `status`.
   expect: the last good host apply is named; Valkey's password file is present; Valkey is `active`; and `valkey proof: pass`, which means a client with no password was refused and one with the password got `PONG`. Then one line per unit, `omniroute`, `openclaw`, `hermes`, `paperclip-db` and `paperclip`, with its service's state. When OmniRoute is `active`: `omniroute proof: pass (health 200, unauth /v1/models 401)`, which means `GET /api/health` on 127.0.0.1:20128 answered 200 and `GET /v1/models` with no API key was refused. Not yet run on the VPS: OmniRoute's first start and this proof. When `paperclip-db` is `active`: `paperclip-db proof: pass (127.0.0.1:5432 answers PostgreSQL)`, a PostgreSQL protocol reply with no sign-in. When `paperclip` is `active`: `paperclip proof: pass (health 200, authenticated mode)`, which means `GET /api/health` on 127.0.0.1:3100 answered 200 and named `deploymentMode` `authenticated`. Not yet run on the VPS: Paperclip's first start and these proofs.
6. **Start Paperclip.** After step 4 has made its file, start `lab-vps-host` with action `apply`, then `status` (step 5).
   expect: the apply starts `paperclip-db.service`, then `paperclip.service`, and passes its public-port check. Paperclip's first start runs its database migrations: it answered its health after 23 s in the 2026-11-30 run (D-0046). Under Podman, open its web UI through an SSH tunnel over the tailnet to the VPS's 127.0.0.1:3100; under Docker, at `http://<tailnet address>:3100` from a tailnet device the policy lets in.

**Podman units before cutover or after rollback.** Each app is a Quadlet unit in `hosts/vps-apps/<app>/<app>.container` (OmniRoute 2.5 GiB, OpenClaw 3 GiB, Hermes Agent 4 GiB, D-0046 rule 1), pinned to an image digest, with its host port on 127.0.0.1 only (OmniRoute 20128, OpenClaw 18789, Hermes none). Paperclip has two, listed in start order in the role's `vps_app_host_units`: `paperclip-db.container` (PostgreSQL 16.10, 0.5 GiB, 127.0.0.1:5432) and `paperclip.container` (1.5 GiB, 127.0.0.1:3100), which requires the database's unit and reaches it and OmniRoute through `Network=pasta:-T,5432,-T,20128` (D-0046 rules 15 and 17). Their data is in the `paperclip` user's Podman named volumes `paperclip-db` and `paperclip-data`. Every `apply` copies each file to its app user's `~/.config/containers/systemd/`, runs `systemctl --user daemon-reload` as that user, and fails if the generated service carries no `--memory` cap. Each unit skips itself until `~/.config/vps-apps/secrets.env` exists, which `vps-apply secrets` makes for OmniRoute (S5). Once that file exists, `vps-apply host` starts the unit when it is not running and restarts it when its unit file changed; with no file it leaves the unit alone. OmniRoute is started only once its file sets all six names it reads (step 4), so an apply never starts it on an older file with only `VPS_*` names; the role reads only the names, never a value, and keeps even those out of its output. If `secrets` changes the file while OmniRoute runs and the restart fails, `secrets` exits 1 and records the failure. OpenClaw and Hermes have no secrets file until the provider key step (S7) and their own config, so they are not started yet. OmniRoute's file holds the six names it reads (step 4). Its container uses `Network=pasta:-T,6379`, which forwards only the container's loopback port 6379 to Valkey on the host's 127.0.0.1:6379, with no host networking. Not yet run on the VPS: OmniRoute's first start under these names. Linger is on and each unit has `WantedBy=default.target`, so once `secrets.env` exists a unit also starts at every boot of the VPS, with no apply. Images are pinned to the newest release at least two weeks old (STD-0003 rule 1; the version is in a comment above each `Image=`). To move to a newer image, change the digest in the unit file and merge.

**Close the public SSH door.** When `vps_app_host_harden` is `true` in the inventory, the role's `harden.yml` turns off sshd password login and sets root to key only. It also turns on firewalld with the tailnet's interface trusted and Tailscale's UDP port 41641 open. Port 22 and the `ssh` service leave the public zone unless `vps_app_host_public_ssh` is `true`. It is `false` by default, after the owner's ask of 2026-11-19 04:40:35 UTC that nobody reach the VPS by SSH from the internet. So sshd answers only over the tailnet. The role refuses to start unless Tailscale SSH is on, the tailnet interface exists and root has some authorized key. Afterwards it checks `sshd -t` and the live firewall: the tailnet interface is trusted, and 22/tcp and `ssh` are in the public zone exactly when `vps_app_host_public_ssh` is `true`. Tailscale SSH does not go through sshd, so the agents' way in is untouched. If the tailnet is down, the provider's web console is the way back. Run on 2026-11-19 at 06:52 UTC from main 935d0ab, with the owner's typed go: ok=58 changed=8 failed=0. That run predates `vps_app_host_public_ssh`, so it left 22/tcp public, key-only. The next run closes it.

After a change to role `vps_app_host` merges, start `lab-vps-host` with action `apply`. The VPS checks out `main`'s commit and applies the role to itself.

## The Docker runtime

With `vps_app_host_runtime: docker`, the role's default since [spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md), the role runs the apps as the Docker Compose project `vps-apps` instead of the Quadlet units ([the spec](../specs/0011-vps-docker-compose-caddy.md)). See [spec 0016](../specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md) for the CI rehearsals.

- **What it installs.** Docker Engine, its CLI, containerd and Compose, each pinned, from Docker's signed RHEL repository; `daemon.json` with `"ip": "127.0.0.1"` and `"userland-proxy": false`; a drop-in that starts Docker once the tailnet address exists; the guard `vps-apps-docker-user.service`, which fills the `DOCKER-USER` chain (IPv4 and IPv6) so no published port takes a new connection from the public interface; Caddy's own system user `caddy`; and in `/opt/vps-apps/` the files of `hosts/vps-apps/` (`compose.yaml`, `valkey.conf`, `caddy/`, `hermes/Dockerfile`) with an `.env` of each app user's uid, gid and home folder, Valkey's and Caddy's uid and gid, the tailnet IPv4 address and the ACME directory. No secret, host name or domain is in any of them.
- **The containers.** `valkey`, `omniroute`, `manifest-db`, `manifest-gateway`, `openclaw`, `hermes`, `hermes-qdrant`, `paperclip-db`, `paperclip`, `matrix` and `caddy`, each image pinned by digest except Caddy's (built on the VPS with its Cloudflare DNS-01 module from two digest-pinned stages) and Hermes Agent's (built on the VPS from `hosts/vps-apps/hermes/Dockerfile`, adding `bubblewrap`, LGPL-2.1, Graphify and the Claude Code CLI on top of its digest-pinned upstream base). Each app runs as its own user's uid and gid on that user's data folder (Hermes Agent's init starts as root with five capabilities, no `SYS_ADMIN`, plus `seccomp=unconfined` and `systempaths=unconfined` for unprivileged `bwrap` namespaces, and drops to its user).
- **Manifest first-apply bootstrap order.** On a fresh host where `~manifest/.config/vps-apps/secrets.env` does not exist yet (and `~manifest/db` is empty/absent with neither Manifest container present), `compose.yaml` marks Manifest's `env_file` optional (`required: false`) so `docker compose config` passes, and the first `apply` leaves `manifest-db` and `manifest-gateway` stopped (`off (no manifest secrets.env yet)`). Run `lab-vps-host` with action `secrets` (`vps-apply secrets`) to generate Manifest's mode-0600 `secrets.env`, then run `apply` again to start `manifest-db` and `manifest-gateway` and verify both proofs. Once Manifest has been bootstrapped, missing, empty, truncated, or symlinked secrets or DB paths fail closed across `apply`, `secrets`, `status`, and `vps-backup`.
- **Ports.** Off loopback, on the tailnet address only: Caddy's 443, and OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100 for D-0046 rule 16's path from c1 (Paperclip's since spec 0023). On 127.0.0.1: Valkey's 6379 and `paperclip-db`'s 5432, and 20128, 18789 and 3100 again for the proofs. Nothing is published on `0.0.0.0` or the public address, and the `DOCKER-USER` guard drops any new connection to a published port from the public interface. Hermes Agent publishes none. The tailnet policy, not the role, decides who reaches each tailnet port: c1's egress proxy (`tag:c1-vps-egress`) and the owner's devices.
- **Caddy.** One wildcard site, `*.<domain>`, with routes for `omniroute.`, `openclaw.` and `paperclip.<domain>`. Its first rule answers 403 and closes the connection for any address outside `100.64.0.0/10`, and its admin API is off. It stays off until `/etc/vps-apps/caddy.env` (root, mode 600) holds `CF_DNS_API_TOKEN` and `VPS_DOMAIN`; placing it is the owner's secrets step, never this repository's. OpenClaw's own web UI stays on the SSH tunnel until a later change names its HTTPS address as an allowed origin. Paperclip's allowed origin is `http://<tailnet address>:3100` (`PAPERCLIP_PUBLIC_URL`), so its UI answers there; its Caddy name is a later change too.
- **Valkey** reads `hosts/vps-apps/valkey.conf`, and the host package's config gets the same `appendonly no`, so `dump.rdb` is Valkey's whole store under either runtime. The apps' addresses for each other change from `127.0.0.1` to the Docker names (`valkey`, `paperclip-db-internal`, `omniroute`), in the secrets files and in OpenClaw's and Hermes Agent's first-start configs, and back on a rollback.

**Before the cutover.** Steps 1 to 3 are the owner's (owner decision A1); step 4 is the apply's.

1. **Optional dev-VM rehearsal (D-0046 rule 12).** Large runtime cutovers may be rehearsed on a throwaway AlmaLinux 10 VM on the dev VNet (8 GiB RAM, 80 GB disk, stub secrets, Let's Encrypt staging) when helpful; routine VPS config changes do not require a double dev-VM rehearsal. See [Rehearse on a dev VM](#rehearse-on-a-dev-vm).
2. **Caddy's private values and private Split DNS.** Place a Cloudflare DNS-edit token (for wildcard DNS-01 ACME only) and the domain in `/etc/vps-apps/caddy.env` on the VPS. Configure private hostnames (`omniroute.`, `manifest.`, `openclaw.`, `hermes.`, `paperclip.`, `matrix.<domain>`) through **Tailscale Split DNS -> OPNsense Unbound host overrides** pointing to the VPS's tailnet IPv4 address — never create public Cloudflare A records for private VPS apps. Caddy's DNS-01 challenge writes and removes its own `_acme-challenge` TXT record automatically.
3. **Pin the tailnet name.** The same apply renames the host to `palapapps01`, so first do [Rename the host](#rename-the-host-std-0001), step 1, or the box's `vps-host` may lose the VPS.
4. **The backup, taken by the apply.** No step of the owner's: the cutover's apply runs `vps-backup backup` as root as its first Docker task, while Podman still runs, and stops before any change unless it passes. `deploy`'s sudo still does not name `vps-backup` (D-0046 rule 4); `vps-apply host` runs the role as root. The owner may also run `vps-backup backup` by hand first, from their own root login, to see it pass.
   expect, either way: one line per file with its size (`paperclip.dump`, `valkey.rdb`, a data tar per app, `hermes-data.tar.gz` and `secrets.tar`), then `pass (<n> tables counted)`; the files and their `manifest.json` (each file's size and sha256, each table's row count, `pg_restore --list` passed on the dump) are in a root-only folder under `/var/lib/vps-apply/backups/` whose name ends in `-owner`. `vps-backup switch docker` then checks such a backup passed in the last six hours, which the apply's own just did. Hermes data excludes workspace mirrors (keeping `workspace/pr-bundles`), caches, logs and bundles, and snapshots its SQLite databases with the online backup API; the timer `vps-backup.timer` runs the same backup every four hours, and `vps-backup-freshness.timer` checks `vps-backup check-recent` hourly (logging a `daemon.err` alert if no passing backup exists within six hours).

**The cutover.**

1. **The switch.** [Spec 0023](../specs/0023-vps-docker-compose-cutover-paperclip-tailnet-and-hostname.md)'s PR sets `vps_app_host_runtime: docker` in the role's defaults. It merges after the owner's typed go names it and its commit (it writes the `DOCKER-USER` chain, a firewall change). Pin the tailnet name (step 3 above), then start `lab-vps-host` with action `apply`.
   expect: the role sets the hostname `palapapps01`, then takes and checks the full backup above (a failure stops the apply with Podman untouched), then installs and writes everything with the Podman units still running, then `vps-backup switch docker` stops Paperclip, OpenClaw, Hermes Agent and OmniRoute, takes the final backup, stops `paperclip-db` and the host's Valkey, starts Docker and the guard, writes the Docker addresses, and restores before any writer starts: Valkey's `dump.rdb` (sha256 checked), PostgreSQL into an empty folder (every table's row count compared) and Paperclip's data. It hands Hermes Agent's data folder to the `hermes` user (under Podman, with no keep-id map, its files were a subuid's), then starts the project, removes the Quadlet files and runs `vps-backup proofs`, which must pass. The apply also checks that both chains end in their drop. On a host already on Docker, each apply looks for a file in Hermes Agent's data folder the `hermes` user does not own; if it finds one it hands the folder to that user before the project comes up and then makes the `hermes` container again, so its gateway writes a fresh state.
2. **Check.** Start `lab-vps-host` with action `status`.
   expect: `runtime: docker`, each container `active`, and a `proof: pass` line for Valkey, OmniRoute, OpenClaw, Hermes Agent, `paperclip-db`, Paperclip and, once its private file exists, Caddy; otherwise `caddy: off (no /etc/vps-apps/caddy.env yet)`. It also ends with the backup proof line: `vps-apply: backup proof: pass (<folder-name>)`, or `vps-apply: backup proof: fail (no owner-run backup that passed in the last six hours)` when no owner-run backup passed in the last six hours.
3. **Measure (D-0046 rule 17).** Each container's memory every 10 seconds for 30 minutes, idle and after one company and one agent in Paperclip. A cap changes only as rule 17 says.

**The rollback.** A PR that sets `vps_app_host_runtime` back to `podman`, after the owner's go, then `apply`. The role puts the Quadlet files back unstarted, and `vps-backup switch podman` stops the writers' containers, takes the final backup from the Docker side, stops the project and Docker, puts the addresses back, restores Valkey's RDB (sha256 checked) before the host's Valkey starts, PostgreSQL into an emptied `paperclip-db` volume and Paperclip's data into `paperclip-data`, and only then starts the writers and runs every proof. A failed sha256 or row-count check stops it before any writer starts; the proofs run after the writers started, so a failed proof leaves them running and fails the apply. The Podman images, volumes and data stay until a later cleanup.

**The shared memory collection.** While `hermes-qdrant` runs, `vps-apply secrets` and a passing `vps-apply host` make the collection `shared_cross_harness` (1024 dimensions, Cosine) if it is missing, and print `present`, `created` or `FAIL`; a `FAIL` fails the run. An existing collection is left as it is, its size unchecked. The first `host` run after this change still runs the old `vps-apply` while it installs the new one, so the collection appears on the next `host` or `secrets` run.

## Check access from the VPS to hub-mcp

A healthy app can still time out when it calls the lab. Check this path after a rebuild or when all three apps lose access together. Use the private zone and addresses from inventory. Keep those values out of the repository.

1. Check the live [tailnet policy](run-the-tailnet-policy-as-a-pipeline-job.md) against D-0046 rule 3. Confirm that the VPS tag can reach the private DNS resolver on UDP and TCP 53 and the lab gateway on TCP 443. Check the resolver for the MCP name with `tailscale dns status`. Stop if the grants or advertised routes are missing.
2. On the VPS, check `tailscale debug prefs` for `RouteAll`. Run `ip route get <address>` for both the resolver and the gateway. Both should use `tailscale0`. If they use the public interface and route acceptance is off, review all advertised subnets with the owner. The setting affects the whole VPS.
3. With the owner's go for this change under A1, run `tailscale set --accept-routes=true` on the VPS. Repeat both route checks. Leave the access rules and DNS settings alone.
4. Set `MCP_URL` to the HTTPS origin of hub-mcp without a trailing slash. Run these checks on the VPS without credentials. Check the remote address against the lab gateway. Do not follow redirects.

   ```bash
   for app in hermes openclaw paperclip; do
     for endpoint in healthz mcp .well-known/oauth-protected-resource/mcp; do
       docker exec "$app" curl -sS --max-time 7 -o /dev/null \
         -w "$app $endpoint %{remote_ip} %{http_code}\n" "$MCP_URL/$endpoint"
     done
   done
   ```

5. Expect 200 for health, 401 for the protected endpoint and 200 for discovery in each container. Read the discovery body for each app with the command below. Check that the resource is the expected MCP URL and the authorization server matches the configured issuer. These checks leave signed-in tool calls and phone pairing untested.

   ```bash
   for app in hermes openclaw paperclip; do
     echo "$app"
     docker exec "$app" curl -fsS --max-time 7 "$MCP_URL/.well-known/oauth-protected-resource/mcp"
     echo
   done
   ```

**Way back.** If either route or any container check fails after enabling acceptance, restore the previous off setting with `tailscale set --accept-routes=false`. Confirm `RouteAll` is false and compare both routes with the original results. Never turn it off as rollback if it was already on.

Source: [Tailscale subnet routers](https://tailscale.com/docs/features/subnet-routers) and [the policy template](../../hosts/terraform/home/tailnet-policy/policy.hujson.tftpl).

## Rename the host (STD-0001)

The VPS is an app host, not a Kubernetes node, so STD-0001 gives it a name of the form `<env>alap<what><nn>`: env, `al` for AlmaLinux, `ap` for app, a 3 to 8 letter word, and two digits, 15 characters at most. On 2026-12-07 the owner named it `palapapps01` (prod, AlmaLinux, app, `apps`, 01), and the role's default `vps_app_host_hostname` holds that name, so the first apply at or after that change sets it, in the same apply as the cutover. The old name and the tailnet name stay private. Changing the tailnet's name for a machine is the owner's step (owner decision A1: a tailnet change), with its own typed go.

The role never touches Tailscale. By default Tailscale names a machine after its OS hostname, so a rename can move the machine's tailnet name, and with it the name the agent box's `vps-host` signs in to (`agent_box_vps_host`). The tailnet policy grants by tag (`tag:vps`), not by machine name, so its grants and SSH rules do not change.

1. **Pin the tailnet name first.** From the owner's root login on the VPS, `tailscale set --hostname=<current tailnet name>` ([tailscale set](https://tailscale.com/kb/1080/cli#set)).
   expect: `tailscale status` lists the machine under the same name, so the box still reaches it.
2. **Another name, only if wanted.** `vps-apply host` passes the role no variables, so the VPS takes the default `palapapps01`. For any other name, write it as root in `/etc/vps-apps/hostname` (root, mode 600) on one line; a name in that file wins over the default and over an inventory's `vps_app_host_hostname`.
3. **Apply.** Start `lab-vps-host` with action `apply` (the first time, this is the cutover's apply).
   expect: `failed=0`; `hostnamectl --static` on the VPS prints `palapapps01` (or the file's name). A name not in STD-0001's form fails the run with `not STD-0001's <env>alap<what><nn>` before anything changes.
4. **Move the tailnet name too, if wanted.** `tailscale set --hostname=<new name>` on the VPS (or rename the machine in the tailnet's admin console). Then set `agent_box_vps_host: {name: <new tailnet name>}` in the box's private inventory and apply role `agent_box` from the controller, which rewrites the box's `vps-host.json`.
   expect: `vps-host status` on the box answers. Its known-hosts file records the host key again under the new name on first use (`accept-new`).

Way back: another name in STD-0001's form in the file, then apply. For a name outside STD-0001's form, a PR that sets `vps_app_host_hostname` to empty, then, with no file, `hostnamectl set-hostname <old name>` from the owner's root login. `tailscale set --hostname=` with the old name moves the tailnet name back.

## Rehearse on a dev VM

D-0046 rule 12 makes dev-VM rehearsal an optional best practice for major runtime cutovers (routine VPS config changes do not require a double dev-VM rehearsal). CI already rehearses the same playbook on a stand-in AlmaLinux 10 container (job `vps-alma`, see Proofs); that proves the role's steps, not this VM, its network or the real apps. The run folder `hosts/terraform/home/vps-rehearsal/` makes VM 260 on VNet dev, in pool dev (so the agents' dev token holds its dev-VM rights on it, as on the lab test copy), with 8 GiB and 80 GB, and only when `vps_rehearsal_enabled` is `true`: off, its plan makes nothing, and it shares no state with any other folder. `playbooks/vps-app-host-rehearsal.yml` applies role `vps_app_host` to it from the owner's controller, never to a host in group `vps_app_host`, with the runtime from `-e vps_rehearsal_runtime=podman|docker`, Caddy on Let's Encrypt's staging directory and `vps_app_host_harden` off; it refuses any other value before a role task runs. The rehearsal changes neither the VPS's own path nor the role's defaults (`docker` since spec 0023, the production directory).

**Rules for the whole run.** Every step here is the owner's; `tofu apply` and `tofu destroy` on the Mac, the tailnet join and the run of `iac-access.sh` each wait for a typed go (owner decision A1). Never during a dev rebuild run or the Sunday GPU block: a dev run that starts while VM 260 runs is refused by its preflight (`hosts/rebuild-k8s.sh`, `VPS_REHEARSAL_VMID`), and a stopped VM 260 may stay. The preflight reads it only when a run starts, and nothing in the code knows the GPU block, so start the VM only when neither is going. The VM gets stub secrets only (the ones `vps-apply secrets` makes on it, gone with the VM) and no model provider key, so OmniRoute has no provider. Never run `vps-apply host` on the VM: it applies `main`'s role defaults, which are the VPS's, its hostname among them. The rehearsal playbook sets `vps_app_host_hostname` empty and refuses any other value, so it leaves the VM's hostname alone. Commands run from `hosts/ansible/` unless they say otherwise; `<dev address>` is the VM's address in the private `home.tfvars`.

1. **Room on the dev host.** Read the node's free memory and `local-lvm`'s free space.
   expect: at least 8 GiB of memory and 80 GB free beside what runs; otherwise the rehearsal waits, and so does the cutover.
2. **The IaC token's rights, once.** On the Proxmox host, run `hosts/terraform/home/bootstrap/iac-access.sh` again (after `agent-access.sh`, which makes pool dev).
   expect: `iac-access: done`; the token holds IacOps on `/vms/260` and, unpropagated, on `/pool/dev`.
3. **Make the VM.** In `hosts/terraform/home/vps-rehearsal/`, copy `home.tfvars.example` to the git-ignored `home.tfvars`, fill in the private values, and set `vps_rehearsal_enabled = true`.

   ```sh
   tofu init -backend-config="path=<folder outside the repo>/home-vps-rehearsal.tfstate"
   tofu plan -var-file=home.tfvars
   tofu apply -var-file=home.tfvars
   ```

   expect: the plan shows `Plan: 1 to add, 0 to change, 0 to destroy.`, the one VM 260; the apply makes it and starts it.
4. **Join the tailnet.** On the VM, install Tailscale and join with a one-off ephemeral auth key the owner makes. The Docker runtime publishes on the tailnet address, and its apply stops unless `tailscale ip -4` gives one in `100.64.0.0/10`.
   expect: `tailscale ip -4` prints a `100.` address.
5. **The inventory.** In the private `inventories/home/hosts.yml`, group `vps_app_host_rehearsal` as in `hosts.example.yml`, with `ansible_host` the dev address.
6. **Podman first.**

   ```sh
   ansible-playbook -i inventories/home playbooks/vps-app-host-rehearsal.yml -e vps_rehearsal_runtime=podman
   ```

   expect: `failed=0`, and the public-port check passes. Then on the VM `sudo vps-apply secrets`, the same playbook again (Paperclip starts once its file exists), and `sudo vps-apply status`.
   expect: as in steps 4 to 6 above: Valkey, OmniRoute, `paperclip-db` and Paperclip `active`, each with `proof: pass`.
7. **Test data.** Write one key into Valkey (`valkey-cli` as root, with the password from `/etc/valkey/vps-secret.conf`), and make one company in Paperclip through an SSH tunnel to the VM's 127.0.0.1:3100.
   expect: the key reads back, and the company is listed.
8. **A backup by hand.** On the VM, `sudo vps-backup backup` from the admin login, to see one pass before the cutover takes its own.
   expect: as in [Before the cutover](#the-docker-runtime), step 3: `pass (<n> tables counted)`, in a folder whose name ends in `-owner`.
9. **Caddy's file, if wanted.** For the Caddy proof, `/etc/vps-apps/caddy.env` (root, mode 600) with a Cloudflare token for the zone, DNS edit only, and a name kept for the rehearsal; certificates come from the staging directory. Without the file, Caddy stays off.
10. **The cutover.**

    ```sh
    ansible-playbook -i inventories/home playbooks/vps-app-host-rehearsal.yml -e vps_rehearsal_runtime=docker
    ```

    expect: as in [The cutover](#the-docker-runtime), step 1, ending in `vps-backup proofs` passing and `failed=0`.
11. **Status.** On the VM, `sudo vps-apply status`.
    expect: `runtime: docker`, each container `active`, and `proof: pass` for every app; `caddy: off (no /etc/vps-apps/caddy.env yet)` without step 9.
12. **The public ports.** From the controller, try each published port on the dev address: `nc -z -w 3 <dev address> <port>` for 443, 20128, 18789, 6379, 5432 and 3100.
    expect: none connects; only 22 answers on the dev address.
13. **The data survived.** The Valkey key and the Paperclip company from step 7 are there under Docker.
14. **The rollback.**

    ```sh
    ansible-playbook -i inventories/home playbooks/vps-app-host-rehearsal.yml -e vps_rehearsal_runtime=podman
    ```

    expect: as in [The rollback](#the-docker-runtime); then `sudo vps-apply status` says `runtime: podman` with every proof passing, and the step 7 data is there.
15. **Twice.** Repeat steps 8 to 14 once more; each cutover takes its own fresh backup.
16. **Destroy the VM.** In `hosts/terraform/home/vps-rehearsal/`:

    ```sh
    tofu destroy -var-file=home.tfvars
    ```

    expect: `Destroy complete! Resources: 1 destroyed.` Then set `vps_rehearsal_enabled = false` in `home.tfvars`, remove the VM's entry from `hosts.yml`, and check the tailnet no longer lists it.

What each run shows, and any of the real-host assumptions it settles, goes in the cutover's PR.

## Opt-in budget watcher, quarantine gate, and OpenClaw memory

Three additional `vps_app_host` switches (`tasks/ops_guards.yml`) stay `false` by default so CI rehearsals remain unchanged until enabled in a private inventory:

- **Budget and quota watcher (`vps_app_host_budget_watcher_enabled`):** installs `/usr/local/bin/budget-quota-watcher.py` from `hosts/ansible/roles/agent_box/files/budget-quota-watcher.py` and schedules `budget-quota-watcher.service` and `budget-quota-watcher.timer` (`OnCalendar=daily` by default). Before enabling the timer, create `/etc/vps-apps/budget-watcher.env` as a root-owned `0600` file on the host with `OPENROUTER_API_KEY` and `BUDGET_ALERT_WEBHOOK_URL`; the systemd unit requires that file without `-` and the role stops if it is missing or readable by non-root users. When spend reaches 90% or a probe fails closed, the watcher writes `/var/lib/vps-budget/auto-pause.json`, and `paperclip-delegation-bridge.py` checks that sentinel fail-closed and refuses new `/delegate` requests with HTTP `503`.
- **Supply-chain quarantine intake gate (`vps_app_host_quarantine_gate_enabled`):** installs `/usr/local/bin/skill-supply-chain-quarantine.py` and the fail-closed intake wrapper `/usr/local/bin/vps-skill-intake.py`. Operators and agents run `vps-skill-intake.py <candidate-dir> --target-dir <skills-dir>` (or `--check-only`) before placing an external skill or plugin into a runtime folder; installation proceeds only on `ALLOW_SANDBOX` with exit `0` and stages the receipt before replacing an existing folder (`--force` restores the backup on swap failure, and preserves the backup directory if restoration itself fails). The wrapper enforces quarantine when invoked and does not intercept direct filesystem writes.
- **OpenClaw workspace `MEMORY.md` (`vps_app_host_openclaw_memory_enabled`):** renders `templates/openclaw-memory.md.j2` to `/home/openclaw/data/workspace/MEMORY.md` (`0600`, owned by `openclaw`). Per STD-0004 rules 1 and 2, the domain, notebook repository, and IP inputs (`vps_app_host_openclaw_memory_domain`, `vps_app_host_openclaw_memory_notebook_repo`, `vps_app_host_openclaw_memory_lab_gateway_ip`, `vps_app_host_openclaw_memory_vps_ip`, `vps_app_host_openclaw_memory_llm_host`, `vps_app_host_openclaw_memory_llm_ip`) have no defaults and reject example domains or RFC 5737 placeholders when enabled.

## Opt-in shared memory facade (`hub-mcp` to `hermes-memory-facade`)

`hermes-memory-facade` runs under the opt-in Compose profile `memory-facade` and exposes a read-only Mem0/Qdrant search API behind Caddy HTTPS (`memory.<zone>`, port `443`, `memory-facade-edge:8650`). `c1` nodes have no Tailscale client, so `hub-mcp` reaches it through `apps/vps-egress` (`D-0046` rule 16), one way only.

1. **Provision secret files on the VPS:** create the directory `${HERMES_HOME}/.config/vps-apps/memory-facade` (or set `HERMES_MEMORY_FACADE_SECRETS_DIR`) owned by `hermes:hermes` with mode `0700`, and place three `0600` files inside it:
   - `bearer-token`: dedicated random bearer token shared only with `hub-mcp`;
   - `qdrant-api-key`: matching Qdrant API key for `hermes-qdrant`;
   - `embed-api-key`: API key for embedding calls via `omniroute-llm:20128/v1`.
2. **Start the facade profile:** from the Compose directory on the VPS, run:

   ```sh
   docker compose --profile memory-facade up -d hermes-memory-facade
   ```

3. **Populate OpenBao and Split DNS:** write the matching `bearer-token` value to OpenBao key `c1/hub-mcp`, property `memory-facade-token`, and confirm private Split DNS resolves `memory.<zone>` to `<vps-tailnet-ip>`.
4. **Apply tailnet and chart switches:**
   - Apply `hosts/terraform/home/tailnet-policy` with `vps_egress_enabled = true` so `tag:c1-vps-egress` may reach `tag:vps` on `tcp:443` (alongside `3100`, `20128`, `18789`) while `tag:vps` stays denied `tag:c1-vps-egress:443`.
   - Confirm `hosts/kubernetes/home/c1/apps/vps-egress/values.yaml` lists `{namespace: hub-mcp, name: hub-mcp}` in `allowedClients`.
   - `hosts/kubernetes/home/c1/root/values.yaml` passes `memory.upstreamURL: "https://memory.{zone}"` to `hub-mcp` and automatically switches `memory.enabled` and `memory.confirmed` to `"true"` via `switchAllParameters` when both `vpsEgressEnabled` and `vpsEgressHost` are set. Keep `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml` defaults at `false` (dev clusters) and keep `memory.proxy.proxyURL` at `http://vps-egress.vps-egress.svc.cluster.local:1056`.
5. **Verify:** confirm `hermes-memory-facade` reports healthy (`/healthz` returns `200` inside the container) and that `hub-mcp` serves `memory_stats` and `memory_search` through the proxy with no bearer-token errors.
6. **Rollback:** remove `memory.enabled` / `memory.confirmed` from `hosts/kubernetes/home/c1/root/values.yaml` (or set `vpsEgressEnabled: false`), then run `docker compose --profile memory-facade stop hermes-memory-facade` on the VPS.

## Proofs

- `vps-apply status` checks Valkey itself (step 5): no password is refused, the password gets `PONG`.
- `vps-apply status` checks OmniRoute when it runs (step 5): health answers 200 and `/v1/models` with no API key gets 401. It prints only the status codes. Not yet run on the VPS.
- `vps-apply status` checks Paperclip's database and Paperclip when they run (step 5): the database answers PostgreSQL on 127.0.0.1:5432, and Paperclip's health answers 200 in authenticated mode. It prints only the status and pass or fail. Not yet run on the VPS.
- Every apply fails if a port other than 22 listens on a public address (the role's last task).
- `vps-apply status` checks Hermes Agent when it runs, under either runtime; it publishes no port, so its proof is its gateway state file, which must say `running` and have been written since its container last started. A failing proof adds only the container's restart count under Docker (`restarts: N`) and, when both times are known, the seconds from its start to the state's write (`age_s: N`, negative when written before). Under Docker it also checks Caddy, once its private file exists: its own health check is healthy and the tailnet address's 443 answers TLS 1.2 or later; it prints neither the address nor the domain. Neither proof has run on the VPS or a rehearsal VM.
- `vps-backup backup`, the cutover's first task while Podman runs: a failed dump, `pg_restore --list`, BGSAVE or manifest stops the apply before any change (`test_vps_backup.sh`).
- `vps-backup proofs`, which ends the cutover, the rollback and every Docker apply, needs a `proof: pass` line for every app (and Caddy's under Docker once its file exists); a missing proof fails like a failed one.
- Unit tests, run by CI with stand-ins for Docker, Podman, PostgreSQL, Valkey and `iptables`: `.github/hosts-check/tests/test_vps_compose.sh`, `test_vps_caddy.sh`, `test_vps_docker_user.sh`, `test_vps_valkey_conf.sh`, `test_vps_backup.sh`, `test_vps_apply.sh`, `test_vps_tailnet_draft.sh`, `test_vps_hostname.sh`, and `hosts/tests/test_vps_ops_guards.py` (budget sentinel HTTP `503` pause enforcement, fail-closed skill intake gate, and STD-0004 no-default address checks).
- CI's rehearsals ([spec 0016](../specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md)), on GitHub's runners with no secret and no lab access. They are not a run on a host:
  - job `vps`: `docker compose config` with a stub `.env`; Caddy's image built, with `caddy validate` and `caddy adapt`; and the network smoke test, with the role's `daemon.json` and guard and BusyBox stand-ins for the apps, in network namespaces for the tailnet and the public side;
  - job `vps-alma`: the role on a stand-in AlmaLinux 10 host, `podman`, the cutover to `docker`, `docker` again and the rollback to `podman`, with a stand-in `vps-backup` (`vps_app_host_backup_src`) that moves no app data;
  - job `terraform`: a real `tofu plan` of `vps-rehearsal` against a stand-in endpoint.
- Paperclip's 3100 on the tailnet address is in `hosts/vps-apps/compose.yaml` itself since spec 0023, which retired spec 0016's draft override; `test_vps_tailnet_draft.sh` checks it is published on 127.0.0.1 and the tailnet address only, with its allowed origin there, and that no service publishes on `0.0.0.0`.
- `test_vps_hostname.sh` checks the hostname: `palapapps01` by default, the owner's file winning over it, empty in the rehearsal, refused unless STD-0001's `<env>alap<what><nn>`, set by one task after that check, and no task changes Tailscale.
- The sudo rule is checked with `visudo` before it is written, and lists `vps-apply` only.
- **The VPS's host key is trusted on first use, on purpose for now.** `vps-host` connects with `StrictHostKeyChecking=accept-new` and its own known-hosts file, so the first run records the key and any later run against a changed key stops. The box reaches the VPS only over the tailnet, where Tailscale's node keys already prove which node answers at that address ([Tailscale SSH](https://tailscale.com/docs/features/tailscale-ssh)). Pinning the key in the box's private inventory is a later step, not built.

## Way back

- To undo a role change, start `apply` after the revert merges. `vps-apply host` takes any commit on `main`.
- To make new secrets, run `secrets-rotate`. Services that read them restart with them. Under Docker, a running container whose secrets changed is made again.
- To leave the Docker runtime, follow [the rollback](#the-docker-runtime).
- To remove the setup, the owner deletes the app users and packages; that is a delete, so it is the owner's step. The VPS itself is never torn down (D-0046 rule 10).

## Related

- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md)
- [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md)
- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md)
- [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md)
- [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md)
- [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md)
