#!/usr/bin/env bash
# The root grow of a node (hosts/ansible/playbooks/files/grow-root.sh, run by playbooks/k8s-grow-root.yml), with stand-ins for
# findmnt, lsblk, growpart, blockdev, the LVM tools and the file system tools, which keep a fake disk's sizes in files:
#   1. A plain partition with xfs on a disk made bigger: plan prints the sizes and that apply would grow it, and changes nothing;
#      apply grows the partition and then the file system, prints BEFORE and AFTER and "changed"; a second apply changes nothing.
#   2. Nothing to take (the disk was not made bigger, or the file system is short of its device by less than the slack): nothing.
#   3. A partition already grown (cloud-init at boot) with a smaller file system: only the file system grows.
#   4. ext4 on an LVM logical volume: the partition, the physical volume, the logical volume and the file system grow, in that
#      order; a second apply changes nothing.
#      LVM prints its byte sizes with a fraction (4194304.00), as some releases do.
#   5. Refused with no change: a volume group with two physical volumes, btrfs, a root on RAID, no growpart on the node, and
#      an LVM size that is not a number.
#   6. The playbook runs apply only outside check mode and only when plan found something; it installs and deletes nothing.
# Usage: .github/hosts-check/tests/test_grow_root.sh   (needs bash 4, numfmt)
# shellcheck disable=SC2016  # the stand-ins' bodies are single-quoted on purpose: they expand when the stand-in runs
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
script=hosts/ansible/playbooks/files/grow-root.sh
playbook=hosts/ansible/playbooks/k8s-grow-root.yml
GiB=$((1024 * 1024 * 1024)) MiB=$((1024 * 1024))

mkdir -p "$t/bin" "$t/sys/class/block/sda4" "$t/s"
echo 4 > "$t/sys/class/block/sda4/partition"
# The script runs with only this folder on its PATH, so a real tool on the runner (Ubuntu has growpart) never stands in.
# Each stand-in reads and writes the fake disk's sizes in $S/<name> and logs every call that changes something to $S/calls.
stub() { printf '#!/usr/bin/env bash\nS=%q\nv() { cat "$S/$1"; }\nw() { echo "$2" > "$S/$1"; }\n%s\n' "$t/s" "$2" > "$t/bin/$1"; chmod +x "$t/bin/$1"; }
stub findmnt 'case "$*" in *SOURCE*) v src ;; *FSTYPE*) v fstype ;; esac'
stub lsblk 'd=${*: -1}
case "$*" in
  *PKNAME*) echo sda ;;
  *TYPE*) case $d in /dev/sda) echo disk ;; /dev/sda4|/dev/sdb1) echo part ;; /dev/mapper/*) echo lvm ;; /dev/md*) echo raid1 ;; *) exit 32 ;; esac ;;
esac'
stub blockdev 'case ${*: -1} in /dev/sda) v disk ;; /dev/sda4) v part ;; /dev/mapper/*) v lv ;; esac'
stub growpart 'if [[ $1 == --dry-run ]]; then
  if (( $(v part) < $(v disk) - 2097152 )); then echo "CHANGE: partition=4 start=2048 old: size=1 end=2 new: size=3 end=4"; exit 0; fi
  echo "NOCHANGE: partition 4 is size 1. it cannot be grown"; exit 1
fi
echo "growpart $*" >> "$S/calls"; w part $(( $(v disk) - 2097152 )); echo "CHANGED: partition=4"'
stub lvs 'echo "  almalinux"'
stub pvs 'case "$*" in
  *pv_name*) cat "$S/pvnames" ;;
  *pv_size*) echo "  $(v pv).00 $(v part).00" ;;
esac'
stub vgs 'echo "  $(v vgfree).00 4194304.00"'
stub pvresize 'echo "pvresize $*" >> "$S/calls"; w vgfree $(( $(v vgfree) + $(v part) - $(v pv) )); w pv "$(v part)"'
stub lvextend 'echo "lvextend $*" >> "$S/calls"; w lv $(( $(v lv) + $(v vgfree) )); w vgfree 0'
stub xfs_info 'echo "meta-data=/dev/root isize=512 agcount=4, agsize=1 blks"; echo "data     =                       bsize=4096   blocks=$(( $(v fs) / 4096 )), imaxpct=25"; echo "naming   =version 2              bsize=4096   ascii-ci=0"'
stub xfs_growfs 'echo "xfs_growfs $*" >> "$S/calls"; case $(v src) in /dev/mapper/*) w fs "$(v lv)" ;; *) w fs "$(v part)" ;; esac'
stub tune2fs 'echo "Block count:              $(( $(v fs) / 4096 ))"; echo "Block size:               4096"'
stub resize2fs 'echo "resize2fs $*" >> "$S/calls"; case $(v src) in /dev/mapper/*) w fs "$(v lv)" ;; *) w fs "$(v part)" ;; esac'
for x in bash numfmt sed tr cat basename readlink seq; do p=$(command -v "g$x" 2>/dev/null || command -v "$x"); ln -sf "$p" "$t/bin/$x"; done

disk() { # <src> <fstype> <disk> <part> <fs> [<pv> <vgfree> <lv>]
  : > "$t/s/calls"; echo "$1" > "$t/s/src"; echo "$2" > "$t/s/fstype"; echo "$3" > "$t/s/disk"; echo "$4" > "$t/s/part"; echo "$5" > "$t/s/fs"
  echo "${6:-0}" > "$t/s/pv"; echo "${7:-0}" > "$t/s/vgfree"; echo "${8:-0}" > "$t/s/lv"; echo "  /dev/sda4" > "$t/s/pvnames"
}
run() { : > "$t/s/calls"; out=$(env -i PATH="$t/bin" GROW_ROOT_SYS="$t/sys" bash "$script" "$@" 2>&1); rc=$?; calls=$(cat "$t/s/calls"); }

# 1: plain partition, xfs, disk from 20 to 40 GiB
disk /dev/sda4 xfs $((40 * GiB)) $((20 * GiB)) $((20 * GiB))
run plan; p_rc=$rc p_out=$out p_calls=$calls
run apply; a_rc=$rc a_out=$out a_calls=$calls a_fs=$(cat "$t/s/fs")
run apply; b_rc=$rc b_out=$out b_calls=$calls
if [[ $p_rc -eq 0 && -z $p_calls && $p_out == *"BEFORE / (xfs on /dev/sda4) file system 20GiB, device 20GiB, disk /dev/sda 40GiB"* &&
      $p_out == *"plan: partition grow, file system grow"* && $p_out == *"apply would grow it"* && $p_out != *AFTER* &&
      $a_rc -eq 0 && $a_calls == $'growpart /dev/sda 4\nxfs_growfs /' && $a_out == *"AFTER / (xfs on /dev/sda4) file system 40GiB"* &&
      $a_out == *"grow-root: changed"* && $a_fs -eq $((40 * GiB - 2 * MiB)) &&
      $b_rc -eq 0 && -z $b_calls && $b_out == *"nothing to grow"* && $b_out != *changed* ]]; then
  ok "1. partition and xfs: plan changes nothing, apply grows both with BEFORE and AFTER, a second apply changes nothing"
else bad "1. [$p_rc $p_out | $p_calls] [$a_rc $a_out | $a_calls] [$b_rc $b_out | $b_calls]"; fi

# 2: nothing to take; a file system short of its device by less than the slack
disk /dev/sda4 xfs $((40 * GiB)) $((40 * GiB - 2 * MiB)) $((40 * GiB - 2 * MiB)); run apply; r2a="$rc|$calls|$out"
disk /dev/sda4 xfs $((40 * GiB)) $((40 * GiB - 2 * MiB)) $((40 * GiB - 40 * MiB)); run apply; r2b="$rc|$calls|$out"
if [[ $r2a == "0||"*"nothing to grow"* && $r2b == "0||"*"nothing to grow"* ]]; then ok "2. nothing to take, or less than the slack: nothing grows"
else bad "2. [$r2a] [$r2b]"; fi

# 3: partition grown at boot, file system not
disk /dev/sda4 xfs $((40 * GiB)) $((40 * GiB - 2 * MiB)) $((20 * GiB)); run apply
if [[ $rc -eq 0 && $calls == "xfs_growfs /" && $out == *"plan: partition full, file system grow"* && $out == *"grow-root: changed"* ]]; then
  ok "3. a partition already grown: only the file system grows"
else bad "3. $rc [$calls] $out"; fi

# 4: ext4 on LVM, disk from 20 to 30 GiB
disk /dev/mapper/almalinux-root ext4 $((30 * GiB)) $((20 * GiB)) $((19 * GiB)) $((20 * GiB)) $((1 * GiB)) $((19 * GiB))
run plan; p4=$out p4c=$calls
run apply; a4=$out a4c=$calls a4fs=$(cat "$t/s/fs") a4rc=$rc
run apply; b4=$out b4c=$calls
if [[ -z $p4c && $p4 == *"volume group almalinux on /dev/sda4"* && $p4 == *"plan: partition grow, logical volume grow, file system grow"* &&
      $a4rc -eq 0 && $a4c == $'growpart /dev/sda 4\npvresize /dev/sda4\nlvextend -l +100%FREE /dev/mapper/almalinux-root\nresize2fs /dev/mapper/almalinux-root' &&
      $a4fs -eq $((30 * GiB - 2 * MiB)) && $a4 == *"volume group almalinux free 0B"* && $a4 == *"grow-root: changed"* &&
      -z $b4c && $b4 == *"nothing to grow"* ]]; then
  ok "4. ext4 on LVM: partition, physical volume, logical volume, file system, in order; a second apply changes nothing"
else bad "4. [$p4] [$a4c] [$a4] [$b4c] [$b4]"; fi

# 5: refusals
disk /dev/mapper/almalinux-root xfs $((30 * GiB)) $((20 * GiB)) $((19 * GiB)) $((20 * GiB)) 0 $((19 * GiB)); printf '  /dev/sda4\n  /dev/sdb1\n' > "$t/s/pvnames"
run apply; r5a="$rc|$calls|$out"
disk /dev/sda4 btrfs $((40 * GiB)) $((20 * GiB)) $((20 * GiB)); run apply; r5b="$rc|$calls|$out"
disk /dev/md0 xfs $((40 * GiB)) $((20 * GiB)) $((20 * GiB)); run apply; r5c="$rc|$calls|$out"
mv "$t/bin/growpart" "$t/growpart.off"; disk /dev/sda4 xfs $((40 * GiB)) $((20 * GiB)) $((20 * GiB)); run plan; r5d="$rc|$calls|$out"; mv "$t/growpart.off" "$t/bin/growpart"
disk /dev/mapper/almalinux-root ext4 $((30 * GiB)) $((20 * GiB)) $((19 * GiB)) $((20 * GiB)) junk $((19 * GiB)); run apply; r5e="$rc|$calls|$out"
if [[ $r5e == 1\|\|*"LVM printed 'junk.00', not a number of bytes"* && $r5e != *BEFORE* && $r5a == 1\|\|*"has 2 physical volumes"* && $r5b == 1\|\|*"only xfs and ext4"* && $r5c == 1\|\|*"raid1 device"* && $r5d == 1\|\|*"installs nothing"* ]]; then
  ok "5. two physical volumes, btrfs, RAID, no growpart and an LVM size that is not a number are refused with no change"
else bad "5. [$r5a] [$r5b] [$r5c] [$r5d] [$r5e]"; fi

# 6: the playbook
code=$(grep -v '^ *#' "$playbook")
if grep -q "not ansible_check_mode" <<< "$code" && grep -q "'grow-root: apply would grow it' in k8s_grow_root_plan.stdout" <<< "$code" &&
   [[ $(grep -c "grow-root, plan\]" <<< "$code") -eq 1 && $(grep -c "grow-root, apply\]" <<< "$code") -eq 1 ]] &&
   ! grep -qiE 'dnf|yum|package|state: absent|delete|reboot|systemd|service' <<< "$code" &&
   ! grep -qiE '(dnf|yum|rpm|pip) ' <(grep -v '^ *#' "$script"); then
  ok "6. the playbook applies only outside check mode and when plan found something; neither file installs or deletes"
else bad "6. the playbook or the script does more than plan and grow"; fi
exit "$fail"
