#!/usr/bin/env bash
# Make sure a client's realm-role scope mappings exist in a live realm (for clients with fullScopeAllowed: false),
# without touching anything else in the realm.
# Run inside the Keycloak container: bash -c <this file> ensure-client-scope-mappings <realm> <clientId> <roles, comma separated>
# The realm import applies spec.realm.scopeMappings only for a new realm; on a live realm this does the same in place:
# roles already mapped to the client's realm scope are left alone, and missing ones are added via POST to
# clients/<id>/scope-mappings/realm. Same sign-in and error style as ensure-client-roles.sh;
# prints "scope mappings ok: <n> added, <m> present".
set -euo pipefail
realm=$1
client_id=$2
roles=${3:-}
IFS=, read -r -a role_list <<< "$roles"
for role in "${role_list[@]}"; do
  [ -n "$role" ] || continue
  if [[ ! $role =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "ensure-client-scope-mappings: invalid role name"
    exit 1
  fi
done
kcadm=${KCADM:-/opt/keycloak/bin/kcadm.sh}
config=$(mktemp)
err=$(mktemp)
payload=$(mktemp)
trap 'rm -f "$config" "$err" "$payload"' EXIT
fail() { echo "ensure-client-scope-mappings: $1 failed (kcadm exit $2, $(wc -c < "$err" | tr -d ' ') bytes of error text)"; exit 1; }
user=${KC_BOOTSTRAP_ADMIN_USERNAME:-${KEYCLOAK_ADMIN:-}}
recovery=${KC_RECOVERY_ADMIN_USERNAME:-c1-admin}
for try in $(seq 1 60); do
  "$kcadm" config credentials --config "$config" --server http://localhost:8080 --realm master \
    --user "$user" \
    --password "${KC_BOOTSTRAP_ADMIN_PASSWORD:-${KEYCLOAK_ADMIN_PASSWORD:-}}" >/dev/null 2>"$err" && break
  if grep -q -e "nvalid user credentials" -e "invalid_grant" "$err"; then
    [ "$user" != "$recovery" ] && { user=$recovery; continue; }
    fail "admin sign-in" 1
  fi
  [ "$try" = 60 ] && fail "admin sign-in" 1
  sleep 5
done
found=$("$kcadm" get clients -r "$realm" -q "clientId=$client_id" --fields id --format csv --noquotes --config "$config" 2>"$err") \
  || fail "client lookup" $?
id=${found%%$'\n'*}
id=${id%$'\r'}
[ -n "$id" ] || { echo "ensure-client-scope-mappings: client lookup failed: client $client_id is not in realm $realm"; exit 1; }
have=$("$kcadm" get "clients/$id/scope-mappings/realm" -r "$realm" --fields name --format csv --noquotes --config "$config" 2>"$err") \
  || fail "scope mappings lookup" $?
have=${have//$'\r'/}
added=0 present=0
for role in "${role_list[@]}"; do
  [ -n "$role" ] || continue
  if printf '%s\n' "$have" | grep -Fxq "$role"; then
    present=$((present + 1))
    continue
  fi
  rid=$("$kcadm" get "roles/$role" -r "$realm" --fields id --format csv --noquotes --config "$config" 2>"$err") \
    || fail "role $role lookup" $?
  rid=${rid%%$'\n'*}
  rid=${rid%$'\r'}
  [ -n "$rid" ] || { echo "ensure-client-scope-mappings: role $role lookup failed: empty id"; exit 1; }
  printf '[{"id":"%s","name":"%s"}]\n' "$rid" "$role" > "$payload"
  "$kcadm" create "clients/$id/scope-mappings/realm" -r "$realm" -f "$payload" --config "$config" >/dev/null 2>"$err" \
    || fail "add realm role $role to scope mappings" $?
  added=$((added + 1))
done
echo "scope mappings ok: $added added, $present present"
