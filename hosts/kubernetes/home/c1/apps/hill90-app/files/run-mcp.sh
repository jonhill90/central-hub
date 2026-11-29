#!/bin/sh
set -eu
# Runs beside the API in its pod. It verifies Keycloak tokens, so it waits for the issuer file the identity stage puts in Secret
# hill90-app-oidc (the kubelet fills the folder when the Secret appears), then starts the gateway.
until [ -s /var/run/hill90/oidc/issuer ]; do sleep 2; done
KEYCLOAK_ISSUER="$(cat /var/run/hill90/oidc/issuer)"
export KEYCLOAK_ISSUER
cd /mcpout
exec /mcpout/venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port "$PORT"
