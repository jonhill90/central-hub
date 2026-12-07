#!/usr/bin/env bash
# loop-engine's workbench vault against a real OpenBao (spec 0018): not a render, a running store.
# 1. The store is c1's own OpenBao image, by the digest apps/openbao-store pins, in dev mode with TLS (in memory, unsealed,
#    a CA it makes at start). Its root token is random per run and never leaves this run's temp folder.
# 2. It gets what the runbook's "The vault in OpenBao" gives c1's store: a KV v2 mount (secretVault.openbao.kvMount), the
#    policy loop-engine-vault on <prefix>/* only, and a login role (secretVault.openbao.role) at the auth mount
#    (secretVault.openbao.authMount) bound to ServiceAccount loop-engine/loop-engine with token_ttl 15m. The auth method here
#    is OpenBao's jwt method mounted at that path with a throwaway RSA key, because there is no Kubernetes API to review a
#    token; its login call is the one the app makes (POST /v1/auth/<mount>/login with role and jwt).
# 3. The app's own OpenBaoVault (services/loop-engine/src/loop_engine/secret_vault.py at the commit apps/loop-engine pins)
#    signs in over HTTPS checked against the store's CA, then stores, reads back, and deletes a random value.
# 4. Refused: no token, a token from a JWT for another ServiceAccount, and the scoped token outside <prefix>/ (another
#    path in the same mount, the dev mount secret/, the policy list); the app's class refuses an http address.
# Needs: docker (CI), or OPENBAO_BIN=/path/to/bao for a local run without docker; curl, openssl, python3.
# APP_SRC=/path/to/central-hub-app reads secret_vault.py from that checkout (git show <commit>:...) instead of GitHub.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
c1=$top/hosts/kubernetes/home/c1
work=$(mktemp -d)
name=ch-openbao-smoke-$$
pid=
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  if [ -z "${OPENBAO_BIN:-}" ]; then docker rm -f "$name" >/dev/null 2>&1 || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL: openbao container: $*" >&2; exit 1; }
start=$SECONDS

# What c1 pins and sets, read from the values files (one key per line, so plain sed).
image=$(sed -n 's/^  image: \(quay\.io\/openbao\/openbao:.*\)$/\1/p' "$c1/apps/openbao-store/values.yaml")
[[ $image =~ ^quay\.io/openbao/openbao:[0-9.]+@sha256:[0-9a-f]{64}$ ]] || fail "openbao-store's image is not pinned by digest: $image"
le=$c1/apps/loop-engine/values.yaml
commit=$(sed -n '/^source:/,/^[^ ]/s/^  commit: "\([0-9a-f]\{40\}\)"$/\1/p' "$le")
[ -n "$commit" ] || fail "no source.commit in apps/loop-engine/values.yaml"
val() { sed -n "/^  openbao:/,/^  [^ ]/s/^    $1: \(.*\)$/\1/p" "$le"; }
role=$(val role); auth=$(val authMount); kv=$(val kvMount); prefix=$(val prefix)
[ -n "$role" ] && [ -n "$auth" ] && [ -n "$kv" ] && [ -n "$prefix" ] || fail "secretVault.openbao role, authMount, kvMount or prefix missing"

# The policy is the runbook's, word for word, so the doc and the test can't drift apart.
p_data="path \"$kv/data/$prefix/*\" { capabilities = [\"create\", \"update\", \"read\", \"delete\"] }"
p_meta="path \"$kv/metadata/$prefix/*\" { capabilities = [\"list\", \"read\", \"delete\"] }"
runbook=$top/docs/runbooks/run-loop-engine-on-c1.md
grep -qF "\`$p_data\`" "$runbook" || fail "the runbook's loop-engine-vault policy differs from $p_data"
grep -qF "\`$p_meta\`" "$runbook" || fail "the runbook's loop-engine-vault policy differs from $p_meta"

# The app's vault code at the pinned commit: standard library only, so one file is the whole backend.
mkdir -p "$work/app"
src=services/loop-engine/src/loop_engine/secret_vault.py
if [ -n "${APP_SRC:-}" ]; then
  git -C "$APP_SRC" show "$commit:$src" > "$work/app/secret_vault.py"
else
  curl -fsS --retry 3 -o "$work/app/secret_vault.py" "https://raw.githubusercontent.com/jonhill90/central-hub-app/$commit/$src"
fi
grep -q '^class OpenBaoVault(Vault):' "$work/app/secret_vault.py" || fail "secret_vault.py at $commit has no OpenBaoVault"

# 1. The store.
BAO_DEV_ROOT_TOKEN_ID=$(openssl rand -hex 16); export BAO_DEV_ROOT_TOKEN_ID
root=$BAO_DEV_ROOT_TOKEN_ID
mkdir -p "$work/tls"
if [ -n "${OPENBAO_BIN:-}" ]; then
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  "$OPENBAO_BIN" server -dev -dev-tls -dev-tls-cert-dir="$work/tls" -dev-listen-address="127.0.0.1:$port" > "$work/bao.log" 2>&1 &
  pid=$!
  ca_wait() { [ -s "$work/tls/bao-ca.pem" ] || [ -s "$work/tls/vault-ca.pem" ]; }
else
  docker pull -q "$image" >/dev/null
  # bao writes its dev CA only into a folder that exists, so the shell makes it first (the image is Alpine).
  docker run -d --name "$name" -e BAO_DEV_ROOT_TOKEN_ID -p 127.0.0.1::8200 --entrypoint /bin/sh "$image" -c \
    'mkdir -p /tmp/tls && exec bao server -dev -dev-tls -dev-tls-cert-dir=/tmp/tls -dev-listen-address=0.0.0.0:8200' >/dev/null
  port=$(docker port "$name" 8200/tcp | sed -n 's/^127\.0\.0\.1:\([0-9]*\)$/\1/p' | head -1)
  ca_wait() { docker cp "$name:/tmp/tls/." "$work/tls" >/dev/null 2>&1 && { [ -s "$work/tls/bao-ca.pem" ] || [ -s "$work/tls/vault-ca.pem" ]; }; }
fi
[ -n "$port" ] || fail "no port for the store"
for _ in $(seq 1 60); do ca_wait && break; sleep 0.25; done
ca=$(find "$work/tls" -name '*-ca.pem' | head -1)
[ -n "$ca" ] || fail "the store made no CA"
addr=https://127.0.0.1:$port
health=
for _ in $(seq 1 60); do
  health=$(curl -s --cacert "$ca" "$addr/v1/sys/health" || true)
  case $health in *'"sealed":false'*) break ;; esac
  sleep 0.25
done
case $health in *'"initialized":true'*'"sealed":false'*) ;; *) fail "the store did not come up unsealed: $health" ;; esac

# call <token or -> <method> <path> [json]: prints the HTTP status, the body into $work/body.
call() {
  local args=(-s -o "$work/body" -w '%{http_code}' --cacert "$ca" -X "$2")
  [ "$1" = - ] || args+=(-H "X-Vault-Token: $1")
  [ $# -lt 4 ] || args+=(-H 'Content-Type: application/json' --data "$4")
  curl "${args[@]}" "$addr$3"
}
expect() { # <want, a regex> <what> <call args...>
  local want=$1 what=$2 got; shift 2
  got=$(call "$@")
  [[ $got =~ ^($want)$ ]] || fail "$what: HTTP $got, want $want ($(head -c 300 "$work/body"))"
}
json() { python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }

# 2. What c1's store would get: KV v2, the policy, the login role.
expect '204|200' "mount KV v2 at $kv" "$root" POST "/v1/sys/mounts/$kv" '{"type": "kv", "options": {"version": "2"}}'
expect '204|200' "write policy loop-engine-vault" "$root" PUT /v1/sys/policies/acl/loop-engine-vault \
  "{\"policy\": $(json "$p_data
$p_meta")}"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$work/sa.key" 2>/dev/null
openssl pkey -in "$work/sa.key" -pubout -out "$work/sa.pub"
expect '204|200' "enable the login method at auth/$auth" "$root" POST "/v1/sys/auth/$auth" '{"type": "jwt"}'
expect '204|200' "configure auth/$auth" "$root" POST "/v1/auth/$auth/config" \
  "{\"jwt_validation_pubkeys\": [$(json "$(cat "$work/sa.pub")")]}"
expect '204|200' "write role $role" "$root" POST "/v1/auth/$auth/role/$role" \
  '{"role_type": "jwt", "user_claim": "sub", "bound_audiences": ["openbao"], "bound_subject": "system:serviceaccount:loop-engine:loop-engine", "token_policies": ["loop-engine-vault"], "token_ttl": "15m", "token_max_ttl": "15m"}'

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
mint() { # <subject> <file>: a ServiceAccount-shaped JWT, signed with the throwaway key, valid 5 minutes
  local now head body
  now=$(date +%s)
  head=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
  body=$(printf '{"iss":"ci","sub":"%s","aud":["openbao"],"iat":%d,"nbf":%d,"exp":%d}' "$1" "$now" "$now" $((now + 300)) | b64url)
  printf '%s.%s.%s' "$head" "$body" "$(printf '%s.%s' "$head" "$body" | openssl dgst -sha256 -sign "$work/sa.key" -binary | b64url)" > "$2"
}
mint system:serviceaccount:loop-engine:loop-engine "$work/jwt"
mint system:serviceaccount:hub-agents:default "$work/jwt-other"

# 3. The app's own backend, through the front door.
probe=$(openssl rand -hex 24)
PROBE=$probe python3 -I - "$work/app/secret_vault.py" "$addr" "$ca" "$role" "$work/jwt" "$auth" "$kv" "$prefix" "$work/jwt-other" <<'PY'
import importlib.util, os, sys
path, addr, ca, role, jwt, auth, kv, prefix, jwt_other = sys.argv[1:]
spec = importlib.util.spec_from_file_location("secret_vault", path)
sv = importlib.util.module_from_spec(spec)
sys.modules["secret_vault"] = sv
spec.loader.exec_module(sv)
value = os.environ["PROBE"]
vault = sv.OpenBaoVault(addr, ca_file=ca, role=role, jwt_file=jwt, auth_mount=auth, kv_mount=kv, prefix=prefix)
assert vault.get("providers", "ci-probe") is None, "a value before any write"
vault.put_value("providers", "ci-probe", value)
assert vault.get("providers", "ci-probe") == value, "read back a different value"
vault.put_value("connectors", "ci-probe", value)
assert vault.delete_value("connectors", "ci-probe") is True
assert vault.delete_value("providers", "ci-probe") is True
assert vault.get("providers", "ci-probe") is None, "a value after delete"
for bad in (dict(jwt_file=jwt_other), dict(ca_file=None)):
    other = sv.OpenBaoVault(addr, **{**dict(ca_file=ca, role=role, jwt_file=jwt, auth_mount=auth, kv_mount=kv, prefix=prefix), **bad})
    try:
        other.get("providers", "ci-probe")
    except sv.VaultError as exc:
        assert exc.code == "vault_unavailable", exc.code
    else:
        raise AssertionError(f"signed in with {sorted(bad)}")
try:
    sv.OpenBaoVault(addr.replace("https:", "http:"), ca_file=ca, role=role, jwt_file=jwt, auth_mount=auth, kv_mount=kv, prefix=prefix)
except sv.VaultError:
    pass
else:
    raise AssertionError("an http address was taken")
print("openbao container: the app's OpenBaoVault signed in, stored, read back and deleted under", f"{kv}/{prefix}/")
PY

# 4. What the scoped token and no token may not do.
expect 200 "login as loop-engine" - POST "/v1/auth/$auth/login" "{\"role\": \"$role\", \"jwt\": \"$(cat "$work/jwt")\"}"
token=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["auth"]["client_token"])' "$work/body")
python3 -c 'import json, sys; a = json.load(open(sys.argv[1]))["auth"]; assert a["policies"] == ["default", "loop-engine-vault"] and a["lease_duration"] == 900, a' "$work/body" \
  || fail "the login token's policies or TTL differ"
expect '400|403' "login as another ServiceAccount" - POST "/v1/auth/$auth/login" "{\"role\": \"$role\", \"jwt\": \"$(cat "$work/jwt-other")\"}"
expect '200|204' "the scoped token inside $prefix/" "$token" POST "/v1/$kv/data/$prefix/providers/ci-deny" '{"data": {"value": "x"}}'
expect '401|403' "no token reading $prefix/" - GET "/v1/$kv/data/$prefix/providers/ci-deny"
expect '401|403' "no token listing $prefix/" - LIST "/v1/$kv/metadata/$prefix/providers"
expect 403 "the scoped token outside $prefix/" "$token" POST "/v1/$kv/data/c1/other/x" '{"data": {"value": "x"}}'
expect 403 "the scoped token on the dev mount" "$token" GET /v1/secret/data/x
expect 403 "the scoped token listing policies" "$token" GET /v1/sys/policies/acl?list=true
expect 403 "the scoped token mounting" "$token" POST /v1/sys/mounts/other '{"type": "kv"}'
expect '204|200' "the scoped token deleting its own key" "$token" DELETE "/v1/$kv/metadata/$prefix/providers/ci-deny"

echo "openbao container: PASS ($image, app $commit, $((SECONDS - start))s)"
