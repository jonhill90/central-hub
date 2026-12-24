# `hosts/terraform/gcp/foundation`

Google Cloud Architecture Framework (GCAF) foundation run folder ([STD-0004](../../../../docs/standards/0004-hosts-code.md), [D-0048](../../../../docs/decisions/0048-build-the-lab-with-opentofu-and-ansible-core.md)):

- Two folders under the Google Cloud organisation (`fldr-infra` and `fldr-ai-foundry`) and three isolated projects (`<project_id_prefix>-infra`, `<project_id_prefix>-ai-foundry` and `<project_id_prefix>-k8s`) attached to the billing account.
- Eight baseline organisation policies: `iam.disableServiceAccountKeyCreation` (enforced), `gcp.resourceLocations` (default `in:us-locations`), `storage.uniformBucketLevelAccess` (enforced), `compute.vmExternalIpAccess` (deny-all default), `storage.publicAccessPrevention` (enforced), `compute.requireOsLogin` (enforced), `compute.requireShieldedVm` (enforced), `compute.skipDefaultNetworkCreation` (enforced), plus opt-in Domain Restricted Sharing (`iam.allowedPolicyMemberDomains` via `var.allowed_customer_ids`).
- Scoped Data Access audit logs (`ADMIN_READ`, `DATA_READ`, `DATA_WRITE`) for `secretmanager.googleapis.com` and `iam.googleapis.com` on the AI foundry and Kubernetes projects.
- Monthly billing budget (`$35/mo` default, alerts at 50%, 80%, 95% and 100% of current spend plus a `FORECASTED_SPEND` 100% rule) publishing alert messages to Pub/Sub topic `budget-alerts` (notifications only; stopping spend automatically requires deploying a separate billing-detach subscriber in a follow-up stack). The budget filters cover all three projects.
- Opt-in org-level Essential Contacts (`var.essential_contact_email`) for `SECURITY`, `BILLING`, `SUSPENSION` and `LEGAL`.
- Keyless IAM Workload Identity Federation pool, OIDC provider and `agent-gcp` service account (`roles/iam.workloadIdentityUser` bound only to `var.oidc_allowed_subject`, zero service account JSON keys), plus an opt-in GitHub Actions OIDC provider (`github-actions`) in the same pool locked to `refs/heads/main` and `gcp-gke-deploy`.
- Outputs for the next run folder (`gcp/gke-autopilot`): `k8s_project_id`, `workload_identity_pool_name`, `github_workload_identity_provider_name`, `budget_kill_switch_service_account_email` and `budget_kill_switch_subscription_id`.

## Day-1 billing visibility (G5)

Enable BigQuery Billing Export in the console for `<project_id_prefix>-infra` on day 1 so SKU-level GKE Autopilot and Cloud NAT costs are visible; the automated billing-detach Cloud Run handler is deferred to Slice 2. Keep `enable_staging_vm = false` in `gcp/workload-placement` while GKE runs 24/7 and keep the `$300/yr` credit-pool guard armed as a warning before the `$340` credit pool is exhausted.

## Run

Follow [docs/runbooks/set-up-gcp-gcaf-foundation.md](../../../../docs/runbooks/set-up-gcp-gcaf-foundation.md) to prepare Cloud Identity Free, two FIDO2 emergency access accounts and the bootstrap project first, then run:

```sh
cp gcp.tfvars.example gcp.tfvars && chmod 0600 gcp.tfvars
# Fill in the real organisation, billing, bootstrap project and OIDC values in gcp.tfvars.
export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/foundation"
tofu plan -var-file=gcp.tfvars
```

State is AES-GCM encrypted client-side in GCS (`enforced = true` in `backend.tf`); see [docs/runbooks/encrypt-opentofu-state.md](../../../../docs/runbooks/encrypt-opentofu-state.md).

Keep `$HOME/.local/state/central-hub/gcp-foundation.tfstate` and `gcp.tfvars` at mode `0600`. Both are outside git (`*.tfstate*` and `*.tfvars` in `.gitignore`).
