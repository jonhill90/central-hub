#!/usr/bin/env bash
# playbooks/k8s-grow-root.yml, run for real (ansible-playbook, connection local) on a PATH that holds no disk tool but stand-ins:
# findmnt, lsblk, growpart, pvs, pvresize, lvs, lvextend, xfs_info, xfs_growfs, tune2fs and resize2fs read and write a state file
# (the disk, the partition, the LVM volume and the filesystem's sizes), and every write is logged.
#   1. A disk grown from 40 to 60 GiB under one XFS partition: check writes nothing and says the partition and the filesystem would grow;
#      apply runs growpart and xfs_growfs, ends with the PASS line, and the filesystem then fills the partition.
#   2. A second apply writes nothing (a node with no room changes nothing).
#   3. ext4 on LVM on a partition: check writes nothing and names all four steps; apply runs growpart, pvresize, lvextend and resize2fs,
#      in that order, and ends with the PASS line.
#   4. A run that stopped after growpart: apply runs only xfs_growfs.
#   5. A layout it does not grow (RAID under /): the run fails at the layout check and writes nothing.
#   6. A missing tool (no xfs_growfs): the run fails naming it and writes nothing.
#   7. Before and after lines carry the sizes in GiB.
# Usage: .github/hosts-check/tests/test_k8s_grow_root.sh   (needs ansible-playbook and python3)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
mkdir -p "$t/bin" "$t/stub"
py=$(command -v python3); ap=$(command -v ansible-playbook)
# The system tools Ansible itself needs for a local run; no disk tool comes from the host.
for c in sh bash mkdir chmod rm sleep cat cp mv env "$py"; do ln -s "$(command -v "$c")" "$t/bin/${c##*/}"; done
cat > "$t/stub/tool" <<'S'
#!/bin/bash
# One stand-in for every disk tool, by the name it is called with. State: DISK START PART PV LV FSB LAYOUT FS (bytes; START is the
# root partition's offset, so the partition can grow to DISK - START - 1 MiB, the space the GPT backup keeps).
. "$GR_STATE"
M=1048576
save() { printf 'DISK=%s START=%s PART=%s PV=%s LV=%s FSB=%s LAYOUT=%s FS=%s\n' "$DISK" "$START" "$PART" "$PV" "$LV" "$FSB" "$LAYOUT" "$FS" > "$GR_STATE"; }
wrote() { printf '%s\n' "$*" >> "$GR_WRITES"; }
dev() { if [[ $LAYOUT == lvm ]]; then echo "$LV"; else echo "$PART"; fi; }
maxp=$((DISK - START - M))
case ${0##*/} in
  findmnt)
    src=/dev/sda4; [[ $LAYOUT == lvm ]] && src=/dev/mapper/vg-root; [[ $LAYOUT == raid ]] && src=/dev/md0
    printf '{"filesystems":[{"source":"%s","fstype":"%s","size":%s,"used":%s,"avail":%s}]}\n' "$src" "$FS" "$FSB" $((8 * 1073741824)) $((FSB - 8 * 1073741824)) ;;
  lsblk)
    disk='{"name":"sda","path":"/dev/sda","type":"disk","size":'$DISK',"partn":null}'
    if [[ $1 == -J ]]; then
      case $LAYOUT in
        part) echo '{"blockdevices":[{"name":"sda4","path":"/dev/sda4","type":"part","size":'$PART',"partn":4,"children":['$disk']}]}' ;;
        lvm) echo '{"blockdevices":[{"name":"vg-root","path":"/dev/mapper/vg-root","type":"lvm","size":'$LV',"partn":null,"children":[{"name":"sda3","path":"/dev/sda3","type":"part","size":'$PART',"partn":3,"children":['$disk']}]}]}' ;;
        raid) echo '{"blockdevices":[{"name":"md0","path":"/dev/md0","type":"raid1","size":'$PART',"partn":null,"children":[{"name":"sda4","path":"/dev/sda4","type":"part","size":'$PART',"partn":4,"children":['$disk']},{"name":"sdb4","path":"/dev/sdb4","type":"part","size":'$PART',"partn":4,"children":[]}]}]}' ;;
      esac
    else dev; fi ;;
  growpart)
    if [[ $1 == --dry-run ]]; then
      if (( maxp - PART > M )); then echo "CHANGE: partition=${3} start=$START old: size=$PART new: size=$maxp"; exit 0; fi
      echo "NOCHANGE: partition ${3} is size $PART. it cannot be grown"; exit 1
    fi
    (( maxp - PART > M )) || { echo "NOCHANGE"; exit 1; }
    wrote "growpart $*"; PART=$maxp; save ;;
  pvs) echo "  $PV,$PART" ;;
  pvresize) wrote "pvresize $*"; PV=$((PART - M)); save ;;
  lvs) echo "  $((PV - LV))" ;;
  lvextend) [[ "$1 $2" == "-l +100%FREE" ]] || exit 3; wrote "lvextend $*"; LV=$PV; save ;;
  xfs_info) echo "meta-data=/dev/sda4              isize=512    agcount=4, agsize=1 blks"
            echo "data     =                       bsize=4096   blocks=$((FSB / 4096)), imaxpct=25" ;;
  tune2fs) echo "Block count:              $((FSB / 4096))"; echo "Block size:               4096" ;;
  xfs_growfs | resize2fs) wrote "${0##*/} $*"; FSB=$(( $(dev) / 4096 * 4096 )); save ;;
  *) exit 127 ;;
esac
S
chmod +x "$t/stub/tool"
for n in findmnt lsblk growpart pvs pvresize lvs lvextend xfs_info xfs_growfs tune2fs resize2fs; do ln -s tool "$t/stub/$n"; done
printf '%s\n' "all:" "  children:" "    k8s_nodes:" "      hosts:" "        node-a:" \
  "          ansible_connection: local" "          ansible_become: false" "          ansible_python_interpreter: $py" > "$t/hosts.yml"
G=$((1 << 30)) M=1048576
state() { printf 'DISK=%s START=%s PART=%s PV=%s LV=%s FSB=%s LAYOUT=%s FS=%s\n' "$@" > "$t/state"; : > "$t/writes"; }
play() {
  : > "$t/writes"
  out=$(cd "$root/hosts/ansible" && env -i HOME="$t" PATH="$t/stub:$t/bin" GR_STATE="$t/state" GR_WRITES="$t/writes" \
        ANSIBLE_HOME="$t/ahome" ANSIBLE_LOCAL_TEMP="$t/atmp" ANSIBLE_REMOTE_TEMP="$t/rtmp" ANSIBLE_NOCOLOR=1 ANSIBLE_FORCE_COLOR=0 \
        "$ap" -i "$t/hosts.yml" playbooks/k8s-grow-root.yml "$@" 2>&1); rc=$?
  writes=$(cat "$t/writes")
}
start=$((G + 2 * M))

# 1-2, 7: one XFS partition, disk 40 -> 60 GiB
state $((60 * G)) $start $((39 * G - 3 * M)) 0 0 $((39 * G - 3 * M)) part xfs
play --check --diff; c_rc=$rc c_out=$out c_w=$writes
play; a_rc=$rc a_out=$out a_w=$writes; . "$t/state"
fsb_after=$FSB part_after=$PART
play; r_rc=$rc r_out=$out r_w=$writes
if [[ $c_rc -eq 0 && -z $c_w && $c_out == *"grow-root: check, nothing changed: partition, filesystem would grow"* ]]; then
  ok "1a. XFS partition: check writes nothing and says the partition and the filesystem would grow"
else bad "1a. $c_rc [$c_w] ${c_out: -1500}"; fi
if [[ $a_rc -eq 0 && $a_w == $'growpart /dev/sda 4\nxfs_growfs /' && $a_out == *"grow-root: PASS: / fills the disk's room"* &&
      $part_after -eq $((60 * G - start - M)) && $fsb_after -eq $((part_after / 4096 * 4096)) && $a_out == *"after: partition, filesystem grown"* ]]; then
  ok "1b. apply grows the partition, then the filesystem, and the PASS line proves the filesystem fills it"
else bad "1b. $a_rc [$a_w] $part_after $fsb_after ${a_out: -1500}"; fi
if [[ $r_rc -eq 0 && -z $r_w && $r_out == *"after: nothing grown"* && $r_out == *"grow-root: PASS"* && $r_out == *"changed=0"* ]]; then
  ok "2. a second apply writes nothing and changes nothing"
else bad "2. $r_rc [$r_w] ${r_out: -1500}"; fi
if [[ $c_out == *"grow-root: before: disk sda 60.0 GiB, part sda4 39.0 GiB, xfs on / 39.0 GiB (31.0 GiB free)"* &&
      $a_out == *"disk sda 60.0 GiB, part sda4 59.0 GiB, xfs on / 59.0 GiB (51.0 GiB free)"* ]]; then
  ok "7. before and after lines carry the disk, the partition and the filesystem in GiB"
else bad "7. $(grep -o 'grow-root: [^"]*' <<< "$c_out$a_out")"; fi

# 3: ext4 on LVM on a partition
p=$((39 * G - 3 * M))
state $((60 * G)) $start $p $((p - M)) $((p - M)) $((p - M)) lvm ext4
play --check --diff; c_rc=$rc c_out=$out c_w=$writes
play; a_rc=$rc a_out=$out a_w=$writes; . "$t/state"
if [[ $c_rc -eq 0 && -z $c_w && $c_out == *"check, nothing changed: partition, pv, lv, filesystem would grow"* &&
      $a_rc -eq 0 && $a_w == $'growpart /dev/sda 3\npvresize /dev/sda3\nlvextend -l +100%FREE /dev/mapper/vg-root\nresize2fs /dev/mapper/vg-root' &&
      $a_out == *"grow-root: PASS"* && $LV -eq $PV && $FSB -eq $((LV / 4096 * 4096)) ]]; then
  ok "3. ext4 on LVM: check writes nothing and names all four steps; apply runs growpart, pvresize, lvextend, resize2fs in order"
else bad "3. $c_rc [$c_w] $a_rc [$a_w] ${a_out: -1500}"; fi

# 4: growpart ran before, the filesystem did not
state $((60 * G)) $start $((60 * G - start - M)) 0 0 $((39 * G)) part xfs
play; . "$t/state"
if [[ $rc -eq 0 && $writes == "xfs_growfs /" && $out == *"grow-root: PASS"* && $FSB -eq $((PART / 4096 * 4096)) ]]; then
  ok "4. a run that stopped after growpart: apply grows only the filesystem"
else bad "4. $rc [$writes] ${out: -1500}"; fi

# 5: RAID under /
state $((60 * G)) $start $((39 * G)) 0 0 $((39 * G)) raid xfs
play
if [[ $rc -ne 0 && -z $writes && $out == *"grow-root: FAIL: the layout under / is not one partition"* ]]; then
  ok "5. a layout it does not grow (RAID): the run stops at the layout check and writes nothing"
else bad "5. $rc [$writes] ${out: -1500}"; fi

# 6: no xfs_growfs
rm "$t/stub/xfs_growfs"
state $((60 * G)) $start $((39 * G)) 0 0 $((39 * G)) part xfs
play
if [[ $rc -ne 0 && -z $writes && $out == *"The tools it needs are installed"* && $out == *"xfs_growfs"* ]]; then
  ok "6. a missing tool: the run stops naming it and writes nothing"
else bad "6. $rc [$writes] ${out: -1500}"; fi
exit "$fail"
