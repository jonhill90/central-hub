variable "state_key" {
  description = "Passphrase for native OpenTofu pbkdf2 + aes_gcm state encryption (TF_VAR_state_key). Stored outside git."
  type        = string
  sensitive   = true
  default     = ""
}

variable "name_prefix" {
  description = "Lowercase prefix for Azure AI Landing Zone resource names (alphanumeric and hyphens only)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,15}$", var.name_prefix))
    error_message = "name_prefix must be 3-16 chars, lowercase letters, digits, or hyphens, starting with a letter."
  }
}

variable "environment" {
  description = "Deployment environment label (e.g., prod, dev, sandbox)."
  type        = string
  default     = "sandbox"

  validation {
    condition     = contains(["sandbox", "dev", "prod"], var.environment)
    error_message = "environment must be one of: sandbox, dev, prod."
  }
}

variable "location" {
  description = "Azure region for the AI Hub Landing Zone spoke."
  type        = string
  default     = "eastus2"
}

variable "vnet_address_space" {
  description = "CIDR block for the isolated AI Hub virtual network (Azure East US 2 per STD-0002)."
  type        = list(string)
  default     = ["10.16.0.0/16"]
}

variable "private_endpoints_subnet_prefix" {
  description = "CIDR block for the private endpoints subnet (STD-0002)."
  type        = string
  default     = "10.16.2.0/24"
}

variable "ai_workloads_subnet_prefix" {
  description = "CIDR block for the isolated AI workloads subnet (STD-0002)."
  type        = string
  default     = "10.16.1.0/24"
}

variable "agent_azure_principal_id" {
  description = "Optional Entra ID object ID of the keyless agent-azure federated identity to grant scoped RBAC."
  type        = string
  default     = ""
}

variable "monthly_budget_amount" {
  description = "Hard monthly USD budget cap for the AI Hub resource group (strict cost guardrail)."
  type        = number
  default     = 50

  validation {
    condition     = var.monthly_budget_amount > 0 && var.monthly_budget_amount <= 500
    error_message = "monthly_budget_amount must be between 1 and 500 USD."
  }
}

variable "budget_start_date" {
  description = "First day of the month (RFC3339, e.g., 2027-01-01T00:00:00Z) for the monthly budget."
  type        = string
  default     = "2027-01-01T00:00:00Z"
}

variable "budget_alert_emails" {
  description = "Email addresses notified when budget thresholds are crossed."
  type        = list(string)
  default     = ["alerts@example.com"]
}

variable "tags" {
  description = "Common tags applied to all Azure AI Landing Zone resources."
  type        = map(string)
  default = {
    managed_by = "opentofu"
    component  = "azure-ai-hub"
    cost_tier  = "strict-budget"
  }
}
