---
title: Hand off VPS agent PR bundles to GitHub
status: tested
kind: automated
trigger: on request, after a VPS agent (Hermes or OpenClaw) emits a verified patch bundle
runner: operator workstation or lab jumpbox with authenticated GitHub CLI (`gh`) access
outcome: a SHA-256 verified git bundle and format-patch emitted by a VPS agent that holds no GitHub write token is fetched, verified, re-tested in an isolated local clone, and optionally pushed to a branch with a GitHub pull request opened
needs: SSH access to the VPS host (`VPS_SSH_TARGET`), local clones of `central-hub`, `central-hub-app`, and `agent-notebook`, `git`, `python3`, `shasum`, and authenticated `gh` CLI for `--mode push-pr`
private-values: [vps-name]
files: [hosts/vps-apps/handoff-pr-bundle.sh, docs/decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md]
last-tested: 2026-12-16, automated handoff verified across all 6 (agent, repo) pairs and live draft PR opened on central-hub
superseded-by:
---

# Hand off VPS agent PR bundles to GitHub

**Status:** tested. Under [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) rule 3, the VPS apps host holds no GitHub write tokens, no lab admin credentials and no SSH into the lab. It reaches the lab only through opt-in, `/32`-pinned, zero-trust narrow-port grants (`tcp:443` to local GPU inference and to c1's Gateway, plus optional `:53` Split DNS). VPS agents (`hermes` and `openclaw`) work in isolated git worktrees, run repository tests, and emit SHA-256 checksummed bundles (`<repo>.bundle`, `<repo>.patch`, `SHA256SUMS`, `pr-manifest.json`). The operator or lab automation runs `hosts/vps-apps/handoff-pr-bundle.sh` to pull, verify, re-test, and optionally push and open the pull request.

## Before you start

- Confirm the VPS agent has emitted a bundle under `/home/<agent>/data/workspace/pr-bundles/<bundle-id>` using its container `worktree-pr.sh` helper.
- Set `VPS_SSH_TARGET` to the VPS SSH target from the private inventory (for example `root@<vps-tailnet-ip>`).
- Confirm `gh auth status` succeeds on the operator workstation if using `--mode push-pr`.

## Steps

1. **List available bundles on the VPS.**
   Run `hosts/vps-apps/handoff-pr-bundle.sh --host "$VPS_SSH_TARGET" --list`.
   why: confirms the exact `<agent>` and `<bundle-id>` emitted by Hermes or OpenClaw before pulling artifacts.
   expect: bundle IDs listed under `=== openclaw ===` and `=== hermes ===`.

2. **Verify integrity, patch application, and lab-side tests.**
   Run `hosts/vps-apps/handoff-pr-bundle.sh --host "$VPS_SSH_TARGET" --agent <agent> --bundle <bundle-id> --mode verify`.
   why: pulls the bundle into a temporary directory, checks `SHA256SUMS` against `pr-manifest.json`, runs `git bundle verify`, fetches the branch into an isolated temporary clone, checks `git apply --check`, and re-runs the repository's test suite without modifying local working trees.
   expect: `HANDOFF_STATUS=PASS` with `exit=0` on every step (`scp_fetch_bundle`, `sha256_verify`, `git_bundle_verify`, `git_bundle_fetch`, `git_apply_check`, `lab_repo_tests`).

3. **Push the verified branch and open a GitHub pull request.**
   Run `hosts/vps-apps/handoff-pr-bundle.sh --host "$VPS_SSH_TARGET" --agent <agent> --bundle <bundle-id> --mode push-pr --draft` (add `--pr-spec-line "- Spec: ..."` or `--pr-spec-line "- No spec: ..."` when a `central-hub` bundle touches `hosts/`).
   why: re-runs all verification checks from step 2, pushes the verified branch to `origin`, and opens the pull request via the operator's authenticated `gh` session while keeping GitHub write credentials off the VPS.
   expect: `HANDOFF_STATUS=PASS` and a GitHub pull request URL printed by `gh_pr_create`.

## If it fails

- **Checksum or bundle verification failure:** stop immediately and discard the staging directory; do not push or apply the patch. Have the VPS agent regenerate the bundle from a clean worktree.
- **Lab test failure:** inspect the `lab_repo_tests` output; the temporary clone is removed automatically on exit, leaving local repositories untouched.
- **GitHub push or PR failure:** verify `gh auth status` and repository branch rules; no changes are written to local `main`.

## Afterwards

- Record the bundle ID, head commit SHA, and resulting pull request URL in the task or change receipt.

## Related

- [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) (rule 3: zero-trust narrow-port VPS-to-lab access)
- [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md)
- [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md)
