# c1 storage and backups

An app that must remember something, such as Grafana's dashboards or Jellyfin's library, asks for a **volume**. On c1 each volume is a plain folder on the worker's **data disk**. Nothing copies it to a second machine while it runs. The copies are the backups.

![A volume is a folder on the worker VM's data disk; a pod mounts a claim, the local-path StorageClass and its provisioner make the folder, and backups copy it](images/c1-data.svg)

The claim and folder names in the drawing are examples. Each folder is named `<namespace>/<claim>` by the provisioner's settings in `hosts/kubernetes/home/c1/apps/local-path/values.yaml`.

## The words

| Word | What it is | On c1 |
|---|---|---|
| **VM disk** | A disk image that Proxmox gives a VM. | The worker has a second disk just for app data. Ansible formats it as ext4 and mounts it at `/var/lib/c1-data` (`hosts/ansible/roles/k8s_storage/defaults/main.yml`). |
| **StorageClass** | A kind of storage the cluster offers. A claim that names no class gets the default class ([Kubernetes: Storage Classes](https://kubernetes.io/docs/concepts/storage/storage-classes/)). | One class, `local-path`, the default. It keeps a volume's folder when its claim is deleted (`Retain`), and uses only nodes labelled `central-hub/data-disk=true` ([Move c1's volume provisioner to Argo CD](../runbooks/move-local-path-to-argo-cd.md)). |
| **PersistentVolumeClaim (PVC)** | An app's request for storage: how much, and of which class ([Kubernetes: Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)). | Grafana, Prometheus, Loki, Jellyfin and OpenBao each have claims. |
| **PersistentVolume (PV)** | One real piece of storage, bound to one claim. | A folder under `/var/lib/c1-data/local-path` on the worker. |
| **Provisioner** | The program that makes a volume when a claim asks for one. | The Local Path Provisioner, pinned by digest, Apache-2.0 (D-0051). |
| **Mount** | Where a volume appears inside a container, as a folder. | Set in each app's chart. |

## Why local-path and not Ceph

**Ceph** is storage spread across many machines. Its monitors keep the map of the cluster, and its OSD daemons store the data as objects and keep copies on other machines ([Ceph: The Ceph Storage Cluster](https://docs.ceph.com/en/latest/architecture/storage-cluster/)). Proxmox's guide asks for at least three servers for a Proxmox and Ceph cluster ([Proxmox: Deploy Hyper-Converged Ceph Cluster](https://pve.proxmox.com/wiki/Deploy_Hyper-Converged_Ceph_Cluster)). The lab has one Proxmox host ([architecture.md](../architecture.md)), so Ceph would have no other machine to copy to.

| | local-path, as c1 has it | Ceph |
|---|---|---|
| Machines needed | one | at least three |
| A disk dies | its volumes are lost until a backup is restored | the data stays on the other copies |
| Parts to run | one small pod | monitors, managers and OSDs on every machine |
| Fits one Proxmox host | yes | no |

## Copies, and how to swap it

- **The risk.** A volume lives on one node's disk, so losing that disk loses everything since the last backup (D-0051, Consequences).
- **The copies.** The nightly Proxmox backup of the VM, and restic snapshots of every volume folder and of etcd, with a weekly restore test ([Back up c1 off the box](../runbooks/back-up-c1-off-box.md)). Off-site copies go to one Azure Blob container with restic (D-0033). OpenBao's own Raft snapshots are covered on [Secrets and the VPS](secrets-and-vps.md).
- **The proof.** A dev rebuild puts prod's newest volume snapshot on dev's data disk, so every dev rebuild proves the volumes come back ([Rebuild one cluster's Kubernetes layer](../runbooks/rebuild-k8s-layer-with-one-command.md#restore-on-dev)).
- **The swap.** Apps name only a claim and, at most, the class name. To move to other storage, make a new class, restore the backups into claims of that class, and change the class name in the app, or nothing if the new class becomes the default (D-0051, Exit path). Ceph becomes an option only when the lab has three machines.

## Sources

- In this repository: D-0033 and D-0051 in [decisions/](../decisions/README.md), [Move c1's volume provisioner to Argo CD](../runbooks/move-local-path-to-argo-cd.md), [Back up c1 off the box](../runbooks/back-up-c1-off-box.md), `hosts/ansible/roles/k8s_storage/defaults/main.yml` and `hosts/kubernetes/home/c1/apps/local-path/values.yaml`.
- Upstream: Kubernetes [Persistent Volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/) and [Storage Classes](https://kubernetes.io/docs/concepts/storage/storage-classes/); Ceph [The Ceph Storage Cluster](https://docs.ceph.com/en/latest/architecture/storage-cluster/); Proxmox [Deploy Hyper-Converged Ceph Cluster](https://pve.proxmox.com/wiki/Deploy_Hyper-Converged_Ceph_Cluster).
