#!/usr/bin/env bash
# The SATA kernel parameter playbook (playbooks/proxmox-grub-sata.yml), run on localhost against made-up copies of
# /etc/default/grub and grub.cfg, with update-grub replaced by a script that logs each run and writes grub.cfg:
#   1. A check run changes nothing and does not run update-grub.
#   2. A first run adds both flags, keeps the others and every other line, and runs update-grub once.
#   3. A second run changes nothing and does not run update-grub.
#   4. It refuses a wanted flag that has another value, and an unquoted line, and changes nothing.
#   5. It fails when grub.cfg lacks the flags although the defaults file has them.
# Usage: .github/hosts-check/tests/test_proxmox_grub_sata.sh   (needs ansible-playbook and python3 with PyYAML)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
fail=0
python3 -I - "$root/hosts/ansible/playbooks/proxmox-grub-sata.yml" "$t/play.yml" <<'PY'
import sys, yaml
play = yaml.safe_load(open(sys.argv[1]))
play[0].update(hosts="localhost", connection="local")
yaml.safe_dump(play, open(sys.argv[2], "w"), sort_keys=False)
PY
cat > "$t/update-grub" <<'SH'
#!/usr/bin/env bash
# <defaults file> <grub.cfg> <log>
echo run >> "$3"
. "$1"
printf '\tlinux /vmlinuz root=/dev/x ro %s\n' "$GRUB_CMDLINE_LINUX_DEFAULT" > "$2"
SH
chmod +x "$t/update-grub"
new_case() { # <name> <cmdline assignment>
  mkdir -p "$t/$1"; : > "$t/$1/log"; : > "$t/$1/grub.cfg"
  printf 'GRUB_DEFAULT=0\n%s\nGRUB_CMDLINE_LINUX=""\n' "$2" > "$t/$1/grub"
  cp "$t/$1/grub" "$t/$1/grub.orig"
}
run_play() { # <name> [ansible-playbook options]
  local d=$t/$1; shift
  ANSIBLE_NOCOLOR=1 ansible-playbook -i localhost, "$t/play.yml" "$@" \
    -e proxmox_grub_default_file="$d/grub" -e proxmox_grub_cfg_file="$d/grub.cfg" \
    -e "{\"proxmox_grub_update_command\": \"$t/update-grub $d/grub $d/grub.cfg $d/log\"}" > "$d/out" 2>&1
}
runs() { grep -c run "$t/$1/log" || true; }

new_case main 'GRUB_CMDLINE_LINUX_DEFAULT="quiet intel_iommu=on iommu=pt"'
if run_play main --check && cmp -s "$t/main/grub" "$t/main/grub.orig" && [[ $(runs main) == 0 ]]; then
  ok "1. a check run changes nothing"
else bad "1. $(tail -15 "$t/main/out")"; fi
want=$'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet intel_iommu=on iommu=pt libata.force=1.00:noncq ahci.mobile_lpm_policy=1"\nGRUB_CMDLINE_LINUX=""'
if run_play main && [[ $(cat "$t/main/grub") == "$want" && $(runs main) == 1 ]]; then
  ok "2. a run adds both flags, keeps the rest, and runs update-grub once"
else bad "2. $(cat "$t/main/grub") runs=$(runs main) $(tail -15 "$t/main/out")"; fi
if run_play main && [[ $(cat "$t/main/grub") == "$want" && $(runs main) == 1 ]] && grep -q 'changed=0 ' "$t/main/out"; then
  ok "3. a second run changes nothing"
else bad "3. runs=$(runs main) $(tail -15 "$t/main/out")"; fi

for c in 'other:GRUB_CMDLINE_LINUX_DEFAULT="quiet ahci.mobile_lpm_policy=3"' 'unquoted:GRUB_CMDLINE_LINUX_DEFAULT=quiet'; do
  name=${c%%:*}
  new_case "$name" "${c#*:}"
  if ! run_play "$name" && cmp -s "$t/$name/grub" "$t/$name/grub.orig" && [[ $(runs "$name") == 0 ]]; then
    ok "4. refused and unchanged: $name"
  else bad "4. $name: $(tail -15 "$t/$name/out")"; fi
done

new_case stale 'GRUB_CMDLINE_LINUX_DEFAULT="quiet libata.force=1.00:noncq ahci.mobile_lpm_policy=1"'
if ! run_play stale && grep -q 'but not in' "$t/stale/out" && [[ $(runs stale) == 0 ]]; then
  ok "5. fails when grub.cfg lacks the flags"
else bad "5. $(tail -15 "$t/stale/out")"; fi
exit $fail
