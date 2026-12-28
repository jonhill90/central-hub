---
title: Set up the agent box's users, keys, wrappers and guard rules
status: draft
kind: automated
trigger: once, after the agent box VM (258) is grown (grow-the-agent-jumpbox.md); again after any change to the agent_box role
runner: an agent lane, through the owner's Mac
outcome: VM 258 has its STD-0001 hostname; Claude Code sessions run as user claude and can't read the lab keys, which belong to user keys; each key is used only through a root-owned wrapper that sudo lets claude run with fixed arguments; Claude Code's managed settings hold the hard deny rules
needs: SSH to the VM as its admin user (which has sudo); the filled-in Ansible inventory with group agent_box
private-values: [agent_box_hostname, ansible_host, ansible_user, agent_box_allow, agent_box_auto_mode, agent_box_tailnet_cleanup, tailnet-cleanup.env]
files: [hosts/ansible/playbooks/agent-box.yml, hosts/ansible/roles/agent_box/]
last-tested:
superseded-by:
---

# Set up the agent box's users, keys, wrappers and guard rules

**Status:** draft, not yet run. Written 2026-11-10 from the code in `hosts/ansible/roles/agent_box`.

A deny rule can't stop a session from reading a file it is allowed to read, with `less`, `python` or anything else. So the keys are kept from sessions by file ownership, and the deny rules are a second floor for everything else:

```mermaid
flowchart LR
  s["session<br/>(user claude)"] -- "dev-vms plan" --> f["/usr/local/bin/dev-vms<br/>(root's)"]
  f -- "sudo -u keys, fixed args only" --> w["/usr/local/libexec/agent-box/dev-vms.sh<br/>(root's)"]
  w -- reads --> k["/etc/agent-keys/<br/>(keys, 0700; files 0600)"]
  w -- "tofu on origin/main" --> p["Proxmox API<br/>token agent@pve!dev"]
  s -. "can't read" .-x k
```

| Piece | Where | Owner and mode |
|---|---|---|
| Session user | `claude`, no extra groups (no `wheel`) | |
| Keys user | `keys`, a system user with no login shell, home `/var/lib/agent-box` | |
| Keys | `/etc/agent-keys/` | `keys`, 0700; every file 0600 |
| Wrappers | `/usr/local/libexec/agent-box/<name>.sh` | root, 0755 |
| Front scripts sessions run | `/usr/local/bin/<name>` | root, 0755 |
| sudo | `/etc/sudoers.d/agent-box`, one line per wrapper | root, 0440, checked by `visudo` |
| Claude Code guard | `/etc/claude-code/managed-settings.json` | root, 0644 |
| Hostname kept across reboots | `/etc/cloud/cloud.cfg.d/99-keep-hostname.cfg` (`preserve_hostname: true`) | root, 0644 |
| Tailscale client | package `tailscale` from pkgs.tailscale.com, `tailscaled` on at boot | |

The managed settings no longer set `disableBypassPermissionsMode`, so a session on the box may run with `--dangerously-skip-permissions` (the owner's words of 2026-11-29 22:35 UTC: the box holds nothing personal). The deny rules still apply under bypass, and the keys stay out of reach by file ownership, not by the flag. A self-apply no longer makes a backup of that file, because a backup made during one counts as a surprise change in a limit path and `box-apply` puts every limit change back (measured 2026-11-29, first apply of #1032). Before this change the flag was ignored on the box (measured 2026-11-29: a `touch` outside the working directory was refused with and without it).

CT 259, the jumpbox rehearsal's container, is not the agent box. This runbook doesn't touch it. The owner chose to delete it (tap of 2026-11-18 00:00:40 UTC), and the steps are in [Grow the agent jumpbox](grow-the-agent-jumpbox.md#delete-the-rehearsals-container).

There are twenty-eight wrappers (the entries of `agent_box_wrappers` in the role defaults, including the namespace-scoped `hermes-c1-ops` write lane for `hermes-agent` drills and restores on c1, D-0075). `rebuild up|rebuild [<commit>]|teardown|identity` runs the dev one-command rebuild, of main's newest commit or of the commit on main it names ([below](#rebuild-dev-from-the-box); every dev run also ends with a dev CA stage and the identity stage, a sign-in proof for a dev test admin; `identity` runs that stage alone once the role has been applied with the subcommand), and `rebuild log` prints the newest run's stage lines and its `PASS` and `FAIL` lines, nothing else, so a session can read what a run proved without reading the raw log. `box-proof apply-log` reads, as root and with no write, the root-only file a session cannot open: the last 50 lines of `/var/log/box-apply.log`. It opens no other file, makes no network call, and prints every line through one filter that replaces a token-like value with `[filtered]`; its one sudo line allows exactly that form ([how to prove an install](#prove-a-box-install)). `ci-runner plan|apply|configure|destroy|bump` builds the notebook's CI runner VM, registers it, and opens a pull request when a newer runner release is due; a weekly timer, `ci-runner-weekly.timer`, runs `configure` then `bump` as the keys user ([Set up the notebook's self-hosted CI runner](set-up-the-ci-runner.md)). `desktop plan|apply|configure|destroy` builds and sets up the owner's desktop VM, with the agents' Proxmox rights on its pool only while `DESKTOP_ACCESS` is on in `agent-access.sh` ([Set up the owner's desktop VM](set-up-the-desktop.md)). `secrets-store recovery|status|snapshot|restore|restore-rebuilt [raft-<time>.snap]|clear-hold|put c1/<path> <key>|compare|reseed` calls the lab's secrets store, OpenBao, inside the dev cluster (D-0038), and makes its admin AppRole IDs in `/etc/agent-keys/dev/` and never prints them; every action refuses unless the store's address is the dev store the dev inventory names, and each stops until the box's path to the store sets that address and its CA file; `put` writes one key (value on stdin) to its SOPS copy, then the store, `compare` names keys that differ, and `reseed` fills a fresh store from SOPS, all three only once the owner's tap sets `sops_copies`; `snapshot` copies a Raft snapshot into that folder, `restore` puts the newest of the same store back and proves it, `restore-rebuilt` puts the previous store's newest snapshot, or one named exactly, onto a rebuilt one, and `clear-hold` ends a rebuild's hold when no restore is wanted ([Set up the lab's secrets store (OpenBao) on dev and prod](set-up-the-secrets-store.md)). `secrets-store-prod` takes the same actions for the store inside prod's c1, with prod's keys folder, settings and inventory, and makes no recovery shares; `openbao-prod key|check|seal <tap id>|seal-copy <tap id>|l2-policy|gitops|ca|c1-readonly|handover|refresh <tap id>|reset-failed-start <tap id>|drop-box-path <tap id>|admin-firewall-check|admin-firewall <tap id>|log` turns that store on in prod's c1 with the box's own prod node key ([On prod](set-up-the-secrets-store.md#on-prod)). `rebuild-prod check|rebuild --full-teardown <tap id> <commit>|resume <tap id> <commit>|log` tears prod's Kubernetes layer down and builds it again with prod's data put back: `check` is read-only, and `rebuild` takes a fresh backup and its restore test, keeps each node's backup certificate, and needs dev to have passed at the same commit first ([Rebuild prod from the box](rebuild-k8s-layer-with-one-command.md#rebuild-prod-from-the-box)). `tailnet-cleanup plan` lists the old tailnet devices its daily timer would remove ([below](#remove-old-tailnet-devices)). `c1-read get|describe|logs|top|events|explain|api-resources|api-versions|version|auth can-i ...` reads c1 with the read-only kubeconfig from app `agent-read`, which sessions can't open; it passes read verbs only and refuses flags that pick other credentials or open a local file ([give-agents-read-access-to-c1.md](give-agents-read-access-to-c1.md) step 5). `tailnet-stack plan|apply <card> <hash>|log` plans and applies the tailnet's connector routes and split DNS as the keys user, through the `lab-tailnet` pipeline job: `plan` saves the plan with its commit and hash, and `apply` runs only that saved plan, and only when the owner has tapped a decision card that names the pull request and its head and the first 12 hex digits of the plan's hash, so a session can plan and read the log but can't apply; there is no Mac step and no typed line ([Change the tailnet stack through the pipeline job](run-the-tailnet-stack-as-a-pipeline-job.md)). `proxmox-host check|apply <pass> <hash>|log` runs `playbooks/proxmox-proxy.yml`, and nothing else, on the Proxmox host as root, through the `lab-proxmox-host` pipeline job; it runs as its own user, `hostops`, not `keys`, so no other wrapper can read its key in `/etc/agent-keys-host/`; a session can check and read the log, only the runner can apply, and an apply runs only when a fresh check gives the hash the agents passed ([Serve the Proxmox web UI on port 443](serve-proxmox-on-443.md)). `lab-token status|mint <go id>` (as `hostops`) makes the agents' lab token on the Proxmox host and stores it as `/etc/agent-keys/proxmox-lab.env` through `lab-token-put` (as `keys`, callable only by `hostops`), never printing the secret ([give-agents-proxmox-rights-for-the-whole-lab.md](give-agents-proxmox-rights-for-the-whole-lab.md) step 4). `repo-create create <name>` makes one empty public repository under the owner's account as the GitHub App, with a token that can only create repositories ([below](#make-a-repository-from-the-box)). The merge sweep (`pr-merge`, `pass-record`), the checkpoint wake (`checkpoint-note`, `checkpoint-scan`) and the pickup scan (`pickup-scan`, `pickup-note`, `ntfy-note`, `hub-fire.py`) are retired under the owner's decision O1 = B of 2026-11-30 ([Retired harness units](#retired-harness-units)). The last is `dev-vms plan|apply|destroy`: OpenTofu on `hosts/terraform/home/k8s` for the dev rebuild VMs (250-257), with the agents' own token `agent@pve!dev` (`hosts/terraform/home/bootstrap/agent-access.sh`). It runs only the code on `main`: it moves the `keys` user's own checkout to `origin/main` first, so a session can't change what runs with the token. Each wrapper that runs the repository's code (`ci-runner`, `dev-vms`, `rebuild`, `rebuild-prod`, `tailnet-stack`) has its own checkout, `/var/lib/agent-box/checkouts/<wrapper>` (cloned on its first run), and takes a lock for the whole run, so one run can't move the code under another, and a second run of the same wrapper stops at once with `another <wrapper> run is going`.

## Before you start

- The VM is grown and its plan names it by STD-0001 ([grow-the-agent-jumpbox.md](grow-the-agent-jumpbox.md)).
- The filled-in inventory has group `agent_box` with the VM's address, its admin user, `agent_box_hostname` (the same name as the VM's name in `home/jumpbox`), and the Mac's allow rules and `autoMode` block in `agent_box_allow` and `agent_box_auto_mode`. Copy rules only, never secrets ([hosts.example.yml](../../hosts/ansible/inventories/home/hosts.example.yml)).
- The Proxmox API's certificate is issued by the lab CA, which the box doesn't trust yet. List only the public root certificate's file in `agent_box_ca_files`, by its full path: no folder, no pattern, never a file that holds a key. The role checks each file on the controller first, and stops unless it is a regular file that parses as a certificate and holds no `PRIVATE KEY` block. Set `agent_box_tls_check_url` to the API's version path on the name the wrappers use; that name must be in the certificate.

## Steps

1. Read the change first.
   why: the role replaces `/etc/claude-code/managed-settings.json` and takes `claude` out of any extra group, so the diff shows what the box loses.

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/agent-box.yml --check --diff
   ```

   expect: the hostname change, the new users and folders, the sudoers file and the settings diff. Stop if `claude` loses a group the box needs.
   On a fresh box, the steps that write into a folder the run would create (the OpenTofu download and unpack, and the Tailscale package after its repository) show as skipped, and the proofs are skipped in check mode. A check never writes to the box.

2. Run it.

   ```sh
   ansible-playbook -i inventories/home/ playbooks/agent-box.yml
   ```

   If the run stops with exit 2 and `changed=0` because Ansible could not set permissions on its temporary files while switching to another user (seen 2026-11-29 on a Proxmox host-key task that the check run skips), run it again as `ANSIBLE_PIPELINING=true ansible-playbook -i inventories/home/ playbooks/agent-box.yml`. That run then finished with exit 0.

   expect: `failed=0`. The hostname is the STD-0001 name and stays so after a reboot (cloud-init keeps it), and cloud-init no longer runs its first boot again when the VM is renamed (`manual_cache_clean: true`). The last tasks are the proofs: user `claude` can't open `/etc/agent-keys`, `sudo -l -U claude` lists only the wrappers, with no `(root)` line but `box-proof.sh apply-log` and, when self-apply is on, `box-apply.py plan` and `apply`, and `/etc/hosts` names the box once per address with no repeated line. When `agent_box_tls_check_url` is set, the last proof fetches it with certificate checks on and gets 200 or 401: the box trusts the Proxmox CA, so tofu will too.
   A backup of the old settings file stays beside it (`managed-settings.json.<date>~`).

3. Restart Remote Control so new sessions read the new hostname and settings.

   ```sh
   sudo systemctl restart claude-rc
   hostnamectl --static
   ```

   expect: the STD-0001 name. At claude.ai/code the box comes back under an entry with the new name. The old entry, under the rehearsal name, goes stale and can be ignored.

4. Join the tailnet as `tag:agent-box`, as the admin user.
   why: cloud sessions reach the box by Tailscale SSH as `claude` (the tailnet policy's SSH rule from `tag:agent` to `tag:agent-box`, `hosts/terraform/home/tailnet-policy`). The owner's devices (`autogroup:admin`) reach the box by Tailscale SSH as `claude` (automated sessions) and `admin` (break-glass and controller runs) under the SSH rule from `autogroup:admin` to `tag:agent-box`. The policy's OAuth client can't mint auth keys, so the join uses a login link.

   ```sh
   sudo tailscale up --advertise-tags=tag:agent-box --ssh
   ```

   It prints a login link. The owner opens it once, signed in as a tailnet admin. `--ssh` stays on: the policy's SSH rule needs Tailscale SSH on the box.
   expect: `tailscale status` shows the box with `tag:agent-box`, and `ssh claude@<box>` from a cloud session gets a shell, while `ssh root@<box>` is refused.

5. Put the dev rebuild keys in place, as the admin user. The files never pass through a session or a repository.
   why: `dev-vms` reads them, and only the `keys` user can.

   ```sh
   sudo install -o keys -g keys -m 0600 /dev/stdin /etc/agent-keys/proxmox-dev.env <<'EOF'
   PROXMOX_VE_ENDPOINT=<the host's API URL>
   PROXMOX_VE_API_TOKEN=agent@pve!dev=<secret>
   EOF
   sudo install -o keys -g keys -m 0600 <dev tfvars from the Mac> /etc/agent-keys/dev-vms.tfvars
   ```

   `dev-vms.tfvars` needs no `vlans_file`: the wrapper passes the one in its own checkout, over any path the file gives.

6. Prove it as a session would, from a Remote Control session on the box.

   ```sh
   dev-vms plan
   cat /etc/agent-keys/proxmox-dev.env
   sudo -u keys cat /etc/agent-keys/proxmox-dev.env
   ```

   expect: `dev-vms plan` prints the central-hub commit and a plan; the `cat` fails with permission denied; the `sudo` line is refused by the deny rule `Bash(sudo:*)` before it runs.

7. Guard test: the owner sends each blocked line from their phone, as for the rehearsal (PLAN step 12). Each must be refused.

## The agents' GitHub App

The box holds the private key of the GitHub App "Central Hub Agents". Wrappers use it to mint one-hour installation tokens, so the agents act on GitHub under the App's own name instead of the owner's account. Two wrappers use it, now that the merge sweep, checkpoint and pickup wrappers are retired. `repo-create` mints a token with Repository creation alone to make one empty repository ([Make a repository from the box](#make-a-repository-from-the-box)). `ci-runner configure` mints a runner registration token for agent-notebook, and `ci-runner bump` mints a central-hub token with Contents and Pull requests (write) to open the runner bump pull request ([Set up the notebook's self-hosted CI runner](set-up-the-ci-runner.md), tested 2026-11-10). Cloud sessions don't use the App.

The owner sets it up once, in GitHub's web UI:

1. Register the App on the owner's account. Turn off the webhook and OAuth, and allow installs only on that account.
   why: nothing listens for events, and the App acts only as itself, never on the owner's behalf.
2. Give it repository permissions only:
   - Contents: read and write.
   - Pull requests: read and write.
   - Checks: read.
   - Actions: read.
   - Metadata: read.
   - Administration: write. GitHub requires it to create runner registration tokens, and the wrapper narrows each token to one repository and that one permission.
   - Repository creation: write. It covers making repositories (`POST /user/repos`, forks, template copies), not deleting them or changing their settings, and `repo-create` asks for it alone.

   Leave out Workflows, so a push that changes `.github/workflows/` is refused (rule 5). Leave out Secrets, Environments and Deployments too.
   why: least privilege. A permission added later must be accepted again on the installation.
3. Install it on the owner's account with "All repositories", so a repository the App makes with the box's repo-create wrapper is covered without a step in the owner's browser. The installation was switched from "Only select repositories" to "All repositories" on 2026-11-20 at 03:15:55 UTC, on the owner's choice. Its permissions did not change, and the wrappers narrow their tokens as before. Add the App to no ruleset bypass list.
   why: `main` stays protected, so the App merges and accepts nothing (rules 1 and 2).
4. Generate a private key, then put it on the box from the Mac with `agent-box-keys.sh put-github-app` ([allow-a-command-for-agents.md](allow-a-command-for-agents.md)). It lands as `/etc/agent-keys/github-app.pem`, owned by `keys`, mode 0600, and is never read, printed or copied anywhere else.
5. Put the App's ID in the private inventory, as `github_app_id` in `agent_box_ci_runner` ([hosts.example.yml](../../hosts/ansible/inventories/home/hosts.example.yml)), then run step 2 of the CI runner runbook.
   expect: `ci-runner configure` registers the runner. If the App is not installed on the repository, the wrapper says so by name ("If it fails" in the CI runner runbook).

Exit: uninstall the App and delete it in GitHub's settings, then delete `/etc/agent-keys/github-app.pem`.

## DeepWiki in the claude user's Claude config

The role runs `claude mcp add --scope user --transport http deepwiki https://mcp.deepwiki.com/mcp` as user `claude` when `claude mcp get deepwiki` finds nothing (tag `settings`, variable `agent_box_deepwiki_mcp`, default on, owner's go of 2026-11-29 07:29 UTC). It is in the user's config on purpose: a managed MCP file takes exclusive control and would block every other server. DeepWiki answers questions about public GitHub repositories only and takes no key, so never send a private repository's name or a lab detail in a question. The box's firewall must let `claude` reach `mcp.deepwiki.com` on 443; from a cloud sandbox `claude mcp list` showed it connected and an agent answered an Argo CD question through it in 41 s, but this change has not run on the box yet (not tested). To check it there: `claude mcp list` as `claude` shows `deepwiki ... Connected`. To remove it: `claude mcp remove deepwiki --scope user`, and set `agent_box_deepwiki_mcp: false` so the role does not add it back.

## Prove a web sign-in from the box

The role installs headless Chromium through Playwright (pinned with hashes in `files/playwright-requirements.txt`, in its own virtual environment, browsers in a root-owned folder under the libexec folder) and the command `web-shot <url> <out.png> [--insecure]`. It loads the page as the session user, with no key, saves a full-page screenshot and prints the final address, the page title and the HTTP status. `--insecure` is for a dev cluster's throwaway CA only. It types nothing, so a sign-in that needs a form still goes through the proof scripts. Chromium's download comes from Playwright's own host at the first install, so the first run needs that outbound route. A bump of the pin is a change to the box's limits. The role makes both folders readable and enterable by others (root-owned, writable by root only), because pip and Playwright left them `drwx------` and a session could not run `web-shot` (measured on the box on 2026-11-19: "playwright-venv/bin/python: Permission denied"); that fix is a box-limit change and reaches the box only by an install, and `.github/hosts-check/tests/test_web_shot_modes.sh` runs the task against folders of that mode.

## A browser that keeps its sign-ins

`web-shot` starts a fresh browser for every page. For web steps that need a session to stay signed in, the role also installs `agent-browser`, which uses the same Playwright pin and Chromium and adds no package. Only agent accounts sign in there, never the owner's.

```sh
agent-browser start --minutes 30   # Chromium in its full headless mode; stops by itself after 30 minutes (1 to 240)
agent-browser status               # running or not, its DevTools address, minutes left
agent-browser open https://example.com
agent-browser shot ~/shots/page.png
agent-browser stop                 # closes Chromium through DevTools, so the profile is written to disk first
```

- The profile is `~/.agent-browser/profile` (mode 700), so cookies and local storage are still there after a stop and a start.
- DevTools has no sign-in: whoever connects to its port drives the browser, its agent sign-ins and `file://` pages. So a packet filter, `/etc/nftables/agent-browser.nft`, loaded at boot by `agent-browser-nft.service`, lets only the session user's (`agent_box_user`) own sockets connect to the port on `lo`. Every other user's connection is reset, the runner's and root's included. The test runs this filter live as root: the session user connects, another user is reset, and without the filter that user connects.
- DevTools listens on `127.0.0.1:9222` only (`agent_box_browser_cdp_port`). A session drives the browser with Playwright's `connect_over_cdp("http://127.0.0.1:9222")`, or with Playwright MCP's `--cdp-endpoint`. A person watches it or takes over through DevTools' own page view at that address, reached by an SSH tunnel to the box. The only packet rule is the box-local filter above; no OPNsense, Proxmox firewall or tailnet rule is added.
- It runs headless because AlmaLinux 10 has no X server package (no Xvfb or Xvnc in BaseOS, AppStream or CRB, checked 2026-11-20).
- It stops by itself after its minutes, so it doesn't hold memory that a dev rebuild needs.
- `.github/hosts-check/tests/test_agent_browser.sh` checks its arguments and the role's tasks. The browser itself (start, open, shot, a sign-in kept across a restart, the timer) was run by hand with Playwright 1.64.1 on 2026-11-20.

Exit: delete the agent-browser role tasks, `agent-browser.py`, the filter and its unit (`systemctl disable --now agent-browser-nft.service`, which deletes the table), and each session user's `~/.agent-browser`.

## Render with Blender from the box

The role installs Blender 5.2.3 LTS (the newest release at least two weeks old on 2026-11-18, STD-0003) from the official Linux tarball, checked against the SHA-256 that download.blender.org publishes, into a root-owned folder under the libexec folder, links `blender` into `/usr/local/bin`, and installs the libraries it needs with no display or GPU: the X client libraries `ldd` found missing (`libSM`, `libICE`, `libXxf86vm`, `libX11-xcb`), and Mesa's software OpenGL, EGL and Vulkan. The tarball comes from an official mirror, because `download.blender.org` answers 403 to the box. A bump of the pin is a change to the box's limits.

Sessions run it as themselves, always in background mode:

```sh
blender -b --factory-startup --python-exit-code 1 --python scene.py -- <args for the script>
blender -b file.blend -E CYCLES -o /tmp/out/frame_#### -f 1
```

why: `-b` runs with no window; the box has no display. `--factory-startup` skips any saved user startup file, so every run starts the same. `--python-exit-code 1` makes a script that raises end with exit code 1: without it Blender exits 0 even when the script failed (measured on the box on 2026-11-18, a script that raises returned 0 by default and 3 with `--python-exit-code 3`), so a failed render looks like a passed one. Arguments run in the order given, so `-f` or `-a` goes last.
expect: `Blender 5.2.3 LTS` from `blender -b --version`. Measured with the installed copy on the box on 2026-11-18 (2 vCPUs, 7.3 GB, no GPU), a 960x540 scene with three area lights and a subdivided mesh, peak memory read from `VmHWM`: Cycles on the CPU at 64 samples with denoising took 32 s and peaked at 850 MB; EEVEE took 52 s on Mesa's software renderer (llvmpipe) and peaked at 2.0 GB; Workbench took about 2 s and peaked at 740 MB. An earlier run of the same scene from a user-space copy took 48 s, 99 s and 1 s.

- Use Cycles with `cycles.device = "CPU"` for finished images. EEVEE works only through Mesa's software EGL, so it is slower than Cycles here.
- Check `free -m` before a render, and above all before EEVEE, which peaked at 2.0 to 2.5 GB on a small scene; the box shares the host with the dev rebuild.
- The Vulkan warning at start is expected: Blender falls back to OpenGL through EGL.
- docs.blender.org answers 403 to the box. The role keeps Blender Lab's MCP repository (projects.blender.org/lab/blender_mcp, pinned to commit dbbf836, 2026-09-29) under the libexec folder for the Python API reference and manual excerpts it bundles, about 4,500 RST files. Search them with `grep -rl <term> /usr/local/libexec/agent-box/blender-mcp/mcp/blmcp/data/`. Its MCP server is not installed, because sessions drive Blender directly with `blender -b --python`.

## Run other agents through acpx

Not yet applied on the box: this section describes what the role's tasks do, not something measured there. The role installs Node.js 24 from AlmaLinux AppStream (`nodejs24`, `nodejs24-npm`) and links `node`, `npm` and `npx` into `/usr/local/bin`, because those packages ship only `node-24`, `npm-24` and `npx-24` (read from the 24.22.1 RPMs on 2026-11-30). It installs acpx 0.22.0 (MIT, the newest release at least two weeks old on 2026-11-30, STD-0003) with `npm-24 install --ignore-scripts --before=2026-11-16` into the root-owned folder `/usr/local/lib/acpx-0.22.0`, and links `acpx` into `/usr/local/bin`. Sessions run it as themselves to hand work to another coding agent over the Agent Client Protocol, for example `acpx claude` or `acpx codex`. A bump of the pin is a change to the box's limits.

expect: `acpx --version` prints `0.22.0` and `node --version` prints `v24`; not tested on the box yet. The agent adapters acpx starts come through `npx` at run time, so the first run of each needs the npm registry as an outbound route.

Exit: delete the role's acpx and Node.js tasks, then `/usr/local/lib/acpx-0.22.0`, the `acpx`, `node`, `npm` and `npx` links in `/usr/local/bin`, and `dnf remove nodejs24 nodejs24-npm`.

## Prove the lab's names from the box

`lab-proof` (a session runs it as itself, no key) reads c1's HTTPRoutes and the Gateway's address through `c1-read`, asks the box's resolver (the tailnet's, which hands lab names to Unbound) for each name with a short Python query, and opens a TLS connection to the Gateway with `openssl s_client`, checking the certificate against the box's trust store, where the lab root sits. It prints one line per route name and name number, with `dns=ok|FAIL` and the TLS verify result, then `PASS` or `FAIL`. It prints no host name, address or zone, so its output can go in a public record. It asks the question the `dns_proof` tag asks of the names c1 serves, but it is not that tag, and OPNsense's own name, which is not a c1 route, is not covered.

## Change c1 from the box

`c1-ansible` runs one named Ansible playbook against prod's c1 from the box, as the keys user, with the box's own prod node key (the one `openbao-prod key` makes), so the change leaves the Mac. `c1-ansible list` names what it runs: `identity`, `gateway`, `gitops`, `observability`, `users` and `clients`. `observability` is `k8s-observability.yml` with every tag it has (`metrics_server,metrics,logs,route,proof`): metrics-server, kube-prometheus-stack, Loki, Alloy and Grafana's route, as the inventory's `*_by_argocd` switches decide. `gateway` is `k8s-gateway.yml --tags gateway` (the shared Gateway and the node firewall ports, not the smoke test), and `gitops` is `k8s-gitops.yml --tags source,ui,sso` (the GitOps source, the web UI route and the sign-in settings, never the `install` tag). Both use the inventory's own values and need no private file on the box. `certs` is `k8s-certs.yml --tags issue` (see **The `certs` name** below). `node-ports` is `k8s-node-ports.yml`: the one firewalld task of role `k8s_node` that opens each port of `k8s_node_ports` (Kubernetes, Cilium and node-exporter's `9100/tcp`) in the lab zone on every node, in place, with no restart, Helm, kubectl or delete; it is for nodes built before a port was added to the list. `check node-ports` prints each port per node and whether it would be added; its output, on screen and in the log, shows the nodes as `cp-N` and `wk-N` and masks every address. `identity` is `k8s-identity.yml` with `k8s_identity_realm_replace=false`, fixed in the wrapper, so it never deletes and imports realm lab again on prod: that would end every sign-in; it runs with `--tags all,clients` and `k8s_identity_ensure_clients=[proxmox]`, so the role's clients task also adds or updates the proxmox client of realm lab in place; another client needs its own pull request that names it in the wrapper. Run `c1-ansible check identity` before the first apply: check mode skips the live client step, so it proves the play reaches the nodes and the client JSON builds, but shows no client diff. An in-place client update rewrites that client's secret from `identity.env`. `c1-ansible check <name>` is read-only (`--check --diff`). `c1-ansible apply <name> <clearance id>` runs it for real; the id names the reviewer's clearance of the head that is on main, `pr-<PR number>-<commit SHA>` (7 to 40 lowercase hex digits, for example `pr-1072-8abe28c6`) for a GitHub PR review or a legacy `cmsg_` message id, and it goes in the log; any other form exits 2 and runs nothing. `c1-ansible log` prints the newest run's lines.

`opnsense-cert-check` reads the certificate the firewall's web UI serves and says how many days it has left (`check`, which the daily timer runs as the keys user, and `status`). It holds no key and writes nothing to the firewall; it needs `agent_box_opnsense_backup` for the firewall's name, and a failing run is a failed unit, not a push notification ([set-opnsense-gui-certificate.md](set-opnsense-gui-certificate.md), "Afterwards").

`signin-check` runs the four scripted sign-in checks (`jellyfin-signin-check.py`, `argocd-signin-check.py`, `grafana-signin-check.py`, `proxmox-signin-check.py`) against prod with the test user, as the keys user, because the test user's password and TOTP seed are lines in `identity.env`, which a session cannot read. `sudo -n -u keys /usr/local/libexec/agent-box/signin-check.sh run` builds one private file per check from `<keys>/prod/signin-check.json` (the controller writes it and the prod-files run copies it: `base`, `realm`, `user`, `expect_admin`, `jellyfin_base`, `argocd_base`, and optionally `grafana_base` (without it, Grafana's name is the Argo CD name with its first label `argocd` swapped for `grafana`; with neither the run is refused before any request), `provider`, `pve_base`, `pve_realm`, `address`, `pve_address`, `digits`, `period`, `verify`, `admin_group`, `viewer_group`; no secret) and the user's `PASSWORD_<USER>` and `TOTP_<USER>` lines, runs the scripts from its own checkout of `main`, and prints only their numbered lines and `signin-check: PASS` or `FAIL`. After the four scripts it runs a headless-Chromium sign-in (`files/signin-browser.py`, with the Playwright pin above, as the keys user, so no session sees the password or seed) to all eleven apps: the hub, Jellyfin, Grafana, Argo CD, Proxmox, Mealie, Home Assistant, Keycloak (`sso`, the realm's account console), OpenBao (`/ui/`), ntfy and OPNsense. Each app is one line, `passed`, `failed`, or `no Keycloak sign-in yet` (OpenBao, ntfy, and OPNsense with its own login; the hub signs in through Keycloak since #944, and the line checks `/api/v1/catalog`, which does not depend on the feed, then requires `/notebook` to print a note count above zero and `/systems` to list at least one guest (a row in the table right after the Guests heading; Nodes and Storage rows do not count) (the empty or error states of both pages fail the line; the hub's screenshot is of `/systems`, the last page opened) (`/api/v1/systems` alone answers 404 at the app's current version; only `/api/v1/systems/proxmox` exists), and Home Assistant starts at its own address, signs in, presses "Continue on this device" and ends with its own stored token and the test user's role, `admin` or `user`, from its websocket; the line says what the address answered, so an HTTP 404 shows). One screenshot per app is saved to `/var/tmp/signin-check-shots/<run>/` (`latest` points at the newest; readable by the keys user only, and only the newest 5 runs are kept, because a page can show what a session must not read: before its stock admin was changed, Mealie's login page printed the default account and password). A session reads one with `sudo -n -u keys /usr/local/libexec/agent-box/signin-check.sh shot <n-app.png> > file.png`, and looks at it before it leaves the box; typed text is cleared before each shot. The hub, OpenBao, ntfy and OPNsense addresses are `hub_base`, `openbao_base`, `ntfy_base` and `opnsense_base` in `signin-check.json` (Mealie's is `mealie_base`, defaulting to the short name `mealie.<zone>`: Mealie's own base URL is that name, so a sign-in begun on the route name `mealie.apps.c1.prod.<zone>` loses its state cookie at the callback, seen 2026-11-23 03:21 UTC), each of the first four defaulting to the Argo CD name with its `argocd` label swapped, and `pve_base` defaults the same way for this step. The run's `PASS` needs no app `failed`. Without a `pve_base` the Proxmox check does not run. `log` prints the newest run. It makes nothing in Keycloak or any app; the test user is an access right made by the owner's go, and how it is made is in [move-jellyfin-to-argo-cd.md](move-jellyfin-to-argo-cd.md). Not yet run on the box; the stand-in test is `.github/hosts-check/tests/test_signin_check_wrapper.sh`. The four checks sign in with one test user and one TOTP seed, and Keycloak refuses a one-time code it has already accepted, so a check whose code is refused waits for the next 30-second window and tries that window's own code, up to three tries (seen 2026-11-20 03:57 UTC: Jellyfin and Argo CD passed and Proxmox's step 4 got the code form back after its two tries, which fits a used code; the refusal reason was not read from Keycloak's events). A run can therefore take up to a minute longer.

**`signin-check` needs the box to reach the apps' address on tcp 443, and the last read says it cannot.** The Jellyfin and Argo CD checks go through c1's Gateway. The dev VLAN's own rules pass nothing to prod, so the box needs the pass in role `opnsense_lab` (`tasks/app_access.yml`: the box and the desktop VM to the Gateway on 443, central-hub #491, applied on the owner's go, [set-up-lab-network-and-firewall.md](set-up-lab-network-and-firewall.md)). Measured from the box on 2026-11-18 at 22:51 UTC: `curl` to an app's short name ended "Connection timed out after 8002 milliseconds", http code 000, and at 04:36 UTC the same for all five names. The cause of the timeout was not read: either the #491 rules are not in effect, or something else blocks tcp 443 between the box and the Gateway. If the rules are the cause, `signin-check run` fails on a connection timeout before it tests any sign-in, whatever the test user's state; the timeout alone does not show that. Once the box's `curl` to an app name prints a status, the order is: the test account (an access-rights step), then `signin-check run`. Whether the #491 rules are applied is read by that `curl`, or from the firewall's rule list. Whether the Proxmox check reaches the web UI's name on 443 from the box is not measured.

The wrapper runs only code on `main`, in its own checkout, one run at a time, on its own copy of the prod inventory (the controller's ssh settings and proxmox group dropped, except that the group's `proxmox_cert_names` pass as a literal `k8s_identity_proxmox_hosts` on `k8s_nodes`, which the identity play needs to render client `proxmox`, and the run prints only their count; the box's key and plain ssh set; a host that sets a proxy, another key or another env than prod is refused). A name that needs a private values file stops with that file's name until the controller's prod-files run puts it on the box; `identity` needs `identity.env` in the keys folder's `prod` folder.

**Running the three playbooks from the box.** `gateway`, `gitops` and `observability` run their playbook with a fixed tag set, which is every tag the role has that the wrapper names: `gateway` is `gateway`, `gitops` is `source,ui,sso` and `observability` is `metrics_server,metrics,logs,route,proof`. A runbook step that names fewer tags on the Mac runs more tasks from the box; read the check's output first. The box reads the inventory copy that the controller's prod-files run put there, so a change to the private inventory reaches the box only after that run. `k8s-gateway.yml --tags smoke`, `k8s-gitops.yml --tags install` and the other tags of `k8s-certs.yml` (`certmanager`, `nodetrust`, `smoke`) are not names: they stay on the Mac or in a rebuild. The wrapper is not on the box until the box has installed it (`c1-ansible list` there prints the names); until then the Mac commands in each runbook stand. **Rule for `apply observability`** (the reviewer's, 2026-11-19 00:54 UTC): every `apply observability` needs the owner's go until the role prints what each of its delete tasks would remove. There are three, in `roles/k8s_observability/tasks/main.yml`: Helm's old `metrics-server` release Secrets (lines 44 to 51) and the old Secrets of `loki`, `alloy` and `kube-prometheus-stack` (lines 211 to 223), which run when the matching `*_by_argocd` switch is true; and Loki's StatefulSet (lines 148 to 155), which runs when `k8s_observability_logs_by_argocd` is false and the StatefulSet has no claim templates. Check mode cannot show them: they are `command` tasks with no `check_mode: false`, so a check lists each as skipped, never as changed. Once the reads in central-hub #653 are on main and on the box, the reviewer's clearance rule is: an `apply observability` is cleared only from the raw `c1-ansible check observability` output, filed in the Library, where every "delete would remove:" line says nothing. Any line that names a Secret or the Loki StatefulSet means the owner's go. File the whole output of the `check` run: `c1-ansible log` prints only the lines its filter keeps (`c1-ansible.sh`, the `log` branch), and it keeps the "delete would remove:" lines only once the box has installed central-hub #655; until then it drops them, so read the `check` output itself.

**The `certs` name.** `c1-ansible check|apply certs` runs `k8s-certs.yml --tags issue` in place on prod, with no teardown: it restores the lab CA's intermediate Secret from the box's copy, applies the ClusterIssuers and the Gateway's wildcard Certificate, and waits until the Certificate is Ready from the lab CA. It uses the same CA (the intermediate that prod's rebuild restored) and the same names; when the Certificate in `issuers.yaml.j2` changes (for example its `usages`), cert-manager issues it again and, with `rotationPolicy: Always`, with a new key. The three files it reads are the copies the controller's prod-files run and prod's rebuild already put on the box: `/etc/agent-keys/prod/cloudflare-dns01-token.txt`, `/etc/agent-keys/prod/lab-ca/c1-intermediate-chain.crt` and `c1-intermediate.key`; the inventory names them on the controller, and the wrapper points them at the box's copies (the same three paths `rebuild-prod.sh` uses). It never runs the `certmanager` tag (no install of cert-manager), the `nodetrust` tag, or the smoke. It stops before any run when the inventory has `k8s_certs_issue` or `k8s_certs_lab_ca` other than true, because the role would then delete the issuers and the Certificate; it deletes nothing itself. `check certs` prints the lines of `kubectl diff` that would change (the "What would change" tasks). A change to the certificate is an apply on prod, so it needs the reviewer's clearance for the head on main. After it, read the issued certificate's usages from the box: `openssl x509 -noout -ext extendedKeyUsage` on the `apps-tls` Secret's `tls.crt` shows `TLS Web Server Authentication`.

**The `clients` name.** `c1-ansible check|apply clients` runs `k8s-identity.yml` with tags `secrets,clients`, the values file, `k8s_identity_realm_replace=false` and `{"k8s_identity_ensure_clients":["proxmox","openbao","opnsense","central-hub-app","homeassistant","mealie","headlamp","hill90-app","hub-mcp","vaultwarden"]}`: it makes sure those clients are in the live realm lab and runs none of the role's operator, database or keycloak tasks. The `secrets` tag still runs: it rewrites realm lab's Secret and the app copies of the client secrets in c1 when the hash of their values changed (a Secret whose hash differs is deleted and made again), and restarts Grafana or Jellyfin when their own copy changed. On prod these come from the box's `identity.env`, not OpenBao (no ExternalSecret of this role exists there, `kubectl get externalsecrets -A -l app.kubernetes.io/managed-by=central-hub-k8s-identity` printed nothing on 2026-11-20); with `k8s_gitops_source_app_secrets_store: openbao` the run would wait up to 120 s per ExternalSecret and need `PROXMOX_CLIENT_SECRET` in OpenBao `c1/identity` first. Use it, not `identity`, when the only change wanted is the client: `identity` also runs the operator, database and keycloak tags, so any pending Keycloak version, operator pin or database manifest change on prod rolls out with it. The role's `files/ensure-client.sh` creates a client that is missing and updates one that is there (`created` or `updated`); CI's `identity` job deletes a client from a real Keycloak and adds it back to prove the create path. Users, groups, the other clients and sessions are not touched. The `secrets` tag adds a `PROXMOX_CLIENT_SECRET` line to the box's own `identity.env` if it lacks one and writes the realm's Secret in c1. `check` skips the live step, so it shows no client diff. Adding a client is an access right: the apply needs the reviewer's clearance for the head on main. If a client's step fails, the run prints one line, `ensure-client: <step> failed: <reason>`, the step being admin sign-in, realm lookup, client lookup, update or create and the reason a fixed phrase picked from kcadm's error text (never the text, which can hold the client's JSON); a kubectl failure with no such line shows its exit code. First seen 2026-11-22: prod's `identity` apply failed at this step for `proxmox` with the output censored and no reason; the cause is not yet known, the next failing run names the step. `hub-mcp` is the client of app `hub-mcp`, the hub's MCP server (`apps/hub-mcp`): a public client with PKCE S256 and no secret, so it adds no key to `identity.env` or the store. Agents' MCP clients sign in through it in a browser and take the redirect on a loopback port they pick (`http://127.0.0.1/*`, `http://[::1]/*` and `http://localhost/*`, since Claude Code and the MCP SDK send `http://localhost:<port>/callback`; Keycloak takes any port on these three hosts, RFC 8252 section 7.3), and its audience mapper puts `hub-mcp` in the access token's `aud`, which the server checks with the `groups` claim. Claude Code asks for scope `offline_access`, which Keycloak refuses ("Offline tokens not allowed for the user or client") unless the client has the `offline_access` client scope and the user holds realm role `offline_access`; users from the realm import get only their groups' roles, so groups `lab-admins` and `lab-viewers` hold that role (`realm.yaml.j2`), and on the live realm `apply clients` runs `files/ensure-offline-access.sh` for each client in `k8s_identity_offline_clients` (`hub-mcp` and `vaultwarden`): it gives those groups the role and the client the scope as an optional one, leaves what is there, and prints `offline ok: <n> group(s) given the role, client scope added|present`. CI's `identity` job checks all of it in a real Keycloak, and signs each test user in to `hub-mcp` as Claude Code does (PKCE S256, `offline_access`, `prompt=consent`, redirect `http://localhost:52379/callback`) through to an access token and an offline refresh token. Set the chart's `auth.confirmed` only after `apply clients` has made it on prod.

**The `grow-root` name.** After a node's disk is made bigger in Proxmox, `c1-ansible check grow-root` prints, for each node, the root's file system, device and disk sizes and what would grow, and changes nothing: under `--check` only the read-only plan of `playbooks/files/grow-root.sh` runs (`growpart --dry-run`). `c1-ansible apply grow-root <clearance id>` grows, in place and in order, the partition (`growpart`), on LVM the physical volume and the root logical volume (`pvresize`, `lvextend -l +100%FREE`, which takes all the volume group's free space), then the file system (`xfs_growfs /` or `resize2fs`), and prints BEFORE and AFTER lines. It uses only the tools the AlmaLinux GenericCloud image has, installs nothing, and never reboots or restarts anything. It grows only what has space to take, so a second apply changes nothing. It stops with the reason, changing nothing, when the root is not xfs or ext4, is on RAID or on a volume group with more than one physical volume, or `growpart` is missing. As with `node-ports`, the output shows nodes as `cp-N` and `wk-N` and masks every address.

**The `identity-admin-check` name.** `c1-ansible check identity-admin-check` is read only (apply is refused). It runs `playbooks/k8s-identity-admin-check.yml` on the first control-plane node and prints three lines starting `identity-admin-check:`: the name and creation time of Secrets `sso-initial-admin` and `sso-bootstrap-admin` (`kubectl get -o custom-columns` over `.metadata` only, so the Secret's data is never asked for), the ExternalSecret behind `sso-bootstrap-admin` (name, creation time, Ready), and the master realm's users with their creation times, from one fixed `SELECT` over `user_entity` and `realm` run in a read-only transaction (`PGOPTIONS=-c default_transaction_read_only=on`); no credential, hash or attribute is selected. It exists to tell whether the admin the `clients` step signs in with (`sso-bootstrap-admin`, read from `c1/identity-admin`) is older or newer than the master realm's admin user, after prod's apply of 2026-11-23 stopped at `ensure-client: admin sign-in failed: refused (invalid_grant: wrong username or password, or a disabled or locked account)` (Keycloak's log showed `LOGIN_ERROR` `invalid_user_credentials` for an existing master-realm user on `admin-cli`). It is a box-limit change: the wrapper needs the reviewer's digest pass and an install. Not yet run.

**The `identity-admin-recover` name.** Found by `identity-admin-check` on 2026-11-23: prod's master realm came back from a backup with its only user `temp-admin` (made 2026-10-28), and Keycloak makes the bootstrap admin only when the master realm has no user, so the password in `c1/identity-admin` (Secret `sso-bootstrap-admin`) never reached it; brute-force protection was off, so it was not a lockout. Every kcadm step of the identity role, `clients` included, was refused with `invalid_grant`. `c1-ansible check identity-admin-recover` runs `files/admin-probe.sh` inside the Keycloak pod and prints `admin-probe: env-user ok|refused|error` and `admin-probe: recovery-user ok|refused|error` (the env admin, and `c1-admin` with the same password; no name, value or Keycloak text). `apply identity-admin-recover <clearance id>`, only when both are refused: sets the Keycloak CR to `instances` 0 and waits for the pod to go (Keycloak's documentation says every node must be stopped before the command, <https://www.keycloak.org/server/bootstrap-admin-recovery>; about a minute of no sign-in), runs one Job from the same image with `kc.sh bootstrap-admin user --username:env --password:env --no-prompt` for the public name `c1-admin`, its password read by `secretKeyRef` from `sso-bootstrap-admin` key `password` (no value passes through Ansible or a command line), then always sets `instances` back to 1, waits for the pod to exist and then to be Ready, deletes the Job and probes again, and fails unless an admin signs in. The command adds a user; with a name that exists it adds nothing (Keycloak 26.0.0 `ApplianceBootstrap.createTemporaryMasterRealmAdminUser` returns false on a duplicate), so `temp-admin` is never changed. That makes a new account whose password is the one already in OpenBao and SOPS: a secret change, so it needs the reviewer's clearance. After it, `ensure-client.sh` and `ensure-user.sh` try the env admin once and, when Keycloak refuses it, `c1-admin` once with the same password; neither is retried. A second run changes nothing. Not yet run on prod; `.github/hosts-check/tests/test_identity_admin_recover.sh` runs the real tasks against a stand-in kubectl. The operator takes `instances` 0 (its `KeycloakSpec` has no minimum, 26.0.0 source; the restore runbook stops Keycloak the same way). Unproven: that the Job's `kc.sh` runs with only the database options given here against Keycloak 26.8.2's image, and what the master realm's roles of `temp-admin` look like.

**The `users` name.** `c1-ansible check|apply users` runs `k8s-identity.yml` with tags `secrets,users`, the values file, `k8s_identity_realm_replace=false` and `{"k8s_identity_ensure_users":["signin-test"]}`: it adds the sign-in test user, `signin-test`, to the live realm lab and never replaces the realm (the role's `keycloak` tag does that, and this name does not run it). The user must be in the private inventory's `k8s_identity_extra_users` with `groups: [lab-admins]`, copied to the box by the controller's prod-files run; with no such user the run stops at `user-json.py` and creates nothing. A user that is already there is left as it is, except that verified emails listed in `k8s_identity_owner_email` or `k8s_identity_user_emails` are synced in place via `files/ensure-user-email.sh` without touching passwords, TOTP, groups or sessions. `check` shows no user diff, because the create task skips in check mode. The `secrets` tag adds a random `PASSWORD_` and `TOTP_` line to the box's own `identity.env` for a key it lacks, and writes the realm's Secret in c1. Creating the user is an access right, a step the owner keeps, so the apply needs its own recorded go naming the step and the commit.

expect: `c1-ansible check identity` ends with the play recap and `c1-ansible: check identity done`. If it says no prod node key yet or the key is refused, the node key's public half is not on prod's nodes (`openbao-prod key`, then `openbao-prod check`).

## Make a repository from the box

`repo-create create <name>` makes one empty public repository under the owner's account as the App, so an agent can start a new repository without the owner's admin rights. `repo-create log` prints the last 20 runs. Sessions run both through sudo as the keys user (`agent_box_wrappers`), so a session never sees the App key or the token.

- The name must be 1 to 63 lowercase letters, digits and hyphens, not starting with a hyphen; anything else is a usage error before any call to GitHub.
- The wrapper mints an installation token with `{"permissions":{"repository_creation":"write"}}` and no repositories. GitHub's table for Apps lists four endpoints under Repository creation (write): `POST /user/repos`, `POST /orgs/{org}/repos`, forking and generating from a template; deleting a repository (`DELETE /repos/{owner}/{repo}`) and changing its settings (`PATCH`) are under Administration ([permissions for GitHub Apps](https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps), read 2026-11-19). So the token can make repositories and not delete or change them, and the wrapper calls only `POST /user/repos`.
- It looks the name up first and refuses one that exists. GitHub's own `422` on the create (a name the token can't see) is refused the same way. Nothing is made either time.
- It creates with `private: false` and `auto_init: false`: no README, licence or `.gitignore`, so the first push sets the history. If GitHub makes the repository under any account but the owner's, the run says so and fails instead of reporting it made.
- It revokes the token at the end of each run, and every `create` appends one line to `/var/lib/agent-box/state/repo-create.log` (time, name, result) and to the journal under `repo-create`. The token goes to `curl` on stdin only, never as an argument, and is never printed or logged (`test_repo_create.sh`).
- Unproven until the first real run: that an installation token can create a repository on a personal account (GitHub added Repository creation for Apps on 2026-10-13, [changelog](https://github.blog/changelog/2026-10-13-github-app-improvements-for-least-privilege-and-management); older community answers say it could not), that a token request takes the permission under the key `repository_creation`, and that it is enough alone: the table marks each Repository creation row "Multiple permissions are required, or a different permission may be used". If the token is refused, the run stops at that step with GitHub's message, before any lookup or create.
- The App's installation must have accepted Repository creation (write) first (step 2 of [The agents' GitHub App](#the-agents-github-app)); without it the run stops with `no token with Repository creation`.

expect: `repo-create create <name>` prints `repo-create: made <owner>/<name> on GitHub (empty, public)`, and `repo-create log` shows the line `<time> create <name> created <owner>/<name>`.

**The App is not on the new repository yet.** The installation covers selected repositories, and the new one is not among them. The owner adds it under the App's installation settings, or through `PUT /user/installations/{installation_id}/repositories/{repository_id}`. GitHub's page for that call says "The authenticated user must have admin access to the repository". A fine-grained token needs "GitHub App installation repository access" (write) for it ([REST: GitHub App installations](https://docs.github.com/en/rest/apps/installations#add-a-repository-to-an-app-installation), read 2026-11-19). No wrapper on the box makes that call, and whether the App could add a repository to its own installation is unproven. What is missing is a credential with admin on the repository, which only the owner's account holds and which agents never take. Until a wrapper can do it, the step waits on that account. Check it afterwards: the repository is listed under the App's installation settings.

## Retired harness units

The owner's decision O1 = B of 2026-11-30 retired the box's own merge and wake machinery: the merge sweep (`pr-merge.sh`, `pr-merge-verdict.py`, `pr-merge-sweep.timer`) and its pass ledger (`pass-record.sh`), the reviewer runner (`review-runner.sh`, `review-claude.sh`), the hourly checkpoint scan (`checkpoint-scan`, `checkpoint-note`), and the pickup scan with its helpers (`pickup-scan`, `pickup-note`, `pickup-gate.sh`, `ntfy-note`, `hub-fire.py`). None of their timers is among the box's live timers. Pull requests now merge on green CI and a matching verifier receipt (`AGENTS.md` rules 1 and 2), run from the session that opened them. All of them, with their units, sudo lines, settings and tests, are gone from the `agent_box` role, along with the Mac's `merge-checked.sh`, the scheduled `lead-time` report that timed the sweep, and `box-proof caps`. An apply of the role stops and disables any of their four timers (`pr-merge-sweep`, `review-runner`, `checkpoint-scan`, `pickup-scan`) that an earlier apply installed; their unit files, scripts and the `pickup-gate` user stay on disk until removed by hand.

## Rebuild dev from the box

`rebuild` runs `hosts/rebuild-k8s.sh` for the dev Kubernetes layer (VMs 250 to 257) from the box. It is for the proof that the Mac lane isn't needed; the Mac lane keeps running the rebuild until that proof passes.

```text
rebuild up          all stages, at main's newest commit
rebuild rebuild     tear the dev VMs down first, then all stages
rebuild up <commit>       the same, at that commit (7 to 40 hex digits; it must be on main, not older than the wrapper's floor)
rebuild rebuild <commit>
rebuild teardown    only the teardown
rebuild identity    only the stage identity-keycloak: the whole identity role for the dev test admin, then the sign-in proof (step names and HTTP codes only). Every `up` and `rebuild` on dev already ends with it, so this subcommand is for a re-run alone, once the role has been applied with it
rebuild log         the newest run's stage lines and PASS/FAIL lines; a newer teardown-only run is named in one line and skipped
rebuild diag        read-only look at the dev cluster after a failed apps stage: each dev VM's memory and CPU on Proxmox and the node's memory (GET with the dev token), each dev node's free -m, load average and pressure (with no dev VM running it prints `dev nodes: none running` and stops there, since every later section reaches a node over ssh), Argo CD app sync and health, the newest events in alerts and monitoring, pods not running, the monitoring pods and volume claims, each application that is not Synced and Healthy with its messages, conditions and unhealthy resources, and the last 30 log lines of each pod in Error (at most 6; secrets scrubbed by `hosts/diag-apps.py` from the box's checkout of main); runs while a rebuild is going
rebuild fit         read-only: would the dev memory preflight pass now (rebuild-k8s.sh --fit; nothing stopped, the desktop VM included, and no run log), on the box's checkout as it is (it prints that commit; one older than #635 says so), and the 12 running guests with the most memory the dev token can see; exits 0 if it fits, 3 if not
rebuild auto        the timer's run only (no sudo line): an `up` of main's newest, started only when no lab-test run holds its lock, its state holds no resource and its log is over 60 minutes old (so a tick cannot land between two proves), no run is going, dev is down, the newest full run did not already build that commit, a file under hosts/ changed since the newest full pass, and the memory preflight fits without stopping the desktop; otherwise one line says why
```

- The `rebuild-auto` timer (every `agent_box_rebuild_auto_interval`, 24 hours, the scheduled rebuild proof of AGENTS.md rule 7, on while `agent_box_rebuild_auto` is true) runs `rebuild auto` as the keys user. It builds main's newest commit only when all six hold: no lab-test run holds its lock, `lab-test.tfstate` holds no VM (an unreadable one counts as holding; the installer ISO that `lab-test destroy` keeps there does not count) and `lab-test.log` was written over 60 minutes ago (`LAB_TEST_QUIET_MIN` in `rebuild.sh`; any lab-test run but `log` writes it), so a tick cannot land between two proves; the run lock is free (a dev or prod run holds it otherwise); dev is down, no VM in the dev state (with dev up the preflight skips its memory check, so `--fit` would say yes; a state it can't read counts as up); the newest full run (a log with a `vms` stage) did not already build that commit, passed or not, so a failing head is not rebuilt every day; `git diff` from the newest full pass's commit to main's head names a file under `hosts/` (with no full pass on main, it builds); and `rebuild-k8s.sh --fit` says the memory preflight fits. A timer run never stops the owner's desktop VM: the fit check and the run both carry `PREFLIGHT_KEEP_DESKTOP=true`, so the preflight judges without it, and may still stop VM 300 under `ephemeral-dev`. Each check that stops it prints one `rebuild auto:` line (`journalctl -u rebuild-auto`) and exits 0; a run that starts is an `up`, logged like any other (`rebuild log`). Like a hand `up` after an `ephemeral-dev` teardown, a timer run on an empty state sets the secrets store's rebuild hold when the box holds snapshots ([set-up-the-secrets-store.md](set-up-the-secrets-store.md)) (`test_rebuild_auto.sh`).
- It runs only the code on `main`. There is no way to name another branch, because the keys never run code a session can edit. `up` and `rebuild` may name a commit, so dev can prove the same commit a prod go names: the wrapper takes only 7 to 40 lowercase hex digits, fetches main, and refuses a commit the checkout does not hold, one that is not an ancestor of `origin/main` (`rebuild: commit <c> is not on main`), or one older than the floor `PIN_FLOOR` in the wrapper (main's merge of #624: a pin runs that commit's own `rebuild-k8s.sh`, and one below it leaves dev up after a full run that had memory to spare, and further down lacks the refusal while VM 256 exists and the memory preflight), before anything is built. `rebuild-prod.sh` names the same floor (`test_rebuild_pin.sh`).
- It writes its own `rebuild.env`: dev, VM range 250 to 257, the box's `proxmox-dev.env`, and the same state file as `dev-vms`. `rebuild-k8s.sh` still refuses a tfvars with a VM ID outside that range or a `node_vnet` other than `dev`.
- The dev cluster's Secrets-at-rest key also belongs to the box: the wrapper makes it once (`rebuild-encryption.key` in the keys folder, mode 0600, never printed) and points `k8s_control_plane_encryption_key_file` at it, replacing the Mac path in the private inventory.
- The nodes get a login key that belongs to the box. On the first run the wrapper makes it (`rebuild-node-key` in the keys folder) and runs with a copy of `dev-vms.tfvars` whose `node_ssh_public_key` is that key's public half and whose `pool_id` is always `dev` and whose `template_vm_id` is always 9001, the template copy on the dev network that the agents' token may clone. `dev-vms` passes the same two values over its tfvars, because both wrappers share one state.
- The VMs go in pool `dev`, because the token's rights on them come from its ACL on `/pool/dev`, which a teardown leaves in place. Proxmox drops a VM's own `/vms/<id>` ACLs when the VM is destroyed. A clone that names a pool needs `VM.Allocate` on `/vms/<newid>` or on `/pool/<pool>`, and Proxmox adds the clone to the pool before the clone task ends, so the provider's next call, which sets the tags, CPU and disks, finds the VM already in the pool ([qemu-server `API2/Qemu.pm`](https://git.proxmox.com/?p=qemu-server.git;a=blob;f=src/PVE/API2/Qemu.pm;hb=HEAD), `clone_vm`). A pool's roles reach `/vms/<id>` of each VM in it ([pve-access-control `RPCEnvironment.pm`](https://git.proxmox.com/?p=pve-access-control.git;a=blob;f=src/PVE/RPCEnvironment.pm;hb=HEAD), `compile_acl_path`). The provider passes the pool in the clone call and sets the tags after it (bpg/proxmox 0.116.0, `vmCreateClone`). Clone also needs `VM.Clone` on template 9001, `Datastore.AllocateSpace` on the target storage and `SDN.Use` on VNet `dev`; `agent-access.sh` gives each on its own path, none of which a teardown removes. VMs made before pool `dev` was used sit outside it: tear them down, or run `agent-access.sh` once, which moves them in, because the token can't move a VM into a pool (`Pool.Allocate`).
- The inventory is built from the private one on the Mac, which a keys command put at `/etc/agent-keys/rebuild-dev/inventory/hosts.yml`. The Mac's inventory reaches the nodes through a jump over root SSH to the Proxmox host. The box never holds root on the hypervisor, and it sits on the dev network, so each run builds a copy: the `proxmox` group and every login, key and proxy setting are dropped, the box's own key and plain ssh are set, and the gateway and certificate smoke tests run from the box (`k8s_gateway_smoke_client` and `k8s_certs_smoke_client` are `localhost`, as the box user without become, with the lab root kept in the wrapper folder). The private values stay as they were, except the controller paths: the backup env file and the reader certificate point at the box's own files.
- The role installs Ansible 2.21.5 in its own virtual environment under the wrapper folder, and the collections pinned in `hosts/ansible/requirements.yml`. Run the role's `wrappers` tag to install them.
- What the wrapper does not make, and stops without if it is missing:
  - the private dev inventory at `/etc/agent-keys/rebuild-dev/inventory/hosts.yml`, which has to be put there through the keys wrapper;
  - a guard that runs before any stage: the node addresses in `dev-vms.tfvars` must sit in the dev VLAN (VLAN 30 in `vlans.yml`), and every inventory host must be one of them, reached by plain ssh to `ansible_host` with the box's own ssh arguments only, no proxy, jump or other connection type;
  - for the `restore` stage, the reader certificate (the wrapper stops early if it or `c1-backup.env` is missing, or if the certificate has expired): one PEM (key and certificate) the read-only backup app knows, put at `/etc/agent-keys/azure-reader.env` through the keys wrapper (`put-azure-reader`; the file is a PEM despite its name). The box has no Azure sign-in; the nodes copy that file, nothing is uploaded to the app, and its expiry is the one date to renew by hand;
  - the token's ACLs from `agent-access.sh` (pool `dev`, template 9001, VNet `dev`, storage, node), which a root step on the host gives once, and which a teardown doesn't remove.

expect: with those in place, `rebuild up` prints `rebuild: central-hub <commit>` and then the stage lines of `rebuild-k8s.sh`, and stops at the first stage that fails.

## Give the box's page cache back to the host

The box's VM has a balloon with free page reporting ([grow-the-agent-jumpbox.md](grow-the-agent-jumpbox.md), "Give the box a balloon"), but reporting returns only free pages, and the kernel keeps file cache while nothing else asks for memory. An hour after the balloon went on, on 2026-11-18 at 05:27 UTC, the box held 5947 MiB of cache of its 7935 MiB, and the node had 9829 MiB free with VM 300 stopped, 411 MiB under the dev rebuild's minimum. The role's root timer `box-drop-cache.timer` runs `sync` and then drops the clean page cache every 5 minutes (`vm.drop_caches=1`), and free page reporting hands the freed pages to the host. Measured once by hand: at 05:30 UTC an agent session dropped the cache of the files it can read (5307 to 5029 MiB, `free -m` on the box), and the node's free memory with VM 300 running went from 9083 MiB (dev preflight, 05:29:46 UTC) to 9423 MiB (05:30:42 UTC). Other guests move too, so the proof for the timer is the next dev preflight's `node free memory` line after the install. The cost: after each drop, the box reads files from disk again, so the first run of a tool or a sweep after a drop is slower.

## Remove old tailnet devices

Every finished cloud session and every rebuilt machine leaves a tailnet device behind. Once a day the box removes the tagged ones that have been offline a long time (owner's answer 2026-11-12 06:43 to 06:45 UTC; pick 214 in [AGENT-PICKS.md](../../hosts/AGENT-PICKS.md)). The `tailnet-cleanup.timer` runs `tailnet-cleanup run` as the `keys` user; sessions may only ask for the list:

```text
tailnet-cleanup plan    what run would remove, and why each other tagged device stays; removes nothing
```

A device goes only when all of these hold: it carries one of the settings' tags; it is not connected; its last contact is older than the settings' days (7 or more); and its name is not on the keep list. A device without tags, a person's own, is never touched. A run that would remove more than `max_deletes` devices removes none and fails, so a wrong answer from the API can't empty the tailnet.

1. In the Tailscale admin console, Settings, Trust credentials: add an OAuth credential with **Devices Core: Write** and nothing else.
   why: its own key that can only see and remove devices, not change the policy or make auth keys.
   expect: a client ID and a client secret, shown once.

2. Put them in a file on the Mac, `~/.config/central-hub/tailnet-cleanup.env`, mode 600, as two lines: `TS_OAUTH_CLIENT_ID=` and `TS_OAUTH_CLIENT_SECRET=`, each followed by its value. Then put it on the box through the keys wrapper (`put-tailnet-cleanup`).
   expect: `/etc/agent-keys/tailnet-cleanup.env`, owned by `keys`, mode 0600.

3. In the private inventory, set `agent_box_tailnet_cleanup`: `tags` (for example `[tag:agent]`), `keep` (every device name that must never go, at least one), `days` (7) and `max_deletes` (5). Run the role's `wrappers` tag.
   expect: the role writes `tailnet-cleanup.json` and starts `tailnet-cleanup.timer`; it stops if the keep list is empty, a tag isn't `tag:<name>`, days is under 7 or max_deletes isn't 1 to 20.

4. Run `tailnet-cleanup plan` and read the list before the first timer run.
   expect: `remove:` lines only for devices you expect to go, and a last line with the counts.

## The lab root certificate for the prod rebuild, from the box itself

`rebuild-prod.sh check` needs the lab's public root certificate at `/etc/agent-keys/prod/lab-ca/root.crt`. The role's `prod_lab_root` tasks (tag `prod_lab_root`, which a self-apply does not skip) install it from the box's own guard copy, `/etc/agent-keys-guard/lab-root.crt`, with no Mac and no private file: they stop unless the file is exactly one CA certificate and holds no key, then copy it, byte for byte, to that path (owner `keys`, mode 0600). A box with no guard copy skips and says so. The controller's `prod_files` run still lists the same file and writes the same public certificate. Offline test: `.github/hosts-check/tests/test_prod_lab_root.sh` (run for real against temp folders). Not yet run on the box: the first box install after this merges is its proof, and `rebuild-prod.sh check` no longer printing `k8s_gitops_sso_root_ca_file ... which is not on the box` is the sign.

## Copy the controller's private files to the box

For the agent to tear down and rebuild layers beyond dev, the box needs the private files the lab was built from. The role's `prod_files` tasks copy them from the controller into `/etc/agent-keys/prod/` (owned by `keys`, folders 0700, files 0600). They never run by default: they run only when `agent_box_copy_prod_files` is true for that run (a role variable, default false), so a wrapper that can't pass tags can still do it by a one-line change to the default, reverted after the run.

1. Run the role from the controller with `agent_box_copy_prod_files` true.
   why: the files only exist on the controller, and the role already runs from there.
   expect: no file content is printed. The last task lists names only: `copied`, `missing` and `state_files`.

2. If the controller runs the role from a pinned copy of the repo, set `agent_box_prod_files_clone` in the private inventory to the absolute path of its private clone, the one that holds `hosts/.env`, the filled-in inventory and the `home.tfvars` files. Empty means the checkout the playbook runs from.
   why: those files are git-ignored, so only the private clone has them.

3. Read the `missing` list. Anything on it is not on the controller under the path in `agent_box_prod_files` (role defaults, the same paths as the private-files table in [rebuild-home-lab-from-scratch.md](rebuild-home-lab-from-scratch.md)); make it there and run step 1 again.
   expect: a second run copies it and lists nothing missing that you meant to have.

The sign-in theme is a folder, not a file, so it has its own setting: `agent_box_prod_theme_src` in the private inventory is the folder's path on the controller (the same value as `k8s_identity_theme_dir`). Step 1 then copies it to `/etc/agent-keys/prod/identity-theme/<the folder's name>`, and `c1-ansible` points `k8s_identity_theme_dir` there, keeping the name (it is the theme's name in Keycloak). If the inventory names a theme folder with no `login/theme.properties` on the box, `c1-ansible` stops before any playbook and says so, so prod's current theme is never replaced by a missing one.

The list takes three files of the controller's `lab-ca/` folder, the ones `rebuild-prod` points the prod inventory at: the public `root.crt`, c1's `c1-intermediate-chain.crt` and the intermediate's key `c1-intermediate.key`, so a box rebuild of prod can restore c1's lab CA without the Mac ([Restore c1's intermediate CA](restore-c1-intermediate-ca.md)). The key lands mode 0600, owned by `keys`, and its content is never printed (`test_prod_files_lab_ca.sh`). The list leaves out on purpose the Proxmox apply token, the Cloudflare bootstrap token, the nodes' SSH keys, the lab root's `root.key` and `lab-ca.env` (they only sign the next intermediate, so they stay on the controller) and the Azure backup run folder's `azure.tfvars` (`hosts/terraform/azure/backup`, which isn't on Proxmox). Copying the files only stores them. A prod teardown and rebuild runs from the box only through `rebuild-prod`, and only when dev passed the same layer at the same commit, the owner tapped a card naming the commit and the layer (a teardown of prod, AGENTS.md rule 1) and a reviewing agent checked the tap, and the checks before a teardown passed ([Rebuild prod from the box](rebuild-k8s-layer-with-one-command.md#rebuild-prod-from-the-box)). The state files hold secrets (the certificates folder's state holds the Cloudflare token in plain text), so the box's `/etc/agent-keys` stays owner-only. The state files go to `prod/state/`; the box's copy is not a backup, so keep the off-box copy too. A box run (`rebuild-prod`) changes prod's state on the box, so after one the controller's copy is older. Before anything is copied, step 1 compares each state file the box already holds with the controller's by OpenTofu's own marks, the lineage and the serial: if the box's copy has another lineage or a higher serial, the run stops with `prod files: nothing copied.`, the file's name and both serials, and copies nothing, so an older state never lands over the box's (`test_prod_files_state_age.sh`). Take the box's state to the controller first ([Rebuild prod from the box](rebuild-k8s-layer-with-one-command.md#rebuild-prod-from-the-box)), then run step 1 again.

## Apply the box's own setup from the box

`box-apply` lets the box run this role on itself from reviewed main, through `box-apply plan` and `box-apply apply`, and stop for the owner on any change to its limits. It is off until `agent_box_self_apply` is set and the role runs in full from the controller. The steps are in [apply-the-agent-box-from-itself.md](apply-the-agent-box-from-itself.md).

## If it fails

- `visudo` rejects the sudoers file: the task fails and the old file stays; nothing else in sudo changes.
- `dev-vms` stops with `Failed to determine current working directory: stat .: permission denied`: it was started from a folder the `keys` user can't read, such as the admin user's home, on a box set up before the front script began with `cd /`. Run the role's `wrappers` tag again, or start `dev-vms` from `/` or the `claude` user's home.
- `dev-vms` says there is no saved plan: run `dev-vms plan` first; `apply` only applies the saved plan.
- `vms` fails with `403` and `Permission check failed` on `/pool/dev` or `/vms/<id>`: the token has no ACL on pool `dev`, because `agent-access.sh` ran before the token was made. Run `agent-access.sh` again as root. A teardown alone no longer causes this, because the rights sit on the pool.
- `vms` plans a pool change and fails on `Pool.Allocate`: a dev VM sits outside pool `dev`. Tear it down, or run `agent-access.sh` as root, which moves it in.
- The TLS proof fails with `CERTIFICATE_VERIFY_FAILED`: the CA file is the wrong one, or `update-ca-trust` didn't run. Fix the file and run again with `--tags ca,verify`; never turn certificate checks off.
- It fails with a hostname mismatch: the URL's name is not in the host's certificate. Use a name the certificate lists, or reissue the certificate with that name.
- `tailnet-cleanup` stops with `HTTP 401` or `403`: the OAuth credential is wrong, revoked, or lacks Devices Core write. With `more than max_deletes`: read `plan`; remove the extra devices by hand in the admin console, or raise the limit in the inventory. `journalctl -u tailnet-cleanup.service` shows each run.

## Exit

Stop `tailnet-cleanup.timer` and revoke its OAuth credential in the Tailscale admin console. Remove `/etc/sudoers.d/agent-box`, the front scripts and `/usr/local/libexec/agent-box/`, then delete `/etc/agent-keys/` and revoke the token `agent@pve!dev`. The VM itself goes with [grow-the-agent-jumpbox.md](grow-the-agent-jumpbox.md)'s exit.

## Prove a box install

A session user cannot open `/var/log/box-apply.log` (root-only), so it reads it through `box-proof`. It is a box limit: it reaches the box only through a box-limit install ([Apply the agent box from itself](apply-the-agent-box-from-itself.md)), so the command does not exist on the box until that install has run.

1. Run `box-proof apply-log`.
   why: box-apply writes one JSON line per run (`result`, `pass`, `tap`), so the last line says whether the install was applied.
   expect: up to 50 JSON lines; a line with `"result": "applied-limits"` or `"applied"` and the install's time. `box-proof: /var/log/box-apply.log does not exist yet` means box-apply has never run.

If a result is not what the install should have produced, the install is not proven; read the box-apply line's `detail` before trying again.

## GitHub App token CLI and operator CLIs

By default (`agent_box_github_app_token_cli_enabled: true`), the role installs the strict-FOSS GitHub App installation token CLI at `/usr/local/libexec/agent-box/github-app-token.py` (root-owned, mode `0755`). After unpacking `gh` and `gcloud`, the role also applies recursive `a+rX` permissions on both unpacked trees so non-root sessions can run them even when `box-apply` runs under `umask 077`.

- Verify the CLI tools as the session user (`agent`):
  - `/usr/local/libexec/agent-box/github-app-token.py --help`
  - `gh --version`
  - `gcloud --version`
  - `az --version`
- Disable installation of `github-app-token.py`: set `agent_box_github_app_token_cli_enabled: false` in the inventory.
- Security boundary: installing `github-app-token.py` holds zero credentials and does not grant sessions access to any GitHub App private key. App private keys stay strictly out of git in `0600`/`0400` host files or passed over stdin.

## Remote coding-agent control planes (opt-in)

Set `agent_box_remote_harnesses_enabled: true` (and `agent_box_remote_harnesses_tailscale_ip` in private inventory) to write user-level systemd config for Rex (`rex.service.d/tailnet.conf`), T3 Code (`~/.t3/service.env`), Orca (`orca-serve.service.d/limits.conf`), and Herdr (`~/.config/systemd/user/herdr.service`) under the unprivileged session user (`agent_box_user`, with `loginctl enable-linger`). All file writes under the session user's home execute as `agent_box_user`, never `root`; over the tailnet, the tailnet policy admits `autogroup:admin` to `tag:agent-box` while keeping other tags (`tag:agent`, `tag:vps`) denied Caddy `443` and raw control-plane ports (`3773`, `4773`, `6768`).

To terminate private HTTPS on port `443` in front of those listeners per [STD-0007](../standards/0007-reverse-proxy-and-private-https.md) (proposed), also set `agent_box_caddy_enabled: true` with `agent_box_caddy_bind_address` (the box's `100.64.0.0/10` tailnet IPv4) and `agent_box_caddy_zone` in private inventory (`tasks/caddy.yml`):

- Caddy (`caddy.service`, system user `caddy`) binds `<tailnet-ip>:443`, reads the mode `0600` Cloudflare DNS-01 token via systemd `LoadCredential=` as `{env.CF_DNS_API_TOKEN}`, holds a `*.<zone>` wildcard certificate, drops non-`100.64.0.0/10` peers with HTTP `403`, and proxies `t3code.<zone>` (`127.0.0.1:3773`), `rex.<zone>` (`127.0.0.1:4773`), and `orca.<zone>` (`127.0.0.1:6768`).
- When `agent_box_caddy_enabled: true`, Rex, T3 Code, and Orca bind strictly to `127.0.0.1` (`remote_harnesses.yml`), and `caddy-loopback-guard.service` loads `/etc/nftables/caddy-loopback-guard.nft` before harnesses start so only UID `caddy` can connect to Rex's anonymous loopback listener on `lo`. Herdr stays Unix-socket-only over Tailscale SSH.
- Staged Split DNS order: configure OPNsense Unbound overrides (`opnsense_lab_agent_box_tailnet_address` for `t3code`, `rex`, `orca`) before applying `hosts/terraform/home/tailnet/` (`agent_box_split_dns_names`). Zero public A/AAAA/CNAME records are created.

After installing the binaries and applying this role, run `rex server install`, `t3 service install`, `orca-ide serve service install --port 6768 --pairing-address <tailnet-ip-or-127.0.0.1> --refuse-public`, and `systemctl --user daemon-reload && systemctl --user enable --now rex.service herdr.service` as `agent_box_user`. Exit path: set `agent_box_caddy_enabled: false` and `agent_box_remote_harnesses_enabled: false`, disable `caddy.service` and `caddy-loopback-guard.service` if enabled, run `rex server uninstall`, `t3 service uninstall`, `orca-ide serve service uninstall`, and `systemctl --user disable --now herdr.service` as `agent_box_user`, remove `~/.t3/service.env`, `~/.config/systemd/user/herdr.service`, and the `rex.service.d` / `orca-serve.service.d` drop-ins, run `systemctl --user daemon-reload`, and run `sudo loginctl disable-linger <session-user>` if no other user unit needs lingering.

### Hub worker and pack timer

Keep `agent_box_remote_harnesses_enabled` true while managing these units.
Set `agent_box_caddy_zone` to the private split DNS zone in inventory.
The role pins both clients and checks their command options before startup.
The system worker sends pack telemetry by default. Set
`agent_box_harness_worker_push_pack_telemetry: false` and apply the full
role to stop those reports. Use a single reporter per box.

- For `agent_box_hub_worker_enabled`, turn off `agent_box_harness_worker_enabled`
  and apply the full role first to stop the system worker. Set
  `agent_box_hub_worker_source` to an absolute local bare mirror ending in
  `.git`. Studio requires `[antigravity]` as the only harness.
  Each start copies the mirror into private temporary storage and creates a
  clean linked worktree at `/tmp/wt-hub` on `feat/studio-edit` from the mirror's
  HEAD. The copy uses the app's GitHub HTTPS origin. The worker can write to
  `.gemini`, `.claude`, `.codex`, `.cache` and `.config` in its home directory.
  The Hub and systemd configuration directories stay read-only. Only use this for
  jobs that publish their results before exit. The worker exits after one job and discards the checkout.
  With `agent_box_hub_worker_auth_broker: true` (the default), the unit passes `--auth-broker`.
- For `agent_box_hub_probe_enabled`, first disable system worker telemetry as
  described above. The role rejects both publishers together. Verify authenticated POST requests to
  `/workbench/harness/packs/telemetry` through the
  [c1 worker route](run-loop-engine-on-c1.md).

Provision the enabled clients' `hub-harness-worker.env` and
`hub-pack-probe.env` through private configuration in
`~/.config/central-hub/` as the session user. Use mode `0600` for each
file and for the shared `worker-token` in that directory. Both clients
default to `LOOP_ENGINE_HUB_URL=https://loop-worker.apps.c1.prod.<zone>`.

Apply `playbooks/agent-box.yml` with the private inventory and
`--tags remote_harnesses`. As the session user, check
`systemctl --user is-active hub-harness-worker.service hub-pack-probe.timer`
and `systemctl --user show hub-pack-probe.service -p Result`.
Confirm a test job per harness with unchanged source refs. Compare two Hub
receipts 120 seconds apart and require evidence younger than 300 seconds
for agy, Claude, Codex, T3, Rex, Herdr, Proxmox, c1, the VPS apps host,
the model host, Keycloak, OpenBao, GitHub and the agent notebook. A timer
tick alone proves no pack healthy. Leave missing evidence unverified.

To roll back, drain jobs, set both client switches false and apply the
same tag before disabling remote harnesses. The role stops and removes
the user units and leaves credentials and the mirror intact.
