#!/bin/bash
# Grow a node's root file system into free space on its disk, in place, with the tools the AlmaLinux 10 GenericCloud
# image already has (growpart from cloud-utils-growpart, lvm2 when the root is on LVM, xfs_growfs or resize2fs). It
# installs nothing. Run by playbooks/k8s-grow-root.yml as root on each node:
#   grow-root.sh plan    reads only: prints the sizes and what apply would grow; it changes nothing (growpart --dry-run).
#   grow-root.sh apply   grows only what plan finds: the partition when the disk has unallocated space after it, then on
#                        LVM the physical volume and the root logical volume, then the file system when it is smaller
#                        than its device. A second run finds nothing and changes nothing. It prints "grow-root: changed"
#                        only when it grew something.
# The root must be xfs or ext4 on a disk partition, or on a logical volume whose volume group has one physical volume;
# anything else stops with the reason and changes nothing. Only device names and sizes are printed.
set -euo pipefail
export LC_ALL=C
mode=${1:-}
[[ $mode == plan || $mode == apply ]] || { echo "usage: grow-root.sh plan|apply" >&2; exit 2; }
sys=${GROW_ROOT_SYS:-/sys}
# A file system this much smaller than its device is grown; less is the geometry's rounding (xfs keeps a partial
# allocation group off), which xfs_growfs would never take, so the run stays idempotent.
slack=$((64 * 1024 * 1024))

die() { echo "grow-root: $*" >&2; exit 1; }
human() { numfmt --to=iec-i --suffix=B "$1"; }
devsize() { blockdev --getsize64 "$1"; }
fssize() { # <fstype> <device>: the file system's own size in bytes, from its superblock
  local bs n
  if [[ $1 == xfs ]]; then
    read -r bs n < <(xfs_info / | sed -nE 's/^data +=.*bsize=([0-9]+) +blocks=([0-9]+).*/\1 \2/p')
  else
    bs=$(tune2fs -l "$2" | sed -nE 's/^Block size: +([0-9]+)$/\1/p')
    n=$(tune2fs -l "$2" | sed -nE 's/^Block count: +([0-9]+)$/\1/p')
  fi
  [[ ${bs:-} =~ ^[0-9]+$ && ${n:-} =~ ^[0-9]+$ ]] || die "could not read the size of the $1 file system on /"
  echo $((bs * n))
}

src=$(findmnt -n -o SOURCE /)
fstype=$(findmnt -n -o FSTYPE /)
[[ $fstype == xfs || $fstype == ext4 ]] || die "the root file system is $fstype; only xfs and ext4 are grown"
kind=$(lsblk -dno TYPE "$src" | tr -d ' ') || die "the root's source $src is not a block device"
lv='' vg='' pv=''
case $kind in
  part) part=$src ;;
  lvm)
    lv=$src
    vg=$(lvs --noheadings -o vg_name "$lv" | tr -d ' ')
    [[ -n $vg ]] || die "could not find the volume group of $lv"
    mapfile -t pvlist < <(pvs --noheadings -o pv_name -S "vg_name=$vg" | tr -d ' ' | sed '/^$/d')
    [[ ${#pvlist[@]} -eq 1 ]] || die "volume group $vg has ${#pvlist[@]} physical volumes; grow it by hand"
    pv=${pvlist[0]}
    part=$pv ;;
  *) die "the root is on a $kind device; only a partition or an LVM logical volume is grown" ;;
esac

# The partition that holds the root (or its physical volume), and its disk. A physical volume on a whole disk has
# no partition to grow.
partnum='' disk=''
if [[ $(lsblk -dno TYPE "$part" | tr -d ' ') == part ]]; then
  pname=$(basename "$(readlink -f "$part")")
  partnum=$(cat "$sys/class/block/$pname/partition")
  disk=/dev/$(lsblk -dno PKNAME "$part" | tr -d ' ')
  [[ $partnum =~ ^[0-9]+$ && $disk != /dev/ ]] || die "could not find the disk and number of partition $part"
  command -v growpart >/dev/null || die "growpart (cloud-utils-growpart) is not on this node; this playbook installs nothing"
fi

part_plan() { # prints "grow" when the disk has space after the partition, "full" when not
  [[ -n $partnum ]] || { echo full; return; }
  local out rc=0
  out=$(growpart --dry-run "$disk" "$partnum" 2>&1) || rc=$?
  if [[ $rc -eq 0 && $out == *CHANGE:* && $out != *NOCHANGE* ]]; then echo grow
  elif [[ $out == *NOCHANGE* ]]; then echo full
  else die "growpart --dry-run $disk $partnum failed (exit $rc)"; fi
}
pv_gap() { # bytes the physical volume could take from its device
  local p d
  read -r p d < <(pvs --noheadings --units b --nosuffix -o pv_size,dev_size "$pv")
  echo $((d - p))
}
vg_free() { # bytes free in the volume group, and its extent size
  vgs --noheadings --units b --nosuffix -o vg_free,vg_extent_size "$vg"
}
report() { # <BEFORE|AFTER>
  local line f
  line="grow-root: $1 / ($fstype on $src) file system $(human "$(fssize "$fstype" "$src")"), device $(human "$(devsize "$src")")"
  [[ -n $disk ]] && line+=", disk $disk $(human "$(devsize "$disk")")"
  if [[ -n $vg ]]; then read -r f _ < <(vg_free); line+=", volume group $vg free $(human "$f")"; fi
  echo "$line"
}

echo "grow-root: root $src ($kind, $fstype)${disk:+, partition $partnum of $disk}${vg:+, volume group $vg on $pv}"
report BEFORE
pplan=$(part_plan)
lvplan=''
if [[ -n $lv ]]; then
  lvplan=full
  read -r free extent < <(vg_free)
  if [[ $pplan == grow || $(pv_gap) -ge $extent || $free -ge $extent ]]; then lvplan=grow; fi
fi
fsgap=$(( $(devsize "$src") - $(fssize "$fstype" "$src") ))
fsplan=full
if [[ $pplan == grow || $lvplan == grow || $fsgap -gt $slack ]]; then fsplan=grow; fi
echo "grow-root: plan: partition ${pplan}${lv:+, logical volume $lvplan}, file system $fsplan"

if [[ $pplan == full && $lvplan != grow && $fsplan == full ]]; then
  echo "grow-root: nothing to grow"; exit 0
fi
if [[ $mode == plan ]]; then echo "grow-root: apply would grow it"; exit 0; fi

changed=''

if [[ $pplan == grow ]]; then
  growpart "$disk" "$partnum" >/dev/null || die "growpart $disk $partnum failed"
  echo "grow-root: grew partition $partnum of $disk"; changed=1
fi
if [[ -n $lv ]]; then
  read -r _ extent < <(vg_free)
  if [[ $(pv_gap) -ge $extent ]]; then
    pvresize "$pv" >/dev/null || die "pvresize $pv failed"
    echo "grow-root: grew physical volume $pv"; changed=1
  fi
  read -r free extent < <(vg_free)
  if [[ $free -ge $extent ]]; then
    lvextend -l +100%FREE "$lv" >/dev/null || die "lvextend $lv failed"
    echo "grow-root: grew logical volume $lv"; changed=1
  fi
fi
if [[ $(( $(devsize "$src") - $(fssize "$fstype" "$src") )) -gt $slack ]]; then
  if [[ $fstype == xfs ]]; then xfs_growfs / >/dev/null || die "xfs_growfs / failed"
  else resize2fs "$src" >/dev/null 2>&1 || die "resize2fs $src failed"; fi
  echo "grow-root: grew the $fstype file system on /"; changed=1
fi
report AFTER
if [[ -n $changed ]]; then echo "grow-root: changed"; else echo "grow-root: nothing grew"; fi
