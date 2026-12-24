# `hosts/terraform/gcp/gke-autopilot`

GKE Autopilot run folder for Hermes Agent, layered on [hosts/terraform/gcp/foundation](../foundation/README.md) ([STD-0004](../../../../docs/standards/0004-hosts-code.md), [STD-0005](../../../../docs/standards/0005-tests.md)). Zero `locals` blocks, no state sharing; project IDs, the WIF pool name, `github_repository` and all CIDRs are plain inputs with no defaults.

```mermaid
flowchart LR
  F["gcp/foundation outputs<br/>k8s_project_id, WIF pool name"] --> G["gcp/gke-autopilot"]
  G --> VPC["Private VPC + subnet<br/>Private Google Access + Cloud NAT (ERRORS_ONLY logs)"]
  G --> CL["GKE Autopilot (1 free cluster)<br/>private nodes + DNS-only IAM control plane"]
  G --> D["gke-hermes-deployer SA<br/>container.developer + 2 per-secret accessors"]
  G --> B["GCS backup bucket (30d lifecycle)<br/>hermes-backup-gcs GKE WIF SA"]
```

## What it creates

- Project APIs on the `<prefix>-k8s` project: `container`, `compute`, `secretmanager`, `storage`, `logging`, `monitoring`, `iam`, `iamcredentials`.
- Private VPC, node subnet with `private_ip_google_access = true`, Cloud Router and Cloud NAT (`AUTO_ONLY`, `ERRORS_ONLY` logs) scoped to the node primary range plus the `pods` secondary range.
- One GKE Autopilot cluster in the primary US region: `REGULAR` channel, private nodes, DNS-based IAM control-plane endpoint only (`ip_endpoints_config.enabled = false`, `dns_endpoint_config.allow_external_traffic = true`), `SYSTEM_COMPONENTS` logging/monitoring, managed Prometheus disabled, `deletion_protection` on by default.
- `gke-hermes-deployer` service account: `roles/container.developer` on the project, `roles/secretmanager.secretAccessor` on two empty Secret Manager shells only (`hermes-openrouter-api-key`, `hermes-google-api-key`), and `roles/iam.workloadIdentityUser` bound to `attribute.repository/<owner>/<repo>` (the foundation provider condition locks `refs/heads/main` and `gcp-gke-deploy`).
- GCS backup bucket `<workload_project_id>-hermes-backups`: uniform access, public access prevention enforced, versioning, 30-day deletion lifecycle for aged and noncurrent objects, `force_destroy = false`, and `hermes-backup-gcs` allowed as `roles/storage.objectUser` on the bucket and as GKE Workload Identity `hermes-agent/hermes-backup`.

## Run order (no state sharing)

1. Apply `../foundation` first and read its outputs `k8s_project_id` and `workload_identity_pool_name`.
2. Copy the example and fill in the private values:

```sh
cp gcp.tfvars.example gcp.tfvars && chmod 0600 gcp.tfvars
export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/gke-autopilot"
tofu plan -var-file=gcp.tfvars
```

State is AES-GCM encrypted client-side in GCS (`enforced = true` in `backend.tf`); see [docs/runbooks/encrypt-opentofu-state.md](../../../../docs/runbooks/encrypt-opentofu-state.md).

## Day-1 billing guardrails (G5)

- In the Google Cloud console on day 1, enable BigQuery Billing Export into the `<prefix>-infra` project (free within the BigQuery sandbox/free tier `[not tested]`) so SKU-level Autopilot and Cloud NAT costs are visible; the automated billing-detach Cloud Run handler is deferred to Slice 2.
- Keep `enable_staging_vm = false` in `../workload-placement` while GKE runs 24/7 (`~$26-$28/mo` modeled `[not tested]`): the `$35/mo` budget with `FORECASTED_SPEND` 100% alert and the opt-in `$300/yr` credit-pool guard leave roughly one month of buffer before the `$340` credit pool is exhausted.
- Seed the two Secret Manager versions out of band after apply; OpenTofu state holds no secret value.

## Validate offline

```sh
tofu fmt -check
tofu init -backend=false
tofu validate
tofu test
```

## Exit path (`STD-0006`)

The same `jyje/hermes-agent-helm` (MIT) chart and `values-hardened.yaml` run on `c1` or any CNCF cluster; GKE-specific lines are `runtimeClassName: gvisor`, `storageClass: standard-rwo`, and the out-of-band Secret. Copy the final SQLite `.backup()` from GCS, enable `hermesAgentEnabled` on `c1`, then `tofu destroy` this folder and `../foundation`.
