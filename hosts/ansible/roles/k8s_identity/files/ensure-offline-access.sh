#!/usr/bin/env bash
# Make sure a client can hand out offline refresh tokens (scope offline_access) in a live realm, without touching anything else.
# Run inside the Keycloak container: bash -c <this file> ensure-offline-access <realm> <clientId> <groups, comma separated>
# Keycloak refuses scope offline_access ("Offline tokens not allowed for the user or client") unless the client has the
# offline_access client scope and the user holds realm role offline_access. The realm import gives the groups that role
# (realm.yaml.j2), but it never runs on a live realm, so this does the same in place: the named groups get the role and the
# client gets the scope as an optional one; a group that holds it or a client that has it is left alone. Same sign-in and
# error style as ensure-client-roles.sh; prints "offline ok: <n> group(s) given the role, client scope <added|present>".
set -euo pipefail
realm=$1
client_id=$2
groups=$3
kcadm=${KCADM:-/opt/keycloak/bin/kcadm.sh}
config=$(mktemp)
err=$(mktemp)
trap 'rm -f "$config" "$err"' EXIT
fail() { echo "ensure-offline-access: $1 failed (kcadm exit $2, $(wc -c < "$err" | tr -d ' ') bytes of error text)"; exit 1; }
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
"$kcadm" get roles/offline_access -r "$realm" --config "$config" >/dev/null 2>"$err" || fail "role offline_access lookup" $?
given=0
IFS=, read -r -a group_list <<< "$groups"
for group in "${group_list[@]}"; do
  [ -n "$group" ] || continue
  have=$("$kcadm" get-roles -r "$realm" --gname "$group" --config "$config" 2>"$err") || fail "roles of group $group" $?
  case $have in *'"offline_access"'*) continue ;; esac
  "$kcadm" add-roles -r "$realm" --gname "$group" --rolename offline_access --config "$config" >/dev/null 2>"$err" \
    || fail "give group $group offline_access" $?
  given=$((given + 1))
done
found=$("$kcadm" get clients -r "$realm" -q "clientId=$client_id" --fields id --format csv --noquotes --config "$config" 2>"$err") \
  || fail "client lookup" $?
id=${found%%$'\n'*}
[ -n "$id" ] || { echo "ensure-offline-access: client lookup failed: client $client_id is not in realm $realm"; exit 1; }
scopes=$("$kcadm" get "clients/$id/default-client-scopes" -r "$realm" --config "$config" 2>"$err") || fail "client scopes" $?
scopes+=$("$kcadm" get "clients/$id/optional-client-scopes" -r "$realm" --config "$config" 2>"$err") || fail "client scopes" $?
scope=present
case $scopes in
  *'"offline_access"'*) ;;
  *)
    all=$("$kcadm" get client-scopes -r "$realm" --fields id,name --format csv --noquotes --config "$config" 2>"$err") \
      || fail "client scope lookup" $?
    sid=$(printf '%s\n' "$all" | sed -n 's/^\([^,]*\),offline_access$/\1/p')
    [ -n "$sid" ] || { echo "ensure-offline-access: client scope lookup failed: offline_access is not in realm $realm"; exit 1; }
    "$kcadm" update "clients/$id/optional-client-scopes/$sid" -r "$realm" --config "$config" >/dev/null 2>"$err" \
      || fail "add client scope offline_access" $?
    scope=added
    ;;
esac
echo "offline ok: $given group(s) given the role, client scope $scope"
