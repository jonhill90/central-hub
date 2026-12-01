# Offline tests for home/vps-rehearsal: a plan against a mocked provider, so no Proxmox host or token is
# needed (STD-0005). Values are made up, as in home.tfvars.example.

mock_provider "proxmox" {}

variables {
  proxmox_node_name = "examplehv01"
  vnet              = "dev"
  vlans_file        = "../../../ansible/inventories/home/group_vars/all/vlans.yml"
  template_vm_id    = 9000
  ssh_public_key    = "ssh-ed25519 AAAAexample admin"
  vm                = { name = "ddevpsdemo01", vm_id = 260, address = "10.1.30.95", cores = 2 }
}

run "off_by_default_plans_no_vm" {
  command = plan

  assert {
    condition     = var.vps_rehearsal_enabled == false && length(proxmox_virtual_environment_vm.rehearsal) == 0
    error_message = "With no vps_rehearsal_enabled the folder must plan no VM."
  }

  assert {
    condition     = output.vm_id == null
    error_message = "Off, the folder has no VM ID to output."
  }
}

run "on_makes_one_vm_on_dev_with_rule_12s_size" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
  }

  assert {
    condition     = length(proxmox_virtual_environment_vm.rehearsal) == 1 && proxmox_virtual_environment_vm.rehearsal[0].vm_id == 260
    error_message = "On, the folder makes one VM, VM 260."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.rehearsal[0].network_device[0].bridge == "dev" && length(proxmox_virtual_environment_vm.rehearsal[0].network_device) == 1
    error_message = "The rehearsal VM has one NIC, on VNet dev."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.rehearsal[0].memory[0].dedicated == 8192 && proxmox_virtual_environment_vm.rehearsal[0].disk[0].size == 80
    error_message = "The rehearsal VM must have 8 GiB of memory and an 80 GB disk by default (D-0046 rule 12)."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.rehearsal[0].on_boot == false && proxmox_virtual_environment_vm.rehearsal[0].pool_id == "dev"
    error_message = "The rehearsal VM never starts with the host, and sits in pool dev where the rebuild's preflight sees it."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.rehearsal[0].clone[0].vm_id == 9000 && proxmox_virtual_environment_vm.rehearsal[0].clone[0].full == true
    error_message = "The rehearsal VM is a full clone of template 9000, AlmaLinux 10."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.rehearsal[0].initialization[0].ip_config[0].ipv4[0].gateway == "10.1.30.1"
    error_message = "The gateway must be the dev VLAN's .1 from the shared VLAN file."
  }
}

run "another_vnet_is_refused" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
    vnet                  = "prod"
  }

  expect_failures = [var.vnet]
}

run "less_than_rule_12s_memory_is_refused" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
    memory_mb             = 4096
  }

  expect_failures = [var.memory_mb]
}

run "less_than_rule_12s_disk_is_refused" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
    disk_gb               = 40
  }

  expect_failures = [var.disk_gb]
}

run "a_dev_rebuild_id_is_refused" {
  command = plan

  variables {
    vm = { name = "ddevpsdemo01", vm_id = 255, address = "10.1.30.95", cores = 2 }
  }

  expect_failures = [var.vm]
}

run "another_pool_is_refused" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
    pool_id               = "k8s"
  }

  expect_failures = [var.pool_id]
}

run "another_template_is_refused" {
  command = plan

  variables {
    vps_rehearsal_enabled = true
    template_vm_id        = 9001
  }

  expect_failures = [var.template_vm_id]
}
