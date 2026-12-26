# Vendor-Native Azure AI Landing Zone ("Azure Hub") Spoke Blueprint
# Architecture follows Microsoft Azure AI Landing Zone baseline (CAF/WAF):
#   - Isolated VNet + Private Endpoints subnet + AI Workloads subnet + NSGs
#   - Private DNS zones for Key Vault and Blob Storage linked to the VNet
#   - Keyless User-Assigned Managed Identity (zero static keys / client secrets)
#   - Key Vault with RBAC authorization, purge protection, soft delete, default-deny ACLs
#   - Storage Account with shared keys disabled and default-deny ACLs
#   - Log Analytics workspace + Application Insights for diagnostics
#   - Azure AI Foundry Hub + Project skeleton
#   - Monthly resource-group spend alert threshold

resource "azurerm_resource_group" "ai_hub" {
  name     = "rg-${var.name_prefix}-${var.environment}-aihub"
  location = var.location
  tags = merge(var.tags, {
    environment = var.environment
  })
}

# --- Private Networking ---

resource "azurerm_virtual_network" "ai_hub" {
  name                = "vnet-${var.name_prefix}-${var.environment}-aihub"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  address_space       = var.vnet_address_space
  tags                = merge(var.tags, { environment = var.environment })
}

resource "azurerm_subnet" "private_endpoints" {
  name                              = "snet-private-endpoints"
  resource_group_name               = azurerm_resource_group.ai_hub.name
  virtual_network_name              = azurerm_virtual_network.ai_hub.name
  address_prefixes                  = [var.private_endpoints_subnet_prefix]
  private_endpoint_network_policies = "Enabled"
}

resource "azurerm_subnet" "ai_workloads" {
  name                 = "snet-ai-workloads"
  resource_group_name  = azurerm_resource_group.ai_hub.name
  virtual_network_name = azurerm_virtual_network.ai_hub.name
  address_prefixes     = [var.ai_workloads_subnet_prefix]
}

resource "azurerm_network_security_group" "private_endpoints" {
  name                = "nsg-${var.name_prefix}-${var.environment}-pe"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  tags = merge(var.tags, {
    environment = var.environment
  })

  security_rule {
    name                       = "allow-workloads-https-inbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.ai_workloads_subnet_prefix
    destination_address_prefix = var.private_endpoints_subnet_prefix
  }

  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "ai_workloads" {
  name                = "nsg-${var.name_prefix}-${var.environment}-workloads"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  tags                = merge(var.tags, { environment = var.environment })

  security_rule {
    name                       = "allow-vnet-https-outbound"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "VirtualNetwork"
  }

  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "private_endpoints" {
  subnet_id                 = azurerm_subnet.private_endpoints.id
  network_security_group_id = azurerm_network_security_group.private_endpoints.id
}

resource "azurerm_subnet_network_security_group_association" "ai_workloads" {
  subnet_id                 = azurerm_subnet.ai_workloads.id
  network_security_group_id = azurerm_network_security_group.ai_workloads.id
}

resource "azurerm_private_dns_zone" "key_vault" {
  name                = "privatelink.vaultcore.azure.net"
  resource_group_name = azurerm_resource_group.ai_hub.name
  tags                = merge(var.tags, { environment = var.environment })
}

resource "azurerm_private_dns_zone" "blob" {
  name                = "privatelink.blob.core.windows.net"
  resource_group_name = azurerm_resource_group.ai_hub.name
  tags                = merge(var.tags, { environment = var.environment })
}

resource "azurerm_private_dns_zone_virtual_network_link" "key_vault" {
  name                = "link-${var.name_prefix}-${var.environment}-kv"
  private_dns_zone_id = azurerm_private_dns_zone.key_vault.id
  virtual_network_id  = azurerm_virtual_network.ai_hub.id
}

resource "azurerm_private_dns_zone_virtual_network_link" "blob" {
  name                = "link-${var.name_prefix}-${var.environment}-blob"
  private_dns_zone_id = azurerm_private_dns_zone.blob.id
  virtual_network_id  = azurerm_virtual_network.ai_hub.id
}

# --- Keyless Identity (OIDC / Managed Identity) ---

resource "azurerm_user_assigned_identity" "ai_hub" {
  name                = "id-${var.name_prefix}-${var.environment}-aihub"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  tags                = merge(var.tags, { environment = var.environment })
}

# --- Observability Baseline ---

resource "azurerm_log_analytics_workspace" "ai_hub" {
  name                = "log-${var.name_prefix}-${var.environment}-aihub"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = merge(var.tags, { environment = var.environment })
}

resource "azurerm_application_insights" "ai_hub" {
  name                = "appi-${var.name_prefix}-${var.environment}-aihub"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  workspace_id        = azurerm_log_analytics_workspace.ai_hub.id
  application_type    = "web"
  tags                = merge(var.tags, { environment = var.environment })
}

# --- Hardened Key Vault (RBAC + Default Deny + Purge Protection) ---

data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "ai_hub" {
  name                          = "kv-${substr(replace("${var.name_prefix}-${var.environment}", "-", ""), 0, 14)}-ai"
  location                      = azurerm_resource_group.ai_hub.location
  resource_group_name           = azurerm_resource_group.ai_hub.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 7
  public_network_access_enabled = false

  network_acls {
    bypass         = "AzureServices"
    default_action = "Deny"
  }

  tags = merge(var.tags, { environment = var.environment })
}

resource "azurerm_private_endpoint" "key_vault" {
  name                = "pe-${var.name_prefix}-${var.environment}-kv"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  subnet_id           = azurerm_subnet.private_endpoints.id

  private_service_connection {
    name                           = "psc-${var.name_prefix}-${var.environment}-kv"
    private_connection_resource_id = azurerm_key_vault.ai_hub.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "pdz-${var.name_prefix}-${var.environment}-kv"
    private_dns_zone_ids = [azurerm_private_dns_zone.key_vault.id]
  }

  tags = merge(var.tags, { environment = var.environment })
}

# --- Backing Storage Account (No Shared Keys, Default Deny) ---

resource "azurerm_storage_account" "ai_hub" {
  name                            = "st${substr(replace("${var.name_prefix}-${var.environment}", "-", ""), 0, 18)}ai"
  resource_group_name             = azurerm_resource_group.ai_hub.name
  location                        = azurerm_resource_group.ai_hub.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  public_network_access           = "Disabled"

  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
  }

  tags = merge(var.tags, { environment = var.environment })
}

resource "azurerm_private_endpoint" "storage_blob" {
  name                = "pe-${var.name_prefix}-${var.environment}-blob"
  location            = azurerm_resource_group.ai_hub.location
  resource_group_name = azurerm_resource_group.ai_hub.name
  subnet_id           = azurerm_subnet.private_endpoints.id

  private_service_connection {
    name                           = "psc-${var.name_prefix}-${var.environment}-blob"
    private_connection_resource_id = azurerm_storage_account.ai_hub.id
    subresource_names              = ["blob"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "pdz-${var.name_prefix}-${var.environment}-blob"
    private_dns_zone_ids = [azurerm_private_dns_zone.blob.id]
  }

  tags = merge(var.tags, { environment = var.environment })
}

# --- Azure AI Foundry Hub & Project Skeleton ---

resource "azurerm_ai_foundry" "ai_hub" {
  name                    = "aif-${var.name_prefix}-${var.environment}-hub"
  location                = azurerm_resource_group.ai_hub.location
  resource_group_name     = azurerm_resource_group.ai_hub.name
  storage_account_id      = azurerm_storage_account.ai_hub.id
  key_vault_id            = azurerm_key_vault.ai_hub.id
  application_insights_id = azurerm_application_insights.ai_hub.id
  public_network_access   = "Disabled"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.ai_hub.id]
  }

  tags = merge(var.tags, { environment = var.environment })
}

resource "azurerm_ai_foundry_project" "default" {
  name               = "aifp-${var.name_prefix}-${var.environment}-default"
  location           = azurerm_resource_group.ai_hub.location
  ai_services_hub_id = azurerm_ai_foundry.ai_hub.id
  description        = "Default isolated project for Azure AI Landing Zone spoke workloads."

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.ai_hub.id]
  }

  tags = merge(var.tags, { environment = var.environment })
}

# --- Least-Privilege RBAC Assignments ---

resource "azurerm_role_assignment" "ai_hub_kv_secrets_user" {
  scope                = azurerm_key_vault.ai_hub.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.ai_hub.principal_id
}

resource "azurerm_role_assignment" "ai_hub_storage_blob_contributor" {
  scope                = azurerm_storage_account.ai_hub.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.ai_hub.principal_id
}

resource "azurerm_role_assignment" "agent_azure_reader" {
  count                = var.agent_azure_principal_id != "" ? 1 : 0
  scope                = azurerm_resource_group.ai_hub.id
  role_definition_name = "Reader"
  principal_id         = var.agent_azure_principal_id
}

# --- Hard Monthly Budget Kill-Switch Alert ---

resource "azurerm_consumption_budget_resource_group" "ai_hub" {
  name              = "budget-${var.name_prefix}-${var.environment}-aihub"
  resource_group_id = azurerm_resource_group.ai_hub.id
  amount            = var.monthly_budget_amount
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    enabled        = true
    threshold      = 50
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = var.budget_alert_emails
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    threshold_type = "Forecasted"
    contact_emails = var.budget_alert_emails
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = var.budget_alert_emails
  }
}
