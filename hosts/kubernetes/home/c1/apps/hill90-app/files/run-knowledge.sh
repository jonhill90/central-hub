#!/bin/sh
set -eu
# Runs beside the API in its pod. The API makes the Ed25519 signing key and the internal token on the shared state volume on its
# first start; this waits for them, derives the public key the knowledge manager verifies agent tokens with, then starts it.
S=/state
until [ -s $S/akm.pem ] && [ -s $S/akm-token ]; do sleep 2; done
umask 077
mkdir -p /tmp/akm
/kout/venv/bin/python - <<'PY'
from cryptography.hazmat.primitives import serialization
k = serialization.load_pem_private_key(open("/state/akm.pem", "rb").read(), None)
open("/tmp/akm/public.pem", "wb").write(k.public_key().public_bytes(
    serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
PY
AKM_INTERNAL_SERVICE_TOKEN="$(cat $S/akm-token)"
export AKM_INTERNAL_SERVICE_TOKEN
export AKM_PUBLIC_KEY_PATH=/tmp/akm/public.pem AKM_PRIVATE_KEY_PATH=$S/akm.pem
cd /kout
exec /kout/venv/bin/python -m uvicorn app.main:create_app --factory --host 0.0.0.0 --port "$PORT"
