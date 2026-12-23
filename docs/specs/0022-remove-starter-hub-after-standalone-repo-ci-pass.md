---
id: SPEC-0022
kind: spec
title: Remove Starter-Hub's code and CI from central-hub now that its own repository's CI passes, and keep the rebuild script's stage list and --fit tested here
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Remove Starter-Hub's code and CI from central-hub now that its own repository's CI passes, and keep the rebuild script's stage list and --fit tested here

## What and why

[D-0067](../decisions/0067-move-starter-hub-out-of-central-hub-into-its-own-repository.md) moves Starter-Hub ([spec 0014](0014-starter-hub-day0-bootstrap-container.md), [D-0020](../decisions/0020-give-the-owner-a-local-starter-hub-container-that-wraps-rebuild-k8s-sh-and-never-tears-down.md)) out of this repository. On 2026-12-07 the owner approved `GO-STARTER-REPO`, answering part R01 of the owner-review drafts: the repository is the public [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub). Its first commit, `519fe99`, comes from `git subtree split --prefix=hosts/starter-hub`, and its three CI jobs passed in GitHub Actions run 47766259595: `unit` (the page's unit tests), `ui` (the Connections card in headless Chromium) and `image` (the linux/amd64 image built and its `--fit` dry-runs). D-0067 rule 5 says that, once that CI passes, one central-hub pull request keeps a pointer and removes the code. This is that pull request.

1. **Remove the code and its CI.** `hosts/starter-hub/`; `.github/hosts-check/starter-hub/` (the stand-in Proxmox API); the four test files `tests/test_starter_hub.py`, `test_starter_hub.sh`, `test_starter_hub_image.sh` and `test_starter_hub_connect_ui.py`; the `starter-hub` job in `.github/workflows/hosts.yml`; and the `starter-hub` target, its suite line in `backup` and its usage notes in `.github/hosts-check/run.sh` and its `README.md`. The Playwright pins in role `agent_box` stay: the role installs them on the agent box.
2. **Keep the script's contract tested here** (D-0067 rule 6). `tests/test_rebuild_preflight.sh` already runs `rebuild-k8s.sh --fit` end to end: exit 0 and `fit: yes`, exit 3 and `fit: no`, no logs folder, dev only. The stage list was tested only in `test_starter_hub.py`. A new `tests/test_rebuild_k8s_fit_contract.sh`, in the `backup` suite where `test_starter_hub.sh` ran, reads `hosts/rebuild-k8s.sh` with the page's own patterns: the `default_stages` line, the `run_stage` case labels, the dev-only refusal as a branch's first line, `teardown` never a default, and the `--fit` flag and its two answers. A change to the script that would break the page's parser fails here.
3. **Point at the new repository.** `hosts/README.md`, the rebuild runbook's "From the Starter-Hub page", spec 0014 (a note at the top, its run commands, its unit-test criterion and its pointers), D-0020's Context, Confirmation, Exit path and More Information (a decision change, D-0067 rule 5, logged in [CORRECTIONS.md](../decisions/CORRECTIONS.md)), and [OWNER-REVIEW-DRAFTS.md](../decisions/OWNER-REVIEW-DRAFTS.md), where R01 is answered and its section deleted. Specs 0016 and 0019 keep their file names and acceptance criteria and gain one decision-log line each.

## Out of scope

- Any change to `hosts/rebuild-k8s.sh` or to what runs on the lab.
- Changes in `jonhill90/starter-hub`: its pinned central-hub commit, its README and its CI are that repository's pull requests.
- D-0067's own text: its rules and checklist stay as accepted; the move is recorded in CORRECTIONS.md (its checklist step 7).
- The bodies of specs 0016, 0017, 0019 and 0021, beyond the two decision-log lines: they say what was true when they were written.

## Acceptance criteria

### Automated

- [ ] `bash .github/hosts-check/tests/test_rebuild_k8s_fit_contract.sh`: every check `ok`; with the `default_stages` line renamed, or `fit: no` given another exit code, in a copy of the script, it fails.
- [ ] `.github/hosts-check/run.sh scripts`: ShellCheck and actionlint pass with the `starter-hub` job gone.
- [ ] `git grep -n 'hosts/starter-hub\|test_starter_hub\|run.sh starter-hub'` lists only history: D-0067, the CORRECTIONS lines, D-0020's and spec 0014's notes on where the code was, and the bodies of specs 0016 and 0019, which say what was true when they were written.
- [ ] `.github/docs-check/run.sh` (front matter, links, Markdown, words, runbooks, figures), `python3 -I .github/docs-check/check_adr_guards.py`, `python3 -I .github/foss-check/check_components.py`, and the `hosts`, `docs`, `foss`, `gate`, `spec-line` and `fabrication` workflows pass on the pull request's head.

### Manual (what the owner checks)

- [ ] [jonhill90/starter-hub](https://github.com/jonhill90/starter-hub)'s README, read against D-0020's rules, still says the page only wraps the script, never tears down and binds loopback.

## Points to (read when)

- [D-0067](../decisions/0067-move-starter-hub-out-of-central-hub-into-its-own-repository.md), rules 5 and 6: read before changing what this repository tests of `rebuild-k8s.sh`.
- [Rebuild one cluster's Kubernetes layer with one command](../runbooks/rebuild-k8s-layer-with-one-command.md), "From the Starter-Hub page": read for where the page lives now.
- `.github/hosts-check/tests/test_rebuild_k8s_fit_contract.sh` and `test_rebuild_preflight.sh`: read when changing the script's stage list, its `run_stage` case or `--fit`.

## Decision log

- 2026-12-07: the stage-list contract is a new, small test, not a copy of `test_starter_hub.py`. The page's API, allowlist and redaction are the new repository's to test; only what the page reads from this repository's script is tested here.
- 2026-12-07: the new test reads the script as text with the page's own patterns, rather than importing the page's parser, so this repository needs nothing from the other one.
- 2026-12-07: this spec is `proposed`, like specs 0013 to 0021. `done` needs the owner's acceptance evidence (D-0016 rule 6), which no agent can give itself.
