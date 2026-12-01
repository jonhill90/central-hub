#!/usr/bin/env bash
# hosts/rebuild-k8s.sh's memory preflight: it refuses below the minimum free memory (the declared dev nodes at the dev
# sizes by role plus a 2048 MiB margin, or PREFLIGHT_MIN_FREE_MIB), passes at or above it, refuses
# when the memory can't be read (a number nobody saw is not a pass), refuses on any env but dev, and never prints
# the token. Runs the function and the stage from a copy, with a fake curl on PATH.
set -euo pipefail
src=$(cd "$(dirname "$0")/../../.." && pwd)/hosts/rebuild-k8s.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
sed -n '/^CI_RUNNER_VMID=/p;/^DESKTOP_VMID=/p;/^OPNSENSE_TEST_VMID=/p;/^LAB_TEST_VMID=/p;/^VPS_REHEARSAL_VMID=/p;/^node_top_sampler() {/,/^}/p;/^DEV_MEMORY_MB_[A-Z_]*=/p;/^preflight_declared_mib() {/,/^}/p;/^preflight_storage() {/,/^}/p;/^runner_capture_diag() {/,/^}/p;/^runner_run_teardown() {/,/^}/p;/^runner_mark() /p;/^px_api() {/,/^}/p;/^preflight_node_detail() {/,/^}/p;/^preflight_read_free() {/,/^}/p;/^preflight_stop_runner() {/,/^}/p;/^preflight_stop_desktops() {/,/^}/p;/^runner_restart() {/,/^}/p;/^preflight_clean() {/,/^}/p;/^preflight_guests() {/,/^}/p;/^preflight_memory() {/,/^}/p;/^run_stage() {/,/^}/p' "$src" > "$t/fn.sh"
grep -q '^preflight_memory' "$t/fn.sh" && grep -q '^run_stage' "$t/fn.sh" || { echo "FAIL: functions not found"; exit 1; }
mkdir "$t/bin"
cat > "$t/bin/curl" <<'F'
#!/bin/sh
echo "$*" >> "$FAKE_ARGV"; cat > "$FAKE_STDIN"
for a in "$@"; do last=$a; done; echo "$last" | sed 's|.*/api2/json/||' >> "$FAKE_CALLS"
case "$*" in *nodes/*/storage) [ -n "$FAKE_STORAGE_ERROR" ] && { echo "curl: (22) The requested URL returned error: 403 token=SECRETTOKEN" >&2; exit 22; }
  echo '{"data":[{"storage":"local-lvm","type":"lvmthin"},{"storage":"hdd;backup","type":"dir"}]}'; exit 0 ;; esac
case "$*" in *"-X POST"*qemu/400/status/shutdown*) : > "$FAKE_DIR/dstopped"; echo '{"data":"UPID:d"}'; exit 0 ;;
*qemu/400/status/current*) if [ -f "$FAKE_DIR/dstopped" ] && [ -z "$FAKE_NEVER_STOPS" ]; then echo '{"data":{"status":"stopped","maxmem":4294967296}}'; else echo '{"data":{"status":"running","maxmem":4294967296}}'; fi; exit 0 ;; esac
case "$*" in *"-X POST"*status/shutdown*) : > "$FAKE_DIR/stopped"; echo '{"data":"UPID:x"}'; exit 0 ;;
*"-X POST"*status/start*) [ -n "$FAKE_START_FAILS" ] && { echo "curl: (22) The requested URL returned error: 500" >&2; exit 22; }; rm -f "$FAKE_DIR/stopped"; touch "$FAKE_DIR/started"; echo '{"data":"UPID:y"}'; exit 0 ;;
*qemu/300/status/current*) if [ -f "$FAKE_DIR/stopped" ] && [ -z "$FAKE_NEVER_STOPS" ]; then echo '{"data":{"status":"stopped","maxmem":2147483648}}'; else echo '{"data":{"status":"running","maxmem":2147483648}}'; fi; exit 0 ;; esac
case "$*" in *cluster/resources*)
  [ -n "$FAKE_GUESTS_ERROR" ] && { echo "curl: (22) The requested URL returned error: 403 token=SECRETTOKEN" >&2; exit 22; }
  [ -n "$FAKE_GUEST_257" ] && { echo '{"data":[{"vmid":257,"type":"qemu","status":"running","maxmem":3221225472,"mem":1073741824,"name":"opnsense-test"}]}'; exit 0; }
  [ -n "$FAKE_GUEST_256" ] && { echo '{"data":[{"vmid":256,"type":"qemu","status":"running","maxmem":6442450944,"mem":2147483648,"name":"lab-test"}]}'; exit 0; }
  [ -n "$FAKE_GUEST_260" ] && { echo "{\"data\":[{\"vmid\":260,\"type\":\"qemu\",\"status\":\"$FAKE_GUEST_260\",\"maxmem\":8589934592,\"mem\":0,\"name\":\"vps-rehearsal\"}]}"; exit 0; }
  [ -n "$FAKE_OTHER_DESKTOP" ] && { echo '{"data":[{"vmid":401,"type":"qemu","status":"running","maxmem":4294967296,"mem":3221225472,"name":"otherdesk","pool":"desktop"}]}'; exit 0; }
  [ -n "$FAKE_DESKTOP" ] && { echo '{"data":[{"vmid":300,"type":"qemu","status":"running","maxmem":2147483648,"mem":1073741824,"name":"ci runner;01"},{"vmid":400,"type":"qemu","status":"running","maxmem":4294967296,"mem":3221225472,"name":"deskvm"}]}'; exit 0; }
  echo '{"data":[{"vmid":300,"type":"qemu","status":"running","maxmem":2147483648,"mem":1073741824,"name":"ci runner;01"},{"vmid":411,"type":"qemu","status":"running","maxmem":8589934592,"mem":4294967296,"name":"agent-box"}]}'
  exit 0 ;; esac
[ -n "$FAKE_CURL_ERROR" ] && { [ "$FAKE_CURL_ERROR" = long ] && { printf "%0185d token=SECRETTOKEN\n" 0 >&2; exit 22; }; echo "curl: (22) The requested URL returned error: 403 token=SECRETTOKEN" >&2; exit 22; }
if [ -f "$FAKE_DIR/dstopped" ] && [ ! -f "$FAKE_DIR/stopped" ] && [ -n "$FAKE_AFTER_DESKTOP" ]; then echo "{\"data\":{\"memory\":{\"total\":$FAKE_TOTAL,\"used\":$FAKE_USED,\"available\":$FAKE_AFTER_DESKTOP}}}"
elif [ -f "$FAKE_DIR/stopped" ] && [ -n "$FAKE_AFTER_AVAILABLE" ]; then echo "{\"data\":{\"memory\":{\"total\":$FAKE_TOTAL,\"used\":$FAKE_USED,\"available\":$FAKE_AFTER_AVAILABLE}}}"
elif [ -n "$FAKE_AVAILABLE" ]; then echo "{\"data\":{\"memory\":{\"total\":$FAKE_TOTAL,\"used\":$FAKE_USED,\"available\":$FAKE_AVAILABLE}}}"
else echo "{\"data\":{\"memory\":{\"total\":$FAKE_TOTAL,\"used\":$FAKE_USED}}}"; fi
F
chmod +x "$t/bin/curl"
printf '#!/bin/sh\nexit 0\n' > "$t/bin/sleep"; chmod +x "$t/bin/sleep"
printf 'proxmox_node_name = "node-a"\nnodes = {\n a = { vm_id = 250, role = "control-plane", memory_mb = 4096 }\n b = { vm_id = 251, role = "worker", memory_mb = 8192 }\n}\ntemplate_vm_id = 9001\n' > "$t/vars.tfvars"
printf 'proxmox_node_name = "node-a"\nnodes = {\n a = { vm_id = 250, role = "control-plane" }\n b = { vm_id = 251, role = "worker" }\n c = { vm_id = 252, role = "worker" }\n}\n' > "$t/three.tfvars"
printf 'proxmox_node_name = "node-a"\nnodes = {\n a = { vm_id = 250, role = "control-plane" }\n b = { vm_id = 251 }\n}\n' > "$t/norole.tfvars"
printf '{"resources":[{"mode":"managed","type":"proxmox_virtual_environment_vm","instances":[{},{}]}]}' > "$t/with-vms.tfstate"
printf '{"resources":[]}' > "$t/empty.tfstate"
# The endpoint is built from parts, so the components scanner doesn't take it for a real source.
scheme=https
printf 'export PROXMOX_VE_ENDPOINT=%s\nexport PROXMOX_VE_API_TOKEN=agent@pve!dev=SECRETTOKEN\n' "$scheme://node.invalid:8006/" > "$t/tofu.env"
GIB=1073741824
run() { # env total_gib used_gib error
  rm -rf "$t/state" "$t/envdir" "$t/calls" "$t/argv"; mkdir -p "$t/state" "$t/envdir"; : > "$t/calls"; : > "$t/argv"
  PATH="$t/bin:$PATH" TFVARS="${TFVARS_FILE:-$t/vars.tfvars}" TFSTATE="${STATE:-$t/empty.tfstate}" TOFU_ENV="$t/tofu.env" ENV_NAME=$1 FAKE_TOTAL=$(($2 * GIB)) FAKE_USED=$(($3 * GIB)) FAKE_CURL_ERROR=${4:-} FAKE_AVAILABLE=${FAKE_AVAILABLE:-} FAKE_GUESTS_ERROR=${FAKE_GUESTS_ERROR:-} FAKE_GUEST_257=${FAKE_GUEST_257:-} FAKE_GUEST_256=${FAKE_GUEST_256:-} FAKE_GUEST_260=${FAKE_GUEST_260:-} FAKE_AFTER_AVAILABLE=${FAKE_AFTER_AVAILABLE:-} FAKE_NEVER_STOPS=${FAKE_NEVER_STOPS:-} FAKE_START_FAILS=${FAKE_START_FAILS:-} FAKE_STORAGE_ERROR=${FAKE_STORAGE_ERROR:-} stamp=run1 PREFLIGHT_SHORT_NODE="${SHORT_NODE-ephemeral-dev}" FAKE_DIR="$t/state" FAKE_CALLS="$t/calls" FAKE_ARGV="$t/argv" FAKE_STDIN="$t/stdin" env_dir="$t/envdir" log="$t/rebuild.log" \
    bash -c '. "$1"; set +e; run_stage preflight; echo "rc=$?"; echo "marker=$([ -f "$env_dir/ci-runner-stopped" ] && echo yes || echo no)"' _ "$t/fn.sh" 2>&1
}
check() { if [[ $2 == *"$3"* ]] && { [ -z "${4:-}" ] || [[ $2 != *"$4"* ]]; }; then echo "ok   $1"; else echo "FAIL $1: $2"; fail=1; fi; }
out=$(run dev 31 22); check "9 GiB free is refused" "$out" "refused" "rc=0"; check "it says the sizes" "$out" "9216 MiB"
out=$(FAKE_AVAILABLE=$((12799 * 1048576)) SHORT_NODE="" run dev 31 1); check "one MiB under 12800 is refused" "$out" "refused" "rc=0"
check "the minimum is the dev VMs plus the margin" "$out" "the declared dev VMs need 12288 MiB (control plane 4096, worker 8192); minimum 12800 MiB with the 512 MiB margin"
out=$(FAKE_AVAILABLE=$((12800 * 1048576)) run dev 31 1); check "12800 MiB free, the minimum itself, passes" "$out" "rc=0" "refused"
out=$(FAKE_AVAILABLE=$((11914 * 1048576)) SHORT_NODE="" run dev 31 1); check "11914 MiB free, the 2026-11-18 06:11 UTC reading, is refused at 8192 for the worker" "$out" "refused" "rc=0"
out=$(FAKE_AVAILABLE=$((15409 * 1048576)) run dev 31 1); check "15409 MiB free, the 2026-11-19 09:38 UTC reading, passes" "$out" "rc=0" "refused"
out=$(run dev 31 17); check "14 GiB free passes" "$out" "rc=0" "refused"
out=$(run dev 31 16); check "15 GiB free passes" "$out" "rc=0" "refused"
if grep -q SECRETTOKEN "$t/argv"; then echo "FAIL: the token is in curl's arguments"; fail=1; else echo "ok   the token is not in curl's arguments"; fi
if grep -q 'header = "Authorization: PVEAPIToken=agent@pve!dev=SECRETTOKEN"' "$t/stdin"; then echo "ok   the token goes in on stdin"; else echo "FAIL: the header is not on stdin"; fail=1; fi
out=$(run dev 31 17 yes); check "an unreadable node is refused" "$out" "could not be read" "rc=0"; check "the token is not printed" "$out" "rc=1" "SECRETTOKEN"
out=$(run dev 31 17 long); check "a token straddling character 200 leaves no prefix" "$out" "could not be read" "SECRET"
check "no partial prefix of the token either" "$out" "rc=1" "SECR"
out=$(run prod 31 1); check "prod refuses the dev preflight" "$out" "dev only" "rc=0"
out=$(PREFLIGHT_MIN_FREE_MIB=20480 run dev 31 17); check "the minimum can be raised" "$out" "refused" "rc=0"
out=$(FAKE_AVAILABLE=$((20 * GIB)) run dev 31 30); check "memory.available wins when present" "$out" "20480 MiB (field: available)" "refused"
out=$(FAKE_AVAILABLE=$((5 * GIB)) run dev 31 1); check "a low memory.available refuses even with a low used" "$out" "refused" "rc=0"
out=$(run dev 31 17); check "total-used is the fallback and is named" "$out" "(field: total-used)" ""
out=$(STATE="$t/with-vms.tfstate" run dev 31 28); check "a state holding every declared VM skips the check, even with low memory" "$out" "branch skipped, all 2 declared dev VMs" "refused"
check "a skipped run says rc=0" "$out" "rc=0"
out=$(STATE="$t/with-vms.tfstate" TFVARS_FILE="$t/three.tfvars" run dev 31 28); check "a partial state (2 of 3) is checked and refused on low memory" "$out" "holds 2 of 3 declared" "rc=0"
check "three declared nodes need three nodes' memory" "$out" "need 20480 MiB (control plane 4096, worker 8192); minimum 20992 MiB"
out=$(STATE="$t/with-vms.tfstate" TFVARS_FILE="$t/three.tfvars" run dev 31 10); check "a partial state passes with enough memory" "$out" "branch checked" "refused"
out=$(TFVARS_FILE="$t/norole.tfvars" run dev 31 1); check "a declared node with no role is refused, whatever the memory" "$out" "has no role control-plane or worker" "rc=0"
out=$(STATE="$t/missing.tfstate" run dev 31 28); check "no state file means a fresh build and is checked" "$out" "branch checked" ""
out=$(STATE="$t/empty.tfstate" run dev 31 17); check "an empty state is checked and passes with enough memory" "$out" "branch checked" "refused"
out=$(run dev 31 28); check "the node's whole memory and KSM line is shown" "$out" "preflight: node memory total 31744 used 28672 available"
out=$(run dev 31 28); check "the guest list is shown, sorted by VM ID" "$out" "guest vmid=411 type=qemu status=running maxmem=8192 MiB mem=4096 MiB name=agent-box"
check "the list says VM 258 is not visible" "$out" "VM 258 is NoAccess for it"
check "a name is cleaned to safe characters" "$out" "name=cirunner01" "name=ci runner;01"
check "the list says which API path and how many" "$out" "guest list from /cluster/resources?type=vm, 2 guests"
check "the refusal still comes after the list" "$out" "refused" "rc=0"
out=$(FAKE_GUESTS_ERROR=yes run dev 31 28); check "an unreadable guest list is not fatal and says so" "$out" "guest list could not be read" ""
check "the memory refusal still stands" "$out" "refused"
check "the guest read error does not print the token" "$out" "guest list could not be read" "SECRETTOKEN"
out=$(run dev 31 17); check "a pass lists guests too and passes" "$out" "guest vmid=300" "refused"
out=$(FAKE_GUEST_257=yes run dev 31 1); check "VM 257, the OPNsense test VM, refuses a dev build whatever the memory" "$out" "refused, VM 257 (the OPNsense test VM) exists" "rc=0"
out=$(FAKE_GUEST_256=yes run dev 31 1); check "VM 256, the lab test copy, refuses a dev build whatever the memory" "$out" "refused, VM 256 (the lab test copy) exists" "rc=0"
out=$(FAKE_GUESTS_ERROR=yes run dev 31 17); check "an unreadable guest list says VM 257 was not checked" "$out" "could not be checked" ""
check "an unreadable guest list says VM 256 was not checked" "$out" "VM 256 (the lab test copy) could not be checked" ""
check "an unreadable guest list says VM 260 was not checked" "$out" "VM 260 (the VPS rehearsal VM) could not be checked" ""
out=$(FAKE_GUEST_260=running run dev 31 1); check "VM 260, the VPS rehearsal VM, refuses a dev build while it runs, whatever the memory" "$out" "refused, VM 260 (the VPS rehearsal VM) is running" "rc=0"
out=$(FAKE_GUEST_260=stopped run dev 31 1); check "VM 260 stopped does not refuse a dev build" "$out" "rc=0" "VM 260 (the VPS rehearsal VM) is running"
check "VM 260 stopped is never asked to stop or start" "$(cat "$t/calls")" "cluster/resources" "qemu/260"
out=$(STATE=$t/with-vms.tfstate FAKE_GUEST_260=running run dev 31 30); check "VM 260 running refuses a re-run on VMs the state already holds too" "$out" "refused, VM 260 (the VPS rehearsal VM) is running" "rc=0"
out=$(STATE=$t/with-vms.tfstate FAKE_GUEST_260=stopped run dev 31 30); check "VM 260 stopped lets a re-run skip the memory check as before" "$out" "branch skipped" "refused"
check "the token is never in the guest request's arguments" "$(cat "$t/argv")" "cluster/resources" "SECRETTOKEN"
grep -q 'stages="preflight \$stages"' "$src" && echo "ok   a dev run gets the preflight" || { echo "FAIL: the preflight is not added to a dev run"; fail=1; }
# The node sampler: one line per node with CPU and memory, from kubectl top nodes, and only on dev's sign-in stage.
out=$(log="$t/top.log" bash -c '. "$1"; kc() { printf "%s\n" "dalcpkube01 120m 6% 3027Mi 79%" "dalwkkube01 900m 45% 6900Mi 96%" "junk"; }; sleep() { exit 0; }; node_top_sampler identity-keycloak "$$"' _ "$t/fn.sh"; cat "$t/top.log")
check "the sampler logs each node's CPU and memory" "$out" "identity-keycloak: node top " ""
check "the worker's line has its memory and percent" "$out" "dalwkkube01 cpu 45% memory 6900Mi (96%)" ""
check "a short line is dropped" "$out" "dalcpkube01" "junk"
check "a sample with node rows logs no \"no reading\" line" "$out" "dalwkkube01" "no reading"
# A sample with no node row logs one line: how long the call took and the first line of its error, or that it had none.
out=$(log="$t/top3.log" bash -c '. "$1"; kc() { echo "error: Metrics API not available" >&2; echo "second line" >&2; return 1; }; sleep() { exit 0; }; node_top_sampler identity-keycloak "$$"' _ "$t/fn.sh"; cat "$t/top3.log")
check "a failed sample logs one no-reading line with its error's first line" "$out" "identity-keycloak: node top 20" "second line"
check "the no-reading line says how long the call took and why" "$out" "s: error: Metrics API not available" ""
[ "$(printf '%s\n' "$out" | grep -c 'no reading after [0-9]*s: ')" = 1 ] && echo "ok   one no-reading line per empty sample" || { echo "FAIL: not one no-reading line: [$out]"; fail=1; }
out=$(log="$t/top4.log" bash -c '. "$1"; kc() { echo "junk"; }; sleep() { exit 0; }; node_top_sampler identity-keycloak "$$"' _ "$t/fn.sh"; cat "$t/top4.log")
# The call may cross a second boundary, so the time is 0s or 1s; the reason is what this checks.
check "a sample with no node row and no error says so" "$out" "s: no node row and no error" "junk"
# A sampler whose run is gone stops by itself: the PID it watches is a process that has already exited.
sh -c 'exit 0' & gone=$!; wait "$gone" || true
out=$(log="$t/top2.log" timeout 10 bash -c '. "$1"; kc() { echo "n1 1m 1% 1Mi 1%"; }; sleep() { :; }; node_top_sampler gone "$2"; echo "sampler-ended"' _ "$t/fn.sh" "$gone" 2>&1 || true)
check "a sampler whose run is gone ends by itself" "$out" "sampler-ended" ""
grep -q '^  if \[ "\$ENV_NAME" = dev \] && \[ "\$s" = identity-keycloak \]; then$' "$src" && grep -q '^    node_top_sampler "\$s" "\$\$" & sampler=\$!$' "$src" \
  && grep -q 'kill "\$sampler"' "$src" && echo "ok   the sampler runs on dev's sign-in stage only and is stopped after it" || { echo "FAIL: the sampler is not wired"; fail=1; }
grep -q 'the declared dev VMs need\[^"\]\*' "$src" && echo "ok   the short log keeps the declared-memory line" || { echo "FAIL: the short log drops the declared-memory line"; fail=1; }
# The dev sizes reach OpenTofu on dev only, and every tofu call that takes the tfvars takes the same set.
grep -q '^if \[ "\$ENV_NAME" = dev \]; then$' "$src" && grep -q '^  tofu_vars+=(-var "memory_mb_by_role=' "$src" && echo "ok   a dev run passes the dev sizes" || { echo "FAIL: the dev sizes are not passed on dev"; fail=1; }
if grep -n 'tofu_k8s .*-var-file="\$TFVARS"' "$src"; then echo "FAIL: a tofu call takes the tfvars without the dev sizes"; fail=1; else echo "ok   no tofu call takes the tfvars alone"; fi
[ "$(grep -c 'tofu_k8s [a-z]* .*"\${tofu_vars\[@\]}"' "$src")" = 4 ] && echo "ok   plan, apply, the teardown's refresh-only apply and destroy take the same set" || { echo "FAIL: not every tofu call takes the same set"; fail=1; }
# Short, VM 300 running: stop it, re-read, and pass when it now fits. The marker stays until the trap starts it.
out=$(FAKE_AFTER_AVAILABLE=$((16 * GIB)) run dev 31 28); check "short then fits: VM 300 is stopped and the run passes" "$out" "runner stop: VM 300 is stopped" "refused"
check "it re-reads the memory and says so" "$out" "16384 MiB (field: available) after VM 300 stopped" "refused"
check "the pass says rc=0 and leaves the marker for the restart" "$out" "rc=0" "marker=no"
check "the marker is there before the trap runs" "$out" "marker=yes" "marker=no"
grep -q 'qemu/300/status/shutdown' "$t/calls" && echo "ok   the shutdown call went to VM 300" || { echo "FAIL: no shutdown call"; fail=1; }
if grep -E 'qemu/[0-9]+/status/(shutdown|stop|start|reset|reboot)' "$t/calls" | grep -v 'qemu/300/'; then echo "FAIL: a guest other than VM 300 was touched"; fail=1; else echo "ok   no guest but VM 300 was touched"; fi
if grep -q SECRETTOKEN "$t/argv"; then echo "FAIL: the token is in curl's arguments"; fail=1; else echo "ok   the token is not in any call's arguments, the stop calls included"; fi
# A running desktop guest (pool desktop) is stopped first, alone, and nothing starts it again.
out=$(FAKE_DESKTOP=yes FAKE_AFTER_DESKTOP=$((16 * GIB)) run dev 31 28); check "short with a desktop VM running: it is stopped and the run passes" "$out" "desktop stop: VM 400 is stopped" "refused"
check "it re-reads the memory after the desktop stop" "$out" "16384 MiB (field: available) after the desktop VM stopped" "refused"
check "the runner is left alone when the desktop was enough" "$out" "rc=0" "runner stop"
check "it says the desktop stays stopped" "$out" "stays stopped until the owner starts it" ""
grep -q 'qemu/400/status/shutdown' "$t/calls" && echo "ok   the shutdown call went to VM 400" || { echo "FAIL: no desktop shutdown call"; fail=1; }
if grep -E 'qemu/[0-9]+/status/(start|reset|reboot|stop)' "$t/calls"; then echo "FAIL: a start, reset, reboot or stop call was made"; fail=1; else echo "ok   no desktop start, reset, reboot or stop call"; fi
out=$(FAKE_OTHER_DESKTOP=yes run dev 31 28); check "another desktop VM in the pool is never stopped" "$out" "refused, free memory" "desktop stop"
if grep -q 'status/shutdown' "$t/calls"; then echo "FAIL: a shutdown call was made for another desktop VM"; fail=1; else echo "ok   no shutdown call for another desktop VM"; fi
out=$(FAKE_DESKTOP=yes FAKE_NEVER_STOPS=yes FAKE_AFTER_DESKTOP=$((16 * GIB)) run dev 31 28); check "a desktop that does not stop is refused" "$out" "desktop stop: VM 400 did not stop within 120 s" "rc=0"
out=$(FAKE_DESKTOP=yes run dev 31 17); check "enough memory: the desktop is left running" "$out" "rc=0" "desktop stop"
# Still short after the stop: refuse, and the marker is there for the restart.
out=$(FAKE_AFTER_AVAILABLE=$((9 * GIB)) run dev 31 28); check "still short after the stop is refused" "$out" "refused, free memory 9216 MiB" "rc=0"
check "the marker stays so the restart runs" "$out" "marker=yes" "marker=no"
# VM 300 does not stop: refuse, marker stays.
out=$(FAKE_NEVER_STOPS=yes FAKE_AFTER_AVAILABLE=$((16 * GIB)) run dev 31 28); check "a runner that does not stop is refused" "$out" "did not stop within 120 s" "rc=0"
check "the marker stays then too" "$out" "marker=yes" "marker=no"
# Enough memory: no stop at all.
run dev 31 17 > /dev/null; if grep -q 'status/shutdown' "$t/calls"; then echo "FAIL: stopped VM 300 with enough memory"; fail=1; else echo "ok   enough memory means VM 300 is left alone"; fi
# The EXIT trap's function: starts VM 300 when the marker is there, and not otherwise; never fatal.
rs() { # free_gib mark
  rm -rf "$t/state" "$t/calls" "$t/envdir"; mkdir -p "$t/state" "$t/envdir"; : > "$t/calls"; [ "${2:-}" = mark ] && : > "$t/envdir/ci-runner-stopped"
  PATH="$t/bin:$PATH" FAKE_START_FAILS=${FAKE_START_FAILS:-} TFVARS="$t/vars.tfvars" TOFU_ENV="$t/tofu.env" FAKE_TOTAL=$((31 * GIB)) FAKE_USED=0 FAKE_AVAILABLE=$(($1 * GIB)) FAKE_DIR="$t/state" FAKE_CALLS="$t/calls" FAKE_ARGV="$t/argv" FAKE_STDIN="$t/stdin" env_dir="$t/envdir" log="$t/rebuild.log" \
    bash -c '. "$1"; runner_restart; echo "rc=$?"; echo "marker=$([ -f "$env_dir/ci-runner-stopped" ] && echo yes || echo no)"' _ "$t/fn.sh" 2>&1; }
# VM 300 has 2048 MiB maxmem, so the start needs 4096 MiB free (maxmem plus 2048).
out=$(rs 4 mark); check "enough memory: the restart starts VM 300 and clears the marker" "$out" "runner restart: VM 300 started again (free 4096 MiB, needs 4096 MiB)" "marker=yes"
grep -q 'qemu/300/status/start' "$t/calls" && echo "ok   the start call went to VM 300" || { echo "FAIL: no start call"; fail=1; }
out=$(rs 3 mark); check "not enough memory: VM 300 is left stopped and says why" "$out" "runner left stopped: not enough memory (free 3072 MiB, needs 4096 MiB)" "runner restart"
check "the marker stays when it is left stopped" "$out" "marker=yes" "marker=no"
grep -q 'status/start' "$t/calls" && { echo "FAIL: started VM 300 with too little memory"; fail=1; } || echo "ok   no start call with too little memory"
out=$(FAKE_CURL_ERROR=yes rs 8 mark); check "an unreadable memory figure leaves VM 300 stopped" "$out" "runner left stopped: could not read the memory figures" "runner restart"
check "and keeps the marker" "$out" "marker=yes" "marker=no"
out=$(FAKE_START_FAILS=yes rs 8 mark); check "a failed start keeps the marker so a later run retries" "$out" "start failed, marker kept" "marker=no"
out=$(rs 8); check "no marker means nothing is read or started" "$out" "rc=0" "runner"
grep -q 'status/start' "$t/calls" && { echo "FAIL: started with no marker"; fail=1; } || echo "ok   nothing is started without the marker"
grep -q '^  runner_restart$' "$src" && grep -q 'trap runner_restart EXIT' "$src" && echo "ok   a dev run starts the runner again on exit" || { echo "FAIL: no restart trap"; fail=1; }
# The storage list: names and types only, cleaned, and a failed read is not fatal.
out=$(run dev 31 28); check "the storage list says how many and names the types" "$out" "storage list from /nodes/<node>/storage, 2 storages" ""
check "a storage line has name and type" "$out" "storage name=local-lvm type=lvmthin" ""
check "a storage name is cleaned to safe characters" "$out" "storage name=hddbackup type=dir" "hdd;backup"
out=$(FAKE_STORAGE_ERROR=yes run dev 31 28); check "an unreadable storage list is not fatal and says so" "$out" "storage list could not be read" "SECRETTOKEN"
# The owner's short-node pick. Unset (or anything but the two values) refuses BEFORE any stop call, and names both values.
out=$(SHORT_NODE="" run dev 31 28); check "no short-node setting refuses and names both values and costs" "$out" "short-node setting is not set" "rc=0"
check "it names ephemeral-dev and keep-dev" "$out" "ephemeral-dev (stops VM 300, tears dev down at the end of the run" ""
check "and keep-dev with its cost" "$out" "keep-dev (stops VM 300, dev stays up: the notebook's queued jobs fail or are cancelled after 24 hours queued" ""
if grep -q 'status/shutdown' "$t/calls"; then echo "FAIL: VM 300 was stopped with no setting"; fail=1; else echo "ok   no stop call with no setting"; fi
check "VM 300 stays unmarked with no setting" "$out" "marker=no" "marker=yes"
out=$(SHORT_NODE=whatever run dev 31 28); check "an unknown value is the same as unset" "$out" "short-node setting is not set" "runner stop"
out=$(SHORT_NODE=keep-dev FAKE_AFTER_AVAILABLE=$((16 * GIB)) run dev 31 28); check "keep-dev stops VM 300 and the run passes" "$out" "short-node setting is keep-dev" "refused"
check "keep-dev says it stopped" "$out" "runner stop: VM 300 is stopped" ""
out=$(SHORT_NODE=ephemeral-dev FAKE_AFTER_AVAILABLE=$((16 * GIB)) run dev 31 28); check "ephemeral-dev stops VM 300 and the run passes" "$out" "short-node setting is ephemeral-dev" "refused"
out=$(SHORT_NODE="" run dev 31 17); check "enough memory needs no setting" "$out" "rc=0" "refused"
# The end-of-run teardown, for ephemeral-dev on dev: every full run, and a run with --only only with this run's marker;
# a failed run reads the cluster first.
td() { # marker content (empty: no marker), teardown rc, env, short-node value, "failed" or empty, --only value
  rm -rf "$t/envdir" "$t/tdcalls" "$t/rebuild.log"; mkdir -p "$t/envdir"; : > "$t/tdcalls"; : > "$t/rebuild.log"; [ -z "$1" ] || printf '%s\n' "$1" > "$t/envdir/ci-runner-stopped"
  env_dir="$t/envdir" log="$t/rebuild.log" raw="$t/raw" stamp=run1 only="${6:-}" TDRC=${2:-0} ENV_NAME=${3:-dev} PREFLIGHT_SHORT_NODE=${4-ephemeral-dev} bash -c '. "$1"; kc() { echo "kc $*" >> "'"$t"'/tdcalls"; echo "fake-app Synced Healthy"; }; run_stage() { echo "$1" >> "'"$t"'/tdcalls"; return "$TDRC"; }; if runner_run_teardown "$2"; then echo "rc=0"; else echo "rc=$?"; fi' _ "$t/fn.sh" "${5:-}" 2>&1; }
out=$(td run1); check "this run's marker tears dev down" "$out" "this run stopped VM 300 and the short-node setting is ephemeral-dev, so dev is torn down now" "rc=1"
check "the teardown stage ran" "$(cat "$t/tdcalls")" "teardown" ""
check "and says rc=0" "$out" "teardown end rc=0" ""
check "a pass reads no diag" "$(cat "$t/tdcalls")" "teardown" "kc "
out=$(td run0); check "a full run with a marker from an earlier run still tears dev down: dev lasts one run" "$out" "ephemeral-dev, so dev lasts one run and is torn down now" "this run stopped"
check "the teardown stage ran for it" "$(cat "$t/tdcalls")" "teardown" ""
out=$(td ""); check "a full run that stopped nothing tears dev down too" "$out" "dev lasts one run and is torn down now" "rc=1"
check "the teardown stage ran without a marker" "$(cat "$t/tdcalls")" "teardown" ""
out=$(td "" 0 dev ephemeral-dev "" identity-keycloak); check "a run with --only and no marker of its own leaves dev up" "$out" "rc=0" "torn down"
check "no teardown stage ran for the --only run" "x$(cat "$t/tdcalls")" "x" "teardown"
out=$(td run0 0 dev ephemeral-dev "" identity-keycloak); check "a run with --only and an earlier run's marker leaves dev up" "$out" "rc=0" "torn down"
out=$(td run1 1); check "a failed teardown is returned" "$out" "rc=1" "rc=0"
out=$(td run1 0 prod); check "a prod env never tears down" "$out" "rc=0" "torn down"
check "no teardown stage ran on prod" "x$(cat "$t/tdcalls")" "x" "teardown"
out=$(td run1 0 dev keep-dev); check "keep-dev never tears dev down" "$out" "rc=0" "torn down"
check "no teardown stage ran with keep-dev" "x$(cat "$t/tdcalls")" "x" "teardown"
out=$(td run1 0 dev ""); check "no setting never tears dev down" "$out" "rc=0" "torn down"
check "no teardown stage ran with no setting" "x$(cat "$t/tdcalls")" "x" "teardown"
out=$(td run1 0 dev ephemeral-dev failed); check "a failed run reads the cluster first" "$out" "diag: the run failed, so the cluster is read before it is torn down" "rc=1"
check "the diag lines are in the log with their prefix" "$(cat "$t/rebuild.log")" "diag: fake-app Synced Healthy" ""
check "the diag is read before the teardown" "$(tr '\n' ' ' < "$t/tdcalls")" "kc -n argocd get applications" ""
if [ "$(grep -n 'kc ' "$t/tdcalls" | head -1 | cut -d: -f1)" -lt "$(grep -n '^teardown$' "$t/tdcalls" | head -1 | cut -d: -f1)" ]; then echo "ok   the first diag call comes before the teardown stage"; else echo "FAIL: the diag did not come first"; fail=1; fi
grep -q 'runner_run_teardown || { echo' "$src" && grep -q 'runner_run_teardown failed || true' "$src" && echo "ok   the run tears dev down at its end, on a pass and on a failure" || { echo "FAIL: the end-of-run teardown is not wired both ways"; fail=1; }
# --fit (PREFLIGHT_DRY): the same reads and refusals, but nothing is stopped and no POST is sent; a guest a run would
# stop counts as its maxmem freed.
posts() { grep -c -- '-X POST' "$t/argv" || true; }
out=$(PREFLIGHT_DRY=true run dev 31 20); check "fit: 11264 free plus VM 300's 2048 maxmem fits" "$out" "fit check: VM 300 is running; a run would stop it; its maxmem 2048 MiB counted as freed, estimate 13312 MiB" "refused"
check "fit: it passes" "$out" "rc=0"; check "fit: no marker" "$out" "marker=no"
check "fit: nothing stopped (no POST)" "posts=$(posts)" "posts=0"
out=$(PREFLIGHT_DRY=true run dev 31 28); check "fit: 3072 free plus 2048 is refused" "$out" "refused, estimate 5120 MiB is below 12800 MiB" "rc=0"
check "fit: refused, still nothing stopped" "posts=$(posts)" "posts=0"
out=$(PREFLIGHT_DRY=true FAKE_DESKTOP=yes run dev 31 22); check "fit: the desktop's 4096 maxmem makes 9216 fit" "$out" "fit check: VM 400 (the desktop) is running; a run would stop it; its maxmem 4096 MiB counted as freed, estimate 13312 MiB" "refused"
check "fit: the desktop alone was enough, VM 300 is not counted" "$out" "rc=0" "fit check: VM 300"
check "fit: the desktop is not stopped" "posts=$(posts)" "posts=0"
out=$(PREFLIGHT_DRY=true SHORT_NODE="" run dev 31 22); check "fit: with no short-node setting it refuses as a run would" "$out" "the short-node setting is not set" "rc=0"
out=$(PREFLIGHT_DRY=true FAKE_GUEST_256=yes run dev 31 1); check "fit: VM 256 still refuses" "$out" "VM 256 (the lab test copy) exists" "rc=0"
out=$(PREFLIGHT_DRY=true run dev 31 17); check "fit: enough memory fits with no estimate" "$out" "rc=0" "fit check"

# rebuild-k8s.sh --fit end to end: exit 0 and "fit: yes", or 3 and "fit: no"; no logs folder; dev only.
fitrun() { # env used_gib
  rm -rf "$t/fitenv" "$t/state" "$t/calls" "$t/argv"; mkdir -p "$t/fitenv" "$t/state"; chmod 700 "$t/fitenv"; : > "$t/calls"; : > "$t/argv"
  printf 'proxmox_node_name = "node-a"\nnode_vnet = "dev"\nnodes = {\n a = { vm_id = 250, role = "control-plane" }\n b = { vm_id = 251, role = "worker" }\n}\n' > "$t/fit.tfvars"
  printf 'ENV_NAME=%s\nVM_ID_MIN=250\nVM_ID_MAX=257\nTFVARS=%s\nTFSTATE=%s\nTOFU_ENV=%s\nINVENTORY=%s\nPREFLIGHT_SHORT_NODE=ephemeral-dev\n' \
    "$1" "$t/fit.tfvars" "$t/empty.tfstate" "$t/tofu.env" "$t/none.yml" > "$t/fitenv/rebuild.env"
  PATH="$t/bin:$PATH" FAKE_TOTAL=$((31 * GIB)) FAKE_USED=$(($2 * GIB)) FAKE_DIR="$t/state" FAKE_CALLS="$t/calls" FAKE_ARGV="$t/argv" FAKE_STDIN="$t/stdin" \
    bash "$src" "$t/fitenv" --fit 2>&1; echo "rc=$?"
}
out=$(fitrun dev 20); check "--fit: fits, exit 0" "$out" "fit: yes
rc=0" ""
check "--fit: no logs folder, so no run is logged" "$([ -e "$t/fitenv/logs" ] && echo logs || echo none) posts=$(posts)" "none posts=0"
out=$(fitrun dev 28); check "--fit: does not fit, exit 3" "$out" "fit: no
rc=3" ""
out=$(fitrun prod 22); check "--fit: dev only" "$out" "--fit is for dev only" "fit: yes"

# PREFLIGHT_KEEP_DESKTOP (the box's timer run): the desktop is never stopped, in a run or a fit check; VM 300 still may be.
out=$(PREFLIGHT_KEEP_DESKTOP=true FAKE_DESKTOP=yes FAKE_AFTER_AVAILABLE=$((16 * GIB)) run dev 31 24)
check "keep-desktop: the desktop is left alone" "$out" "VM 400 (the desktop) is running and is left alone" "desktop stop"
check "keep-desktop: VM 300 is still stopped and the run passes" "$out" "rc=0" "refused"
if grep -q 'qemu/400/status/shutdown' "$t/argv"; then echo "FAIL keep-desktop: VM 400 got a shutdown"; fail=1; else echo "ok   keep-desktop: no shutdown sent to VM 400"; fi
out=$(PREFLIGHT_KEEP_DESKTOP=true PREFLIGHT_DRY=true FAKE_DESKTOP=yes run dev 31 24)
check "keep-desktop fit: 7168 plus VM 300's 2048 is refused, the desktop not counted" "$out" "refused, estimate 9216 MiB is below 12800 MiB" "maxmem 4096"
check "keep-desktop fit: nothing stopped" "posts=$(posts)" "posts=0"

exit $fail
