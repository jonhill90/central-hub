terraform {
  required_version = ">= 1.8.0"

  required_providers {
    # 8.12.0 (2026-11-17) is the newest release at least two weeks old on 2026-12-12 (STD-0003
    # rule 1). The provider is MPL-2.0 (docs/standards/components.yaml, Google Cloud).
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
  }
}
