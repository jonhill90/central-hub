# Made-up defaults only for non-private policy parameters; real project IDs live in git-ignored tfvars.

variable "infra_project_id" {
  description = "Project ID of the GCAF infra project (<prefix>-infra). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.infra_project_id))
    error_message = "infra_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "ai_foundry_project_id" {
  description = "Project ID of the GCAF AI foundry project (<prefix>-ai-foundry). Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.ai_foundry_project_id))
    error_message = "ai_foundry_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "primary_region" {
  description = "Primary US region complying with org policy gcp.resourceLocations (in:us-locations)."
  type        = string
  default     = "us-central1"

  validation {
    condition     = startswith(var.primary_region, "us-")
    error_message = "primary_region must be a US region (us-*) to satisfy gcp.resourceLocations (in:us-locations)."
  }
}

variable "primary_zone" {
  description = "Primary US zone inside primary_region for optional ephemeral staging compute."
  type        = string
  default     = "us-central1-a"

  validation {
    condition     = startswith(var.primary_zone, "us-")
    error_message = "primary_zone must be a US zone (us-*) to satisfy gcp.resourceLocations."
  }
}

variable "ultra_monthly_allowance_usd" {
  description = "Monthly Google AI Ultra compute allowance in USD."
  type        = number
  default     = 40

  validation {
    condition     = var.ultra_monthly_allowance_usd > 0 && var.ultra_monthly_allowance_usd <= 100
    error_message = "ultra_monthly_allowance_usd must be between 1 and 100 USD."
  }
}

variable "credit_pool_usd" {
  description = "Total promotional Google Cloud credit pool in USD."
  type        = number
  default     = 340

  validation {
    condition     = var.credit_pool_usd > 0
    error_message = "credit_pool_usd must be positive."
  }
}

variable "credit_pool_guard_usd" {
  description = "Hard annual guardrail ceiling inside credit_pool_usd (aligned with foundation kill-switch)."
  type        = number
  default     = 300

  validation {
    condition     = var.credit_pool_guard_usd > 0 && var.credit_pool_guard_usd <= 340
    error_message = "credit_pool_guard_usd must stay within the 340 USD credit pool."
  }
}

variable "colab_monthly_gpu_minutes" {
  description = "Monthly Google Colab GPU/TPU burst allowance in minutes (offloads GPU evals from GCP billing)."
  type        = number
  default     = 1000

  validation {
    condition     = var.colab_monthly_gpu_minutes >= 0
    error_message = "colab_monthly_gpu_minutes must be non-negative."
  }
}

variable "enable_cloud_run_worker" {
  description = "Deploy the scale-to-zero Cloud Run v2 batch eval/CI worker job ($0 idle)."
  type        = bool
  default     = true
}

variable "cloud_run_worker_image" {
  description = "Strict-FOSS container image for the stateless Cloud Run v2 job."
  type        = string
  default     = "ghcr.io/almalinux/10-minimal:latest"
}

variable "cloud_run_monthly_vcpu_hours" {
  description = "Modeled monthly Cloud Run v2 active vCPU-hours (scale-to-zero when idle)."
  type        = number
  default     = 40

  validation {
    condition     = var.cloud_run_monthly_vcpu_hours >= 0 && var.cloud_run_monthly_vcpu_hours <= 500
    error_message = "cloud_run_monthly_vcpu_hours must be between 0 and 500."
  }
}

variable "enable_staging_vm" {
  description = "Opt-in: deploy an ephemeral zero-external-IP AlmaLinux 10 staging runner VM."
  type        = bool
  default     = false
}

variable "staging_subnet_cidr" {
  description = "IPv4 CIDR block for the optional staging subnet (defaults to RFC 5737 test range in public repo; pass a private subnet CIDR via unversioned tfvars at apply time)."
  type        = string
  default     = "198.51.100.0/28"

  validation {
    condition     = can(cidrhost(var.staging_subnet_cidr, 0))
    error_message = "staging_subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "staging_vm_machine_type" {
  description = "Machine type for the optional staging VM (e2-micro is Always-Free eligible in us-central1; e2-standard-2 for ephemeral CI)."
  type        = string
  default     = "e2-micro"

  validation {
    condition     = contains(["e2-micro", "e2-small", "e2-medium", "e2-standard-2"], var.staging_vm_machine_type)
    error_message = "staging_vm_machine_type must be a small E2 tier (e2-micro, e2-small, e2-medium, or e2-standard-2) to fit budget and E2_CPUS quota."
  }
}

variable "staging_vm_provisioning_model" {
  description = "Provisioning model for the optional staging VM. STANDARD is default because default project PREEMPTIBLE_CPUS quota is 0 until increased."
  type        = string
  default     = "STANDARD"

  validation {
    condition     = contains(["STANDARD", "SPOT"], var.staging_vm_provisioning_model)
    error_message = "staging_vm_provisioning_model must be STANDARD or SPOT."
  }
}

variable "staging_vm_monthly_hours" {
  description = "Modeled monthly active runtime hours for the optional staging VM when enabled."
  type        = number
  default     = 100

  validation {
    condition     = var.staging_vm_monthly_hours >= 0 && var.staging_vm_monthly_hours <= 744
    error_message = "staging_vm_monthly_hours must be between 0 and 744."
  }
}

variable "staging_bucket_suffix" {
  description = "Globally unique suffix for the keyless eval/artifact staging GCS bucket."
  type        = string
  default     = "eval-staging"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,30}[a-z0-9]$", var.staging_bucket_suffix))
    error_message = "staging_bucket_suffix must be 4-32 lowercase alphanumeric/hyphen characters."
  }
}

variable "staging_bucket_retention_days" {
  description = "Lifecycle deletion age in days for staging artifacts to keep storage inside the 5 GiB Always-Free tier."
  type        = number
  default     = 30

  validation {
    condition     = var.staging_bucket_retention_days >= 1 && var.staging_bucket_retention_days <= 90
    error_message = "staging_bucket_retention_days must be between 1 and 90 days."
  }
}

variable "state_key" {
  description = "Passphrase for client-side OpenTofu AES-GCM state encryption (pass via TF_VAR_state_key)."
  type        = string
  sensitive   = true
  default     = ""
}
