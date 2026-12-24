# Variables with no default are private values or place values. Private ones are filled at apply
# time and never written in this repository; set them in the git-ignored gcp.tfvars.

variable "org_id" {
  description = "Numeric ID of the Google Cloud organisation (gcloud organizations list). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{6,20}$", var.org_id))
    error_message = "org_id must be the numeric organisation ID, digits only."
  }
}

variable "billing_account_id" {
  description = "Billing account ID (gcloud billing accounts list), in the form XXXXXX-XXXXXX-XXXXXX. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account_id))
    error_message = "billing_account_id must look like 012345-6789AB-CDEF01 (capital hex digits)."
  }
}

variable "bootstrap_project_id" {
  description = "ID of a project made by hand before the first plan, with the APIs in the runbook enabled. The provider sends its API calls' quota and billing there (user_project_override). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.bootstrap_project_id))
    error_message = "bootstrap_project_id must be 6 to 30 characters: lowercase letters, digits and hyphens, starting with a letter."
  }
}

variable "project_id_prefix" {
  description = "Prefix of the three project IDs (<prefix>-infra, <prefix>-ai-foundry and <prefix>-k8s). Project IDs are unique across all of Google Cloud, so the prefix is private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,17}[a-z0-9]$", var.project_id_prefix))
    error_message = "project_id_prefix must be 3 to 19 characters: lowercase letters, digits and hyphens, starting with a letter, so the longest suffix still fits the 30-character limit."
  }
}

variable "primary_region" {
  description = "Region for the provider's default and for the budget topic's message storage."
  type        = string
  default     = "us-central1"
}

variable "allowed_regions" {
  description = "Values the org policy gcp.resourceLocations allows: value groups (in:us-locations) or single locations (us-central1)."
  type        = list(string)
  default     = ["in:us-locations"]

  validation {
    condition     = length(var.allowed_regions) > 0
    error_message = "allowed_regions needs at least one value, or the organisation policy would allow no location at all."
  }
}

variable "allowed_customer_ids" {
  description = "Opt-in Cloud Identity customer IDs (C0xxxxxxx) for Domain Restricted Sharing (iam.allowedPolicyMemberDomains). Empty list disables the policy."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for id in var.allowed_customer_ids : can(regex("^C[0-9a-z]{5,}$", id))])
    error_message = "Each allowed_customer_ids entry must be a Cloud Identity customer ID such as C0xxxxxxx."
  }
}

variable "monthly_budget_usd" {
  description = "Monthly budget in whole US dollars for all projects together. The alerts fire at the percentages in budget_thresholds."
  type        = number
  default     = 35

  validation {
    condition     = var.monthly_budget_usd > 0 && floor(var.monthly_budget_usd) == var.monthly_budget_usd
    error_message = "monthly_budget_usd must be a positive whole number."
  }
}

variable "budget_thresholds" {
  description = "Fractions of the budget that send a message to the alert topic."
  type        = list(number)
  default     = [0.5, 0.8, 0.95, 1.0]
}

variable "folder_name_infra" {
  description = "Display name of the folder that holds the infrastructure project."
  type        = string
  default     = "fldr-infra"
}

variable "folder_name_ai_foundry" {
  description = "Display name of the folder that holds the AI foundry and Kubernetes projects."
  type        = string
  default     = "fldr-ai-foundry"
}

variable "budget_topic_name" {
  description = "Pub/Sub topic the budget publishes notifications to (alerts only; stopping spend needs a separate billing-detach subscriber)."
  type        = string
  default     = "budget-alerts"
}

variable "essential_contact_email" {
  description = "Opt-in email address for org-level Essential Contacts (SECURITY, BILLING, SUSPENSION, LEGAL). Empty string disables the contact."
  type        = string
  default     = ""

  validation {
    condition     = var.essential_contact_email == "" || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.essential_contact_email))
    error_message = "essential_contact_email must be empty or a valid email address."
  }
}

variable "infra_project_services" {
  description = "APIs enabled on the infrastructure project, which holds the topic and the Workload Identity Federation pool."
  type        = set(string)
  default = [
    "cloudresourcemanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "pubsub.googleapis.com",
    "serviceusage.googleapis.com",
    "sts.googleapis.com",
  ]
}

variable "workload_identity_pool_id" {
  description = "ID of the Workload Identity Federation pool: 4 to 32 lowercase letters, digits and hyphens."
  type        = string
  default     = "agent-pool"
}

variable "workload_identity_provider_id" {
  description = "ID of the OIDC provider inside the pool."
  type        = string
  default     = "agent-oidc"
}

variable "agent_service_account_id" {
  description = "Account ID of the service account the OIDC identity impersonates. It gets no roles here and no key is ever made for it."
  type        = string
  default     = "agent-gcp"
}

variable "oidc_issuer_uri" {
  description = "Issuer URL of the OIDC identity provider that signs the agent's tokens (an https URL). Private. No default."
  type        = string

  validation {
    condition     = startswith(var.oidc_issuer_uri, "https://")
    error_message = "oidc_issuer_uri must start with https://."
  }
}

variable "oidc_allowed_subject" {
  description = "The one token subject (the sub claim) allowed through the pool. Private. No default, so no identity is let in by accident."
  type        = string

  validation {
    condition     = length(var.oidc_allowed_subject) > 0
    error_message = "oidc_allowed_subject must not be empty."
  }
}

variable "enable_github_actions_wif" {
  description = "Opt-in: add a GitHub Actions OIDC provider inside agent-pool, locked to main and github_deploy_environment."
  type        = bool
  default     = false
}

variable "github_repository" {
  description = "GitHub owner/repository allowed to federate (e.g. example/central-hub). Required when enable_github_actions_wif is true."
  type        = string
  default     = ""

  validation {
    condition     = var.github_repository == "" || can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be empty or look like owner/repository."
  }
}

variable "github_repository_owner_id" {
  description = "Numeric GitHub owner ID of github_repository, pinned in the OIDC attribute condition. Required when enable_github_actions_wif is true."
  type        = string
  default     = ""

  validation {
    condition     = var.github_repository_owner_id == "" || can(regex("^[0-9]+$", var.github_repository_owner_id))
    error_message = "github_repository_owner_id must be empty or digits only."
  }
}

variable "github_deploy_environment" {
  description = "GitHub Actions environment whose OIDC tokens may federate (the protected deploy environment)."
  type        = string
  default     = "gcp-gke-deploy"

  # It is interpolated into the provider's CEL attribute_condition inside double quotes, so only
  # characters that cannot end the string or add a CEL term are allowed (no quotes, spaces, backslash).
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]{1,255}$", var.github_deploy_environment))
    error_message = "github_deploy_environment must be 1 to 255 characters of letters, digits, '_', '.' and '-' only."
  }
}

variable "enable_budget_kill_switch" {
  description = "Opt-in: provision a keyless budget-kill-switch service account, Pub/Sub subscription on budget_alerts, and an annual credit-pool budget guard."
  type        = bool
  default     = false
}

variable "credit_pool_budget_usd" {
  description = "Annual credit-pool guardrail in whole US dollars (e.g. 300 USD ceiling inside a 340 USD promotional credit pool) when enable_budget_kill_switch is true."
  type        = number
  default     = 300

  validation {
    condition     = var.credit_pool_budget_usd > 0 && floor(var.credit_pool_budget_usd) == var.credit_pool_budget_usd
    error_message = "credit_pool_budget_usd must be a positive whole number."
  }
}

variable "state_key" {
  description = "Passphrase for client-side OpenTofu AES-GCM state encryption (pass via TF_VAR_state_key)."
  type        = string
  sensitive   = true
  default     = ""
}
