---
id: D-0084
title: Run ephemeral containerized self-hosted runners with egress-only isolation
status: accepted
date: 2026-12-26
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-26T09:13:49Z
  approved-commit: b48d5eabdbe35f824abd76cdf1ae9079620d7f3e
  approval-ref: "owner approval directive at 2026-12-26T09:13:49Z"
  approval-names: "accepts D-0084 (together with D-0085 and D-0086) from proposed"
  check: "verified offline against .github/docs-check/check_docs.py and .github/docs-check/check_adr_guards.py"
  merged: "cf793d83 docs(adr): accept D-0084 through D-0086 (W31-S1b) (#1376)"
revisit-when: runner workloads need nested container builds without a rootless alternative, GitHub changes the actions/runner ephemeral registration contract, or hosted CI minutes become cheaper than self-hosted maintenance
---

# Run ephemeral containerized self-hosted runners with egress-only isolation

## Context and Problem Statement

Long-lived self-hosted GitHub Actions runners accumulate state across jobs and carry persistent access to the host environment if a workflow is compromised. Merged PR `#1372` (`441b103e`) introduces an ephemeral single-job container runner stack under `hosts/runners/ephemeral-container/` and runbook [run-ephemeral-container-runners.md](../runbooks/run-ephemeral-container-runners.md).

## Decision Drivers

- **Security:** prevent cross-job persistence, hide registration tokens from PID 1 (`/proc/1/environ`), drop all Linux capabilities, omit `/var/run/docker.sock`, and block private LAN/tailnet access (`DOCKER-USER` + `INPUT`).
- **Reliability:** clean single-job teardown via `--ephemeral` and `restart: "no"` eliminates snowflake runner drift.
- **Operational Excellence:** pre-flight negative connectivity probe confirms isolation before live registration.
- **Cost Optimization:** `$0` extra spend using existing host capacity and strict-FOSS MIT-licensed `actions/runner` (`STD-0006`).
- **Performance Efficiency:** read-only pre-warmed cache volume at `/opt/runner-cache:ro` avoids repeated downloads without polluting shared state.
- **Sustainability & Replaceability:** standard Compose stack pinned by version and digest with an instant exit path back to `ubuntu-24.04`.
- **Understandability:** single concise Compose file, entrypoint script, and runbook.

## Considered Options

1. **Ephemeral containerized `actions/runner` with `DOCKER-USER` egress-only isolation and same-repo-only rule.**
2. **Long-lived persistent VM runner with broad LAN reach.**
3. **GitHub-hosted runners only.**

## Decision Outcome

Proposed option: **1**.

### Rules

1. **Same-repo-only public-repo boundary.** Self-hosted runners inside a private network must never execute untrusted public fork pull requests. Only private repositories or trusted same-repo workflows gated by maintainer approval or GitHub Environments may target this runner pool.
2. **Single-job ephemeral lifecycle.** Register with `--ephemeral --unattended --disableupdate` using a unique default runner name, run `unset RUNNER_TOKEN`, and execute `exec env -u RUNNER_TOKEN ./run.sh`.
3. **Fail-closed container hardening.** Run as non-root `1001:1001`, omit `/var/run/docker.sock`, set `no-new-privileges:true` and `cap_drop: [ALL]`, enforce `mem_limit: 2g` and `pids_limit: 256`, and use bounded `tmpfs` mounts plus `/opt/runner-cache:ro`.
4. **Private-network egress firewalling.** Block outbound traffic from the runner bridge to RFC1918, CGNAT/tailnet ranges, and host addresses (Proxmox, OpenBao `:8200`, Kubernetes API, and private peers) via `DOCKER-USER` and `INPUT` rules; public destinations remain reachable unless further restricted on the host firewall.

### Consequences

- Good: isolates each job cleanly, removes persistent runner state, and prevents runner access to sensitive lab control planes.
- Good: keeps token handling minimal and `$0` in licensing cost (`STD-0006`).
- Bad: requires host firewall rules (`DOCKER-USER`/`INPUT`) and a pre-flight negative probe before live use; cannot run Docker-in-Docker builds without adding a separate rootless builder design.

### Confirmation

- `docker compose -f hosts/runners/ephemeral-container/compose.yaml config >/dev/null` and `shellcheck hosts/runners/ephemeral-container/entrypoint.sh` pass offline.
- Live negative connectivity probe and ephemeral job execution remain `[not tested]` until scheduled on a runner host.

### Exit path

Stop any running container, remove the `ephemeral-runner-cache` volume, and switch workflow `runs-on:` targets back to `ubuntu-24.04` or another runner pool.

## Pros and Cons of the Options

### 2. Long-lived persistent VM runner

- Good: simpler initial setup.
- Bad: accumulates job state, expands blast radius on compromise, and requires manual hygiene.

### 3. GitHub-hosted runners only

- Good: zero local firewall maintenance.
- Bad: consumes hosted minutes on high-volume repos and cannot use local pre-warmed caches.

## More Information

- Merged PR cited: `#1372` (`441b103e`).
- Spec: [SPEC-0026](../specs/0026-ephemeral-container-self-hosted-runners.md).
- Runbook: [run-ephemeral-container-runners.md](../runbooks/run-ephemeral-container-runners.md).
