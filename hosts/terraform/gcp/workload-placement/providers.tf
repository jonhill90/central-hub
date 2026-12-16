# Keyless provider configuration: authenticates via short-lived ADC or Workload Identity
# Federation (zero service account JSON keys under org policy iam.disableServiceAccountKeyCreation).
provider "google" {
  project               = var.ai_foundry_project_id
  region                = var.primary_region
  user_project_override = true
  billing_project       = var.infra_project_id
}
