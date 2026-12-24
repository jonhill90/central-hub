#!/usr/bin/env bash
# Caddy for the VPS apps, built and run (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md). The static
# reads stay in test_vps_caddy.sh; this one builds hosts/vps-apps/caddy/Dockerfile as the role builds it on the VPS
# (both stages by digest, the Cloudflare module by tag) and, inside that image, run the way Compose runs it (its own
# uid, no capability, no-new-privileges, read-only with tmpfs for /config and /data):
#   1. the binary is Caddy 2.11.9, has the Cloudflare DNS-01 module, and carries no file capability;
#   2. `caddy validate` passes the real Caddyfile and apps.caddy, with a stub domain and a stub token in Cloudflare's
#      token shape (validate provisions every module but obtains no certificate and calls no API);
#   3. `caddy adapt` gives the JSON vps/check_caddy_json.py checks: admin off, 8443 only, the 403 first, each route's
#      repeated range, the wildcard certificate by DNS-01 with the token read at run time;
#   4. fail closed: an apps.caddy without the 403 block fails that checker.
# Usage: .github/hosts-check/tests/test_vps_caddy_validate.sh   (needs docker that can build; or CADDY_BIN=<caddy with
# the Cloudflare module> to run 2 to 4 against a local binary, with no build)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/.github/hosts-check
t=$(mktemp -d)
image=localhost/central-hub-vps-caddy-test:$$
cleanup() { [ -n "${CADDY_BIN:-}" ] || docker rmi -f "$image" >/dev/null 2>&1 || true; rm -rf "$t"; }
trap cleanup EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
domain=example.test
acme=https://acme-staging-v02.api.letsencrypt.org/directory
# Not a token: 40 characters in the shape caddy-dns/cloudflare checks at provision time.
stub=cistub0cistub0cistub0cistub0cistub0cistu

cp -r "$root/hosts/vps-apps/caddy/." "$t/caddy"
caddy() { # <config folder> <caddy args...>: caddy as Compose runs it, the config folder mounted at /etc/caddy
  local dir=$1; shift
  if [ -n "${CADDY_BIN:-}" ]; then
    (cd "$dir" && VPS_DOMAIN=$domain CF_DNS_API_TOKEN=$stub ACME_CA_SERVER=$acme XDG_DATA_HOME=$t/data XDG_CONFIG_HOME=$t/config \
      "$CADDY_BIN" "${@//\/etc\/caddy\//}")
  else
    docker run --rm --user 2001:2001 --cap-drop ALL --security-opt no-new-privileges:true --read-only \
      --tmpfs /config:uid=2001,gid=2001 --tmpfs /data:uid=2001,gid=2001 --network none \
      -e VPS_DOMAIN=$domain -e CF_DNS_API_TOKEN=$stub -e ACME_CA_SERVER=$acme \
      -v "$dir:/etc/caddy:ro" "$image" caddy "$@"
  fi
}

# 1
if [ -z "${CADDY_BIN:-}" ]; then
  if docker build -q -t "$image" "$t/caddy" > "$t/build.log" 2>&1; then ok "hosts/vps-apps/caddy/Dockerfile builds (both stages by digest, module by tag)"
  else bad "the Caddy image does not build: $(tail -20 "$t/build.log")"; exit 1; fi
  v=$(docker run --rm "$image" caddy version)
  [[ $v == v2.11.9* ]] && ok "the binary is Caddy 2.11.9" || bad "caddy version: $v"
  mods=$(docker run --rm "$image" caddy list-modules)
  printf '%s\n' "$mods" | grep -qx dns.providers.cloudflare \
    && ok "the binary has the Cloudflare DNS-01 module" || bad "the Cloudflare module is missing"
  # A binary with a file capability cannot be executed under no-new-privileges with every capability dropped.
  if docker run --rm --user 2001:2001 --cap-drop ALL --security-opt no-new-privileges:true "$image" caddy version >/dev/null 2>&1; then
    ok "the binary runs as a plain uid with cap_drop ALL and no-new-privileges (no file capability left)"
  else bad "the binary does not run with cap_drop ALL and no-new-privileges"; fi
fi

# 2
if caddy "$t/caddy" validate --config /etc/caddy/Caddyfile --adapter caddyfile > "$t/validate.log" 2>&1 && grep -q "Valid configuration" "$t/validate.log"; then
  ok "caddy validate passes the Caddyfile and apps.caddy, run as its own uid with no capability"
else bad "caddy validate: $(tail -5 "$t/validate.log")"; fi

# 3
if caddy "$t/caddy" adapt --config /etc/caddy/Caddyfile --adapter caddyfile > "$t/adapt.json" 2> "$t/adapt.err"; then
  ok "caddy adapt turns the Caddyfile into Caddy's JSON"
  python3 -I "$here/vps/check_caddy_json.py" "$t/adapt.json" --domain "$domain" --acme "$acme" --token-value "$stub" || fail=1
else bad "caddy adapt: $(cat "$t/adapt.err")"; fi

# 4
cp -r "$t/caddy" "$t/plant"
python3 -I - "$t/plant/apps.caddy" <<'P'
import re, sys
p = sys.argv[1]
s = open(p).read()
s2 = re.sub(r"\n\t@not_tailnet not remote_ip 100\.64\.0\.0/10\n\thandle @not_tailnet \{\n.*?\n\t\}\n", "\n", s, flags=re.S)
assert s2 != s, "the 403 block was not found"
open(p, "w").write(s2)
P
if caddy "$t/plant" adapt --config /etc/caddy/Caddyfile --adapter caddyfile > "$t/plant.json" 2>/dev/null &&
    ! python3 -I "$here/vps/check_caddy_json.py" "$t/plant.json" --domain "$domain" --acme "$acme" --token-value "$stub" > "$t/plant.out" &&
    grep -q "FAIL the site's first answering route is 403" "$t/plant.out"; then
  ok "an apps.caddy without the 403 block fails the checker (fail closed)"
else bad "the planted apps.caddy was not caught: $(cat "$t/plant.out" 2>/dev/null)"; fi
exit $fail
