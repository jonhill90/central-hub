# Lab overview

The lab is one Proxmox host at home. On it, a firewall VM splits the lab into VLANs, the Kubernetes cluster c1 runs the apps, and an agent box applies every change from this repository. A small VPS outside the home runs a few apps of its own. This page draws all of it, says what c1 is made of, and marks the places where one failure stops a lot.

![What runs where: the Proxmox host with the firewall, remote access, agent box, dev cluster, backup disk and the c1 cluster with its apps, plus the VPS outside](images/lab-overview.svg)

## What each part does

| Part | What it does | Read more |
|---|---|---|
| Proxmox host | One machine at home that runs every lab VM and container. Its network is split into VLANs: 10 prod, 20 QA and stage, 30 dev, 50 management. | [architecture.md](../architecture.md), [STD-0002](../standards/0002-ip-address-plan.md) |
| Firewall VM | OPNsense routes and filters traffic between the VLANs, and answers the lab's DNS names (D-0040). | [Set up the lab network and firewall](../runbooks/set-up-lab-network-and-firewall.md), [Set up lab DNS](../runbooks/set-up-lab-dns.md) |
| Remote-access container | A tailnet device that routes the owner's devices into the lab from anywhere (D-0043). | [DNS and Tailscale](dns-and-tailscale.md), [Set up the tailnet client](../runbooks/set-up-tailnet-client-in-ct-900.md) |
| c1 | The prod Kubernetes cluster: one control plane and one worker. Argo CD on it reads this repository and installs every app. | [What c1 is made of](#what-c1-is-made-of), [Argo CD and Ansible](argo-cd-and-ansible.md) |
| Sign-in and secrets | Keycloak signs people in to Grafana, Argo CD and Jellyfin, each through its own client. OpenBao is the secrets store inside the cluster, and External Secrets turns its entries into the Secrets the apps read. | [Keycloak realms](keycloak-realms.md), [Secrets and the VPS](secrets-and-vps.md) |
| Agent box | The VM the agents work from. Each job, such as a rebuild, runs through its own wrapper with fixed arguments, and the agents can't read the keys themselves. | [Set up the agent box](../runbooks/set-up-the-agent-box.md) |
| Dev cluster | A copy of c1 on VLAN 30 that the box builds from code, fills with prod's newest backup and tears down, to prove a change before prod. | [Rebuild one cluster's Kubernetes layer](../runbooks/rebuild-k8s-layer-with-one-command.md) |
| CI runner, desktop | Two VMs on VLAN 30 with no lab keys: one runs CI jobs, the other is the owner's remote desktop. | [Set up the CI runner](../runbooks/set-up-the-ci-runner.md), [Set up the desktop](../runbooks/set-up-the-desktop.md) |
| Backups | Every night the Proxmox backup job copies the lab's guests to the host's backup HDD. The restic snapshots of c1's etcd and volumes, with a weekly restore test, are set to go to the same HDD; the runbook's `last-tested` line says where that target has been tested. | [c1 storage and backups](c1-storage-and-backups.md), [Back up c1 off the box](../runbooks/back-up-c1-off-box.md) |
| VPS app host | A rented server outside the home. Its apps run in one Docker Compose project behind tailnet-only Caddy (D-0032), and nothing new listens on a public address (D-0046). | [Secrets and the VPS](secrets-and-vps.md), [Set up the VPS app host](../runbooks/set-up-the-vps-app-host.md) |

## What c1 is made of

c1 runs on two virtual machines on the one Proxmox host: a **control plane** that runs the cluster, and a **worker** that runs the apps. Every app runs in **pods**, and each pod sits in a **namespace** that groups it with its own parts.

![c1 drawn as two VMs: a control plane with the API server, etcd, scheduler and controller-manager, and a worker whose kubelet starts pods in the media, logging and monitoring namespaces on one data disk](images/c1-parts.svg)

| Word | What it is | On c1 |
|---|---|---|
| **Node** | One machine that Kubernetes runs pods on, a VM or a physical machine ([Kubernetes: Nodes](https://kubernetes.io/docs/concepts/architecture/nodes/)). | Two VMs on VLAN 10, one with role `control-plane` and one with role `worker`. The real names stay private. |
| **Control plane** | The API server, etcd, the scheduler and the controller-manager ([Kubernetes Components](https://kubernetes.io/docs/concepts/overview/components/)). | One VM. kubeadm's taint keeps app pods off it, because c1 has a worker (the `k8s_control_plane` role). |
| **API server** | The front door. Every change, from `kubectl` or Argo CD, goes through it. | Built by [Build a single-node kubeadm cluster by hand](../runbooks/build-kubeadm-cluster.md). |
| **etcd** | The store that holds every object the API server knows. | On the control-plane VM, snapshotted every night ([Back up c1 off the box](../runbooks/back-up-c1-off-box.md)). |
| **kubelet** | The agent on each node. It asks the container runtime to start the pods the API server gives that node. | On both VMs, with containerd as the runtime. |
| **Pod** | The smallest unit Kubernetes runs: one or more containers that share an address and storage ([glossary](../glossary.md)). | Each pod gets an address from Cilium. |
| **Namespace** | A named group of objects inside one cluster ([Kubernetes: Namespaces](https://kubernetes.io/docs/concepts/overview/working-with-objects/namespaces/)). | One per job; Argo CD makes each app's from `hosts/kubernetes/home/c1/root/values.yaml`, and the Ansible roles make the rest. |

c1's namespaces: `kube-system` (Kubernetes' own parts, Cilium, metrics-server), `argocd`, `gateway` (the shared Gateway, D-0021), `cert-manager`, `identity` (Keycloak), `external-secrets`, `openbao`, `local-path-storage`, `monitoring` (Prometheus, Grafana, Alertmanager), `logging` (Loki, Alloy), `alerts` (ntfy, D-0053) and `media` (Jellyfin, D-0052).

**How a change reaches a pod.** The API server takes the change and writes it to etcd. The scheduler sees a pod with no node and picks the worker. The worker's kubelet sees the pod, and containerd pulls the image by digest (D-0054) and starts it. The controller-manager keeps checking, so if the pod dies a new one is started.

## Where one failure stops a lot

Red marks a part with no second copy today.

![The lab's connections with the four parts that have no second copy marked 1 to 4](images/whole-lab.svg)

1. **The one host.** Every VM and container in the lab runs on one Proxmox node ([architecture.md](../architecture.md), D-0047). If it is down, the whole lab is down.
2. **The data disk.** A local-path volume lives on one node's disk, so losing that disk loses the data since the last backup (D-0051, Consequences). [c1 storage and backups](c1-storage-and-backups.md) explains why.
3. **The backups sit in the same machine.** The nightly Proxmox backup is on the host's backup HDD, and the restic repository is set to go there too ([Back up c1 off the box](../runbooks/back-up-c1-off-box.md)). A fire or theft that takes the host takes the copies too; D-0033 names the off-site target.
4. **One control plane.** c1 has one control-plane VM, which holds the API server and etcd. Every change to the cluster goes through it, and the backup runbook snapshots etcd every night.

## Sources

- In this repository: [architecture.md](../architecture.md), [STD-0002](../standards/0002-ip-address-plan.md) (the Home VLANs table), the runbooks linked above, and decisions D-0017, D-0021, D-0032, D-0033, D-0040, D-0043, D-0046, D-0047, D-0050 to D-0054 in [decisions/](../decisions/README.md).
- Upstream: Kubernetes [Components](https://kubernetes.io/docs/concepts/overview/components/), [Nodes](https://kubernetes.io/docs/concepts/architecture/nodes/), [Pods](https://kubernetes.io/docs/concepts/workloads/pods/) and [Namespaces](https://kubernetes.io/docs/concepts/overview/working-with-objects/namespaces/).
- No address, hostname or zone is drawn or named (CLAUDE.md rule 4).
