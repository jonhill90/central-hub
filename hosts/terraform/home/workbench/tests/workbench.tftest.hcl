# Offline tests for home/workbench: plan against a mocked provider, so no Proxmox host or token is
# needed (STD-0005 rule 3). Values use RFC 5737 placeholders.

mock_provider "proxmox" {
  mock_resource "proxmox_virtual_environment_file" {
    defaults = {
      id = "local:snippets/workbench-cloud-init.yaml"
    }
  }
}

variables {
  proxmox_node_name = "examplehv01"
  vm_name           = "examplewb01"
  ssh_public_key    = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKey workbench@example.test"
}

run "plans_workbench_vm_with_spec_0030_defaults" {
  command = plan

  assert {
    condition     = proxmox_virtual_environment_vm.workbench.name == "examplewb01"
    error_message = "Workbench VM must use the supplied vm_name."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.workbench.cpu[0].cores == 8 && proxmox_virtual_environment_vm.workbench.memory[0].dedicated == 24576 && proxmox_virtual_environment_vm.workbench.disk[0].size == 160
    error_message = "Workbench VM must default to 8 vCPU, 24 GiB RAM, and 160 GiB disk (SPEC-0030)."
  }

  assert {
    condition     = proxmox_virtual_environment_vm.workbench.network_device[0].bridge == "dev"
    error_message = "Workbench VM must attach to the isolated dev bridge by default."
  }
}

run "rejects_empty_proxmox_node_name" {
  command = plan

  variables {
    proxmox_node_name = "   "
  }

  expect_failures = [
    var.proxmox_node_name,
  ]
}

run "rejects_undersized_memory" {
  command = plan

  variables {
    memory_mb = 4096
  }

  expect_failures = [
    var.memory_mb,
  ]
}
