# `hosts/terraform/gcp/agent-platform`

Non-inference Google-native foundation run folder layered on [hosts/terraform/gcp/foundation](../foundation/README.md) ([STD-0004](../../../../docs/standards/0004-hosts-code.md), [STD-0005](../../../../docs/standards/0005-tests.md)). Zero `locals` blocks, no state sharing; project IDs are plain inputs with no defaults.

Deploys zero live inference endpoints, RAG indices, or eval jobs (`$0` idle cost). Model inference calls require separate parameter confirmation before execution.

```mermaid
flowchart LR
  subgraph AI["ai_foundry_project_id"]
    AI_API["APIs (disable_on_destroy=false)<br/>aiplatform, cloudasset, logging"]
    AI_SINK["Cloud Logging sink (opt-in default true)<br/>agent-audit-logs-to-bq-ai-foundry"]
  end
  subgraph INF["infra_project_id"]
    INF_API["APIs (disable_on_destroy=false)<br/>bigquery, logging"]
    INF_SINK["Cloud Logging sink<br/>agent-audit-logs-to-bq-infra"]
    BQ["BigQuery dataset<br/>agent_audit_logs (US, delete_contents_on_destroy=false)"]
    BE["billing_export dataset<br/>(from gcp/billing-guard)"]
  end
  AI_SINK -->|"unique writer identity<br/>dataset roles/bigquery.dataEditor"| BQ
  INF_SINK -->|"unique writer identity<br/>dataset roles/bigquery.dataEditor"| BQ
  Q["Read-only agent-platform-access-audit<br/>and SKU cost SQL queries"] --> BQ
  Q --> BE
```

## What it creates

- Project APIs on `var.ai_foundry_project_id` (`disable_on_destroy = false`): `aiplatform.googleapis.com` (Vertex AI / Agent Platform OpenMaaS, Evaluation, RAG Engine), `cloudasset.googleapis.com` (principal/asset resolution for `agent-platform-access-audit`), and `logging.googleapis.com`.
- Project APIs on `var.infra_project_id` (`disable_on_destroy = false`): `bigquery.googleapis.com` and `logging.googleapis.com`. Safe alongside [gcp/billing-guard](../billing-guard/README.md), which also sets `disable_on_destroy = false` on `bigquery.googleapis.com` so destroying one folder never disables BigQuery for the other.
- BigQuery dataset `agent_audit_logs` (configurable via `var.audit_dataset_id`, default `agent_audit_logs`, `US`-only validated via `var.audit_dataset_location`, `delete_contents_on_destroy = false`, `max_time_travel_hours = 168`) in `var.infra_project_id`.
- Partitioned Cloud Logging project sinks (`bigquery_options.use_partitioned_tables = true`, `unique_writer_identity = true`) on `var.infra_project_id` and optionally `var.ai_foundry_project_id` (`var.enable_ai_foundry_audit_sink = true` by default) exporting `activity`, `data_access`, `system_event`, and `policy` Cloud Audit Logs into `agent_audit_logs`.
- Dataset-scoped `google_bigquery_dataset_iam_member` granting `roles/bigquery.dataEditor` on `agent_audit_logs` only to each sink's `writer_identity` (zero project-wide BigQuery IAM grants, zero service account JSON keys).

## Run order (no state sharing)

1. Apply `../foundation` first and read `project_ids` (`infra` and `ai_foundry`).
1. Copy the example and fill in the private values:

```sh
cp gcp.tfvars.example gcp.tfvars && chmod 0600 gcp.tfvars
export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/agent-platform"
tofu plan -var-file=gcp.tfvars
```

State is AES-GCM encrypted client-side in GCS (`enforced = true` in `backend.tf`); see [docs/runbooks/encrypt-opentofu-state.md](../../../../docs/runbooks/encrypt-opentofu-state.md).

1. Cloud Logging creates each partitioned table (`cloudaudit_googleapis_com_activity`, `cloudaudit_googleapis_com_data_access`, `cloudaudit_googleapis_com_policy`, `cloudaudit_googleapis_com_system_event`) lazily after the first matching audit event lands (`[not tested]` until live apply and first event).

## Read-only `agent-platform-access-audit` SQL queries

Always keep a time filter on `timestamp` (or `_PARTITIONDATE` on ingestion-time-partitioned tables) to prune partitions and stay within BigQuery free-tier scan limits. Replace `prj-example-infra` and `XXXXXX_XXXXXX_XXXXXX` with private values at run time.

### 1. Recent Vertex AI / Agent Platform activity and data access by principal

```sql
SELECT
  timestamp,
  resource.labels.project_id AS project_id,
  protopayload_auditlog.authenticationInfo.principalEmail AS principal_email,
  protopayload_auditlog.serviceName AS service_name,
  protopayload_auditlog.methodName AS method_name,
  protopayload_auditlog.resourceName AS resource_name,
  protopayload_auditlog.status.code AS status_code
FROM `prj-example-infra.agent_audit_logs.cloudaudit_googleapis_com_data_access`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  AND protopayload_auditlog.serviceName IN (
    'aiplatform.googleapis.com',
    'cloudasset.googleapis.com'
  )
ORDER BY timestamp DESC
LIMIT 200;
```

### 2. Permission checks and denied calls across Admin Activity and Policy logs

```sql
SELECT
  'activity' AS log_stream,
  timestamp,
  resource.labels.project_id AS project_id,
  protopayload_auditlog.authenticationInfo.principalEmail AS principal_email,
  protopayload_auditlog.methodName AS method_name,
  auth.permission AS permission_checked,
  auth.granted AS permission_granted,
  auth.resource AS target_resource
FROM `prj-example-infra.agent_audit_logs.cloudaudit_googleapis_com_activity`,
  UNNEST(protopayload_auditlog.authorizationInfo) AS auth
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
  AND (
    protopayload_auditlog.serviceName = 'aiplatform.googleapis.com'
    OR auth.granted = FALSE
  )
UNION ALL
SELECT
  'policy' AS log_stream,
  timestamp,
  resource.labels.project_id AS project_id,
  protopayload_auditlog.authenticationInfo.principalEmail AS principal_email,
  protopayload_auditlog.methodName AS method_name,
  auth.permission AS permission_checked,
  auth.granted AS permission_granted,
  auth.resource AS target_resource
FROM `prj-example-infra.agent_audit_logs.cloudaudit_googleapis_com_policy`,
  UNNEST(protopayload_auditlog.authorizationInfo) AS auth
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
  AND (
    protopayload_auditlog.serviceName = 'aiplatform.googleapis.com'
    OR auth.granted = FALSE
  )
ORDER BY timestamp DESC
LIMIT 200;
```

### 3. System events and IAM policy mutations summary (30 days)

```sql
SELECT
  'system_event' AS log_stream,
  resource.labels.project_id AS project_id,
  protopayload_auditlog.serviceName AS service_name,
  protopayload_auditlog.methodName AS method_name,
  COUNT(*) AS event_count
FROM `prj-example-infra.agent_audit_logs.cloudaudit_googleapis_com_system_event`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
GROUP BY project_id, service_name, method_name
UNION ALL
SELECT
  'policy' AS log_stream,
  resource.labels.project_id AS project_id,
  protopayload_auditlog.serviceName AS service_name,
  protopayload_auditlog.methodName AS method_name,
  COUNT(*) AS event_count
FROM `prj-example-infra.agent_audit_logs.cloudaudit_googleapis_com_policy`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY)
GROUP BY project_id, service_name, method_name
ORDER BY event_count DESC;
```

### 4. Monthly `billing_export` SKU breakdown (gross, credits, net)

Queries the separate `billing_export` dataset managed by [gcp/billing-guard](../billing-guard/README.md) after the manual Console billing-export link is enabled (`[not tested]` until export populates).

```sql
SELECT
  invoice.month AS invoice_month,
  project.id AS project_id,
  service.description AS service_description,
  sku.description AS sku_description,
  ROUND(SUM(cost), 2) AS gross_cost,
  ROUND(SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c), 0)), 2) AS total_credits,
  ROUND(SUM(cost) + SUM(IFNULL((SELECT SUM(c.amount) FROM UNNEST(credits) AS c), 0)), 2) AS net_cost
FROM `prj-example-infra.billing_export.gcp_billing_export_v1_XXXXXX_XXXXXX_XXXXXX`
WHERE invoice.month = FORMAT_DATE('%Y%m', CURRENT_DATE())
GROUP BY invoice_month, project_id, service_description, sku_description
ORDER BY net_cost DESC;
```

## FOSS exit path and cost envelope (`STD-0006`)

- OpenRouter, OmniRoute, and the local GPU endpoint remain the primary portable inference path.
- Vertex AI OpenMaaS (bounded by the `$340` promotional credit pool and `$35/mo` budget alert in [gcp/foundation](../foundation/README.md) plus optional kill switch in [gcp/billing-guard](../billing-guard/README.md)) is strictly opt-in behind standard OpenAI-compatible client configuration.
- This run folder deploys zero live inference resources (`$0` idle cost). To exit GCP audit export, remove the sinks, export or archive any needed BigQuery rows, empty `agent_audit_logs` manually (`delete_contents_on_destroy = false` prevents accidental deletion), and run `tofu destroy`; already-enabled APIs stay untouched (`disable_on_destroy = false`).

## Validate offline

```sh
tofu fmt -check -recursive
tofu init -backend=false -input=false
tofu validate
tofu test
```
