# Keyless authentication only: sign in via GitHub Actions / workload OIDC
# (`ARM_USE_OIDC=true` with `ARM_TENANT_ID`, `ARM_CLIENT_ID`, and federated token),
# or `az login` during interactive bootstrap. Never store client secrets in this repo.
# `ARM_SUBSCRIPTION_ID` is supplied via the environment.
provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
  }

  storage_use_azuread             = true
  resource_provider_registrations = "none"
  resource_providers_to_register = [
    "Microsoft.KeyVault",
    "Microsoft.Storage",
    "Microsoft.Network",
    "Microsoft.ManagedIdentity",
    "Microsoft.OperationalInsights",
    "Microsoft.Insights",
    "Microsoft.MachineLearningServices",
    "Microsoft.Consumption",
  ]
}
