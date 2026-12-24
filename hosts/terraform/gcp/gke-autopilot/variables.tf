# Required inputs mirror outputs of hosts/terraform/gcp/foundation (plain inputs, no state sharing,
# STD-0004 rule 3). Private values live only in git-ignored gcp.tfvars.

variable "infra_project_id" {
  description = "Project ID of the GCAF infra project (<prefix>-infra), used for provider quota and billing. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.infra_project_id))
    error_message = "infra_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "workload_project_id" {
  description = "Project ID of the GKE Autopilot project (<prefix>-k8s), from foundation output k8s_project_id. Private. No default."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.workload_project_id))
    error_message = "workload_project_id must be a valid 6-30 character lowercase Google Cloud project ID."
  }
}

variable "workload_identity_pool_name" {
  description = "Full Workload Identity Pool name from foundation output workload_identity_pool_name (projects/<number>/locations/global/workloadIdentityPools/<pool>). No default."
  type        = string

  validation {
    condition     = can(regex("^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+$", var.workload_identity_pool_name))
    error_message = "workload_identity_pool_name must be projects/<number>/locations/global/workloadIdentityPools/<pool>."
  }
}

variable "github_repository" {
  description = "GitHub owner/repository allowed to federate through the WIF provider (e.g. example/central-hub). No default."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must look like owner/repository."
  }
}

variable "github_deploy_environment" {
  description = "GitHub Actions environment whose tokens may impersonate the deployer service account."
  type        = string
  default     = "gcp-gke-deploy"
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

variable "cluster_name" {
  description = "Name of the GKE Autopilot cluster."
  type        = string
  default     = "hermes-autopilot"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,38}[a-z0-9]$", var.cluster_name))
    error_message = "cluster_name must be 2-40 lowercase letters, digits and hyphens, starting with a letter and ending alphanumeric."
  }
}

variable "node_subnet_cidr" {
  description = "IPv4 CIDR for the GKE nodes subnet (for example a /24 from the private range chosen at apply time). No default."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.node_subnet_cidr))
    error_message = "node_subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "pods_secondary_cidr" {
  description = "IPv4 CIDR for the pods secondary range (for example a /19). No default."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.pods_secondary_cidr))
    error_message = "pods_secondary_cidr must be a valid IPv4 CIDR block."
  }
}

variable "services_secondary_cidr" {
  description = "IPv4 CIDR for the services secondary range (for example a /22). No default."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.services_secondary_cidr))
    error_message = "services_secondary_cidr must be a valid IPv4 CIDR block."
  }
}

variable "backup_bucket_suffix" {
  description = "Suffix of the GCS backup bucket name (<workload_project_id>-<suffix>)."
  type        = string
  default     = "hermes-backups"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{2,30}[a-z0-9]$", var.backup_bucket_suffix))
    error_message = "backup_bucket_suffix must be 4-32 lowercase alphanumeric/hyphen characters."
  }
}

variable "deletion_protection" {
  description = "Protect the GKE Autopilot cluster from accidental destroy in production."
  type        = bool
  default     = true
}

variable "state_key" {
  description = "Passphrase for client-side OpenTofu AES-GCM state encryption (pass via TF_VAR_state_key)."
  type        = string
  sensitive   = true
  default     = ""
}
