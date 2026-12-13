#!/usr/bin/env bash
# Update one existing user's email and mark it verified in a live realm, without touching passwords, TOTP, groups or
# sessions. Run inside the Keycloak container: bash -c <this file> ensure-user-email <realm> <username> <<< "<email>"
# Email is read from stdin so private addresses never appear in process arguments.
# Prints "updated", "unchanged", or "absent" (when the username does not exist in the realm). Never prints raw kcadm
# error text or credentials.
set -euo pipefail
if [[ $# -ne 2 ]]; then
  echo "ensure-user-email: invalid arguments" >&2
  exit 2
fi
realm=$1
username=$2
IFS= read -r email || email=""
email=${email%$'\r'}
if [[ -z $realm || -z $username || -z $email ]] || [[ $email != *@* || $email == *[[:space:]]* ]]; then
  echo "ensure-user-email: invalid arguments" >&2
  exit 2
fi
kcadm=${KCADM:-/opt/keycloak/bin/kcadm.sh}
config=$(mktemp)
err=$(mktemp)
trap 'rm -f "$config" "$err"' EXIT
fail() { echo "ensure-user-email: $1 failed (kcadm exit $2, $(wc -c < "$err" | tr -d ' ') bytes of error text)"; exit 1; }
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
"$kcadm" get "realms/$realm" --config "$config" >/dev/null 2>"$err" || fail "realm lookup" $?
found=$("$kcadm" get users -r "$realm" -q "username=$username" -q exact=true --fields id --format csv --noquotes --config "$config" 2>"$err") \
  || fail "user lookup" $?
id=${found%%$'\n'*}
if [ -z "$id" ]; then
  echo absent
  exit 0
fi
cur=$("$kcadm" get "users/$id" -r "$realm" --fields email,emailVerified --format csv --noquotes --config "$config" 2>"$err") \
  || fail "user read" $?
cur=${cur%%$'\n'*}
cur=${cur%$'\r'}
if [ "$cur" = "$email,true" ]; then
  echo unchanged
  exit 0
fi
"$kcadm" update "users/$id" -r "$realm" -s "email=$email" -s "emailVerified=true" --config "$config" >/dev/null 2>"$err" \
  || fail "update email" $?
echo updated
