---
title: Create the c1 node VMs on Proxmox from code
status: draft
kind: automated
trigger: on request; at a lab rebuild; to add or resize a node
runner: an agent lane, through the owner's Mac
outcome: template 9000 from the pinned AlmaLinux 10 cloud image, and nodes 200 (control plane) and 201 (worker, with an empty data disk) running on VNet prod with fixed addresses and the controller's SSH key
needs: the controller from set-up-lab-controller.md; the lab network from set-up-lab-network-and-firewall.md; the iac@pve!apply token file
private-values: [proxmox_node_name, nodes, node_ssh_public_key]
files: [hosts/terraform/home/k8s/]
last-tested:
superseded-by:
---

# Create the c1 node VMs on Proxmox

**Status:** draft. `hosts/terraform/home/k8s` was planned and applied against the home lab from the owner's Mac ([hosts/terraform/README.md](../../hosts/terraform/README.md#run-one-folder)); this runbook is written from that code on 2026-11-08 and has not been run as written.

```mermaid
flowchart LR
  i["pinned AlmaLinux 10<br/>cloud image (sha256)"] --> t["template 9000"] --> cp["VM 200<br/>control plane"]
  t --> wk["VM 201<br/>worker + data disk"]
  cp --> p["VNet prod<br/>gateway + DNS = .1"]
  wk --> p
```

## Before you start

- `tofu plan` in `hosts/terraform/home/network` shows no changes: VNet `prod` exists.
- OPNsense is up on VNet `prod`'s `.1`: the nodes use it as gateway and DNS server.
- `hosts/terraform/home/k8s/home.tfvars` holds the real node names (STD-0001), VM IDs, sizes and addresses, and the public half of the controller's node key ([Set up the lab controller](set-up-lab-controller.md) step 5).
- `PROXMOX_VE_ENDPOINT` and `PROXMOX_VE_API_TOKEN` are set in the shell.

## Steps

1. Plan and apply.

   ```sh
   cd hosts/terraform/home/k8s
   tofu init -backend-config="path=$HOME/.local/state/central-hub/home-k8s.tfstate"
   tofu plan -var-file=home.tfvars -out=k8s.tfplan
   tofu apply k8s.tfplan
   ```

   why: the run folder downloads the pinned image to the host, checks its SHA-256, makes template 9000, and clones one full VM per entry in `nodes` into pool `k8s` (spec `2026-10-home-lab-and-c1`, parts 5 and 6). cloud-init gives each node its fixed address, the `.1` gateway and DNS server, and user `almalinux` with the controller's key.
   expect: the apply ends with no error; output `node_vm_ids` lists 200 and 201.

2. Check from the controller.

   ```sh
   tofu plan -var-file=home.tfvars           # "No changes."
   ssh -i ~/.ssh/central-hub-c1 -J root@<host address> almalinux@<node address> hostname
   ```

   why: the spec's first acceptance check is a clean second plan; SSH through the host is how Ansible reaches the nodes (the inventory's `ansible_ssh_common_args`, [D-0022](../decisions/0022-reach-clusters-by-ssh-now-and-keep-admin-kubeconfigs-for-break-glass.md)).
   expect: no changes; each node prints its STD-0001 name.

## Resize a node's CPU

When apps on the worker cannot be scheduled for lack of CPU (a pod stays `Pending` with "Insufficient cpu"), measure first, then add a vCPU.

1. Read the numbers. `kubectl describe node <worker>` shows the CPU requested against the CPU the node has, and `kubectl top node` the real use. On 2026-11-23 the worker had 1990m of 2000m requested while real use was about 16%, so lowering requests (central-hub #931) came before adding a core.
   why: requests are what the scheduler counts, so a node can be full with idle cores; a core costs the host, a lower request costs nothing.
   expect: requested near 100% with real use far lower means fix the requests first.
2. Read how many cores the Proxmox host has free. From the agent box, read-only: the host's node status (`/nodes/<node>/status`, `cpuinfo.cpus`) and each running guest's `cpus` in `/nodes/<node>/qemu`, summed. Pick the new core count from that figure; this runbook does not fix one.
   why: the guests share the host's threads, so the sum of their cores should stay near or under the host's.
3. Set `cores` for the worker in the private `home.tfvars`, and `qm set <vmid> --cores <n>` on the host.
   why: the real node entries live only in the private file (see "Afterwards"); the VM's CPU type is `host` and no CPU hotplug is set on these VMs, so the new count applies only after a full stop and start.
4. Stop and start the worker VM from Proxmox (a guest shutdown, then start).
   why: every app on the single worker is down while it restarts, a few minutes for the guest's shutdown and boot, and its pods return by themselves. Do it when nobody is using the apps.
   expect: `kubectl get nodes` shows the worker `Ready` with the new CPU count in `kubectl describe node`; `tofu plan -var-file=home.tfvars` shows no changes.

A second worker is not the way to add CPU here: the 200 GB data disk, the local-path volumes and Keycloak's database sit on the first worker.

## Grow a node's OS disk

When a node's `ephemeral-storage` runs low (`DiskPressure`, or the kubelet evicting pods), give its OS disk more room in two parts: the VM's disk, then the guest's partition and filesystem. Neither part reboots the node.

1. Raise `disk_gb` for the node in the private `home.tfvars`, then `tofu plan -var-file=home.tfvars`.
   why: the provider resizes `scsi0` in place while the VM runs. Proxmox only grows a disk, so never lower the number.
   expect: one in-place update whose only change is the node's `disk[0].size`. Any other change (a key, cores, memory, a replace) means the private file has drifted from the live VM: fix that first.
2. `tofu apply` that plan.
   expect: the Proxmox config shows the new `scsi0` size and the node's uptime keeps counting. The guest now sees a bigger disk with the new room unallocated.
3. From the agent box: `c1-ansible check grow-root`, then `c1-ansible apply grow-root <clearance id>` ([set-up-the-agent-box.md](set-up-the-agent-box.md), "The `grow-root` name").
   why: it runs on every node, one at a time, and grows only where there is room: the partition with `growpart`, the LVM physical and logical volume when `/` is on LVM, then the filesystem with `xfs_growfs` or `resize2fs`.
   expect: `check` prints each node's `grow-root: before:` line and what would grow, and changes nothing. `apply` ends each node with `grow-root: PASS: / fills the disk's room`, and `kubectl describe node` then shows the larger `ephemeral-storage` with `DiskPressure=False`.

## If it fails

- The image download fails its checksum: the pinned build was removed upstream. Pin a newer build and its sha256 in `variables.tf` by STD-0003, in a PR.
- A node can't be reached: check in the Proxmox console that cloud-init set the address, and that OPNsense routes mgmt to prod.
- To start over: `tofu destroy -var-file=home.tfvars` in this folder removes the nodes and the template, nothing else. The worker's data disk goes with it.

## Afterwards

Set `last-tested`. If you changed a size or an address, the change is in `home.tfvars` only; nothing goes in git.

## Related

- [Rebuild the home lab from bare metal](rebuild-home-lab-from-scratch.md).
- [hosts/terraform/README.md](../../hosts/terraform/README.md). [STD-0001](../standards/0001-names.md): node names. [STD-0003](../standards/0003-version-choice.md): version pins.
