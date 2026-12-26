output "vm_id" {
  description = "Proxmox VM ID assigned to workbench-01."
  value       = proxmox_virtual_environment_vm.workbench.vm_id
}

output "vm_name" {
  description = "Configured hostname of workbench-01."
  value       = proxmox_virtual_environment_vm.workbench.name
}

output "ipv4_address" {
  description = "Configured static IPv4 CIDR of workbench-01."
  value       = var.ipv4_address
}

output "preview_wildcard_fqdn" {
  description = "Wildcard preview DNS pattern served by Caddy."
  value       = "*.${var.preview_domain}"
}
