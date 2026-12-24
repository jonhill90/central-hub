# Required inputs mirror outputs of hosts/terraform/gcp/foundation (plain inputs, no state sharing,
# STD-0004 rule 3). Private values live only in git-ignored gcp.tfvars.

variable "infra_project_id" {
  description = "Project ID of the GCAF infra project (<prefix>-infra), which hosts the budget topic, kill-switch function, and BigQuery export dataset. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.infra_project_id))
    error_message = "infra_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "target_project_ids" {
  description = "Workload project IDs whose billing account is detached when costAmount >= budgetAmount (e.g. ai-foundry and k8s projects). Private. No default."
  type        = list(string)

  validation {
    condition     = length(var.target_project_ids) > 0 && alltrue([for id in var.target_project_ids : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", id))])
    error_message = "target_project_ids must be a non-empty list of valid 6-30 character lowercase Google Cloud project IDs."
  }
}

variable "budget_topic_id" {
  description = "Full Pub/Sub topic ID from foundation output budget_topic_id (projects/<id>/topics/<name>). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^projects/[a-z][a-z0-9-]{4,28}[a-z0-9]/topics/[A-Za-z0-9._~%-]{3,255}$", var.budget_topic_id))
    error_message = "budget_topic_id must match projects/<project-id>/topics/<topic-name>."
  }
}

variable "kill_switch_sa_email" {
  description = "Email of the existing keyless budget-kill-switch service account from foundation output budget_kill_switch_service_account_email. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]+@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.kill_switch_sa_email))
    error_message = "kill_switch_sa_email must be a valid <account>@<project>.iam.gserviceaccount.com address."
  }
}

variable "primary_region" {
  description = "Primary US region for the Cloud Function v2, Eventarc trigger, and source bucket, complying with org policy gcp.resourceLocations (in:us-locations)."
  type        = string
  default     = "us-central1"

  validation {
    condition     = startswith(var.primary_region, "us-")
    error_message = "primary_region must be a US region (us-*) to satisfy gcp.resourceLocations (in:us-locations)."
  }
}

variable "function_name" {
  description = "Name of the Cloud Functions v2 (Cloud Run-backed) billing kill-switch subscriber."
  type        = string
  default     = "billing-kill-switch"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,48}[a-z0-9]$", var.function_name))
    error_message = "function_name must be 3-50 lowercase letters, digits and hyphens, starting with a letter and ending alphanumeric."
  }
}

variable "dry_run" {
  description = "Safe default: when true, log would-detach events without calling Cloud Billing projects.updateBillingInfo. Set to false only when ready to arm live billing detach."
  type        = bool
  default     = true
}

variable "allowed_budget_display_names" {
  description = "Allowlist of Cloud Billing budgetDisplayName values permitted to trigger the kill switch. Must be non-empty when dry_run is false."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for name in var.allowed_budget_display_names : name != "" && name == trimspace(name)])
    error_message = "allowed_budget_display_names entries must be non-empty strings without leading or trailing whitespace."
  }
}

variable "source_bucket_suffix" {
  description = "Suffix of the GCS bucket holding the Cloud Function v2 source zip (<infra_project_id>-<suffix>)."
  type        = string
  default     = "billing-guard-src"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,30}[a-z0-9]$", var.source_bucket_suffix))
    error_message = "source_bucket_suffix must be 4-32 lowercase alphanumeric/hyphen characters."
  }
}

variable "bigquery_dataset_id" {
  description = "BigQuery dataset ID in infra_project_id for Cloud Billing export tables."
  type        = string
  default     = "billing_export"

  validation {
    condition     = length(var.bigquery_dataset_id) >= 1 && length(var.bigquery_dataset_id) <= 1024 && can(regex("^[A-Za-z0-9_]+$", var.bigquery_dataset_id))
    error_message = "bigquery_dataset_id may contain only letters, digits, and underscores (1-1024 chars)."
  }
}

variable "bigquery_location" {
  description = "Location of the BigQuery billing export dataset (US multi-region or a us-* region complying with gcp.resourceLocations)."
  type        = string
  default     = "US"

  validation {
    condition     = var.bigquery_location == "US" || startswith(var.bigquery_location, "us-")
    error_message = "bigquery_location must be US or a US region (us-*) to satisfy gcp.resourceLocations (in:us-locations)."
  }
}

variable "bigquery_delete_contents_on_destroy" {
  description = "Protect the BigQuery billing export dataset from accidental deletion; keep false in production."
  type        = bool
  default     = false
}

variable "bigquery_default_table_expiration_ms" {
  description = "Optional default table expiration in milliseconds for BigQuery billing export tables (null retains tables indefinitely)."
  type        = number
  default     = null

  validation {
    condition     = var.bigquery_default_table_expiration_ms == null || var.bigquery_default_table_expiration_ms >= 3600000
    error_message = "bigquery_default_table_expiration_ms must be null or at least 3600000 ms (1 hour)."
  }
}

variable "state_key" {
  description = "Passphrase for client-side OpenTofu AES-GCM state encryption (pass via TF_VAR_state_key)."
  type        = string
  sensitive   = true
  default     = ""
}
