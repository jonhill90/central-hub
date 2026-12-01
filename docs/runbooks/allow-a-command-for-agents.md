---
title: Let agents run a new command without a permission block
status: draft
kind: manual
trigger: an agent on the owner's Mac is blocked by the permission guard for a command its task needs
runner: the agent (steps 1-4); the owner (step 5)
outcome: the command runs without a prompt or a block from then on, through a narrow rule the owner pasted, and nothing was routed around the guard
needs: Claude Code 2.1.283 or later on the Mac (auto mode is the starting mode); the owner at a terminal for step 5
private-values: []
files: [~/.claude/settings.json, ~/.config/central-hub/*.sh]
last-tested:
superseded-by:
---

# Let agents run a new command without a permission block

Agent sessions on the owner's Mac run in auto mode. Each call goes through three gates in order: permission rules (deny, then ask, then allow), then the built-in read-only list and working-directory edits, then a classifier model. A matching allow rule skips the classifier; a deny rule in any settings file wins over every allow rule.

```mermaid
flowchart LR
  call["tool call"] --> rules{"deny / ask / allow<br/>rule matches?"}
  rules -- deny --> blocked["blocked"]
  rules -- ask --> prompt["owner prompted"]
  rules -- allow --> run["runs"]
  rules -- none --> ro{"read-only, or edit<br/>in a working dir?"}
  ro -- yes --> run
  ro -- no --> cls{"classifier"}
  cls -- allow --> run
  cls -- block --> blocked
```

※ Claude Code docs, "Configure auto mode" (<https://code.claude.com/docs/en/auto-mode-config>) and "Configure permissions", sections "Compound commands" and "Settings precedence" (<https://code.claude.com/docs/en/permissions>).

## Before you start

- Agents never edit `~/.claude/settings.json` themselves, and never write a script whose purpose is to get a blocked command past the guard. The classifier blocks both as Self-Modification or Auto-Mode Bypass, and they stay the owner's decision.
- Read the block reason in brackets, such as `[Blind Apply]`. `claude auto-mode defaults --label '<name>'` prints the rule's full text.

## Steps

1. Rewrite the call so a rule can match it.
   why: an allow rule matches only the command text as written. In a compound command every part must match, a `cd` outside the working directories is not read-only, a `cd` followed by `git` always prompts, an assignment like `FOO=1 cmd` stops an allow match, and commands inside loops or `$(...)` go to the classifier.
   - One command per call. No `cd … &&` chains, loops or `$(...)`.
   - Use the tool's own directory flag (`git -C <dir>`, `tofu -chdir=<dir>`), or start the session in the right folder.
   - Pass settings as flags, not leading environment assignments.
   - Spell wrapper scripts exactly as the rule does, starting with `~/.config/central-hub/`.
   expect: many blocks disappear here, because the rule already existed.

2. Prefer the reversible form of the action.
   why: the classifier's soft blocks clear for actions that can be undone or that name their target.
   - Discarding a local change: `git -C <repo> stash push -m "<why>" -- <file>`, not `git restore` or `git checkout --`.
   - Applying infrastructure: plan to a file, show the plan, apply that file (the wrappers do this).
   - Secrets: never `cat` a secret file; a wrapper loads it into the environment without printing it.
   expect: the reversible form runs, or is blocked for a reason step 3 or 4 can fix.

3. If the command loads a secret or applies infrastructure, propose a wrapper in `~/.config/central-hub/` that does exactly one job with fixed arguments, like `tofu-azure.sh <stack> plan|apply|output`. Put the script text in the proposal; the owner installs it in step 5.
   why: a rule for a fixed wrapper approves one known action. A rule for the raw tool (`tofu apply *`) approves every argument the agent could add.
   ※ the plan-then-apply form comes from step 2.
   expect: the proposal holds the whole script, with no secret values in it.

4. Write the proposed rule in the narrowest form that covers the task:
   - exact command: `Bash(tofu version)`
   - one subcommand with any arguments: `Bash(gh pr view *)`
   - one wrapper action: `Bash(~/.config/central-hub/tofu-azure.sh * apply)`
   - file edits in one folder: `Edit(~/source/repos/Personal/agent-notebook/**)`
   - a destination the classifier treats as external: one prose line in `autoMode.environment`, such as `Source control: github.com/jonhill90 and every repository under it.`
   Never propose `Bash(*)`, an interpreter wildcard like `Bash(python*)`, or a bare tool with a wildcard in the middle of its subcommand. Auto mode drops the broad forms anyway. Give the owner one block: the rule, what it matches, the denial it fixes, and its exit (delete the line).
   why: allow rules skip the classifier, so each rule is the whole review for the commands it matches.
   ※ a wrapper from step 3 gets a rule for its one action, not for the raw tool.
   expect: one rule per block, each naming the denial it clears.

5. (Owner) Paste the rule into the `permissions.allow` list (or `autoMode.environment`) in `~/.claude/settings.json`, then run `claude auto-mode config` to see the effective list.
   why: `autoMode` is read only from user or managed settings, never from a repository's `.claude/settings*.json`, and project allow rules apply only after the folder's trust dialog.
   ※ the rule text comes from step 4.
   expect: the agent's next call runs without a block. Sessions already running may need a new session to pick up the change.

## If it fails

- Still blocked with an allow rule in place: check every settings file for a deny rule that matches (central-hub's own `.claude/settings.json` denies `gh pr merge` and `gh api`; a deny always wins), then check the command text against step 1.
- `Not run · auto mode's check had no usable answer`: the classifier gave no verdict; retry once, then ask the owner.
- After 3 blocks in a row or 20 in a session, auto mode pauses and prompts the owner for everything; start a fresh session once the rule is in.

## Afterwards

Record the rule you added, and the denial it fixed, in the task note that needed it, so the next agent can find why the rule exists. When the task no longer needs the rule, delete the line.

## The wrappers on the owner's Mac today

These live only on the owner's Mac, in `~/.config/central-hub/` (mode 0700), not in this repository, because they name private paths and lab addresses. Each does one job with fixed arguments and prints no secret. The owner installs or changes them (2026-11-10 08:29 UTC). Agents may change exactly one thing, a wrapper's `PIN` line, and only to a commit already merged on `main`, and they report each move (the owner's card, 2026-11-10 09:42 UTC).

| Wrapper | Arguments | Job | Pinned |
|---|---|---|---|
| `tofu-azure.sh` | `<stack> check\|plan\|apply\|output` | OpenTofu on one `hosts/terraform/azure/<stack>` as the agents' service principal | no, shared checkout |
| `az-login-agent.sh` | none | sign `az` in as the agents' service principal | no |
| `tofu-plan-check.sh` | `network\|firewall\|remote-access\|k8s` | read-only drift check: `tofu plan -lock=false`, summary line only | no |
| `tofu-home-jumpbox.sh` | `init\|plan\|apply` | `hosts/terraform/home/jumpbox` (VM 258); apply runs only the saved plan | no |
| `tofu-jumpbox.sh` | `init\|plan\|apply\|destroy` | the jumpbox rehearsal kit, whose state holds CT 259; its `destroy` deletes CT 259 ([Grow the agent jumpbox](grow-the-agent-jumpbox.md#delete-the-rehearsals-container)) | no |
| `tofu-tailnet-policy.sh` | `init\|import\|plan\|apply` | `hosts/terraform/home/tailnet-policy` | no |
| `jumpbox-claude-install.sh` | `j1\|j2` | install Claude Code on one jumpbox test guest | no |
| `ansible-agent-box.sh` | `check\|apply\|verify` | `playbooks/agent-box.yml` ([Set up the agent box](set-up-the-agent-box.md)) | yes |
| `ansible-opnsense.sh` | `agent-box-check\|agent-box-apply` | the agent box's OPNsense pass rules | yes |
| `proxmox-firewall.sh` | `check\|apply` | `playbooks/proxmox-safety.yml --tags firewall` on the Proxmox host | yes |
| `proxmox-agent-access.sh` | `run\|mint-token` | `hosts/terraform/home/bootstrap/agent-access.sh` on the Proxmox host, then the agents' token; order run, mint-token, run | yes |
| `agent-box-keys.sh` | `put-proxmox-dev\|put-dev-tfvars\|put-github-app\|put-c1-readonly` | put one private file into the agent box's `/etc/agent-keys/` over SSH stdin | uses the shared library, no pin |
| `c1-kubectl.sh` | any kubectl arguments | kubectl on c1's control plane over SSH | no; see below |

A pinned wrapper sources `lib/pinned.zsh`. That library moves a separate checkout of `main` to the wrapper's `PIN`. It refuses to run unless that commit is on `origin/main` and no tracked file differs. Then it copies the git-ignored home inventory in, with mode 0600, for that one run. Each run appends one line and its output to a log under `~/.config/central-hub/rehearsal/logs/`.

`c1-kubectl.sh` is the exception to the pattern. It passes any arguments to kubectl with c1's admin kubeconfig, and it doesn't check the host key. The permission guard has refused every write sent through it. It is on the access register, to be replaced by fixed subcommands or retired.

The wrappers go away as the agent box takes over their jobs with its own root-owned wrappers ([Set up the agent box](set-up-the-agent-box.md)).

## Related

- D-0031, retired on 2026-11-30 (its line is in [the decisions corrections log](../decisions/CORRECTIONS.md)): the rule on when agents may merge a PR, which no allow rule changes.
- [Give agents their own access to the owner's Azure tenant](give-agents-access-to-azure.md): where `~/.config/central-hub/azure.env`, which the wrappers load, comes from.
