# `hosts/terraform/gcp/foundation`

Google Cloud Architecture Framework (GCAF) foundation run folder ([STD-0004](../../../../docs/standards/0004-hosts-code.md), [D-0048](../../../../docs/decisions/0048-build-the-lab-with-opentofu-and-ansible-core.md)):

- Two folders under the Google Cloud organisation (`fldr-infra` and `fldr-ai-foundry`) and two isolated projects (`<project_id_prefix>-infra` and `<project_id_prefix>-ai-foundry`) attached to the billing account.
- Four baseline organisation policies: `iam.disableServiceAccountKeyCreation` (enforced), `gcp.resourceLocations` (default `in:us-locations`), `storage.uniformBucketLevelAccess` (enforced) and `compute.vmExternalIpAccess` (deny-all default).
- Monthly billing budget (`$35/mo` default, alerts at 50%, 80%, 95% and 100% of current spend) publishing alert messages to Pub/Sub topic `budget-alerts` (notifications only; stopping spend automatically requires deploying a separate billing-detach subscriber in a follow-up stack).
- Keyless IAM Workload Identity Federation pool, OIDC provider and `agent-gcp` service account (`roles/iam.workloadIdentityUser` bound only to `var.oidc_allowed_subject`, zero service account JSON keys).

## Run

Follow [docs/runbooks/set-up-gcp-gcaf-foundation.md](../../../../docs/runbooks/set-up-gcp-gcaf-foundation.md) to prepare Cloud Identity Free, two FIDO2 emergency access accounts and the bootstrap project first, then run:

```sh
install -d -m 0700 "$HOME/.local/state/central-hub"
cp gcp.tfvars.example gcp.tfvars && chmod 0600 gcp.tfvars
# Fill in the real organisation, billing, bootstrap project and OIDC values in gcp.tfvars.
tofu init -backend-config="path=$HOME/.local/state/central-hub/gcp-foundation.tfstate"
tofu plan -var-file=gcp.tfvars
```

Keep `$HOME/.local/state/central-hub/gcp-foundation.tfstate` and `gcp.tfvars` at mode `0600`. Both are outside git (`*.tfstate*` and `*.tfvars` in `.gitignore`).
