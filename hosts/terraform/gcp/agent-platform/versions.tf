terraform {
  required_version = ">= 1.8.0"

  required_providers {
    # 8.12.0 matches hosts/terraform/gcp/foundation, gcp/billing-guard, and gcp/gke-autopilot (MPL-2.0, STD-0003 / STD-0006).
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
  }
}
