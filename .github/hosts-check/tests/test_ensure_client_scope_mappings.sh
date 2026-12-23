#!/usr/bin/env bash
# files/ensure-client-scope-mappings.sh against a stand-in kcadm: idempotent in-place realm-role scope mappings
# for clients with fullScopeAllowed: false (such as hub-mcp).
#   1. Empty existing mappings -> adds all three roles and prints "scope mappings ok: 3 added, 0 present",
#      sending valid JSON [{"id":"...","name":"..."}] payloads to clients/<id>/scope-mappings/realm.
#   2. Partial existing mappings -> adds only missing roles ("1 added, 2 present").
#   3. All mappings already present -> adds nothing ("0 added, 3 present").
#   4. Missing client -> exits 1 with fixed reason line.
#   5. Invalid role name -> exits 1 before invoking kcadm create.
#   6. Wrong admin password -> tries env admin then recovery admin once each, exits 1 without printing error text.
# Usage: .github/hosts-check/tests/test_ensure_client_scope_mappings.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
script=$root/hosts/ansible/roles/k8s_identity/files/ensure-client-scope-mappings.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

cat > "$t/kcadm.sh" <<'SH'
#!/usr/bin/env bash
case "$1" in
  config)
    echo config >> "${FAKE_CALLS:-/dev/null}"
    if [[ ${FAKE_FAIL:-} == signin ]]; then echo "Invalid user credentials [invalid_grant] SECRET" >&2; exit 1; fi
    exit 0 ;;
  get)
    if [[ $2 == clients ]]; then
      printf '%b' "${FAKE_CLIENT_ID:-}"
      exit 0
    elif [[ $2 == clients/*/scope-mappings/realm ]]; then
      printf '%b' "${FAKE_HAVE:-}"
      exit 0
    elif [[ $2 == roles/* ]]; then
      role=${2#roles/}
      printf 'rid-%s\n' "$role"
      exit 0
    fi
    exit 1 ;;
  create)
    f=""
    args=("$@")
    for ((i=0; i<${#args[@]}; i++)); do
      if [[ ${args[$i]} == -f ]]; then f=${args[$((i+1))]}; fi
    done
    printf '%s %s\n' "$2" "$(cat "$f")" >> "${FAKE_CREATED:-/dev/null}"
    exit 0 ;;
esac
SH
chmod +x "$t/kcadm.sh"

run() {
  out=$(env KCADM="$t/kcadm.sh" KEYCLOAK_ADMIN=a KEYCLOAK_ADMIN_PASSWORD=b "$@" \
    bash -c "$(cat "$script")" ensure-client-scope-mappings lab hub-mcp "${ROLES:-admin,viewer,offline_access}" 2>&1)
  rc=$?
}

: > "$t/created"
run FAKE_CLIENT_ID='cid-1\n' FAKE_HAVE='' FAKE_CREATED="$t/created"
if [[ $rc -eq 0 && $out == "scope mappings ok: 3 added, 0 present" ]] &&
   grep -Fqx 'clients/cid-1/scope-mappings/realm [{"id":"rid-admin","name":"admin"}]' "$t/created" &&
   grep -Fqx 'clients/cid-1/scope-mappings/realm [{"id":"rid-viewer","name":"viewer"}]' "$t/created" &&
   grep -Fqx 'clients/cid-1/scope-mappings/realm [{"id":"rid-offline_access","name":"offline_access"}]' "$t/created"; then
  ok "1. empty mappings: adds all 3 realm roles with exact JSON payloads"
else bad "1. rc=$rc out=[$out] created=[$(cat "$t/created")]"; fi

: > "$t/created"
run FAKE_CLIENT_ID='cid-1\n' FAKE_HAVE='admin\noffline_access\n' FAKE_CREATED="$t/created"
if [[ $rc -eq 0 && $out == "scope mappings ok: 1 added, 2 present" ]] &&
   [[ $(wc -l < "$t/created" | tr -d ' ') -eq 1 ]] &&
   grep -Fqx 'clients/cid-1/scope-mappings/realm [{"id":"rid-viewer","name":"viewer"}]' "$t/created"; then
  ok "2. partial mappings: adds only the missing role"
else bad "2. rc=$rc out=[$out] created=[$(cat "$t/created")]"; fi

: > "$t/created"
run FAKE_CLIENT_ID='cid-1\n' FAKE_HAVE='admin\nviewer\noffline_access\n' FAKE_CREATED="$t/created"
if [[ $rc -eq 0 && $out == "scope mappings ok: 0 added, 3 present" && ! -s "$t/created" ]]; then
  ok "3. all mappings present: idempotent no-op"
else bad "3. rc=$rc out=[$out]"; fi

run FAKE_CLIENT_ID=''
if [[ $rc -eq 1 && $out == "ensure-client-scope-mappings: client lookup failed: client hub-mcp is not in realm lab" ]]; then
  ok "4. missing client: clean failure"
else bad "4. rc=$rc out=[$out]"; fi

: > "$t/created"
ROLES='admin,bad"role' run FAKE_CLIENT_ID='cid-1\n' FAKE_HAVE='' FAKE_CREATED="$t/created"
if [[ $rc -eq 1 && $out == "ensure-client-scope-mappings: invalid role name" && ! -s "$t/created" ]]; then
  ok "5. invalid role name refused before kcadm create"
else bad "5. rc=$rc out=[$out]"; fi

: > "$t/calls"
run FAKE_FAIL=signin FAKE_CALLS="$t/calls"
n6=$(wc -l < "$t/calls" | tr -d ' ')
if [[ $rc -eq 1 && $out == "ensure-client-scope-mappings: admin sign-in failed"* && $out != *SECRET* && $n6 -eq 2 ]]; then
  ok "6. admin sign-in refusal tries primary and recovery once each and leaks no error text"
else bad "6. rc=$rc calls=$n6 out=[$out]"; fi

exit "$fail"
