#!/usr/bin/env bash
# hosts/ansible/roles/agent_box/files/desktop.sh: Proxmox HTTP 401/403/5xx handling in px_api & vm_power.
#   1. HTTP 401 exits non-zero and prints a clean actionable token-refresh error naming agent@pve!dev, with zero
#      Python JSONDecodeError or Traceback, and never prints the API token value.
#   2. HTTP 403 exits non-zero with a clean permission error and zero Python Traceback.
#   3. HTTP 500 exits non-zero with a clean HTTP 500 error and zero Python Traceback.
#   4. HTTP 200 parses running status and memory cleanly.
# The functions are extracted directly from shipped desktop.sh so the test runs the live code.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
wrapper=$root/hosts/ansible/roles/agent_box/files/desktop.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

awk '/^px_api\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' "$wrapper" > "$t/fn.sh"
awk '/^vm_power\(\) \{/ {on=1} on {print} on && /^\}$/ {exit}' "$wrapper" >> "$t/fn.sh"
[[ -s $t/fn.sh ]] || { echo "FAIL could not extract px_api and vm_power from desktop.sh"; exit 1; }

mkdir -p "$t/bin" "$t/keys"
dummy_tok="agent@pve!dev=dummy-secret-token-never-print"
cat > "$t/keys/proxmox-dev.env" <<EOF
PROXMOX_VE_ENDPOINT=https://127.0.0.1:8006
PROXMOX_VE_API_TOKEN=$dummy_tok
EOF

cat > "$t/bin/curl" <<'EOS'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n%s' "${MOCK_BODY:-}" "${MOCK_CODE:-200}"
exit "${MOCK_RC:-0}"
EOS
chmod +x "$t/bin/curl"

run_status() { # <http_code> <body> [curl_rc]
  local code=$1 body=$2 crc=${3:-0} rc=0
  PATH="$t/bin:$PATH" MOCK_CODE=$code MOCK_BODY=$body MOCK_RC=$crc \
    KEYS_DIR="$t/keys" FN_FILE="$t/fn.sh" \
    bash -c '
      set -euo pipefail
      keys=$KEYS_DIR
      setting() { case $1 in proxmox_node_name) echo pve ;; vm_id) echo 400 ;; esac; }
      # shellcheck source=/dev/null
      . "$FN_FILE"
      vm_power status
    ' > "$t/out" 2>&1 || rc=$?
  printf '%s' "$rc" > "$t/rc"
}

# 1. HTTP 401
run_status 401 ""
rc=$(cat "$t/rc"); out=$(cat "$t/out")
if [[ $rc -ne 0 ]] \
   && [[ $out == *"HTTP 401: Proxmox rejected agent@pve!dev token"* ]] \
   && [[ $out != *"JSONDecodeError"* && $out != *"Traceback"* && $out != *"$dummy_tok"* ]]; then
  ok "1. HTTP 401 prints clean actionable agent@pve!dev token error with zero JSONDecodeError/Traceback or token leak"
else
  bad "1. HTTP 401 rc=$rc out=$out"
fi

# 2. HTTP 403
run_status 403 '{"data":null}'
rc=$(cat "$t/rc"); out=$(cat "$t/out")
if [[ $rc -ne 0 ]] \
   && [[ $out == *"HTTP 403: Proxmox denied agent@pve!dev permission"* ]] \
   && [[ $out != *"JSONDecodeError"* && $out != *"Traceback"* && $out != *"$dummy_tok"* ]]; then
  ok "2. HTTP 403 prints clean permission error with zero Traceback or token leak"
else
  bad "2. HTTP 403 rc=$rc out=$out"
fi

# 3. HTTP 500
run_status 500 "Internal Server Error"
rc=$(cat "$t/rc"); out=$(cat "$t/out")
if [[ $rc -ne 0 ]] \
   && [[ $out == *"HTTP 500 from Proxmox API"* ]] \
   && [[ $out != *"JSONDecodeError"* && $out != *"Traceback"* ]]; then
  ok "3. HTTP 500 prints clean HTTP status error with zero Traceback"
else
  bad "3. HTTP 500 rc=$rc out=$out"
fi

# 4. HTTP 200
run_status 200 '{"data":{"status":"running","maxmem":8589934592}}'
rc=$(cat "$t/rc"); out=$(cat "$t/out")
if [[ $rc -eq 0 && $out == "desktop: VM 400 is running (memory 8192 MiB)" ]]; then
  ok "4. HTTP 200 parses running status and memory cleanly"
else
  bad "4. HTTP 200 rc=$rc out=$out"
fi

exit "$fail"
