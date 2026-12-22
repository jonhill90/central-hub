terraform {
  required_version = ">= 1.8.0"

  required_providers {
    # 8.12.0 matches hosts/terraform/gcp/foundation and gcp/gke-autopilot (MPL-2.0, STD-0003 / STD-0006).
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
    # 2.8.1 (2026-09-11) is the newest release at least two weeks old (MPL-2.0, STD-0003 / STD-0006).
    archive = {
      source  = "hashicorp/archive"
      version = "2.8.1"
    }
  }
}
