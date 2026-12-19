#!/usr/bin/env bash
# The VPS apps' Compose project rendered by real Docker Compose (`docker compose config`), with the stub .env of
# vps/stub-env.sh (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md). Static YAML reads stay in
# test_vps_compose.sh; this one checks what Compose itself makes of the file:
#   1. compose.yaml renders with no error and no warning, with and without Caddy's profile `edge` (eleven services and
#      nine), and vps/check_compose_render.py passes it: every published port on 127.0.0.1 or the tailnet address,
#      exactly Caddy's 443, OmniRoute's 20128, OpenClaw's 18789 and Paperclip's 3100 off loopback, digests, caps,
#      egress.
#   2. Every required variable is required: the render fails, naming it, when any one is left out of the .env.
#   3. Paperclip's 3100 on the tailnet address (spec 0023, which retired spec 0016's draft override): rendered on
#      127.0.0.1 and the tailnet address only, with its allowed origin there, and no egress.
#   4. The checker fails closed: planted copies that publish a port with no address, or on 0.0.0.0, fail it.
# No daemon is needed: `docker compose config` reads files only.
# Usage: .github/hosts-check/tests/test_vps_compose_config.sh   (needs docker with the compose plugin, python3)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/.github/hosts-check
apps=$root/hosts/vps-apps
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
tailnet=100.64.0.10
base_off=caddy:443,omniroute:20128,openclaw:18789,paperclip:3100

bash "$here/vps/stub-env.sh" "$t/stub" "$tailnet"
render() { # <out> <env file> <compose files...> [-- extra args]: the render as JSON in <out>, stderr in <out>.err
  local out=$1 env=$2; shift 2
  local files=() extra=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do files+=(-f "$1"); shift; done
  [ "${1:-}" = -- ] && { shift; extra=("$@"); }
  docker compose "${files[@]}" --env-file "$env" "${extra[@]}" config --format json > "$out" 2> "$out.err"
}
checker() { python3 -I "$here/vps/check_compose_render.py" "$1" --tailnet "$tailnet" --off-loopback "$2"; }
count() { python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["services"]))' "$1"; }

# 1
if render "$t/edge.json" "$t/stub/env" "$apps/compose.yaml" -- --profile edge; then
  [ -s "$t/edge.json.err" ] && bad "the render warned: $(cat "$t/edge.json.err")" || ok "compose.yaml renders with profile edge, no warning"
  [ "$(count "$t/edge.json")" = 11 ] && ok "profile edge renders eleven services" || bad "profile edge: $(count "$t/edge.json") services"
  checker "$t/edge.json" "$base_off" || fail=1
else bad "compose.yaml (edge) does not render: $(cat "$t/edge.json.err")"; fi
if render "$t/plain.json" "$t/stub/env" "$apps/compose.yaml"; then
  if [ "$(count "$t/plain.json")" = 9 ] && ! grep -q '"caddy"' "$t/plain.json"; then
    ok "without profile edge Caddy is left out (nine services), as on a VPS without the owner's private file"
  else bad "without profile edge: $(count "$t/plain.json") services"; fi
  checker "$t/plain.json" omniroute:20128,openclaw:18789,paperclip:3100 >"$t/plain.check" || { cat "$t/plain.check"; fail=1; }
else bad "compose.yaml does not render: $(cat "$t/plain.json.err")"; fi
rm -f "$t/stub/home/manifest/.config/vps-apps/secrets.env"
if render "$t/no-manifest-sec.json" "$t/stub/env" "$apps/compose.yaml" -- --profile edge; then
  if [ ! -s "$t/no-manifest-sec.json.err" ] && [ "$(count "$t/no-manifest-sec.json")" = 11 ]; then
    ok "compose.yaml renders with profile edge before Manifest's secrets.env exists (first-apply bootstrap safe)"
  else bad "render without manifest secrets.env warned or wrong count: $(cat "$t/no-manifest-sec.json.err")"; fi
else bad "compose.yaml failed without manifest secrets.env: $(cat "$t/no-manifest-sec.json.err")"; fi
: > "$t/stub/home/manifest/.config/vps-apps/secrets.env"

# 1b. SOPS+age RAM-only tmpfs secret path overrides render cleanly with zero warnings and inject tmpfs values.
mkdir -p "$t/tmpfs"
printf 'requirepass tmpfs-valkey-stub\n' > "$t/tmpfs/valkey.conf"
printf 'CF_DNS_API_TOKEN=stub-cf\nVPS_DOMAIN=stub.example\n' > "$t/tmpfs/caddy.env"
for app in omniroute openclaw hermes paperclip manifest hermes-qdrant; do
  printf 'SOPS_TMPFS_MARKER=%s-from-tmpfs\n' "$app" > "$t/tmpfs/${app}.env"
done
cp "$t/stub/env" "$t/sops.env"
cat >> "$t/sops.env" <<EOF
VALKEY_SECRET_CONF=$t/tmpfs/valkey.conf
CADDY_ENV_FILE=$t/tmpfs/caddy.env
OMNIROUTE_SECRETS_FILE=$t/tmpfs/omniroute.env
OPENCLAW_SECRETS_FILE=$t/tmpfs/openclaw.env
HERMES_SECRETS_FILE=$t/tmpfs/hermes.env
HERMES_QDRANT_SECRETS_FILE=$t/tmpfs/hermes-qdrant.env
PAPERCLIP_SECRETS_FILE=$t/tmpfs/paperclip.env
MANIFEST_SECRETS_FILE=$t/tmpfs/manifest.env
EOF
if render "$t/sops.json" "$t/sops.env" "$apps/compose.yaml" -- --profile edge; then
  if [ ! -s "$t/sops.json.err" ] && python3 -I - "$t/sops.json" "$t/tmpfs" <<'P'
import json, sys
doc = json.load(open(sys.argv[1]))["services"]
tmpfs = sys.argv[2]
assert any(v.get("source") == f"{tmpfs}/valkey.conf" and v.get("target") == "/etc/valkey/vps-secret.conf"
           for v in doc["valkey"]["volumes"]), doc["valkey"]["volumes"]
for svc, app in (("omniroute", "omniroute"), ("openclaw", "openclaw"), ("hermes", "hermes"),
                 ("paperclip-db", "paperclip"), ("paperclip", "paperclip"),
                 ("manifest-db", "manifest"), ("manifest-gateway", "manifest"),
                 ("hermes-qdrant", "hermes-qdrant")):
    assert doc[svc]["environment"].get("SOPS_TMPFS_MARKER") == f"{app}-from-tmpfs", (svc, doc[svc]["environment"])
assert doc["hermes"]["environment"].get("SOPS_TMPFS_MARKER") == "hermes-from-tmpfs", doc["hermes"]["environment"]
assert "hermes-qdrant-from-tmpfs" not in json.dumps(doc["hermes"]), doc["hermes"]["environment"]
assert doc["caddy"]["environment"].get("VPS_DOMAIN") == "stub.example", doc["caddy"]["environment"]
P
  then ok "compose.yaml renders SOPS tmpfs secret overrides for every service with zero warnings"
  else bad "SOPS tmpfs overrides did not render into every service: $(cat "$t/sops.json.err")"; fi
else bad "compose.yaml failed with SOPS tmpfs overrides: $(cat "$t/sops.json.err")"; fi

# 2
missing=()
while IFS='=' read -r key _; do
  case $key in ''|'#'*|ACME_CA_SERVER) continue ;; esac
  grep -v "^$key=" "$t/stub/env" > "$t/less.env"
  if render "$t/less.json" "$t/less.env" "$apps/compose.yaml" -- --profile edge || ! grep -q "$key" "$t/less.json.err"; then
    missing+=("$key")
  fi
done < "$t/stub/env"
[ ${#missing[@]} = 0 ] && ok "the render fails, naming the variable, when any one required variable is left out" \
  || bad "the render did not fail for: ${missing[*]}"

# 3
if [ -s "$t/edge.json" ] && python3 -I - "$t/edge.json" "$tailnet" <<'P'
import json, sys
pc = json.load(open(sys.argv[1]))["services"]["paperclip"]
ip = sys.argv[2]
assert pc["environment"]["PAPERCLIP_PUBLIC_URL"] == f"http://{ip}:3100", pc["environment"]
assert sorted(p.get("host_ip") for p in pc["ports"]) == sorted(["127.0.0.1", ip]), pc["ports"]
assert {p.get("published") for p in pc["ports"]} == {"3100"} and "egress" in pc["networks"] and "loop" not in pc["networks"], pc
P
then ok "Paperclip renders on 127.0.0.1 and the tailnet address only, with its allowed origin there and egress for OAuth"
else bad "Paperclip's tailnet listener or allowed origin does not render as spec 0023 says"; fi

# 4
for plant in '"3100:3100"' '"0.0.0.0:6379:6379"'; do
  mkdir -p "$t/plant"; cp -r "$apps/." "$t/plant/"
  case $plant in
    *3100*) sed -i.bak 's|"${TAILNET_IPV4:?}:3100:3100"|"3100:3100"|' "$t/plant/compose.yaml" ;;
    *) sed -i.bak 's|ports: \["127.0.0.1:6379:6379"\]|ports: ["0.0.0.0:6379:6379"]|' "$t/plant/compose.yaml" ;;
  esac
  if cmp -s "$apps/compose.yaml" "$t/plant/compose.yaml"; then bad "the plant $plant did not apply"; continue; fi
  render "$t/plant.json" "$t/stub/env" "$t/plant/compose.yaml" -- --profile edge
  if checker "$t/plant.json" "$base_off" > "$t/plant.out"; then bad "a port published as $plant passed the checker"
  elif grep -q "FAIL every published port binds" "$t/plant.out"; then ok "a port published as $plant fails the checker (fail closed)"
  else bad "the plant $plant failed for another reason: $(cat "$t/plant.out")"; fi
  rm -rf "$t/plant"
done
exit $fail
