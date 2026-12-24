# Variables with no default are private values or place values. Private ones are filled at apply
# time and never written in this repository; set them in the git-ignored azure.tfvars.

variable "location" {
  description = "Azure region for the resource group and the storage account. A place value. No default."
  type        = string
}

variable "resource_group_name" {
  description = "Resource group that holds only c1's backup storage, so its role assignment and its deletion stay separate from everything else."
  type        = string
  default     = "rg-c1-backup"
}

variable "storage_account_name" {
  description = "Storage account name: 3 to 24 lowercase letters and digits, unique in all of Azure, and part of a public DNS name (<name>.blob.core.windows.net). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "storage_account_name must be 3 to 24 lowercase letters and digits."
  }
}

variable "container_name" {
  description = "Blob container that holds the restic repository (RESTIC_REPOSITORY azure:<container>:/c1)."
  type        = string
  default     = "c1-backup"
}

variable "allowed_ip_addresses" {
  description = "Public IPv4 addresses or ranges allowed to reach the account's data (blob) endpoint: the home's public address, which c1 and the Mac both leave through. A bare address, not /32 or /31 (Azure refuses those). Private. No default."
  type        = list(string)

  validation {
    condition     = length(var.allowed_ip_addresses) > 0 && alltrue([for a in var.allowed_ip_addresses : can(cidrhost(strcontains(a, "/") ? a : "${a}/32", 0)) && !endswith(a, "/32") && !endswith(a, "/31")])
    error_message = "allowed_ip_addresses needs at least one IPv4 address or CIDR, and no /32 or /31 (give a bare address instead)."
  }
}

variable "soft_delete_days" {
  description = "Days a deleted blob or container can still be brought back. Covers a prune or a delete by mistake, including one by an agent."
  type        = number
  default     = 7

  validation {
    condition     = var.soft_delete_days >= 1 && var.soft_delete_days <= 365 && floor(var.soft_delete_days) == var.soft_delete_days
    error_message = "soft_delete_days must be a whole number from 1 to 365."
  }
}

variable "tags" {
  description = "Tags on every resource."
  type        = map(string)
  default = {
    workload   = "c1-backup"
    managed-by = "central-hub/hosts/terraform/azure/backup"
  }
}

variable "app_display_name" {
  description = "Display name of the backup's app registration in Entra ID, the identity the nodes sign in as."
  type        = string
  default     = "c1-backup"
}

variable "narrow_agent_access" {
  description = "true narrows agent-azure to the backup roles (main.tf, pick 247). Turn on only on the owner's tap; once on and Owner is removed, only the owner can turn it off."
  type        = bool
  default     = false
}

variable "agent_object_id" {
  description = "Object ID of agent-azure's service principal, the only principal the narrowing in main.tf names. Private. Needed only with narrow_agent_access."
  type        = string
  default     = null
}

variable "reader_app_display_name" {
  description = "Display name of the read-only app registration that dev's worker signs in as to restore prod's newest volume snapshot (Storage Blob Data Reader on the container)."
  type        = string
  default     = "c1-backup-reader"
}

variable "opnsense_container_name" {
  description = "Blob container that holds the restic repository of OPNsense's configuration copies from the agent box (RESTIC_REPOSITORY azure:<container>:/opnsense). Its own container, so its role is separate from c1's."
  type        = string
  default     = "opnsense-backup"

  validation {
    condition     = var.opnsense_container_name != var.container_name
    error_message = "opnsense_container_name must differ from container_name: each backup has its own container."
  }
}

variable "opnsense_app_display_name" {
  description = "Display name of the app registration the agent box signs in as to copy OPNsense's configuration off the box (Storage Blob Data Contributor on the OPNsense container only)."
  type        = string
  default     = "opnsense-backup"
}

variable "opnsense_vault_name" {
  description = "Key Vault that holds the OPNsense copies' restic password: 3 to 24 letters, digits and hyphens, starting with a letter, unique in all of Azure and part of a public DNS name (<name>.vault.azure.net). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9-]{1,22}[a-zA-Z0-9]$", var.opnsense_vault_name)) && !strcontains(var.opnsense_vault_name, "--")
    error_message = "opnsense_vault_name must be 3 to 24 letters, digits and single hyphens, starting with a letter and not ending with a hyphen."
  }
}

variable "opnsense_vault_retention_days" {
  description = "Days a deleted vault or secret can still be brought back (7 to 90). Purge protection is on, so nobody can shorten it."
  type        = number
  default     = 90

  validation {
    condition     = var.opnsense_vault_retention_days >= 7 && var.opnsense_vault_retention_days <= 90 && floor(var.opnsense_vault_retention_days) == var.opnsense_vault_retention_days
    error_message = "opnsense_vault_retention_days must be a whole number from 7 to 90."
  }
}

variable "opnsense_escrow_role_name" {
  description = "Name of the custom role that lets the OPNsense app set the password secret and read secrets' metadata, never their values."
  type        = string
  default     = "opnsense-backup password escrow"
}

variable "enable_agent_oidc_federation" {
  description = "Opt-in: attach a GitHub Actions OIDC federated identity credential to agent-azure's app registration so static AZURE_CLIENT_SECRET can be retired. Requires an owner-authenticated Entra admin apply."
  type        = bool
  default     = false
}

variable "agent_application_object_id" {
  description = "Object ID of agent-azure's Entra ID app registration (not the service principal object ID). Private. Required when enable_agent_oidc_federation is true."
  type        = string
  default     = null

  validation {
    condition     = var.agent_application_object_id == null || can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.agent_application_object_id))
    error_message = "agent_application_object_id must be null or a valid UUID."
  }
}

variable "oidc_github_repository" {
  description = "GitHub owner/repository allowed to federate into agent-azure (for example example/repo). Required when enable_agent_oidc_federation is true."
  type        = string
  default     = ""

  validation {
    condition     = var.oidc_github_repository == "" || can(regex("^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9_.-]*$", var.oidc_github_repository))
    error_message = "oidc_github_repository must be empty or look like owner/repository (alphanumeric start on both owner and repository)."
  }
}

variable "oidc_github_owner_id" {
  description = "Optional numeric GitHub owner/org ID for Entra ID immutable OIDC subjects (repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<env>). Set together with oidc_github_repository_id, or leave both empty for the legacy mutable subject."
  type        = string
  default     = ""

  validation {
    condition     = var.oidc_github_owner_id == "" || can(regex("^[0-9]+$", var.oidc_github_owner_id))
    error_message = "oidc_github_owner_id must be empty or digits only."
  }
}

variable "oidc_github_repository_id" {
  description = "Optional numeric GitHub repository ID for Entra ID immutable OIDC subjects (repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<env>). Set together with oidc_github_owner_id, or leave both empty for the legacy mutable subject."
  type        = string
  default     = ""

  validation {
    condition     = var.oidc_github_repository_id == "" || can(regex("^[0-9]+$", var.oidc_github_repository_id))
    error_message = "oidc_github_repository_id must be empty or digits only."
  }
}

variable "oidc_github_environment" {
  description = "Protected GitHub Actions environment whose OIDC tokens may sign in as agent-azure."
  type        = string
  default     = "azure-backup-deploy"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,255}$", var.oidc_github_environment))
    error_message = "oidc_github_environment must be 1 to 255 characters of letters, digits, '_', '.' and '-' only."
  }
}

variable "oidc_credential_display_name" {
  description = "Unique display name for agent-azure's GitHub Actions federated identity credential in Entra ID."
  type        = string
  default     = "github-actions-azure-backup"

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{1,120}$", var.oidc_credential_display_name))
    error_message = "oidc_credential_display_name must be 1 to 120 characters of letters, digits, '_' and '-' only."
  }
}
