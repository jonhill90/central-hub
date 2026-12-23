---
id: SPEC-0014
kind: spec
title: Give the owner one local Starter-Hub container that checks, dry-runs and runs the existing Kubernetes-layer rebuild
status: proposed
created: 2026-12-06
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Give the owner one local Starter-Hub container that checks, dry-runs and runs the existing Kubernetes-layer rebuild

## What and why

> **Moved, 2026-12-07.** Starter-Hub's code, tests and CI now live in their own public repository, [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub), made from `git subtree split --prefix=hosts/starter-hub` ([D-0067](../decisions/0067-move-starter-hub-out-of-central-hub-into-its-own-repository.md)); [spec 0022](0022-remove-starter-hub-after-standalone-repo-ci-pass.md) removed `hosts/starter-hub/` from this repository. The paths below under `hosts/starter-hub/` and its tests name that repository's files as they were here; the rules and the API are unchanged.

The Kubernetes layer of a cluster is rebuilt by one script, `hosts/rebuild-k8s.sh` ([its runbook](../runbooks/rebuild-k8s-layer-with-one-command.md)). Today it runs from the agent box's `rebuild` and `rebuild-prod` wrappers, or from a controller set up by hand ([set-up-lab-controller.md](../runbooks/set-up-lab-controller.md)). To start a rebuild from a fresh machine, the owner first needs a controller with Ansible, OpenTofu and ssh at the pinned versions, and then needs to know the script's arguments and its stage names.

Starter-Hub is a small container the owner runs on their own machine. It holds the controller tools at the pinned versions and this repository's `hosts/` folder at one commit, and serves a web page on `127.0.0.1` with four parts:

- **Preflight:** whether a private config folder is mounted, and read-only; the pinned `central-hub` commit; the version of each tool; and, for the chosen env, whether `rebuild.env` and the files it names are in place.
- **Target and mode:** `dev` (the default) or `prod`, and `Dry-run` (the default) or `Apply`, with a typed confirmation where it matters.
- **Stage pipeline:** the stages `hosts/rebuild-k8s.sh` defines, in its order, each one included or left out with a click, ending in the hand-off to Argo CD and the in-cluster OpenBao.
- **Live run console:** the run's output line by line, secrets redacted, with the time taken, the exit code and a Cancel button.

The owner's decision 4A (2026-12-06) asked for this. Goals served, from the [PRD](../PRD.md): the current state and the next step are always visible (goal 7, REQ-0006), every piece can be replaced (goal 4), and everything is controllable from this repo (goal 6).

### The Day-0 boundary

Each rule below names the code that holds it.

1. **No second copy of the rebuild.** Starter-Hub has no Ansible, OpenTofu or Helm step of its own. It reads the stage list from `hosts/rebuild-k8s.sh` as text: the `default_stages` line, then every other label of the `run_stage` case, in the script's order (`parse_stages` in `hosts/starter-hub/server.py`). A stage whose branch opens with the script's own dev-only refusal is marked dev only. The page's stage descriptions are display text only; a stage the script adds later is still offered.
2. **Fixed commands, no shell.** A run is one `subprocess.Popen` call with an argument list and `shell=False`, in its own process group (`Hub.execute`). The only commands it ever starts are:
   - apply: `bash hosts/rebuild-k8s.sh <env-dir>`, plus `--only <stage>,<stage>,…` unless the stages chosen are exactly the default list (a full run, where the script adds its own env stages, as on the box);
   - dry-run: `bash -n hosts/rebuild-k8s.sh` (syntax), and on dev `bash hosts/rebuild-k8s.sh <env-dir> --fit`, the script's own read-only memory check, which writes no log and stops nothing.

   A stage name must match `^[a-z][a-z0-9-]{0,39}$` and be one the script defines. `--teardown` is never passed, and the `teardown` stage is never offered: a delete on prod needs the owner's typed go (`AGENTS.md` rule 1). Requests with any other field, an unknown stage, a shell character, an empty list or a dev-only stage on prod are refused with 400.
3. **One run at a time.** A second run while one is active gets 409 and the active run's ID (`Hub.wip`). Cancel sends SIGTERM to the run's process group, so Ansible and OpenTofu stop with the script, and SIGKILL 30 s later if anything is still running.
4. **Dry-run is the default and changes nothing.** `rebuild-k8s.sh` has no dry-run flag, and Starter-Hub does not add one. A dry-run runs the two read-only commands above and prints the exact command an apply would run. `fit: no` (exit 3) is reported as a note, because it judges only a full dev run's memory preflight.
5. **Typed confirmation.** An apply on dev needs `confirm_target` = `dev`. Any run on prod needs `prod`; an apply on prod needs `prod <first 7 characters of the pinned commit>`, and is refused with 403 unless Starter-Hub was started with `--allow-prod-apply`. The page's confirmation never replaces the owner's typed go for a host change (`AGENTS.md` rule 1), and an apply on prod from Starter-Hub stays off until that go and a dev run at the same commit exist (the box's form of the same rule is `rebuild-prod.sh check`, [Rebuild prod from the box](../runbooks/rebuild-k8s-layer-with-one-command.md#rebuild-prod-from-the-box)).
6. **Loopback, and a session token.** The server binds `127.0.0.1:8088` by default. A bind to any other address needs an explicit `--token <value>` or `--token auto`; `--no-token` is allowed on a loopback bind only, and the server refuses to start otherwise. Inside the container it binds `0.0.0.0` with `--token auto`, published only on the host's `127.0.0.1`. The launch token is printed once, in the container's log, and works once: it sets an `HttpOnly`, `SameSite=Strict` session cookie, and a second use is refused. Every request must carry a `Host` of `127.0.0.1`, `localhost` or `::1` (against DNS rebinding); a POST must be JSON and same-origin.
7. **Private files are mounted read-only and never copied.** The image holds no secret, inventory, key, tfvars or state. The owner mounts a private config folder at `/run/starter-hub/config` with `:ro`; the preflight warns when it is writable. `rebuild-k8s.sh` needs an env folder of mode 0700 with a `logs/` folder it can write, so Starter-Hub makes one in its work folder (a tmpfs): `rebuild.env` there is a symlink to the mounted file. The image is built from `git archive` of a commit, and `Containerfile.dockerignore` keeps git-ignored private files out of a build from a working checkout.
8. **Redacted output.** Each line is cleaned before it is kept, so no poll or event stream ever holds the raw line: private keys (a key spread over lines is held back from its `BEGIN` line through its `END` line and shown as one `<redacted private key>`), `Authorization` and bearer values, JWTs, Proxmox API tokens, OpenBao tokens, age keys, GitHub tokens, the value after any setting whose name holds `token`, `secret`, `password`, `passphrase`, `credential`, `api_key` or `private_key`, IPv4 addresses (`<ip>`) and tailnet names (`<tailnet-name>`), as `stage_failure_lines` in the script does for its short log. The child process gets a fixed environment, never the server's own variables.
9. **Pure FOSS, no new dependency.** The server is Python 3 standard library only; the page is one HTML file with no outside script, style, font or image. The image's base is the `docker.io/library/python` digest the c1 charts already pin, OpenTofu is the version and checksum role `agent_box` pins, and Ansible comes from `hosts/ansible/requirements.txt` and `requirements.yml`. The `foss/components` check passes with no new register row.

### The config folder

```text
<private-config>/            mounted read-only at /run/starter-hub/config
  dev/rebuild.env            as in hosts/rebuild.env.example, paths written as the container sees them
  dev/…                      the tfvars, Proxmox token file, inventory and keys it names
  prod/rebuild.env           optional
  zone                       optional: the lab's DNS zone, for the Argo CD and Central Hub links after an apply
```

`TFSTATE` is written by stage `vms`, so its folder needs a read-write mount of its own; the preflight warns when it is not writable. Run logs stay in the work folder and are gone when the container stops; the page shows them while it runs.

### Run it

The build and run commands are in the README of [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub): the image fetches this repository at one pinned commit, given as a build argument (D-0067 rule 3), and runs with the private config folder mounted read-only at `/run/starter-hub/config`, a tmpfs work folder and the page published on `127.0.0.1:8088` only. `docker logs <container>` prints the one-time launch URL. Outside a container, that repository's `server.py --config <dir> --work <dir>` runs the same page on a machine that already has the tools.

### API

| Call | Does |
|---|---|
| `GET /api/preflight?target=dev` | config, commit, runner, tools, the env's checks, the confirmation phrases |
| `GET /api/stages` | the stages from the script, the default list, the hand-off |
| `POST /api/runs` | `{"target", "mode", "stages", "confirm_target"}`; 201 with the run, 400, 403, 409 or 415 |
| `GET /api/runs/<id>?after=<n>` | status, exit code, elapsed seconds and the lines from `n` on |
| `GET /api/runs/<id>/events` | the same lines as server-sent events, then `end` |
| `POST /api/runs/<id>/cancel` | SIGTERM to the run's process group |

## What has been proven, and what has not

- `hosts/rebuild-k8s.sh` has two clean dev runs in a row, twice (2026-11-13 and 2026-11-20, [Proven runs](../runbooks/rebuild-k8s-layer-with-one-command.md#proven-runs)), all from the agent box. Its runbook lists no clean prod run and says prod has not been rebuilt with it.
- Starter-Hub itself has run only against a stub of the script, in its tests, and on the drafting agent's machine for the screenshots. It has not run a stage on the lab. The first real use is a dev dry-run, then a dev apply, each a step of the manual criteria below.
- The image was built for arm64 on the drafting agent's machine; amd64 was not built. Reaching the lab from inside the container (the Proxmox API, the nodes' ssh) depends on the owner's network and has not been tried.

## Out of scope

- **Milestone 2, bare metal:** the whole order from an empty Proxmox host up ([rebuild-home-lab-from-scratch.md](../runbooks/rebuild-home-lab-from-scratch.md), still `draft`; the owner's 15-step plan). Starter-Hub covers only the Kubernetes layer that `rebuild-k8s.sh` covers. Each later step is its own spec, and wraps that step's existing runner the same way.
- **Milestone 3, Talos on three machines:** c1 runs kubeadm ([D-0050](../decisions/0050-install-kubernetes-on-c1-with-kubeadm-from-ansible.md)); a move to Talos is its own decision record (D-0050, option 3).
- A teardown from Starter-Hub, a shell or command box of any kind, and any write to git.
- Keeping run logs after the container stops.
- Changes to `hosts/rebuild-k8s.sh` or the box's wrappers.

## Acceptance criteria

### Automated

- [ ] Starter-Hub's unit tests pass in [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub)'s CI (they moved there with the code, D-0067). They cover preflight with and without a config; the stages read from the real script; the non-loopback, token and one-time-token rules; Host, Origin and content-type refusals; every allowlist refusal; 409 for a second run; a dry-run that starts no stage; an apply whose output has no stub secret, address or tailnet name; a failed stage's exit code; SIGTERM cancel; the event stream; the page with no outside URL; and the Containerfile's pins.
- [ ] `bash .github/hosts-check/tests/test_rebuild_k8s_fit_contract.sh` in this repository: the stage list, the dev-only stages and the `--fit` answers the page reads from `hosts/rebuild-k8s.sh` are unchanged (D-0067 rule 6).
- [ ] `python3 .github/hosts-check/check_hosts.py .`, `python3 -I .github/foss-check/check_components.py .` and the `hosts`, `foss`, `docs`, `gate` and `spec-line` workflows pass.

### Manual (what the owner checks)

- [ ] The image builds from `git archive` and the page opens from the launch URL in `docker logs`; the same URL a second time is refused.
- [ ] With the dev config mounted, the preflight shows every required tool and every dev check green.
- [ ] A dev dry-run of the default list ends `passed` and prints the command an apply would run.
- [ ] A dev apply of the default list (a full dev run) ends `rebuild: all stages passed`, and the Argo CD link opens.

## Points to (read when)

- [Rebuild one cluster's Kubernetes layer with one command](../runbooks/rebuild-k8s-layer-with-one-command.md): read for what each stage does and how a run fails.
- `hosts/rebuild.env.example`: read when writing the config folder's `rebuild.env`.
- `server.py` and `ui.html` in [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub): read when changing the API or the page.
- [Rebuild prod from the box](../runbooks/rebuild-k8s-layer-with-one-command.md#rebuild-prod-from-the-box): read before turning on an apply on prod.

## Decision log

- 2026-12-06: dry-run is two read-only commands and a printed plan, not a new flag in `rebuild-k8s.sh`, so the rehearsed script stays unchanged.
- 2026-12-06: `teardown` is left out of the stage list altogether, rather than guarded, because a delete on prod needs the owner's typed go.
- 2026-12-06: the env folder is a symlink in a tmpfs, because the script writes `logs/` beside `rebuild.env` and the config is mounted read-only.
- 2026-12-06: the image installs `openssh-client` and `git` from the base image's Debian sources at build time; their versions follow the base digest, not a pin of their own.
- 2026-12-06: a full run is offered only when the chosen stages are exactly the default list; any other choice runs with `--only`.
- 2026-12-07: the code, its tests and its CI moved to [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub) (D-0067, [spec 0022](0022-remove-starter-hub-after-standalone-repo-ci-pass.md)); this spec keeps its number and file name, and this repository keeps testing the script's stage list and `--fit`.
