---
title: Run ephemeral containerized self-hosted GitHub Actions runners
status: draft
kind: manual
trigger: when running trusted same-repo CI jobs on an isolated ephemeral container runner instead of a long-lived VM or GitHub-hosted minutes
runner: an operator or scoped runner host with Docker Engine and Docker Compose
outcome: a single-job container runner executes one trusted same-repo workflow job with no host Docker socket, dropped capabilities, read-only pre-warmed cache, writable tool cache, and egress-only networking, then exits and is discarded
needs: Docker Engine with Compose plugin, host DOCKER-USER egress-only firewall rules, and a short-lived GitHub Actions registration token
private-values: []
files: [hosts/runners/ephemeral-container/Dockerfile, hosts/runners/ephemeral-container/entrypoint.sh, hosts/runners/ephemeral-container/compose.yaml, hosts/runners/ephemeral-container/README.md]
last-tested:
superseded-by:
---

# Run ephemeral containerized self-hosted GitHub Actions runners

**Status:** draft. Authored as a strict-FOSS (`STD-0006`) ephemeral single-job alternative to long-lived runner processes, using the official MIT-licensed `actions/runner` binary pinned to match `hosts/ansible/roles/ci_runner/defaults/main.yml`.

## Security boundary (fail-closed)

```mermaid
flowchart LR
  gh["GitHub Actions<br/>(same-repo trusted workflow)"] -- "1. short-lived token" --> c["ephemeral runner container<br/>(non-root, cap_drop ALL)"]
  cache["pre-warmed cache volume<br/>(/opt/runner-cache:ro)"] --> c
  c -- "2. HTTPS egress only" --> gh
  c -. "blocked by DOCKER-USER" .-x lan["RFC1918 / CGNAT-tailnet /<br/>Proxmox / OpenBao :8200 / K8s API"]
```

- **Strict public-repo same-repo-only rule:** Unconditionally forbid untrusted fork pull requests on self-hosted runners inside a home lab or private network. Self-hosted runners must only execute private repositories or trusted same-repo workflows gated by maintainer approval or GitHub Environments.
- **No host Docker socket:** The default stack does not mount `/var/run/docker.sock`. Mounting the host Docker socket grants root-equivalent access to the host and is excluded by default.
- **Egress-only isolation (`DOCKER-USER`):** The Compose network `runner-egress` uses `internal: false` solely so the runner can reach GitHub over HTTPS (`443`). On the host, block outbound traffic from the runner bridge interface (`br-<id>`) to RFC1918 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) and CGNAT/tailnet (`100.64.0.0/10` — covering Proxmox, OpenBao `:8200`, the Kubernetes API, and tailnet peers):

  ```bash
  # Example host iptables rules (replace br-runner with the actual runner bridge interface):
  for cidr in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
    iptables -I DOCKER-USER -i br-runner -d "$cidr" -j DROP
  done
  # Block runner access to host-local services while allowing return traffic (rule 1 ACCEPT, rule 2 DROP):
  iptables -I INPUT 1 -i br-runner -j DROP
  iptables -I INPUT 1 -i br-runner -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ```

- **Least privilege and caps:** Containers run as `1001:1001` with `no-new-privileges:true`, `cap_drop: [ALL]`, `mem_limit: 2g`, `pids_limit: 256`, bounded `tmpfs` mounts for `/home/runner/work`, `/home/runner/_tool` (writable and exec-allowed for `setup-*` actions), and `/tmp` (`noexec,nosuid,nodev`), plus a read-only pre-warmed cache at `/opt/runner-cache:ro`.
- **Single-job lifecycle:** `entrypoint.sh` registers with `--ephemeral --unattended --disableupdate --replace`, runs `unset RUNNER_TOKEN`, and executes `exec env -u RUNNER_TOKEN ./run.sh` so PID 1 holds zero `RUNNER_TOKEN` in `/proc/1/environ` and handles `SIGTERM` natively. The `--ephemeral` flag auto-deregisters the runner after one job; manual early removal on GitHub requires a separate removal token.

## Non-destructive rehearsal (no registration token)

1. Validate the Compose file syntax (works without setting `RUNNER_URL` or `RUNNER_TOKEN`):

   ```bash
   docker compose -f hosts/runners/ephemeral-container/compose.yaml config >/dev/null
   ```

2. Lint the entrypoint script:

   ```bash
   shellcheck hosts/runners/ephemeral-container/entrypoint.sh
   bash -n hosts/runners/ephemeral-container/entrypoint.sh
   ```

3. Build the image locally and run the entrypoint dry-run check (does not contact GitHub):

   ```bash
   docker build -t central-hub-ephemeral-runner:local hosts/runners/ephemeral-container
   docker run --rm \
     -e RUNNER_URL=https://github.example.com/example-org/example-repo \
     central-hub-ephemeral-runner:local --dry-run
   ```

4. Mandatory pre-flight negative connectivity probe before registering a live runner:

   ```bash
   set -e
   # Replace with your live private target (RFC 5737 placeholder shown)
   PRIVATE_PROBE_ADDR="198.51.100.10:8200"

   # Step 1: confirm the private service responds from the host (aborts if unreachable)
   curl --connect-timeout 3 -sS -o /dev/null "http://${PRIVATE_PROBE_ADDR}/"
   echo "HOST_CHECK=LIVE (${PRIVATE_PROBE_ADDR})"

   # Step 2: confirm the exact same endpoint is blocked from inside the runner-egress container (exit 28 timeout or 7 refused)
   docker compose -f hosts/runners/ephemeral-container/compose.yaml run --rm --entrypoint /bin/bash runner -c \
     "rc=0; curl --connect-timeout 3 -sS -o /dev/null 'http://${PRIVATE_PROBE_ADDR}/' || rc=\$?; case \$rc in 7|28) echo \"PASS: blocked (exit \$rc)\" ;; *) echo \"FAIL: unexpected exit \$rc\"; exit 1 ;; esac"
   ```

## Token lifecycle and live run

1. Mint a short-lived repository or organization registration token (do not reuse tokens and never commit them to git).
2. Store `RUNNER_URL` and `RUNNER_TOKEN` in a `0600` env file outside the repository (modeled on `hosts/runners/ephemeral-container/.env.example`).
3. Start a single-job container:

   ```bash
   docker compose -f hosts/runners/ephemeral-container/compose.yaml --env-file /path/to/runner.env up --abort-on-container-exit --force-recreate
   ```

4. After the job finishes, the container exits automatically (`restart: "no"`). Remove the stopped container with `docker compose -f hosts/runners/ephemeral-container/compose.yaml down --remove-orphans`.

## Keeping the runner pin current

Update `RUNNER_VERSION` and `RUNNER_SHA256` in `hosts/runners/ephemeral-container/Dockerfile` alongside `hosts/ansible/roles/ci_runner/defaults/main.yml` and refresh the `ubuntu:24.04` `@sha256:` base image digest when rebuilding.

## Exit path

Stop any running container, remove the `ephemeral-runner-cache` volume, and switch workflow `runs-on:` targets back to `ubuntu-24.04` or another runner pool.
