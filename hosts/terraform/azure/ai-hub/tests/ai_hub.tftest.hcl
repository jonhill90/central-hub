mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub"
    }
  }

  mock_resource "azurerm_virtual_network" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Network/virtualNetworks/vnet-centralhub-sandbox-aihub"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Network/virtualNetworks/vnet-centralhub-sandbox-aihub/subnets/snet-private-endpoints"
    }
  }

  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Network/networkSecurityGroups/nsg-centralhub-sandbox-pe"
    }
  }

  mock_resource "azurerm_private_dns_zone" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Network/privateDnsZones/privatelink.vaultcore.azure.net"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-centralhub-sandbox-aihub"
      principal_id = "00000000-0000-0000-0000-000000000001"
    }
  }

  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.OperationalInsights/workspaces/log-centralhub-sandbox-aihub"
    }
  }

  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Insights/components/appi-centralhub-sandbox-aihub"
    }
  }

  mock_resource "azurerm_key_vault" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.KeyVault/vaults/kv-centralhubsa-ai"
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.Storage/storageAccounts/stcentralhubsandboxai"
    }
  }

  mock_resource "azurerm_ai_foundry" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.MachineLearningServices/workspaces/aif-centralhub-sandbox-hub"
    }
  }

  mock_resource "azurerm_ai_foundry_project" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-centralhub-sandbox-aihub/providers/Microsoft.MachineLearningServices/workspaces/aifp-centralhub-sandbox-default"
    }
  }
}

variables {
  state_key                = "offline-mock-passphrase-for-tofu-test"
  name_prefix              = "centralhub"
  environment              = "sandbox"
  location                 = "eastus2"
  agent_azure_principal_id = "00000000-0000-0000-0000-000000000000"
  monthly_budget_amount    = 50
  budget_start_date        = "2027-01-01T00:00:00Z"
  budget_alert_emails      = ["alerts@example.com"]
}

run "verify_ai_hub_landing_zone_controls" {
  command = plan

  # Key Vault hardening: RBAC authorization, purge protection, private only, default Deny ACL
  assert {
    condition     = azurerm_key_vault.ai_hub.rbac_authorization_enabled == true
    error_message = "Key Vault must use Azure RBAC authorization."
  }

  assert {
    condition     = azurerm_key_vault.ai_hub.purge_protection_enabled == true
    error_message = "Key Vault purge protection must be enabled."
  }

  assert {
    condition     = azurerm_key_vault.ai_hub.public_network_access_enabled == false
    error_message = "Key Vault public network access must be disabled."
  }

  assert {
    condition     = azurerm_key_vault.ai_hub.network_acls[0].default_action == "Deny"
    error_message = "Key Vault network ACL default action must be Deny."
  }

  # Storage hardening: no shared keys, no public access, default Deny
  assert {
    condition     = azurerm_storage_account.ai_hub.shared_access_key_enabled == false
    error_message = "Storage account shared access keys must be disabled."
  }

  assert {
    condition     = azurerm_storage_account.ai_hub.public_network_access == "Disabled"
    error_message = "Storage account public network access must be Disabled."
  }

  assert {
    condition     = azurerm_storage_account.ai_hub.network_rules[0].default_action == "Deny"
    error_message = "Storage account network rules default action must be Deny."
  }

  # AI Foundry Hub & Project: private only, User-Assigned Managed Identity (keyless)
  assert {
    condition     = azurerm_ai_foundry.ai_hub.public_network_access == "Disabled"
    error_message = "AI Foundry Hub public network access must be Disabled."
  }

  assert {
    condition     = azurerm_ai_foundry.ai_hub.identity[0].type == "UserAssigned"
    error_message = "AI Foundry Hub must use a User-Assigned Managed Identity."
  }

  assert {
    condition     = azurerm_ai_foundry_project.default.identity[0].type == "UserAssigned"
    error_message = "AI Foundry Project must use a User-Assigned Managed Identity."
  }

  # Keyless agent-azure scoped RBAC assignment created when principal ID is provided
  assert {
    condition     = length(azurerm_role_assignment.agent_azure_reader) == 1 && azurerm_role_assignment.agent_azure_reader[0].role_definition_name == "Reader"
    error_message = "agent-azure must receive least-privilege Reader role when principal ID is configured."
  }

  # Private endpoints NSG allows HTTPS (443) from workload subnet only, then denies all inbound
  assert {
    condition = anytrue([
      for r in azurerm_network_security_group.private_endpoints.security_rule :
      r.name == "allow-workloads-https-inbound" &&
      r.priority == 100 &&
      r.direction == "Inbound" &&
      r.access == "Allow" &&
      r.protocol == "Tcp" &&
      r.destination_port_range == "443" &&
      r.source_address_prefix == "10.16.1.0/24" &&
      r.destination_address_prefix == "10.16.2.0/24"
    ])
    error_message = "Private endpoints NSG must allow inbound TCP 443 from the workload subnet."
  }

  # Monthly spend alert threshold & multi-threshold notifications
  assert {
    condition     = azurerm_consumption_budget_resource_group.ai_hub.amount == 50
    error_message = "Monthly budget cap must match configured amount."
  }

  assert {
    condition     = length(azurerm_consumption_budget_resource_group.ai_hub.notification) == 3
    error_message = "Budget must configure 50%, 80% forecasted, and 100% alert thresholds."
  }
}

run "reject_excessive_budget" {
  command = plan

  variables {
    monthly_budget_amount = 1000
  }

  expect_failures = [
    var.monthly_budget_amount,
  ]
}
