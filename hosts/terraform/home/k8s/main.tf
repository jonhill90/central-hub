# Kubernetes cluster c1, its node VMs (BUILD-PATH S06). One AlmaLinux 10 cloud-image template,
# and the nodes cloned from it onto VNet prod (VLAN 10, STD-0002). Needs home/network applied
# first. What runs inside the nodes (kubeadm, containerd, Cilium) is Ansible's job, not this.
#
# A second cluster (a rehearsal cluster beside c1) uses this same folder with its own state file
# and tfvars, create_template = false, and clones the template c1's state already owns.

# The AlmaLinux 10 GenericCloud image, stored as an "import" file on the host's local storage.
resource "proxmox_download_file" "almalinux10" {
  count = var.create_template ? 1 : 0

  node_name          = var.proxmox_node_name
  datastore_id       = "local"
  content_type       = "import"
  url                = var.almalinux_image_url
  file_name          = "almalinux-10.2-20261012.0-genericcloud.qcow2"
  checksum           = var.almalinux_image_sha256
  checksum_algorithm = "sha256"
  overwrite          = false
}

# The template every node is cloned from. Never started.
resource "proxmox_virtual_environment_vm" "template" {
  count = var.create_template ? 1 : 0

  node_name = var.proxmox_node_name
  vm_id     = var.template_vm_id
  name      = "almalinux10-template"
  pool_id   = var.pool_id
  tags      = ["almalinux", "template"]
  template  = true
  started   = false

  machine       = "q35"
  bios          = "seabios"
  scsi_hardware = "virtio-scsi-single"

  operating_system {
    type = "l26"
  }

  cpu {
    type  = "host"
    cores = 2
  }

  memory {
    dedicated = 2048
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
    import_from  = proxmox_download_file.almalinux10[0].id
    size         = 20
    iothread     = true
    discard      = "on"
  }

  network_device {
    bridge = var.node_vnet
    model  = "virtio"
  }

  initialization {
    datastore_id = "local-lvm"
  }

  lifecycle {
    # The image is read only when the disk is first made. A new pinned image takes effect when
    # the template is rebuilt (tofu apply -replace='proxmox_virtual_environment_vm.template[0]').
    ignore_changes = [disk[0].import_from]
  }
}

# The nodes. Keys of var.nodes are the hostnames (STD-0001), set only in the git-ignored tfvars.
resource "proxmox_virtual_environment_vm" "node" {
  for_each = var.nodes

  node_name = var.proxmox_node_name
  vm_id     = each.value.vm_id
  name      = each.key
  pool_id   = var.pool_id
  tags      = ["almalinux", var.node_vnet, "selfhosted", each.value.role]

  on_boot = true
  started = true

  lifecycle {
    ignore_changes = [startup]
  }

  clone {
    # Through the resource when this state owns the template, so the clone waits for it.
    vm_id = var.create_template ? proxmox_virtual_environment_vm.template[0].vm_id : var.template_vm_id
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
    cores = each.value.cores
  }

  memory {
    dedicated = lookup(var.memory_mb_by_role, each.value.role, each.value.memory_mb)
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
    size         = each.value.disk_gb
    iothread     = true
    discard      = "on"
  }

  # The data disk for Kubernetes volumes, apart from the OS disk so a node rebuild or a move to
  # other storage keeps it (BUILD-PATH S17). Ansible formats and mounts it (role k8s_storage).
  dynamic "disk" {
    for_each = each.value.data_disk_gb > 0 ? [each.value.data_disk_gb] : []
    content {
      interface    = "scsi1"
      datastore_id = "local-lvm"
      size         = disk.value
      iothread     = true
      discard      = "on"
    }
  }

  network_device {
    bridge = var.node_vnet
    model  = "virtio"
  }

  # Fixed address on VNet prod, gateway .1 (OPNsense), which is also the DNS server.
  # The VNet's range comes from the one shared VLAN file, so it is written once.
  initialization {
    datastore_id = "local-lvm"

    ip_config {
      ipv4 {
        address = "${each.value.address}/24"
        gateway = cidrhost([for v in yamldecode(file(var.vlans_file)).lab_vlans : v.cidr if v.name == var.node_vnet][0], 1)
      }
    }

    dns {
      servers = [cidrhost([for v in yamldecode(file(var.vlans_file)).lab_vlans : v.cidr if v.name == var.node_vnet][0], 1)]
    }

    user_account {
      username = var.node_admin_user
      keys     = [var.node_ssh_public_key]
    }
  }
}

# The template and its image became counted resources (create_template). c1's existing state
# moves to index 0 with no change on the host.
moved {
  from = proxmox_download_file.almalinux10
  to   = proxmox_download_file.almalinux10[0]
}

moved {
  from = proxmox_virtual_environment_vm.template
  to   = proxmox_virtual_environment_vm.template[0]
}
