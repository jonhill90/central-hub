#!/usr/bin/env bash
# playbooks/proxmox-gpu.yml's REPORT task, run with ansible-playbook on fake values that stand in for what the five read tasks
# register (lspci -Dnnk with RTX 3060 + audio + iGPU + non-GPU devices + poisoned names/serials, sysfs IOMMU groups, /proc/cmdline,
# /proc/modules, and pvesm status with standard + custom local + remote pools):
#   1. It prints one line per display/audio PCI device, per GPU IOMMU group member count, per cmdline IOMMU flag, per VFIO module
#      and per local storage pool, with sizes in GiB and custom local pool names masked as `custom`.
#   2. No hostname, IP, path, serial number, PCI description string or custom private pool name reaches the output.
#   3. With IOMMU disabled (no sysfs iommu_group entries) and missing modules, PCI devices report `iommu none` and modules `absent`.
#   4. playbooks/proxmox-gpu.yml passes check-check-mode.py (every check_mode: false task is read-only) and check_hosts.py.
#   5. proxmox-host.sh registers `gpu` and its exact allowlist accepts every emitted report line while rejecting hostnames, IPs,
#      paths, serial numbers, custom storage pool names and arbitrary text.
# Usage: .github/hosts-check/tests/test_proxmox_gpu_report.sh   (needs ansible-playbook and python3 with PyYAML)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
fail=0

python3 -I - "$root/hosts/ansible/playbooks/proxmox-gpu.yml" "$t/p1.yml" "$t/p2.yml" <<'PY'
import sys, yaml
tasks = yaml.safe_load(open(sys.argv[1]))[0]["tasks"]
report = next(x for x in tasks if x["name"] == "gpu | REPORT")

pci_lines = [
    "0000:00:00.0 Host bridge [0600]: Intel Corporation Device [8086:4660] (rev 02)",
    "\tSubsystem: SecretVendor secret-board.example [1043:8694]",
    "\tKernel driver in use: skl_uncore",
    "0000:00:02.0 VGA compatible controller [0300]: Intel Corporation UHD Graphics 770 [8086:4680] (rev 0c)",
    "\tDeviceName: Onboard - Video SN987654321",
    "\tSubsystem: SecretVendor [1043:8694]",
    "\tKernel driver in use: i915",
    "\tKernel modules: i915",
    "0000:01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GA106 [GeForce RTX 3060 Lite Hash Rate] [10de:2504] (rev a1)",
    "\tSubsystem: eVGA.com. Corp. GA106 [3842:3657]",
    "\tKernel driver in use: vfio-pci",
    "\tKernel modules: nvidiafb, nouveau",
    "0000:01:00.1 Audio device [0403]: NVIDIA Corporation GA106 High Definition Audio Controller [10de:228e] (rev a1)",
    "\tSubsystem: eVGA.com. Corp. [3842:3657]",
    "\tKernel driver in use: vfio-pci",
    "\tKernel modules: snd_hda_intel",
    "0000:02:00.0 3D controller [0302]: NVIDIA Corporation Device [10DE:2504] (rev a1)",
    "\tKernel modules: nouveau",
    "0000:03:00.0 Display controller [0380]: Example Corp [1234:abcd]",
    "\tKernel driver in use: custom_weird_drv",
]
iommu_lines = [
    "0000:00:00.0 0",
    "0000:00:02.0 1",
    "0000:01:00.0 13",
    "0000:01:00.1 13",
    "0000:02:00.0 14",
    "0000:02:00.1 14",
    "0000:02:00.2 14",
    "0000:03:00.0 2",
]
cmdline = "BOOT_IMAGE=/boot/vmlinuz-6.8.12 root=/dev/mapper/pve-root ro quiet intel_iommu=on iommu=pt host=pve-secret.example ip=192.0.2.10"
modules_lines = [
    "vfio_pci 16384 2 - Live 0xffffffffc0000000",
    "vfio_pci_core 86016 1 vfio_pci, Live 0xffffffffc0010000",
    "vfio_iommu_type1 49152 1 - Live 0xffffffffc0020000",
    "vfio 61440 3 vfio_pci_core,vfio_iommu_type1,vfio_pci, Live 0xffffffffc0030000",
    "i915 3915776 0 - Live 0xffffffffc0040000",
]
storage_lines = [
    "Name                 Type     Status           Total            Used       Available        %",
    "local                 dir     active        98497780        14528924        78919308   14.75%",
    "local-lvm         lvmthin     active       858993459       201326592       657666867   23.44%",
    "local-zfs         zfspool     active      1953514584       512000000      1441514584   26.21%",
    "secret-nvme-pool  lvmthin     active      1953514584       104857600      1848656984    5.37%",
    "private-btrfs       btrfs   inactive               0               0               0    0.00%",
    "nas-private.example   nfs     active      4000000000      1000000000      3000000000   25.00%",
]
facts1 = {
    "gpu_pci": {"stdout_lines": pci_lines},
    "gpu_iommu": {"stdout_lines": iommu_lines},
    "gpu_cmdline": {"stdout": cmdline},
    "gpu_modules": {"stdout_lines": modules_lines},
    "gpu_storage": {"stdout_lines": storage_lines},
}
play1 = [{"hosts": "localhost", "connection": "local", "gather_facts": False,
          "tasks": [{"name": "fake", "ansible.builtin.set_fact": facts1}, report]}]
yaml.safe_dump(play1, open(sys.argv[2], "w"))

facts2 = {
    "gpu_pci": {"stdout_lines": [
        "0000:01:00.0 VGA compatible controller [0300]: NVIDIA Corporation [10de:2504] (rev a1)",
        "\tKernel driver in use: nouveau",
        "0000:01:00.1 Audio device [0403]: NVIDIA Corporation [10de:228e] (rev a1)",
        "\tKernel driver in use: snd_hda_intel",
    ]},
    "gpu_iommu": {"stdout_lines": []},
    "gpu_cmdline": {"stdout": "BOOT_IMAGE=/boot/vmlinuz ro quiet"},
    "gpu_modules": {"stdout_lines": ["nouveau 2990080 0 - Live 0x0"]},
    "gpu_storage": {"stdout_lines": ["Name Type Status Total Used Available %",
                                     "local dir active 104857600 10485760 94371840 10.00%"]},
}
play2 = [{"hosts": "localhost", "connection": "local", "gather_facts": False,
          "tasks": [{"name": "fake", "ansible.builtin.set_fact": facts2}, report]}]
yaml.safe_dump(play2, open(sys.argv[3], "w"))
PY

out1=$(ANSIBLE_NOCOLOR=1 ANSIBLE_CALLBACK_RESULT_FORMAT=yaml ansible-playbook -i localhost, "$t/p1.yml" 2>&1 || true)
want1='pci 0000:00:02.0 class 0300 id 8086:4680 driver i915 iommu 1
pci 0000:01:00.0 class 0300 id 10de:2504 driver vfio-pci iommu 13
pci 0000:01:00.1 class 0403 id 10de:228e driver vfio-pci iommu 13
pci 0000:02:00.0 class 0302 id 10de:2504 driver none iommu 14
pci 0000:03:00.0 class 0380 id 1234:abcd driver other iommu 2
iommu group 1 members 1
iommu group 2 members 1
iommu group 13 members 2
iommu group 14 members 3
cmdline intel_iommu on
cmdline amd_iommu off
cmdline iommu_pt on
module vfio loaded
module vfio_pci loaded
module vfio_iommu_type1 loaded
storage local dir active total_gib 93 used_gib 13 avail_gib 75
storage local-lvm lvmthin active total_gib 819 used_gib 192 avail_gib 627
storage local-zfs zfspool active total_gib 1863 used_gib 488 avail_gib 1374
storage custom lvmthin active total_gib 1863 used_gib 100 avail_gib 1763
storage custom btrfs inactive total_gib 0 used_gib 0 avail_gib 0'
got1=$(grep -E '^ +(pci|iommu|cmdline|module|storage) ' <<<"$out1" | sed -E 's/^ +//')
if [[ $got1 == "$want1" ]]; then
  ok "1. the report prints PCI devices, GPU IOMMU group counts, cmdline flags, VFIO modules and local storage in GiB"
else
  bad "1. mismatch:\n--- want ---\n$want1\n--- got ---\n$got1"
fi

if ! grep -qiE 'secret|192\.0\.2\.10|SN987654321|pve-secret|nas-private|private-btrfs|GeForce|NVIDIA|eVGA|custom_weird_drv|skl_uncore|/boot|/dev' <<<"$got1"; then
  ok "2. no hostname, IP, path, serial, PCI description or custom pool name reaches the report"
else
  bad "2. private text leaked: $got1"
fi

out2=$(ANSIBLE_NOCOLOR=1 ANSIBLE_CALLBACK_RESULT_FORMAT=yaml ansible-playbook -i localhost, "$t/p2.yml" 2>&1 || true)
want2='pci 0000:01:00.0 class 0300 id 10de:2504 driver nouveau iommu none
pci 0000:01:00.1 class 0403 id 10de:228e driver snd_hda_intel iommu none
cmdline intel_iommu off
cmdline amd_iommu off
cmdline iommu_pt off
module vfio absent
module vfio_pci absent
module vfio_iommu_type1 absent
storage local dir active total_gib 100 used_gib 10 avail_gib 90'
got2=$(grep -E '^ +(pci|iommu|cmdline|module|storage) ' <<<"$out2" | sed -E 's/^ +//')
if [[ $got2 == "$want2" ]]; then
  ok "3. IOMMU-disabled host reports iommu none, off flags and absent VFIO modules"
else
  bad "3. mismatch:\n--- want ---\n$want2\n--- got ---\n$got2"
fi

if python3 "$root/.github/hosts-check/check-check-mode.py" "$root" playbooks/proxmox-gpu.yml >/dev/null \
   && python3 "$root/.github/hosts-check/check_hosts.py" "$root" >/dev/null; then
  ok "4. playbooks/proxmox-gpu.yml passes check-check-mode.py and check_hosts.py"
else
  bad "4. check-check-mode.py or check_hosts.py failed"
fi

if python3 -I - "$root/hosts/ansible/roles/agent_box/files/proxmox-host.sh" "$got1" "$got2" <<'PY'
import re, sys
wrapper = open(sys.argv[1]).read()
assert re.search(r'^declare -A jobs=.*\[gpu\]=playbooks/proxmox-gpu\.yml[ )]', wrapper, re.M), "gpu not registered in jobs"
m = re.search(r'if \[\[ \$job == gpu \]\]; then.*?ok = \[re\.compile\(p\) for p in \((.*?)\)\]', wrapper, re.S)
assert m, "gpu allowlist block not found in proxmox-host.sh"
pats = [re.compile(p) for p in re.findall(r'r"([^"]+)"', m.group(1))]
assert len(pats) == 5, f"expected 5 regexes, got {len(pats)}"
for label, block in (("got1", sys.argv[2]), ("got2", sys.argv[3])):
    lines = [l for l in block.splitlines() if l.strip()]
    assert lines, f"{label} empty"
    for l in lines:
        assert any(p.fullmatch(l) for p in pats), f"{label} rejected by allowlist: {l!r}"
bad_lines = [
    "pve-secret.example",
    "192.0.2.10",
    "198.51.100.2",
    "/sys/bus/pci/devices/0000:01:00.0",
    "pci 0000:01:00.0 class 0300 id 10de:2504 driver vfio-pci iommu 13 SN123456",
    "pci 0000:01:00.0 class 0300 id 10de:2504 driver custom_drv iommu 13",
    "pci 0000:01:00.0 class 0600 id 8086:4660 driver none iommu 0",
    "iommu group 13 members 2 /dev/vfio/13",
    "cmdline intel_iommu on root=/dev/mapper/pve-root",
    "cmdline custom_arg on",
    "module custom_mod loaded",
    "storage secret-nvme lvmthin active total_gib 1000 used_gib 10 avail_gib 990",
    "storage local nfs active total_gib 1000 used_gib 10 avail_gib 990",
    "storage local dir active total_gib 93 used_gib 13 avail_gib 75 extra",
]
for b in bad_lines:
    assert not any(p.fullmatch(b) for p in pats), f"poisoned line accepted: {b!r}"
PY
then
  ok "5. proxmox-host.sh registers gpu and its allowlist accepts all report lines while rejecting hostnames, IPs, paths, serials and custom pools"
else
  bad "5. proxmox-host.sh gpu registration or allowlist check failed"
fi

exit "$fail"
