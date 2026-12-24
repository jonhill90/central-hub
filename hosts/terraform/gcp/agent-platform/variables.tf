# Required inputs mirror outputs of hosts/terraform/gcp/foundation (plain inputs, no state sharing,
# STD-0004 rule 3). Private values live only in git-ignored gcp.tfvars.

variable "infra_project_id" {
  description = "Project ID of the GCAF infra project (<prefix>-infra), which hosts the audit-log BigQuery dataset and infra Cloud Audit Logs sink. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.infra_project_id))
    error_message = "infra_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "ai_foundry_project_id" {
  description = "Project ID of the GCAF AI foundry project (<prefix>-ai-foundry), where Vertex AI / Agent Platform, Cloud Logging, and Cloud Asset APIs are enabled. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.ai_foundry_project_id))
    error_message = "ai_foundry_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "primary_region" {
  description = "Primary US region for provider defaults, complying with org policy gcp.resourceLocations (in:us-locations)."
  type        = string
  default     = "us-central1"

  validation {
    condition     = startswith(var.primary_region, "us-")
    error_message = "primary_region must be a US region (us-*) to satisfy gcp.resourceLocations (in:us-locations)."
  }
}

variable "audit_dataset_id" {
  description = "BigQuery dataset ID in infra_project_id for partitioned Cloud Audit Logs exported by Cloud Logging sinks."
  type        = string
  default     = "agent_audit_logs"

  validation {
    condition     = length(var.audit_dataset_id) >= 1 && length(var.audit_dataset_id) <= 1024 && can(regex("^[A-Za-z0-9_]+$", var.audit_dataset_id))
    error_message = "audit_dataset_id must be 1-1024 characters containing only letters, digits, and underscores."
  }
}

variable "audit_dataset_location" {
  description = "Location of the BigQuery audit-log dataset (US multi-region or a us-* region complying with gcp.resourceLocations)."
  type        = string
  default     = "US"

  validation {
    condition     = var.audit_dataset_location == "US" || startswith(var.audit_dataset_location, "us-")
    error_message = "audit_dataset_location must be US or a US region (us-*) to satisfy gcp.resourceLocations (in:us-locations)."
  }
}

variable "audit_default_table_expiration_ms" {
  description = "Optional default table expiration in milliseconds for BigQuery audit-log tables (null retains tables indefinitely)."
  type        = number
  default     = null

  validation {
    condition     = var.audit_default_table_expiration_ms == null || var.audit_default_table_expiration_ms >= 3600000
    error_message = "audit_default_table_expiration_ms must be null or at least 3600000 ms (1 hour)."
  }
}

variable "audit_sink_name" {
  description = "Base name for Cloud Logging project sinks (<audit_sink_name>-infra and optional <audit_sink_name>-ai-foundry)."
  type        = string
  default     = "agent-audit-logs-to-bq"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{1,58}[A-Za-z0-9]$", var.audit_sink_name))
    error_message = "audit_sink_name must be 3-60 characters of letters, digits, dots, underscores, or hyphens, starting and ending alphanumeric."
  }
}

variable "enable_ai_foundry_audit_sink" {
  description = "Route Cloud Audit Logs from ai_foundry_project_id into the infra audit BigQuery dataset alongside infra_project_id."
  type        = bool
  default     = true
}

variable "state_key" {
  description = "Passphrase for client-side OpenTofu AES-GCM state encryption (pass via TF_VAR_state_key)."
  type        = string
  sensitive   = true
  default     = ""
}
