output "vm_id" {
  description = "The rehearsal VM's Proxmox VM ID, or null while vps_rehearsal_enabled is false."
  value       = one(proxmox_virtual_environment_vm.rehearsal[*].vm_id)
}
