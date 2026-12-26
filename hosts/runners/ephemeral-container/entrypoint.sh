#!/usr/bin/env bash
# Ephemeral single-job entrypoint for the containerized GitHub Actions runner.
# Fail-closed: requires explicit repository URL and registration token, never
# logs tokens, registers with --ephemeral --unattended --disableupdate, unsets
# RUNNER_TOKEN, and execs ./run.sh so PID 1 holds no token in /proc/1/environ
# and handles SIGTERM natively.
set -euo pipefail

RUNNER_HOME="${RUNNER_HOME:-/home/runner/actions-runner}"
RUNNER_WORK_DIR="${RUNNER_WORK_DIR:-/home/runner/work}"
RUNNER_LABELS="${RUNNER_LABELS:-ephemeral-container}"
RUNNER_NAME="${RUNNER_NAME:-ephemeral-$(hostname)}"
RUNNER_GROUP="${RUNNER_GROUP:-Default}"

require_env() {
  local var_name="$1"
  if [[ -z "${!var_name:-}" ]]; then
    echo "error: required environment variable ${var_name} is unset or empty" >&2
    exit 1
  fi
}

if [[ "${1:-}" == "--dry-run" ]]; then
  require_env RUNNER_URL
  echo "dry-run: would register ephemeral runner '${RUNNER_NAME}' with labels '${RUNNER_LABELS}' (token not checked or logged)"
  exit 0
fi

require_env RUNNER_URL
require_env RUNNER_TOKEN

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

# Clear token before exec so PID 1 has no RUNNER_TOKEN in /proc/1/environ.
# --ephemeral auto-deregisters the runner on job completion.
unset RUNNER_TOKEN
exec env -u RUNNER_TOKEN ./run.sh
