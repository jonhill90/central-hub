#!/bin/sh
set -eu
# Runs beside the API in its pod. The API makes the model router's signing key, internal token and provider-key encryption key on the
# shared state volume; this waits for them, derives the public key it verifies agent tokens with, then starts the router.
S=/state
until [ -s $S/mr.pem ] && [ -s $S/mr-token ] && [ -s $S/provider-key ]; do sleep 2; done
umask 077
mkdir -p /tmp/mr
/aiout/venv/bin/python - <<'PY'
from cryptography.hazmat.primitives import serialization
k = serialization.load_pem_private_key(open("/state/mr.pem", "rb").read(), None)
open("/tmp/mr/public.pem", "wb").write(k.public_key().public_bytes(
    serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
PY
MODEL_ROUTER_INTERNAL_SERVICE_TOKEN="$(cat $S/mr-token)"
export MODEL_ROUTER_INTERNAL_SERVICE_TOKEN
PROVIDER_KEY_ENCRYPTION_KEY="$(cat $S/provider-key)"
export PROVIDER_KEY_ENCRYPTION_KEY
export PUBLIC_KEY_PATH=/tmp/mr/public.pem
cd /aiout
exec /aiout/venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port "$PORT"
