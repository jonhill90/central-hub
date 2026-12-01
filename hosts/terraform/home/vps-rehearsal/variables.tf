variable "vps_rehearsal_enabled" {
  description = "Make the VPS rehearsal VM. false (the default) plans no resource; the owner sets true in the git-ignored home.tfvars for the rehearsal and back to false (or runs tofu destroy) after it."
  type        = bool
  default     = false
}

variable "proxmox_node_name" {
  description = "The Proxmox node, same value as home/k8s."
  type        = string
}

variable "vlans_file" {
  description = "Path to the place's shared VLAN file (the same one home/network and Ansible read). For home: ../../../ansible/inventories/home/group_vars/all/vlans.yml. No default."
  type        = string
}

variable "vnet" {
  description = "VNet the rehearsal VM sits on. Only dev (D-0046 rule 12)."
  type        = string

  validation {
    condition     = var.vnet == "dev"
    error_message = "The VPS rehearsal VM goes on VNet dev only (D-0046 rule 12)."
  }
}

variable "pool_id" {
  description = "Proxmox resource pool. Pool dev, so the dev token the rebuild's preflight reads with sees the VM."
  type        = string
  default     = "dev"

  validation {
    condition     = var.pool_id == "dev"
    error_message = "The VPS rehearsal VM goes in pool dev, where the dev token the rebuild's preflight reads with sees it."
  }
}

variable "template_vm_id" {
  description = "The AlmaLinux 10 VM template home/k8s owns (9000)."
  type        = number
  default     = 9000

  validation {
    condition     = var.template_vm_id == 9000
    error_message = "The VPS rehearsal VM is cloned from template 9000, the AlmaLinux 10 template home/k8s owns (D-0046 rule 12)."
  }
}

variable "admin_user" {
  description = "Login user with sudo, made by cloud-init."
  type        = string
  default     = "admin"
}

variable "ssh_public_key" {
  description = "Public half of the admin SSH key."
  type        = string
}

variable "memory_mb" {
  description = "The VM's memory. 8 GiB for option 5's cutover and rollback rehearsal (D-0046 rule 12)."
  type        = number
  default     = 8192

  validation {
    condition     = var.memory_mb >= 8192
    error_message = "D-0046 rule 12 gives option 5's rehearsal VM 8 GiB: the seven containers idle at about 3.1 to 3.5 GiB, plus the system."
  }
}

variable "disk_gb" {
  description = "The VM's disk. 80 GB for both runtimes' images, about 45 GB (D-0046 rule 12, the spec's footprint)."
  type        = number
  default     = 80

  validation {
    condition     = var.disk_gb >= 80
    error_message = "D-0046 rule 12 gives option 5's rehearsal VM 80 GB of disk: both runtimes' images take about 45 GB."
  }
}

variable "vm" {
  description = "The rehearsal VM. Name (STD-0001) and address are private values set only in the git-ignored tfvars."
  type = object({
    name    = string
    vm_id   = number
    address = string
    cores   = number
  })

  validation {
    condition     = var.vm.vm_id == 260
    error_message = "The VPS rehearsal VM is VM 260: outside the dev rebuild's 250-257, and the ID its preflight refuses to run beside (hosts/rebuild-k8s.sh, VPS_REHEARSAL_VMID)."
  }

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{10,14}$", var.vm.name))
    error_message = "The rehearsal VM's name must be a STD-0001 hostname: 11 to 15 characters, a-z and 0-9, starting with a letter."
  }
}
