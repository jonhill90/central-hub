#!/usr/bin/env bash
# Writes a stub .env for hosts/vps-apps/compose.yaml into <dir>/env, the shape role vps_app_host writes on the VPS
# (tasks/docker.yml, "The project's .env"), with test values only: one uid and gid for every app, a home folder per
# app user under <dir>/home with an empty secrets.env (Compose needs each env_file to exist), and the tailnet address
# given (default 100.64.0.10, inside 100.64.0.0/10). No value here is a secret.
# Usage: .github/hosts-check/vps/stub-env.sh <dir> [tailnet-ipv4] [uid]
set -euo pipefail
dir=$1 tailnet=${2:-100.64.0.10} id=${3:-2001}
mkdir -p "$dir"
{
  echo "# Stub values for CI only (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md). No secret is here."
  echo "TAILNET_IPV4=$tailnet"
  echo "ACME_CA_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory"
  for v in VALKEY CADDY MATRIX; do echo "${v}_UID=$id"; echo "${v}_GID=$id"; done
  for app in omniroute openclaw hermes paperclip manifest; do
    up=$(printf '%s' "$app" | tr '[:lower:]' '[:upper:]')
    mkdir -p "$dir/home/$app/.config/vps-apps"
    : > "$dir/home/$app/.config/vps-apps/secrets.env"
    echo "${up}_UID=$id"; echo "${up}_GID=$id"; echo "${up}_HOME=$dir/home/$app"
  done
} > "$dir/env"
