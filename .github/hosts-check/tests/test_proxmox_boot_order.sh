#!/usr/bin/env bash
# Exercise the real play on localhost with a temporary qm and guest configurations.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export ANSIBLE_LOCAL_TEMP="$t/local" ANSIBLE_REMOTE_TEMP="$t/remote" ANSIBLE_NOCOLOR=1
printf '[proxmox]\nlocalhost ansible_connection=local\n' > "$t/inventory"
cat > "$t/qm" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
echo "$*" >> calls
case "$1" in
  config)
    if [[ -f denied ]]; then echo 'permission denied' >&2; exit 2; fi
    if [[ ! -f $2 ]]; then
      echo "Configuration file 'nodes/demo/qemu-server/$2.conf' does not exist" >&2
      exit 2
    fi
    cat "$2" ;;
  set)
    [[ $# == 4 && $3 == --startup ]]
    echo "startup: $4" > "$2" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$t/qm"
run_play() {
  : > "$t/calls"
  PATH="$t:$PATH" ansible-playbook -i "$t/inventory" "$root/hosts/ansible/playbooks/proxmox-boot-order.yml" "$@" > "$t/out" 2>&1
}
trap 'cat "$t/out" "$t/calls" >&2' ERR
echo 'startup: order=1' > "$t/100"
echo 'onboot: 1' > "$t/200"
echo 'startup: order=3' > "$t/201"
printf 'config 100\nconfig 200\nconfig 201\n' > "$t/reads"
run_play --check
diff -u "$t/reads" "$t/calls"
grep -q 'changed=1 ' "$t/out"
echo 'ok   check reports drift and only reads'
run_play
cp "$t/reads" "$t/apply"
printf 'set 100 --startup order=1,up=60\nset 200 --startup order=2,up=15\n' >> "$t/apply"
diff -u "$t/apply" "$t/calls"
echo 'ok   apply fixes stale and absent startup, leaves matching VM alone'
run_play
diff -u "$t/reads" "$t/calls"
grep -q 'changed=0 ' "$t/out"
echo 'ok   second apply changed=0'
mv "$t/201" "$t/absent"
if run_play; then exit 1; fi
grep -q 'qm config failed for VM 201' "$t/out"
diff -u "$t/reads" "$t/calls"
optional='{"proxmox_vm_boot_order":[{"vmid":201,"startup":"order=3","allow_missing":true}]}'
run_play -e "$optional"
[[ $(cat "$t/calls") == 'config 201' ]]
touch "$t/denied"
if run_play -e "$optional"; then exit 1; fi
grep -q 'qm config failed for VM 201' "$t/out"
echo 'ok   only explicitly optional missing guests are skipped'
