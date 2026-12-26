---
id: SPEC-0029
kind: spec
title: Author vendor-native Azure AI Landing Zone spoke OpenTofu blueprint
status: proposed
created: 2026-12-26
updated: 2026-12-26
supersedes: []
superseded-by:
---

# Spec 0029: Author vendor-native Azure AI Landing Zone spoke OpenTofu blueprint

## Context

Central Hub's core platform remains strict FOSS (`STD-0006`). For optional cloud spokes, [D-0087](../decisions/0087-build-azure-ai-hub-as-vendor-native-landing-zone-spoke.md) proposes following vendor-native Cloud Adoption Framework (CAF) and Well-Architected Framework (WAF) baselines. This spec introduces an offline-validated, `$0`-spend OpenTofu blueprint under `hosts/terraform/azure/ai-hub/` implementing Microsoft's Azure AI Landing Zone baseline (`Azure Hub`).

## Approach

- **Root module (`hosts/terraform/azure/ai-hub/`):** Uses pinned `hashicorp/azurerm` `5.11.0` matching `hosts/terraform/azure/backup/versions.tf`, with native OpenTofu `pbkdf2` + `aes_gcm` state encryption (`enforced = true`, partial `backend "gcs" {}`) per [D-0085](../decisions/0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md).
- **Private networking:** Provisions an isolated VNet with dedicated `snet-private-endpoints` and `snet-ai-workloads` subnets, deny-all-inbound NSGs, private DNS zones (`privatelink.vaultcore.azure.net`, `privatelink.blob.core.windows.net`), VNet links, and private endpoints.
- **Keyless identity & RBAC:** Provisions a User-Assigned Managed Identity (`azurerm_user_assigned_identity.ai_hub`) with least-privilege RBAC assignments (`Key Vault Secrets User`, `Storage Blob Data Contributor`) and an optional scoped `Reader` assignment for `agent-azure`. Zero static keys or client secrets are stored.
- **Hardened backing services & AI Foundry skeleton:** Configures Azure Key Vault (RBAC enabled, purge protection, soft delete, `public_network_access_enabled = false`, default `Deny` network ACLs), Storage Account (`shared_access_key_enabled = false`, `public_network_access = "Disabled"`, default `Deny` network rules), Log Analytics + Application Insights, and `azurerm_ai_foundry` + `azurerm_ai_foundry_project`.
- **Cost guardrail:** Adds `azurerm_consumption_budget_resource_group.ai_hub` with 50% actual, 80% forecasted, and 100% actual threshold notifications and variable validation capping `monthly_budget_amount` at `<= 500` USD (default `50`).
- **Offline verification & runbook:** Adds `tests/ai_hub.tftest.hcl` using `mock_provider "azurerm"` and documents day-0 deployment and teardown in [deploy-azure-ai-hub-spoke.md](../runbooks/deploy-azure-ai-hub-spoke.md).

## Acceptance criteria

- [ ] `cd hosts/terraform/azure/ai-hub && tofu fmt -check -recursive && tofu init -backend=false && tofu validate && tofu test` exits `0` with all mock tests passing.
- [ ] `ai-hub.tfvars.example` contains only placeholder values with zero real subscription IDs, tenant IDs, secrets, or private lab hostnames (`D-0013`).
- [ ] `.github/docs-check/run.sh front-matter` and `.github/docs-check/run.sh guards` exit `0`.

## Out of scope

- Running `tofu apply` or `tofu plan` against any live Azure subscription (`$0` spend guardrail).
- Modifying `hosts/terraform/azure/backup/` or any `c1` manifests.
- Deploying live LLM models or paid Azure AI compute endpoints.
