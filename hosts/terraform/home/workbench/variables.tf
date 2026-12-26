variable "proxmox_node_name" {
  description = "Target Proxmox VE node name (required; supplied at apply time)."
  type        = string

  validation {
    condition     = length(trimspace(var.proxmox_node_name)) > 0
    error_message = "proxmox_node_name must be non-empty."
  }
}

variable "vm_id" {
  description = "Proxmox VM ID for the workbench VM."
  type        = number
  default     = 260
}

variable "vm_name" {
  description = "Hostname for the workbench preview VM (required; supplied at apply time)."
  type        = string

  validation {
    condition     = length(trimspace(var.vm_name)) > 0
    error_message = "vm_name must be non-empty."
  }
}

variable "pool_id" {
  description = "Optional Proxmox resource pool ID."
  type        = string
  default     = "dev"
}

variable "template_vm_id" {
  description = "Debian cloud-init template VM ID on Proxmox."
  type        = number
  default     = 9002
}

variable "datastore_id" {
  description = "Proxmox datastore ID for the VM disk and cloud-init drive."
  type        = string
  default     = "local-lvm"
}

variable "snippets_datastore_id" {
  description = "Proxmox datastore ID for cloud-init snippets."
  type        = string
  default     = "local"
}

variable "bridge" {
  description = "Proxmox network bridge or VNet name for isolated dev previews."
  type        = string
  default     = "dev"
}

variable "vcpu_cores" {
  description = "Number of vCPU cores allocated to the workbench VM."
  type        = number
  default     = 8

  validation {
    condition     = var.vcpu_cores >= 4 && var.vcpu_cores <= 32
    error_message = "vcpu_cores must be between 4 and 32."
  }
}

variable "memory_mb" {
  description = "Dedicated RAM in MiB for the workbench VM (default 24 GiB; 24-32 GiB recommended)."
  type        = number
  default     = 24576

  validation {
    condition     = var.memory_mb >= 16384 && var.memory_mb <= 65536
    error_message = "memory_mb must be between 16384 (16 GiB) and 65536 (64 GiB)."
  }
}

variable "disk_gb" {
  description = "Root disk size in GiB for the workbench VM."
  type        = number
  default     = 160

  validation {
    condition     = var.disk_gb >= 80 && var.disk_gb <= 1024
    error_message = "disk_gb must be between 80 and 1024."
  }
}

variable "ipv4_address" {
  description = "Static IPv4 address in CIDR notation (RFC 5737 placeholder default)."
  type        = string
  default     = "192.0.2.26/24"
}

variable "ipv4_gateway" {
  description = "IPv4 default gateway (RFC 5737 placeholder default)."
  type        = string
  default     = "192.0.2.1"
}

variable "dns_servers" {
  description = "DNS server list for the workbench VM (RFC 5737 placeholder default)."
  type        = list(string)
  default     = ["192.0.2.1"]
}

variable "admin_user" {
  description = "Unprivileged operator user created via cloud-init."
  type        = string
  default     = "workbench"
}

variable "ssh_public_key" {
  description = "SSH public key for the admin_user."
  type        = string
}

variable "preview_domain" {
  description = "Base wildcard preview domain (for example dev.example.com)."
  type        = string
  default     = "dev.example.com"
}
