# Provision workbench-01 on Proxmox VE using strict-FOSS Debian cloud-init + OpenTofu.
# Never schedules preview workloads on production cluster c1.
# Exit: tofu destroy with this root's state.

resource "proxmox_virtual_environment_file" "cloud_init" {
  content_type = "snippets"
  datastore_id = var.snippets_datastore_id
  node_name    = var.proxmox_node_name

  source_raw {
    data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
      admin_user     = var.admin_user
      ssh_public_key = var.ssh_public_key
      hostname       = var.vm_name
      preview_domain = var.preview_domain
    })
    file_name = "${var.vm_name}-cloud-init.yaml"
  }
}

resource "proxmox_virtual_environment_vm" "workbench" {
  node_name = var.proxmox_node_name
  vm_id     = var.vm_id
  name      = var.vm_name
  pool_id   = var.pool_id
  tags      = ["debian", var.bridge, "workbench", "previews"]

  on_boot = true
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
    cores = var.vcpu_cores
  }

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
    datastore_id = var.datastore_id
    size         = var.disk_gb
    iothread     = true
    discard      = "on"
  }

  network_device {
    bridge = var.bridge
    model  = "virtio"
  }

  initialization {
    datastore_id      = var.datastore_id
    user_data_file_id = proxmox_virtual_environment_file.cloud_init.id

    ip_config {
      ipv4 {
        address = var.ipv4_address
        gateway = var.ipv4_gateway
      }
    }

    dns {
      servers = var.dns_servers
    }
  }
}
