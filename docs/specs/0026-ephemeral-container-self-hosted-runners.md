---
id: SPEC-0026
kind: spec
title: Run ephemeral containerized self-hosted GitHub Actions runners with egress-only isolation
status: proposed
created: 2026-12-26
updated: 2026-12-26
supersedes: []
superseded-by:
---

# Spec 0026: Run ephemeral containerized self-hosted GitHub Actions runners with egress-only isolation

## Context

Long-lived self-hosted CI runners persist workspace state across jobs and broaden the blast radius if a job executes unexpected code. Merged PR `#1372` (`441b103e`) introduces a strict-FOSS (`STD-0006`) single-job containerized runner stack under `hosts/runners/ephemeral-container/` and documents its operation in [run-ephemeral-container-runners.md](../runbooks/run-ephemeral-container-runners.md).

This spec records the acceptance criteria and security boundary aligned with [D-0084](../decisions/0084-run-ephemeral-containerized-self-hosted-runners-with-egress-only-isolation.md) and serves the lab's security, reliability, and cost-optimization goals (`D-0005`).

## Approach

- Package the official MIT-licensed `actions/runner` binary (`STD-0006`) pinned by version and SHA-256 checksum matching `hosts/ansible/roles/ci_runner/defaults/main.yml` inside a non-root (`1001:1001`) container image (`hosts/runners/ephemeral-container/Dockerfile`).
- Configure `hosts/runners/ephemeral-container/entrypoint.sh` to register with `--ephemeral --unattended --disableupdate` using a unique default runner name, run `unset RUNNER_TOKEN`, and execute `exec env -u RUNNER_TOKEN ./run.sh` so PID 1 carries zero registration token in `/proc/1/environ` and exits cleanly after one job.
- Enforce fail-closed isolation in `hosts/runners/ephemeral-container/compose.yaml`: no host Docker socket mount, `no-new-privileges:true`, `cap_drop: [ALL]`, `mem_limit: 2g`, `pids_limit: 256`, bounded `tmpfs` mounts for `/home/runner/work`, `/home/runner/_tool`, and `/tmp`, and a read-only pre-warmed cache at `/opt/runner-cache:ro`.
- Require host `DOCKER-USER` and `INPUT` firewall rules blocking outbound traffic from the runner bridge interface to RFC1918, CGNAT/tailnet ranges, and host addresses (Proxmox, OpenBao `:8200`, Kubernetes API, and private peers); public destinations remain reachable unless further restricted on the host firewall.
- Enforce a strict public-repo same-repo-only rule: never execute untrusted fork pull requests on self-hosted runners inside a private network.
- Maintain `$0` spend and a direct exit path by switching workflow `runs-on:` targets back to `ubuntu-24.04` or another runner pool.

## Acceptance criteria

- [ ] `docker compose -f hosts/runners/ephemeral-container/compose.yaml config >/dev/null` exits `0` without requiring `RUNNER_URL` or `RUNNER_TOKEN`.
- [ ] `shellcheck hosts/runners/ephemeral-container/entrypoint.sh && bash -n hosts/runners/ephemeral-container/entrypoint.sh` exits `0`.
- [ ] Pre-flight negative connectivity probe confirms a live private service is reachable from the host and blocked (`curl` exit `7` or `28`) from inside the `runner-egress` container (`[not tested]` live in this spec).
- [ ] `.github/docs-check/run.sh front-matter` and `.github/docs-check/run.sh guards` exit `0`.

## Out of scope

- Enabling self-hosted runners for untrusted public fork pull requests.
- Mounting `/var/run/docker.sock` inside the default ephemeral runner container.
- Provisioning live runner hosts or minting GitHub registration tokens in this spec.
