#!/usr/bin/env bash
# Ephemeral single-job entrypoint for the containerized GitHub Actions runner.
# Fail-closed: requires explicit repository URL and registration token, never
# logs tokens, registers with --ephemeral --unattended --disableupdate, and
# traps SIGTERM/SIGINT to forward the signal and deregister cleanly.
set -euo pipefail

RUNNER_HOME="${RUNNER_HOME:-/home/runner/actions-runner}"
RUNNER_WORK_DIR="${RUNNER_WORK_DIR:-/home/runner/work}"
RUNNER_LABELS="${RUNNER_LABELS:-ephemeral-container}"
RUNNER_NAME="${RUNNER_NAME:-ephemeral-$(hostname)}"
RUNNER_GROUP="${RUNNER_GROUP:-Default}"
child_pid=""

require_env() {
  local var_name="$1"
  if [[ -z "${!var_name:-}" ]]; then
    echo "error: required environment variable ${var_name} is unset or empty" >&2
    exit 1
  fi
}

cleanup() {
  if [[ -f "${RUNNER_HOME}/.runner" && -n "${RUNNER_TOKEN:-}" ]]; then
    echo "signal received: attempting graceful runner deregistration" >&2
    "${RUNNER_HOME}/config.sh" remove --token "${RUNNER_TOKEN}" >/dev/null 2>&1 || true
  fi
}

handle_signal() {
  if [[ -n "${child_pid}" ]]; then
    kill -TERM "${child_pid}" 2>/dev/null || true
    wait "${child_pid}" 2>/dev/null || true
  fi
  cleanup
  exit 143
}

if [[ "${1:-}" == "--dry-run" ]]; then
  require_env RUNNER_URL
  echo "dry-run: would register ephemeral runner '${RUNNER_NAME}' with labels '${RUNNER_LABELS}' (token not checked or logged)"
  exit 0
fi

require_env RUNNER_URL
require_env RUNNER_TOKEN

trap handle_signal SIGTERM SIGINT

cd "${RUNNER_HOME}"

./config.sh \
  --url "${RUNNER_URL}" \
  --token "${RUNNER_TOKEN}" \
  --name "${RUNNER_NAME}" \
  --labels "${RUNNER_LABELS}" \
  --runnergroup "${RUNNER_GROUP}" \
  --work "${RUNNER_WORK_DIR}" \
  --ephemeral \
  --unattended \
  --disableupdate \
  --replace

export RUNNER_MANUALLY_TRAP_SIG=1

# Run in background without exec so the bash SIGTERM/SIGINT trap remains active.
# Unset RUNNER_TOKEN from the child job environment.
env -u RUNNER_TOKEN ./run.sh &
child_pid=$!

wait "${child_pid}"
