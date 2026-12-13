#!/usr/bin/env bash
# ensure-user-email.sh (role k8s_identity):
# 1. Updates email + emailVerified=true when existing user has a different email or unverified email -> "updated".
# 2. Returns "unchanged" and skips kcadm update when email and emailVerified=true already match.
# 3. Returns "absent" (exit 0) when username is not in the realm.
# 4. Rejects missing/malformed arguments (exit 2) without calling kcadm.
# 5. Falls back to c1-admin when bootstrap admin is refused (invalid_grant), and never leaks password or raw kcadm errors.
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
script=$root/hosts/ansible/roles/k8s_identity/files/ensure-user-email.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

cat > "$t/kcadm.sh" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_LOG"
case "$1" in
  config)
    u=""
    while [[ $# -gt 0 ]]; do [[ $1 == --user ]] && u=$2; shift; done
    echo "$u" >> "$FAKE_USERS"
    if [[ $u == temp-admin ]]; then echo "Invalid user credentials [invalid_grant]" >&2; exit 1; fi
    exit 0 ;;
  get)
    case "$2" in
      realms/*) exit 0 ;;
      users)
        if [[ "$*" == *"username=missing"* ]]; then exit 0; fi
        printf 'uid-123\n'; exit 0 ;;
      users/uid-123)
        printf '%s\n' "${FAKE_CUR:-alice@lab.invalid,true}"; exit 0 ;;
    esac ;;
  update)
    if [[ ${FAKE_UPDATE_FAIL:-0} == 1 ]]; then echo "secret-raw-err hunter2" >&2; exit 1; fi
    exit 0 ;;
esac
exit 1
SH
chmod +x "$t/kcadm.sh"

run_case() {
  local email=$1; shift
  : > "$t/log"; : > "$t/users"
  out=$(printf '%s\n' "$email" | env KCADM="$t/kcadm.sh" FAKE_LOG="$t/log" FAKE_USERS="$t/users" \
    KC_BOOTSTRAP_ADMIN_USERNAME="${TEST_ADMIN:-admin}" KC_BOOTSTRAP_ADMIN_PASSWORD=hunter2 \
    FAKE_CUR="${TEST_CUR:-alice@lab.invalid,true}" FAKE_UPDATE_FAIL="${TEST_FAIL:-0}" \
    bash -c "$(cat "$script")" ensure-user-email "$@" 2>&1)
  rc=$?
}

# 1. Updated when email differs
TEST_CUR="alice@lab.invalid,true" run_case "alice@example.com" lab alice
if [[ $rc -eq 0 && $out == "updated" ]] && grep -q -- 'update users/uid-123 -r lab -s email=alice@example.com -s emailVerified=true' "$t/log"; then
  ok "1. updates email and emailVerified=true when current email differs"
else bad "1. rc=$rc out=[$out] log=[$(cat "$t/log")]"; fi

# 2. Unchanged when already matching
TEST_CUR="alice@example.com,true" run_case "alice@example.com" lab alice
if [[ $rc -eq 0 && $out == "unchanged" ]] && ! grep -q '^update ' "$t/log"; then
  ok "2. skips update and prints unchanged when email and emailVerified already match"
else bad "2. rc=$rc out=[$out] log=[$(cat "$t/log")]"; fi

# 3. Absent user
run_case "alice@example.com" lab missing
if [[ $rc -eq 0 && $out == "absent" ]] && ! grep -q '^update ' "$t/log"; then
  ok "3. prints absent and exits 0 when username is not in realm"
else bad "3. rc=$rc out=[$out]"; fi

# 4. Invalid args and missing args
run_case "not-an-email" lab alice; rc4a=$rc
run_case "alice@example.com" lab; rc4b=$rc
if [[ $rc4a -eq 2 && $rc4b -eq 2 && ! -s "$t/log" ]]; then
  ok "4. rejects invalid email and missing args with exit 2 before calling kcadm"
else bad "4. rc4a=$rc4a rc4b=$rc4b out=[$out]"; fi

# 5. Recovery admin fallback + no password/raw-error leak
TEST_ADMIN=temp-admin TEST_CUR="alice@lab.invalid,false" run_case "alice@example.com" lab alice
u=$(tr '\n' ' ' < "$t/users")
if [[ $rc -eq 0 && $out == "updated" && $u == "temp-admin c1-admin " && $out != *hunter2* ]]; then
  ok "5. falls back to c1-admin and updates unverified email"
else bad "5. rc=$rc out=[$out] users=[$u]"; fi

TEST_FAIL=1 TEST_CUR="alice@lab.invalid,true" run_case "alice@example.com" lab alice
if [[ $rc -eq 1 && $out == "ensure-user-email: update email failed"* && $out != *hunter2* && $out != *secret-raw-err* ]]; then
  ok "6. hides raw kcadm error text on failure"
else bad "6. rc=$rc out=[$out]"; fi

exit "$fail"
