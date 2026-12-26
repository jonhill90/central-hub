# Ephemeral Containerized GitHub Actions Runner

Strict-FOSS (`STD-0006`) single-job containerized runner using the official MIT-licensed `actions/runner` release (`v2.338.2`, SHA-256 verified) and Docker Compose.

## Security Defaults

- Single-job lifecycle: `--ephemeral --unattended --disableupdate`; container exits after one job (`restart: "no"`).
- Non-root user (`1001:1001`), `cap_drop: [ALL]`, `no-new-privileges:true`.
- Resource caps: `mem_limit: 2g`, `pids_limit: 256`, bounded `tmpfs` workdir and `/tmp`.
- No host `/var/run/docker.sock` mount.
- Read-only pre-warmed cache volume (`runner-cache:/opt/runner-cache:ro`) and writable exec-allowed `RUNNER_TOOL_CACHE` (`/home/runner/_tool`).
- Token is unset and cleared before `exec env -u RUNNER_TOKEN ./run.sh` so PID 1 holds no `RUNNER_TOKEN` in `/proc/1/environ` and handles `SIGTERM` natively (`--ephemeral` auto-deregisters on job completion).

For the full public-repo same-repo-only security policy, egress firewall boundary, and operational steps, see [`docs/runbooks/run-ephemeral-container-runners.md`](../../../docs/runbooks/run-ephemeral-container-runners.md).

## Quick Rehearsal (No Token Required)

```bash
docker compose -f hosts/runners/ephemeral-container/compose.yaml config >/dev/null
shellcheck hosts/runners/ephemeral-container/entrypoint.sh
docker build -t central-hub-ephemeral-runner:local hosts/runners/ephemeral-container
docker run --rm -e RUNNER_URL=https://github.example.com/example-org/example-repo \
  central-hub-ephemeral-runner:local --dry-run
```

## Exit Path

Stop the stack (`docker compose down --remove-orphans`), revoke any unused registration token on GitHub, and remove the local image and `ephemeral-runner-cache` volume. Workflows return to GitHub-hosted runners (`ubuntu-24.04`) or the existing VM/pod runner with no lock-in.
