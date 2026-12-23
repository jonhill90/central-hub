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
# 5. The route (spec 0019): apps/openbao-store's templates/route.yaml with route true renders exactly one HTTPS
#    HTTPRoute, on Gateway apps's https-short listener, for openbao.<zone> only, to Service openbao on 8200,
#    the port this store listens on.
# 6. The UI and its OIDC sign-in (spec 0019): GET / sends a browser to /ui/, which answers OpenBao's own UI page and its
#    script. The oidc method is set up as secrets-store-owner.sh sets c1's store up (client openbao, role owner, the UI's
#    callback on the routed name), against a stand-in Keycloak on loopback (HTTPS with its own CA; discovery and JWKS
#    only), so no outside network or live Keycloak is needed. With no token, as the UI asks, auth_url answers the stand-in's
#    authorization address with client openbao, the routed callback, code flow and scope openid. Refused (no address
#    given): the callback on the other routed name, plain http, another host or path; also an unknown role, and a
#    callback with a state the store never gave.
# 7. The admin policy (policies/admin.hcl) against this real store: a token with policy admin mounts ssh-user and
#    ssh-host, generates both CA keys (config/ca), reads public_key and config/ca, writes ssh-user/roles/admin,
#    ssh-host/roles/hosts, policy ssh-sign, and auth/oidc/role/ssh-admin, and signs a host key at ssh-host/sign/hosts
#    (D-0064).
# Needs: docker (CI), or OPENBAO_BIN=/path/to/bao for a local run without docker; curl, openssl, python3, helm.
# APP_SRC=/path/to/central-hub-app reads secret_vault.py from that checkout (git show <commit>:...) instead of GitHub.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
c1=$top/hosts/kubernetes/home/c1
work=$(mktemp -d)
name=ch-openbao-smoke-$$
pid=
idp=
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  if [ -n "$idp" ]; then kill "$idp" 2>/dev/null || true; fi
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
# And the policy file openbao-store ships for the owner's write holds exactly those two rules.
pfile=$top/hosts/kubernetes/home/c1/apps/openbao-store/policies/loop-engine-vault.hcl
[ "$(grep -v '^#' "$pfile")" = "$p_data"$'\n'"$p_meta" ] || fail "$pfile differs from the runbook's loop-engine-vault policy"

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
  # bao writes its dev CA only into a folder that exists, so the shell makes it first (the image is Alpine). The
  # stand-in Keycloak of step 6 runs on this machine, which the container reaches as host.docker.internal.
  docker run -d --name "$name" -e BAO_DEV_ROOT_TOKEN_ID -p 127.0.0.1::8200 --add-host host.docker.internal:host-gateway \
    --entrypoint /bin/sh "$image" -c \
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

# 5. The route the UI is reached by, rendered as Argo CD would with route on (the zone is made up).
zone=example.com
helm template openbao-store "$c1/apps/openbao-store" --namespace openbao --set sealNode=node-1 --set zone=$zone \
  --set route=true --show-only templates/route.yaml > "$work/route.yaml" || fail "route.yaml does not render with route true"
python3 -I - "$work/route.yaml" <<'PY' || fail "route.yaml's HTTPS HTTPRoute differs from the one the UI is reached by"
import sys
docs = [d.strip() for d in open(sys.argv[1]).read().split("\n---\n")]
docs = ["\n".join(l for l in d.splitlines() if not l.startswith("# Source:")).strip() for d in docs]
https = [d for d in docs if "kind: HTTPRoute" in d and "\n  name: openbao-ui\n" in d]
want = """apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: openbao-ui
  namespace: openbao
  annotations:
    argocd.argoproj.io/ignore-healthcheck: "true"
spec:
  parentRefs:
    - name: apps
      namespace: gateway
      sectionName: https-short
  hostnames:
    - openbao.example.com
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: openbao
          port: 8200"""
assert https == [want], https
PY

# 6. The UI, and its OIDC sign-in as c1's store has it. A browser at / is sent to the UI.
expect 307 "GET / (a browser at the store's address)" - GET /
grep -qi '^location: /ui/' <(curl -s -D - -o /dev/null --cacert "$ca" "$addr/") || fail "GET / does not send a browser to /ui/"
expect 200 "GET /ui/" - GET /ui/
grep -q '<title>OpenBao</title>' "$work/body" || fail "/ui/ is not OpenBao's UI page: $(head -c 300 "$work/body")"
asset=$(grep -o 'src="/ui/assets/[A-Za-z0-9._-]*\.js"' "$work/body" | head -1 | sed 's/^src="\(.*\)"$/\1/')
[ -n "$asset" ] || fail "/ui/ names no script under /ui/assets/"
expect 200 "GET $asset (the UI's script)" - GET "$asset"

# What secrets-store-owner.sh writes into c1's store; the test sets the same up, so the two can't drift apart.
owner=$top/hosts/ansible/roles/agent_box/files/secrets-store-owner.sh
for want in 'redirect="https://$host/ui/vault/auth/oidc/oidc/callback"' '"oidc_client_id": "openbao"' \
  '"oidc_discovery_ca_pem": open(ca).read(), "default_role": "owner"' '"role_type": "oidc", "user_claim": "preferred_username"' \
  '"oidc_scopes": ["openid"], "allowed_redirect_uris": [redirect]' 'put_json sys/auth/oidc' 'put_json auth/oidc/config'; do
  grep -qF -- "$want" "$owner" || fail "secrets-store-owner.sh no longer has: $want"
done
redirect=https://openbao.$zone/ui/vault/auth/oidc/oidc/callback

# The stand-in Keycloak: HTTPS with its own CA, OpenID discovery and JWKS for realm lab, every request logged.
if [ -n "${OPENBAO_BIN:-}" ]; then idp_name=127.0.0.1 idp_bind=127.0.0.1; else idp_name=host.docker.internal idp_bind=0.0.0.0; fi
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=stand-in-keycloak -keyout "$work/idp.key" -out "$work/idp.pem" \
  -addext "subjectAltName=DNS:host.docker.internal,IP:127.0.0.1" 2>/dev/null
modulus=$(openssl rsa -in "$work/sa.key" -noout -modulus | sed 's/^Modulus=//')
cat > "$work/idp.py" <<'PY'
import base64, json, ssl, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
bind, name, cert, key, modulus, log, portfile = sys.argv[1:]
b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=").decode()
jwks = {"keys": [{"kty": "RSA", "use": "sig", "alg": "RS256", "kid": "ci", "n": b64(bytes.fromhex(modulus)), "e": "AQAB"}]}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def do_GET(self):
        with open(log, "a") as f:
            f.write(f"GET {self.path}\n")
        iss = f"https://{name}:{self.server.server_port}/realms/lab"
        p = iss + "/protocol/openid-connect"
        docs = {"/realms/lab/.well-known/openid-configuration": {
                    "issuer": iss, "authorization_endpoint": p + "/auth", "token_endpoint": p + "/token",
                    "userinfo_endpoint": p + "/userinfo", "jwks_uri": p + "/certs", "response_types_supported": ["code"],
                    "subject_types_supported": ["public"], "id_token_signing_alg_values_supported": ["RS256"],
                    "scopes_supported": ["openid"]},
                "/realms/lab/protocol/openid-connect/certs": jwks}
        body = json.dumps(docs.get(self.path.split("?")[0], {"error": "not found"})).encode()
        self.send_response(200 if self.path.split("?")[0] in docs else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
srv = ThreadingHTTPServer((bind, 0), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(cert, key)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
with open(portfile, "w") as f:
    f.write(str(srv.server_port))
srv.serve_forever()
PY
python3 -I "$work/idp.py" "$idp_bind" "$idp_name" "$work/idp.pem" "$work/idp.key" "$modulus" "$work/idp.log" "$work/idp.port" \
  2> "$work/idp.err" &
idp=$!
for _ in $(seq 1 40); do [ -s "$work/idp.port" ] && break; sleep 0.25; done
[ -s "$work/idp.port" ] || fail "the stand-in Keycloak did not start: $(cat "$work/idp.err")"
idp_port=$(cat "$work/idp.port")
issuer=https://$idp_name:$idp_port/realms/lab
curl -fsS --cacert "$work/idp.pem" --resolve "$idp_name:$idp_port:127.0.0.1" -o /dev/null \
  "$issuer/.well-known/openid-configuration" || fail "the stand-in Keycloak does not answer discovery"
: > "$work/idp.log"

expect '204|200' "enable the login method oidc" "$root" POST /v1/sys/auth/oidc '{"type": "oidc"}'
python3 -I -c '
import json, secrets, sys
print(json.dumps({"oidc_discovery_url": sys.argv[1], "oidc_client_id": "openbao", "oidc_client_secret": secrets.token_hex(16),
                  "oidc_discovery_ca_pem": open(sys.argv[2]).read(), "default_role": "owner"}))' "$issuer" "$work/idp.pem" \
  > "$work/oidc-config.json"
expect '204|200' "configure auth/oidc against the stand-in Keycloak" "$root" POST /v1/auth/oidc/config "$(cat "$work/oidc-config.json")"
grep -qx 'GET /realms/lab/.well-known/openid-configuration' "$work/idp.log" \
  || fail "the store did not read the stand-in's discovery document: $(cat "$work/idp.log")"
expect '204|200' "write policy owner" "$root" PUT /v1/sys/policies/acl/owner \
  "{\"policy\": $(json 'path "kv/data/owner/*" { capabilities = ["read"] }')}"
expect '204|200' "write role owner" "$root" POST /v1/auth/oidc/role/owner \
  "{\"role_type\": \"oidc\", \"user_claim\": \"preferred_username\", \"bound_claims\": {\"preferred_username\": [\"owner-ci\"]}, \"oidc_scopes\": [\"openid\"], \"allowed_redirect_uris\": [$(json "$redirect")], \"policies\": [\"owner\"], \"token_ttl\": \"15m\", \"token_max_ttl\": \"15m\"}"

# What the UI's "Sign in with OIDC" asks, with no token: the address to send the browser to.
expect 200 "auth_url for the routed callback" - POST /v1/auth/oidc/oidc/auth_url "{\"role\": \"owner\", \"redirect_uri\": $(json "$redirect")}"
python3 -I - "$work/body" "$issuer" "$redirect" <<'PY' || fail "auth_url is not the stand-in's authorization address with client openbao and the routed callback"
import json, sys
from urllib.parse import parse_qs, urlsplit
url = json.load(open(sys.argv[1]))["data"]["auth_url"]
u = urlsplit(url)
q = {k: v[0] for k, v in parse_qs(u.query).items()}
assert f"{u.scheme}://{u.netloc}{u.path}" == sys.argv[2] + "/protocol/openid-connect/auth", url
assert q["client_id"] == "openbao" and q["redirect_uri"] == sys.argv[3], q
assert q["response_type"] == "code" and "openid" in q["scope"].split(), q
assert len(q.get("state", "")) >= 16 and len(q.get("nonce", "")) >= 16, q
print("openbao container: auth_url sends the browser to", u.path, "with client openbao and", q["redirect_uri"])
PY
# Fail closed: OpenBao answers a redirect_uri the role does not allow with HTTP 200 and an empty auth_url (no address
# to send a browser to; OpenBao 2.7.2, as Vault before it), and an unknown role with 400.
refused_url() { # <what> <redirect_uri>
  expect 200 "auth_url with $1" - POST /v1/auth/oidc/oidc/auth_url "{\"role\": \"owner\", \"redirect_uri\": $(json "$2")}"
  python3 -I -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["data"]["auth_url"] != "")' "$work/body" \
    || fail "auth_url took $1: $(head -c 300 "$work/body")"
}
refused_url "the other routed name" "https://vault.$zone/ui/vault/auth/oidc/oidc/callback"
refused_url "plain http" "http://openbao.$zone/ui/vault/auth/oidc/oidc/callback"
refused_url "another host" "https://openbao.$zone.attacker.example/ui/vault/auth/oidc/oidc/callback"
refused_url "another path" "https://openbao.$zone/ui/vault/auth/oidc/oidc/callback/../../x"
expect 400 "auth_url for an unknown role" - POST /v1/auth/oidc/oidc/auth_url "{\"role\": \"nobody\", \"redirect_uri\": $(json "$redirect")}"
expect 400 "a callback with a state the store never gave" - GET "/v1/auth/oidc/oidc/callback?state=ci-made-up&code=ci-made-up"

# 7. Policy admin (policies/admin.hcl) covers every SSH CA API call secrets-store-ssh.sh makes (D-0064).
expect '204|200' "write policy admin from policies/admin.hcl" "$root" PUT /v1/sys/policies/acl/admin \
  "{\"policy\": $(json "$(cat "$c1/apps/openbao-store/policies/admin.hcl")")}"
expect 200 "mint token with policy admin" "$root" POST /v1/auth/token/create '{"policies": ["admin"]}'
admin_tok=$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["auth"]["client_token"])' "$work/body")
expect 200 "admin reads sys/mounts" "$admin_tok" GET /v1/sys/mounts
for m in ssh-user ssh-host; do
  expect '204|200' "admin mounts $m" "$admin_tok" POST "/v1/sys/mounts/$m" '{"type":"ssh"}'
  expect '204|200' "admin generates $m CA key" "$admin_tok" POST "/v1/$m/config/ca" '{"generate_signing_key":true,"key_type":"ssh-ed25519"}'
  expect 200 "admin reads $m/config/ca" "$admin_tok" GET "/v1/$m/config/ca"
  expect 200 "admin reads $m/public_key" "$admin_tok" GET "/v1/$m/public_key"
done
expect '204|200' "admin writes ssh-user/roles/admin" "$admin_tok" POST /v1/ssh-user/roles/admin \
  '{"key_type":"ca","allow_user_certificates":true,"allowed_users":"lab-admin","default_user":"lab-admin","allow_user_key_ids":false,"key_id_format":"{{token_display_name}}","allowed_extensions":"permit-pty","default_extensions":{"permit-pty":""},"allowed_critical_options":"","ttl":"1h","max_ttl":"1h","algorithm_signer":"default"}'
expect '204|200' "admin writes ssh-host/roles/hosts" "$admin_tok" POST /v1/ssh-host/roles/hosts \
  "{\"key_type\":\"ca\",\"allow_host_certificates\":true,\"allow_user_certificates\":false,\"allowed_domains\":\"$zone\",\"allow_subdomains\":true,\"allow_bare_domains\":true,\"ttl\":\"720h\",\"max_ttl\":\"720h\",\"algorithm_signer\":\"default\"}"
expect 200 "admin reads back ssh-user/roles/admin" "$admin_tok" GET /v1/ssh-user/roles/admin
expect 200 "admin reads back ssh-host/roles/hosts" "$admin_tok" GET /v1/ssh-host/roles/hosts
expect '204|200' "admin writes policy ssh-sign" "$admin_tok" POST /v1/sys/policies/acl/ssh-sign \
  "{\"policy\": $(json 'path "ssh-user/sign/admin" { capabilities = ["create", "update"] }')}"
expect 200 "admin reads auth/oidc/config" "$admin_tok" GET /v1/auth/oidc/config
expect '204|200' "admin writes auth/oidc/role/ssh-admin" "$admin_tok" POST /v1/auth/oidc/role/ssh-admin \
  '{"role_type":"oidc","user_claim":"preferred_username","groups_claim":"groups","bound_claims":{"groups":["lab-admins"]},"oidc_scopes":["openid"],"allowed_redirect_uris":["http://localhost:8250/oidc/callback"],"policies":["ssh-sign"],"token_ttl":"15m","token_max_ttl":"15m"}'
ssh-keygen -q -t ed25519 -N '' -f "$work/host_ed25519"
expect 200 "admin signs host key at ssh-host/sign/hosts" "$admin_tok" POST /v1/ssh-host/sign/hosts \
  "{\"public_key\": $(json "$(cat "$work/host_ed25519.pub")"), \"cert_type\": \"host\", \"valid_principals\": \"box1.$zone\", \"ttl\": \"720h\"}"
python3 -I -c 'import json, sys; assert json.load(open(sys.argv[1]))["data"]["signed_key"].startswith("ssh-ed25519-cert-v01@openssh.com ")' "$work/body" \
  || fail "ssh-host/sign/hosts did not return an ssh-ed25519 certificate"
expect '204|200' "admin revokes its own token" "$admin_tok" POST /v1/auth/token/revoke-self

echo "openbao container: PASS ($image, app $commit, UI and OIDC route chain, admin SSH CA policy, $((SECONDS - start))s)"
