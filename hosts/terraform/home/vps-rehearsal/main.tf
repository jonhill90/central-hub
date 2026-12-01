# The VPS rehearsal VM (D-0046 rule 12, docs/specs/2026-12-vps-docker-compose-caddy.md step 4): one throwaway
# AlmaLinux 10 VM on VNet dev, 8 GiB and 80 GB, on which the Podman-to-Docker cutover and its rollback run twice
# before the VPS, with a stub provider, stub secrets and Let's Encrypt's staging directory
# (playbooks/vps-app-host-rehearsal.yml; docs/runbooks/set-up-the-vps-app-host.md, "Rehearse on a dev VM").
# Off by default: with var.vps_rehearsal_enabled false this folder plans no resource, and it shares no state with
# any other run folder, so no existing VM changes. The owner turns it on in the git-ignored home.tfvars.
# VM 260 is outside the dev rebuild's 250-257, so a rebuild never declares or tears it down. It goes in pool dev so
# the dev token sees it (and holds the dev VMs' rights on it, as on VM 256), and the rebuild's preflight refuses while
# it runs (hosts/rebuild-k8s.sh, VPS_REHEARSAL_VMID). on_boot is false, so a host reboot never starts it.
# Exit: tofu destroy with this folder's state, or vps_rehearsal_enabled = false and apply.

resource "proxmox_virtual_environment_vm" "rehearsal" {
  count = var.vps_rehearsal_enabled ? 1 : 0

  node_name = var.proxmox_node_name
  vm_id     = var.vm.vm_id
  name      = var.vm.name
  pool_id   = var.pool_id
  tags      = ["almalinux", var.vnet, "vps-rehearsal"]

  on_boot = false
  started = true

  clone {
    vm_id = var.template_vm_id
    full  = true
  }

  machine       = "q35"
  bios          = "seabios"
  scsi_hardware = "virtio-scsi-single"

  operating_system {
    type = "l26"
  }

  cpu {
    type  = "host"
    cores = var.vm.cores
  }

  # No balloon: the rehearsal measures the containers' memory, so the guest keeps all of it.
  memory {
    dedicated = var.memory_mb
    floating  = 0
  }

  agent {
    enabled = true
  }

  serial_device {
    device = "socket"
  }

  disk {
    interface    = "scsi0"
    datastore_id = "local-lvm"
    size         = var.disk_gb
    iothread     = true
    discard      = "on"
  }

  network_device {
    bridge = var.vnet
    model  = "virtio"
  }

  initialization {
    datastore_id = "local-lvm"

    ip_config {
      ipv4 {
        address = "${var.vm.address}/24"
        gateway = cidrhost([for v in yamldecode(file(var.vlans_file)).lab_vlans : v.cidr if v.name == var.vnet][0], 1)
      }
    }

    dns {
      servers = [cidrhost([for v in yamldecode(file(var.vlans_file)).lab_vlans : v.cidr if v.name == var.vnet][0], 1)]
    }

    user_account {
      username = var.admin_user
      keys     = [var.ssh_public_key]
    }
  }
}
