# `hosts/terraform/gcp/billing-guard`

Opt-in billing guard run folder layered on [hosts/terraform/gcp/foundation](../foundation/README.md) ([STD-0004](../../../../docs/standards/0004-hosts-code.md), [STD-0005](../../../../docs/standards/0005-tests.md)). Zero `locals` blocks, no state sharing; project IDs, topic ID, and service account email are plain inputs with no defaults.

```mermaid
flowchart LR
  B["Cloud Billing budget<br/>budget-alerts topic"] --> E["Eventarc trigger<br/>budget-kill-switch SA"]
  E --> F["Cloud Functions v2 (python312)<br/>ALLOW_INTERNAL_ONLY, 256M, 0..1"]
  F -->|"costAmount >= budgetAmount<br/>(DRY_RUN=false)"| CB["cloudbilling.googleapis.com<br/>projects.updateBillingInfo ('')"]
  CB --> P["Target projects<br/>roles/billing.projectManager"]
  M["Manual one-time Console link<br/>(no GCP API or provider resource)"] -.-> BQ["BigQuery dataset<br/>billing_export (US)"]
```

## What it creates

- Project APIs on `<prefix>-infra`: `cloudbilling`, `cloudfunctions`, `run`, `eventarc`, `cloudbuild`, `artifactregistry`, `bigquery`, and `storage`.
- Keyless Cloud Functions v2 (Cloud Run-backed) subscriber (`billing-kill-switch`, `python312` standard library only, `ALLOW_INTERNAL_ONLY`, `available_memory = "256M"`, `min_instance_count = 0`, `max_instance_count = 1`) bound to `var.kill_switch_sa_email`, built by dedicated `billing-guard-builder` SA (`build_config.service_account`), and triggered by `var.budget_topic_id`.
- Strictly least-privilege IAM: runtime SA holds `roles/billing.projectManager` on each project in `var.target_project_ids` (granted only when `dry_run = false`) and `roles/run.invoker` on the function's Cloud Run v2 service (direct Pub/Sub Eventarc triggers do not require `roles/eventarc.eventReceiver`); dedicated build SA `billing-guard-builder` holds `roles/logging.logWriter` on `var.infra_project_id`, repository-scoped `roles/artifactregistry.writer` on the dedicated `<function_name>-images` Docker repository, and bucket-scoped `roles/storage.objectViewer` on both the source bucket and the managed staging bucket `gcf-v2-sources-<project_number>-<region>` in `var.primary_region` (never the default Compute Engine SA). On existing projects where GCF v2 already created the staging bucket, import it once with `tofu import google_storage_bucket.gcf_v2_sources <infra_project_id>/gcf-v2-sources-<project_number>-<region>`. No service account JSON keys and no organization-wide billing admin role.
- Safe `dry_run = true` default: holds zero `roles/billing.projectManager` grants and logs `dry_run_would_detach_billing` without calling `projects.updateBillingInfo` until explicitly set to `dry_run = false` with a non-empty `allowed_budget_display_names` allowlist.
- BigQuery billing export dataset (`billing_export` in `US`, `delete_contents_on_destroy = false`, optional `bigquery_default_table_expiration_ms`) in `var.infra_project_id`.

## Manual one-time Cloud Billing to BigQuery export link

Google Cloud provides no public API or OpenTofu/Terraform resource to enable or toggle the Cloud Billing -> BigQuery export link itself `[not tested]`. After applying this folder:

1. Open Google Cloud Console -> Billing -> Billing export (`Standard usage cost` and `Detailed usage cost`).
2. Click Edit settings and select `<infra_project_id>` and the `billing_export` dataset.
3. Wait for Google Cloud to populate the initial billing export tables (`[not tested]`).

## Run order (no state sharing)

1. Apply `../foundation` with `enable_budget_kill_switch = true` and read its outputs `project_ids`, `budget_topic_id`, and `budget_kill_switch_service_account_email`.
1. Copy the example and fill in the private values (keep `dry_run = true` for initial smoke testing, then set `dry_run = false` when ready to arm automatic billing detach):

```sh
cp gcp.tfvars.example gcp.tfvars && chmod 0600 gcp.tfvars
export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/billing-guard"
tofu plan -var-file=gcp.tfvars
```

State is AES-GCM encrypted client-side in GCS (`enforced = true` in `backend.tf`); see [docs/runbooks/encrypt-opentofu-state.md](../../../../docs/runbooks/encrypt-opentofu-state.md).

1. If the kill switch detaches a workload project, re-attaching billing requires a human operator with `roles/billing.user` on the billing account after resolving the runaway spend.

## Validate offline

```sh
tofu fmt -check -recursive
tofu init -backend=false -input=false
tofu validate
tofu test
python3 -m unittest discover -s tests -p 'test_*.py'
```
