---
title: Apply the agent box's setup from the box itself
status: draft
kind: automated
trigger: a reviewed change to the agent box's role is merged to main and touches none of the box's limits
runner: a session on the agent box, through `box-apply plan` and `box-apply apply`; the install and a limit change are an agent lane on the controller or an approved limit change on the box, after the agents' pass of the digest
outcome: the box runs its own agent_box role from the commit main points to, without the controller, and stops on any change to its limits until a pass approves it; a limit file changed during a run is put back
needs: the box set up from the controller (set-up-the-agent-box.md), with its Ansible virtual environment and collections; agent_box_self_apply true in the private inventory
private-values: [agent-box-inventory]
files: [hosts/ansible/roles/agent_box/files/box-apply.py, hosts/ansible/roles/agent_box/templates/box-apply.service.j2, hosts/ansible/roles/agent_box/templates/box-apply.timer.j2, hosts/ansible/agent-box-limit-approvals.txt, hosts/ansible/roles/agent_box/tasks/self_apply.yml, hosts/ansible/roles/agent_box/tasks/self_apply_baseline.yml, hosts/ansible/roles/agent_box/templates/box-apply-limits.txt.j2, hosts/ansible/roles/agent_box/templates/sudoers.j2, .github/hosts-check/tests/test_box_apply.sh]
last-tested: 2026-12-01 (the retired pass ledger, test_box_apply.sh 9a and 9b), earlier 2026-11-14, an agent, box-apply.py against a local git repository and a stand-in for ansible-playbook (test_box_apply.sh, approved limit changes included), and the role's templates rendered; not installed on the box
superseded-by:
---

# Apply the agent box's setup from the box itself

**Status:** draft. Written 2026-11-14 from the code in this change and tested offline only. Not installed on the box yet.

## Why

Since the owner's message of 2026-11-14 03:16 UTC, the box applies its own role from reviewed main, so a merged change no longer waits for the controller. The files that set what a session on the box may do stay behind the owner: a change to one of them stops, and is applied from the controller after the owner's go.

## How it works (pick 223)

```mermaid
flowchart LR
  S["session:<br/>box-apply plan / apply"] --> F["fetch main into<br/>root's own checkout"]
  F --> L{"limit file changed<br/>since the baseline?"}
  L -- yes --> X["stop, exit 3:<br/>the controller applies it"]
  L -- no --> C{"check run would<br/>change a limit path?"}
  C -- yes --> X
  C -- no --> A["apply: run the role,<br/>then compare limit paths"]
  A --> D{"changed?"}
  D -- no --> B["baseline = this commit"]
  D -- yes --> P["put back, exit 4,<br/>self-applies stop"]
```

*In words:* `box-apply` fetches main into a checkout only root can write. If any limit file changed since the baseline, it stops. Otherwise it runs the role in check mode and stops if the run would touch a limit path on the box. `apply` then runs the role for real, compares every limit path with its state before, puts back any that changed, and stops self-applies until the controller's next full apply.

| Piece | Where |
|---|---|
| **The wrapper.** `box-apply.py`, root-owned in `/usr/local/libexec/agent-box/`, started as root through one sudo line that allows `plan` and `apply` only. The front script `/usr/local/bin/box-apply` calls it. Every run is one JSON line in `/var/log/box-apply.log`, and the role's output is kept in `/var/lib/box-apply/runs/` (the last 50) | `files/box-apply.py`, `tasks/self_apply.yml`, `templates/sudoers.j2` |
| **The limits.** `/etc/box-apply/limits.txt`, written only by an apply from the controller. Every file of the role is a limit, except its argument specs and its defaults. In the defaults, only the pinned tools' versions and SHA-256s may change (tofu, kubectl, Tailscale), and only to plain literals. Ansible's own pins are limits, because a self-apply runs from that virtual environment. Also limits: the playbook, `ansible.cfg`, the collections' requirements, and the certificate script the off-box copy runs. On the box, `box-apply` compares the sudo rules, the managed settings, the private CAs it trusts, every script in the wrapper folder, the front scripts, the units in `/etc/systemd/system`, its own files, the wrappers' settings files, the key and work folders' owner and mode, and the three users | `templates/box-apply-limits.txt.j2` |
| **The baseline.** The commit of the controller's last full apply, written by the role's last task, and only when the run had no `--tags`, `--skip-tags` or `--start-at-task` and came from a clean git checkout: no tracked file changed, and no untracked file in the role, the playbook, `ansible.cfg`, `requirements.yml` or the certificate script (or named its commit with `-e agent_box_self_apply_commit=<40 hex>`). A narrow apply never moves it, so it can't hide a limit change it didn't make. A good self-apply moves it to the commit it applied | `/var/lib/box-apply/baseline` |
| **The inventory.** The role's `agent_box_*` host variables as the controller had them (only names the role declares in its defaults or argument specs; a result the play registered is not written), written by the controller's apply. Role defaults are not host variables, so a merged change to a free default still applies | `/etc/box-apply/inventory.yml` |
| **What a self-apply skips.** The tags `ca`, `prod_files` and `opnsense_offbox` (they read files on the controller), `lifeline` (the box's firewall), `proxmox_host_inventory` (the Proxmox host job's private inventory) and `verify` | `agent_box_self_apply_skip_tags` |
| **Limit changes on `origin/main` (updated 2026-12-24).** When a merged commit on `origin/main` changes limit files or non-free defaults keys, `box-apply` runs the check-predicted `limit_apply` flow automatically with `agent_box_limit_apply=true` (never changing the inventory), without requiring a second approvals-file PR. It records `limit_files` and the diff `digest` in `/var/log/box-apply.log`, and still rolls back and stops if the apply mutates any limit path the check run did not predict. `hosts/ansible/agent-box-limit-approvals.txt` stays in the repo only as a historical record and one-time transition bridge for boxes running an older `box-apply.py`. | `files/box-apply.py`, `hosts/ansible/agent-box-limit-approvals.txt` |

**The pass ledger and double-digest approvals PR ceremony are retired.** `box-apply` no longer reads `pass-record`'s ledger or requires a second PR to `agent-box-limit-approvals.txt` for already-merged CI-green `origin/main` commits. Real safety controls stay intact: foreign-baseline refusal, `stopped` lockfile, plain-literal free-keys validation, check-mode preflight (`--check --diff`), `before`/`after` snapshot, `put_back` rollback on unpredicted mutations, and root-only audit logging of `limit_files` and `digest`.

## Steps

### Install it (once, from the controller, after the owner's go)

1. In the private inventory, set `agent_box_self_apply: true` for the box.
2. Run the role in full, with no `--tags`, from a clean checkout of main:

   ```sh
   ansible-playbook -i inventories/home/ playbooks/agent-box.yml
   ```

   why: a full run is the only one that writes the baseline. If the controller runs from a pinned copy that is not a git checkout, add `-e agent_box_self_apply_commit=<the commit it was made from>`.
   note: measured once, at 23:30 UTC on 2026-11-18, the controller's direct SSH to the box timed out on its first try and the run went over the Proxmox jump (`failed=0`). The cause was not looked for; if it recurs, go over the jump and look at the route from the controller.
   expect: `failed=0`. On the box, `sudo -l` as the session user lists two `(root)` lines: one for `box-apply.py plan` and `apply`, and one for `box-proof.sh apply-log`. The proofs check those two exact lines and accept no other root line.
3. If sessions on the box need an allow rule to run it, add `Bash(box-apply plan)` and `Bash(box-apply apply)` to the private allow list. That list is itself a limit, so it is part of this same apply.

### Apply a merged change (on the box)

Run `box-apply` as the session user, without `sudo`: the front script calls `sudo -n` itself, and sudo allows it only that root line. `sudo box-apply` doesn't find it, because `/usr/local/bin` is not on root's `secure_path`.

1. Plan:

   ```sh
   box-apply plan
   ```

   expect: `main <commit>, baseline <commit>`, `<n> file(s) changed since the baseline, none of them a limit`, then the tasks the check run would change. Nothing is applied.
2. Apply:

   ```sh
   box-apply apply
   ```

   expect: `applied <commit>: <n> task(s) changed`. The baseline is now that commit.

The box also runs this apply on its own: `box-apply.timer` starts `box-apply.service` every `agent_box_self_apply_interval` (10 minutes by default), as root, so a merged change reaches the box without a session remembering it. It runs `box-apply.py tick`, which sudoers doesn't give sessions: the same run as `apply`, except that it ends at once with `nothing new on main since the baseline` (log result `nothing-new`) when main has not moved, so the role isn't re-run every 10 minutes and the last 50 runs' output stays useful. A stop on a limit with no approval line (exit 3) counts as a normal end of that service; the run's record is the same log as a session's. A session's run while the timer's is going gets `another box-apply run is going`. Stop it with `systemctl stop box-apply.timer` from the controller; a plain self-apply never starts it again, because the timer tasks run only from the controller or in an approved limit apply. `agent_box_self_apply_timer: false` leaves it out.

### Apply a limit change (on the box, directly from `origin/main`)

Merged commits on `origin/main` that touch limit files or non-free defaults keys run `limit_apply` directly through `box-apply plan` and `box-apply apply` without a second PR to `hosts/ansible/agent-box-limit-approvals.txt`:

1. `box-apply plan` fetches `origin/main`, computes the changed `limit_files` and diff `digest`, runs the check-mode preflight with `agent_box_limit_apply=true`, and prints the limit paths the check run would change.
2. `box-apply apply` snapshots limit paths, runs the apply, compares `before`/`after`, and moves the baseline to `origin/main` if every mutated limit path was predicted by the check run. Any unpredicted limit mutation triggers `put_back`, writes `/var/lib/box-apply/stopped`, and exits `4`.
3. Controller-only tags (`ca`, `prod_files`, `opnsense_offbox`, `lifeline`, `proxmox_host_inventory`, `verify`) remain skipped on self-applies, including controller-only secrets tasks.
4. **One-time upgrade transition for older boxes:** a box still running the pre-change `box-apply.py` stops at the old approval check until **either** a one-time transition line targeting this commit is merged to `hosts/ansible/agent-box-limit-approvals.txt` **or** a one-time full apply from the controller installs the updated `box-apply.py`. Once upgraded, future reviewed `origin/main` limit changes apply directly without approval lines.

## If it fails

| Message | Cause and fix |
|---|---|
| `no baseline` | The role has not run in full from the controller since `agent_box_self_apply` was set. Run it in full. If the full run printed "box-apply's baseline is left as it was", that line names what was missing: a run from the first task, all tags, no skip tags, a commit, or a clean checkout (the files that weren't clean are listed). |
| `a limit changed since the baseline` (exit 3) | Expected for a change to the role's tasks, templates, files, playbook, or a defaults key that isn't a pinned tool. It needs the agents' pass of its digest, and an approvals line or a full apply from the controller. A pinned tool's new value must be a plain literal (a version of digits and dots, or 64 hex digits for a SHA-256); anything else, Jinja included, stops with `must be a plain literal`. |
| `the check run would change a limit on the box` (exit 3) | The box's limit files differ from what the role makes, for example after a narrow apply or a hand edit. A full apply from the controller sets them right. |
| `the apply changed a limit on the box ... Put back` (exit 4) | A task changed a limit file anyway. It was put back, and `/var/lib/box-apply/stopped` says what. A changed user can't be put back safely: the message names it, and it needs the controller. Read the run's output in `/var/lib/box-apply/runs/`, fix the change by a PR, and end the stop with a full apply from the controller. |
| `self-applies are stopped` | As above: only a full apply from the controller ends it. |
| `main holds no approval line for it` (exit 3) | A limit changed and no line approves it. Approve it (above) or apply it from the controller. Lines that don't count are named first: `malformed` (wrong field count or format, or a tap of `none`), `not on main`, `no limit changed`, or `its digest is not the diff of`. |
| `the approved apply changed limit paths its check run did not name` (exit 4) | The apply changed a limit path that its check run didn't list, so every limit change of the run was put back, and self-applies stop. Check mode can miss what a task does, for example a command task. It also gives a file that is not on the box yet no path, so a looped task that can add a limit file labels each item with its destination (`loop_control: label:`), and `box-apply` reads that label; CI (`check-loop-labels.py`) fails a looped task that writes a file at a path built from its item without that label, and a new loop with a non-path label would stop here the first time it adds a file. A task that copies a file of the repository without a loop (`copy` with `src`) gives a new destination no label either: the check run's only path is the source in the checkout, so `box-apply` prints the sources ("files it copies to a destination it cannot name") and lets the apply add a limit file only if it is under `/usr/local/libexec/agent-box/` or `/var/lib/agent-box/` and its bytes equal one of those sources, one added file for each result that names the source (sudoers, systemd units and the other limit paths still need their own path in the check run); a template's output is not equal to its source and still stops here. Read `/var/lib/box-apply/runs/`, then end the stop with a full apply from the controller. |
| `the check run failed` or `the apply failed` | The role failed on the box. The message names the failed tasks (names only, never a message) after "Failed tasks:", so a session without root can read what failed; the full JSON output is in `/var/lib/box-apply/runs/` (root only). The baseline didn't move. A user task that puts a limit user in the handoff group reports changed, not failed, in a check run while the group does not exist yet (the check run does not create it); it carries a one-item loop so the result names the user, and any other failure of it still fails. |
| `does not descend from the baseline` | main's history was rewritten. Run the role in full from the controller. |

## Limits

- Root on the box runs whatever reviewed main says. The checks before and after catch a plain change to a limit. They don't stop merged code written to get around them, for example a task that changes a limit file and then puts back its hash. Review and the green merge are the control.
- Pinned tools and package sources change by a self-apply, and so change what a wrapper runs with the keys.
- Users are compared, not put back.
- An approved limit change rests on ids the box can't check: a made-up pass id, or the standing order's id on a change that needs a card, would be applied. The approvals file is not a limit, so any merged PR can add a line. Review, the green merge and the agents' pass are the control, as for the merge job.

## Exit

Set `agent_box_self_apply: false` and run the role in full from the controller. That removes the sudo line. Then delete `/usr/local/libexec/agent-box/box-apply.py`, `/usr/local/bin/box-apply`, `/etc/box-apply/` and `/var/lib/box-apply/` as root. Box changes then wait for the controller again.
