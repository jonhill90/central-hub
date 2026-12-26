---
title: Deploy the Azure AI Landing Zone spoke with OpenTofu
status: draft
kind: manual
trigger: on request
runner: the owner, or an agent lane
outcome: hosts/terraform/azure/ai-hub is validated offline (or applied to an authorized Azure subscription) with encrypted state, private networking, keyless identity, and a monthly budget alert
needs: opentofu >= 1.10.0, azure cli (az) or OIDC federation for live runs, GCS state bucket and TF_VAR_state_key
private-values: [ARM_SUBSCRIPTION_ID, ARM_TENANT_ID, ARM_CLIENT_ID, TF_VAR_state_key, agent_azure_principal_id]
files: [hosts/terraform/azure/ai-hub/main.tf, hosts/terraform/azure/ai-hub/ai-hub.tfvars.example, hosts/terraform/azure/ai-hub/tests/ai_hub.tftest.hcl]
last-tested: 2026-12-26, gemini-helium-low, offline tofu validate and tofu test (mock provider)
superseded-by:
---

# Deploy the Azure AI Landing Zone spoke with OpenTofu

## Before you start

Confirm the core platform boundary: `central-hub` core remains strict FOSS (`STD-0006`), while this spoke follows Microsoft's vendor-native Azure AI Landing Zone (CAF/WAF) baseline ([D-0087](../decisions/0087-build-azure-ai-hub-as-vendor-native-landing-zone-spoke.md)). Do not run `tofu apply` without explicit owner spend approval.

## Steps

1. Run offline validation and mock tests first (strictly `$0` spend).
   why: catches schema, formatting, and policy regressions without touching any Azure API.

   ```sh
   cd hosts/terraform/azure/ai-hub
   tofu fmt -check -recursive
   tofu init -backend=false
   tofu validate
   tofu test
   ```

   expect: `Success! The configuration is valid.` and `Success! 2 passed, 0 failed.`

2. Prepare a git-ignored `ai-hub.tfvars` from `ai-hub.tfvars.example` and authenticate keylessly.
   why: avoids static secrets and keeps real subscription, tenant, and object IDs out of git (`D-0013`).

   ```sh
   cp ai-hub.tfvars.example ai-hub.tfvars
   chmod 600 ai-hub.tfvars
   export ARM_USE_OIDC=true
   # Or interactively during bootstrap: az login
   ```

   expect: `ai-hub.tfvars` exists locally with mode `0600` and placeholder values replaced.

3. Initialize encrypted remote state ([D-0085](../decisions/0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md)) and review the plan.
   why: ensures state ciphertext hides resource and tenant identifiers before any live apply.

   ```sh
   tofu init -reconfigure \
     -backend-config="bucket=<state-bucket>" \
     -backend-config="prefix=azure/ai-hub"
   tofu plan -var-file=ai-hub.tfvars -out=ai-hub.tfplan
   ```

   expect: plan shows only resources inside `rg-<prefix>-<env>-aihub` plus the monthly spend alert threshold.

4. Apply only after reviewing the plan and confirming the monthly budget cap.
   why: enforces the cost guardrail before creating cloud resources.

   ```sh
   tofu apply ai-hub.tfplan
   ```

   expect: outputs print resource IDs and the configured `monthly_budget_amount`.

## If it fails

- Stop immediately on any unexpected `azurerm` role assignment or public network exposure in `tofu plan`.
- To tear down the spoke and exit back to the FOSS core:

  ```sh
  tofu destroy -var-file=ai-hub.tfvars
  ```

- Note that Key Vault purge protection is enabled, so a destroyed vault remains soft-deleted until its retention period expires (7 days by default).

## Afterwards

Record any live deployment proof (subscription environment label, plan summary, budget alert receipt) in the corresponding PR or wave report. Do not paste secrets, subscription IDs, or tenant IDs into git.

## Related

- Spec: [SPEC-0029](../specs/0029-azure-ai-landing-zone-spoke-blueprint.md)
- Decision: [D-0087](../decisions/0087-build-azure-ai-hub-as-vendor-native-landing-zone-spoke.md)
- State encryption: [encrypt-opentofu-state.md](encrypt-opentofu-state.md)
