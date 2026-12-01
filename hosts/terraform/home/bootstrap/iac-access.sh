#!/bin/sh
# Bootstrap, run once as root on the Proxmox host, before the first tofu run. Safe to run again.
# It creates what Terraform needs in order to log in, plus the pools Terraform puts machines in:
#   - group iac, role IacOps (least privilege for hosts/terraform/home/*), user iac@pve in iac
#   - pools firewall, remote-access and k8s (one per workload), with VM 100 and CT 900 moved in when they exist
#   - ACLs for the group and for token iac@pve!apply (privilege-separated, so the token needs its own)
# The token itself is made separately, because its secret must go straight to a file and never be
# printed (see hosts/RUNLOG-2026-10-26.md, step 2):
#   pveum user token add iac@pve apply --privsep 1 --expire <epoch> --output-format json
# Privilege list: from the bpg/proxmox v0.116.0 docs example (docs/index.md L181), cut down to
# the resources this draft manages; names are PVE 9 names (checked with `pveum role list`).
# Added for home/k8s: Datastore.AllocateTemplate (image download), VM.Clone and
# VM.Config.Cloudinit (nodes from the template), Sys.AccessNetwork on the node (download-url and
# query-url-metadata accept it there instead of Sys.Modify on /; PVE API source, Storage/Status.pm).
# Exit path: `pveum user delete iac@pve; pveum role delete IacOps; pveum group delete iac`.
set -eu

NODE=$(hostname)
PRIVS="Datastore.Audit,Datastore.AllocateSpace,Datastore.AllocateTemplate,Pool.Audit,SDN.Audit,SDN.Use,SDN.Allocate,Sys.Audit,VM.Audit,VM.Allocate,VM.Clone,VM.Config.Cloudinit,VM.Config.CDROM,VM.Config.CPU,VM.Config.Disk,VM.Config.HWType,VM.Config.Memory,VM.Config.Network,VM.Config.Options,VM.PowerMgmt,VM.GuestAgent.Audit,Sys.AccessNetwork"

pveum group list --output-format json | grep -q '"groupid":"iac"' || pveum group add iac --comment "Infrastructure as code (Terraform/OpenTofu)"
if pveum role list --output-format json | grep -q '"roleid":"IacOps"'; then
  pveum role modify IacOps --privs "$PRIVS"
else
  pveum role add IacOps --privs "$PRIVS"
fi
pveum user list --output-format json | grep -q '"userid":"iac@pve"' || pveum user add iac@pve --groups iac --comment "Terraform/OpenTofu runs from hosts/terraform"

for pool in firewall remote-access k8s; do
  pveum pool list --output-format json | grep -q "\"poolid\":\"$pool\"" || pveum pool add "$pool" --comment "Workload $pool (hosts/terraform/home/$pool)"
done
# Move each machine into its workload's pool (a guest belongs to at most one pool). Only a guest that
# exists is moved: Proxmox stores the membership of a missing guest, but GET /pools/<id> lists only
# guests that exist (pve-manager PVE/API2/Pool.pm, read: `next if !$vmdata`), so on an empty host a
# second run would not see the first run's entry and `pvesh set` would stop with "VM <id> is already a
# pool member" (same file, update). Terraform sets pool_id when it makes the guest.
move_into_pool() {
  pvesh get /cluster/resources --type vm --output-format json | grep -Eq "\"vmid\": ?$2[,}]" || return 0
  pvesh get "/pools/$1" --output-format json | grep -Eq "\"vmid\": ?$2[,}]" || pvesh set "/pools/$1" --vms "$2" --allow-move 1
}
move_into_pool firewall 100
move_into_pool remote-access 900

# One ACL line per path: <path> <propagate>
acl() {
  for who in "--groups iac" "--tokens iac@pve!apply"; do
    case "$who" in
      --tokens*) pveum user token list iac@pve --output-format json | grep -q '"tokenid":"apply"' || continue ;;
    esac
    # shellcheck disable=SC2086
    pveum acl modify "$1" $who --roles IacOps --propagate "$2"
  done
}
acl /sdn 0                               # the SDN applier (PUT /cluster/sdn)
acl /sdn/zones/lab 1                     # zone lab, its VNets and subnets
# Creating a zone is checked on /sdn/zones itself (pve-network, API2/Network/SDN/Zones.pm, create), which
# neither line above reaches, so an empty host's first network apply needs this one. Not propagated: the
# token can add a zone but gets no rights in any other zone.
acl /sdn/zones 0                         # create zone lab on an empty host
acl /sdn/zones/localnetwork/vmbr0 0      # attach the WAN NIC and the connector's eth0
acl /sdn/zones/localnetwork/vmbr1 0      # attach the firewall's trunk NIC
acl /pool/firewall 1                     # VM 100
acl /pool/remote-access 1                # CT 900
acl /pool/k8s 1                          # c1 node VMs and their template
# A new VM is checked on /vms/<id> before it is in its pool (measured: creating template 9000
# failed on /vms/9000 VM.Config.Options), so each planned k8s VM ID gets its own ACL.
# 250-259 are the dev rehearsal VMs (k8s 250-251, k8s-talos 252-253, and spares); measured: the
# first Talos rehearsal failed on /vms/252 and /vms/253 VM.Config.Options on 2026-11-09.
# VM 100 (firewall) and CT 900 (remote-access) are made by Terraform too, and the script no longer puts them in
# their pools before they exist (move_into_pool), so the token's create of each is checked on /vms/<id> as well.
# VM 260 is the VPS rehearsal VM (home/vps-rehearsal, D-0046 rule 12), made in pool dev, so its create also needs
# VM.Allocate on /pool/dev. Pool dev is agent-access.sh's; until it exists the line is skipped: run this script again after that one.
for id in 100 900 9000 200 201 250 251 252 253 254 255 256 257 258 259 260; do acl "/vms/$id" 0; done
if pveum pool list --output-format json | grep -q '"poolid":"dev"'; then acl /pool/dev 0; fi
acl /storage/local-lvm 0                 # guest disks
acl /storage/local 0                     # the container template and the AlmaLinux image download
acl "/nodes/$NODE" 0                     # read the node and its networks
echo "iac-access: done (node $NODE)"
