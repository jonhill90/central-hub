terraform {
  required_version = ">= 1.10.0"

  required_providers {
    # Matches hosts/terraform/azure/backup/versions.tf (MPL-2.0, STD-0003 / STD-0006).
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "5.11.0"
    }
  }
}
