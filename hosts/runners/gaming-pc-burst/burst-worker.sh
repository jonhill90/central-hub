#!/usr/bin/env bash
set -euo pipefail

# Opt-in Gaming PC burst worker (manual wake only; no WOL daemon).
# Starts or cleanly drains a local Docker/Compose + Tailscale ephemeral burst stack.

ACTION="${1:-status}"
COMPOSE_FILE="${COMPOSE_FILE:-./compose.yaml}"
PROJECT_NAME="${PROJECT_NAME:-workbench-burst}"

usage() {
  cat <<'EOF'
Usage: burst-worker.sh <up|down|status>

Opt-in manual-wake burst worker for heavy preview or CI builds.
Environment variables:
  COMPOSE_FILE   Path to Compose file (default: ./compose.yaml)
  PROJECT_NAME   Docker Compose project name (default: workbench-burst)
EOF
}

check_deps() {
  command -v docker >/dev/null 2>&1 || { echo "Missing required command: docker" >&2; exit 1; }
  docker compose version >/dev/null 2>&1 || { echo "Missing required plugin: docker compose" >&2; exit 1; }
}

case "${ACTION}" in
  up)
    check_deps
    if [[ ! -f "${COMPOSE_FILE}" ]]; then
      echo "Compose file not found: ${COMPOSE_FILE}" >&2
      exit 1
    fi
    if command -v tailscale >/dev/null 2>&1; then
      tailscale status >/dev/null 2>&1 || echo "Warning: tailscale is installed but not connected." >&2
    fi
    docker compose -p "${PROJECT_NAME}" -f "${COMPOSE_FILE}" up -d
    ;;
  down)
    check_deps
    if [[ -f "${COMPOSE_FILE}" ]]; then
      docker compose -p "${PROJECT_NAME}" -f "${COMPOSE_FILE}" down --volumes --remove-orphans
    else
      echo "No compose file at ${COMPOSE_FILE}; nothing to drain."
    fi
    ;;
  status)
    check_deps
    docker compose -p "${PROJECT_NAME}" ps || true
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
