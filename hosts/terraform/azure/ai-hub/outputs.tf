output "resource_group_name" {
  description = "Name of the Azure AI Landing Zone resource group."
  value       = azurerm_resource_group.ai_hub.name
}

output "vnet_id" {
  description = "Resource ID of the isolated AI Hub virtual network."
  value       = azurerm_virtual_network.ai_hub.id
}

output "managed_identity_id" {
  description = "Resource ID of the keyless User-Assigned Managed Identity."
  value       = azurerm_user_assigned_identity.ai_hub.id
}

output "key_vault_id" {
  description = "Resource ID of the hardened Azure Key Vault."
  value       = azurerm_key_vault.ai_hub.id
}

output "ai_foundry_hub_id" {
  description = "Resource ID of the Azure AI Foundry Hub."
  value       = azurerm_ai_foundry.ai_hub.id
}

output "ai_foundry_project_id" {
  description = "Resource ID of the default Azure AI Foundry Project."
  value       = azurerm_ai_foundry_project.default.id
}

output "monthly_budget_amount" {
  description = "Configured monthly USD budget cap for the AI Hub resource group."
  value       = azurerm_consumption_budget_resource_group.ai_hub.amount
}
