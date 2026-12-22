---
id: D-0076
title: Stand up GKE Autopilot billing guard and GCP agent platform audit foundation
status: proposed
date: 2026-12-22
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0046]
supersedes: []
superseded-by:
revisit-when: promotional GCP credits expire or drop below 20 percent; billing-guard is armed with dry_run false; live Vertex AI OpenMaaS endpoints, RAG indices, or eval jobs are proposed; or a public API replaces the manual Console link for BigQuery Billing Export
---

# Stand up GKE Autopilot billing guard and GCP agent platform audit foundation

## Context and Problem Statement

Layering GKE Autopilot (`<prefix>-k8s`) and optional GCP Agent Platform APIs (`<prefix>-ai-foundry`) onto `hosts/terraform/gcp/foundation` (`<prefix>-infra`) introduced two operational requirements under the `$0` extra spend ceiling and `$340` promotional credit pool:

1. **Automated runaway-spend containment and SKU visibility.** Cloud Billing budget notifications warn by email and Pub/Sub, but cannot automatically detach billing from runaway workload projects or query SKU-level spend without a dedicated handler and a BigQuery export dataset (`#1299`, `#1302`, `#1305`, `#1307`, `#1308`).
2. **Non-inference auditability before any Vertex AI usage.** Enabling `aiplatform.googleapis.com` and `cloudasset.googleapis.com` without partitioned Cloud Audit Log export leaves principal access and denied calls transient (`#1310`), while deploying live endpoints or RAG indices prematurely would burn credits.

In parallel, GKE Autopilot required enabling mandatory Google Cloud Managed Service for Prometheus and ordering backup Workload Identity Federation after cluster creation (`#1298`).

## Decision Drivers

- **Zero idle burn:** deploy zero live inference endpoints, RAG indices, or eval jobs (`$0` idle cost).
- **Least-privilege OpenTofu ([STD-0004](../standards/0004-hosts-code.md)):** zero `locals` blocks, zero cross-folder state sharing, zero service account JSON keys, and strictly scoped IAM bindings.
- **Public-repo safety ([D-0013](0013-keep-central-hub-public.md)):** zero real GCP project IDs, org IDs, billing IDs, or personal emails in git; examples use `<prefix>-infra`, `<prefix>-ai-foundry`, `<prefix>-k8s`, and `example.com`.
- **Strict FOSS exit path ([STD-0006](../standards/0006-free-and-open-source-components.md)):** keep portable OpenAI-compatible inference primary so GCP stays optional and removable.

## Considered Options

1. **Standalone `gcp/billing-guard` (dry-run default, pure stdlib GCF v2 + `billing_export`) and non-inference `gcp/agent-platform` (`agent_audit_logs` + partitioned sinks).**
2. **Grant `roles/billing.projectManager` unconditionally using the default Compute Engine build SA.**
3. **Skip BigQuery audit sinks and deploy live Vertex AI endpoints alongside GKE Autopilot.**

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  subgraph INF["<prefix>-infra"]
    T["budget-alerts topic"] --> F["billing-kill-switch<br/>GCF v2 python312 (dry_run=true)"]
    F -.->|"only when dry_run=false"| CB["projects.updateBillingInfo ('')"]
    BQB["BigQuery: billing_export (US)<br/>manual Console link"]
    BQA["BigQuery: agent_audit_logs (US)<br/>partitioned Cloud Audit Logs"]
    SI["infra audit sink<br/>unique writer identity"] --> BQA
  end
  subgraph AI["<prefix>-ai-foundry"]
    SA["ai_foundry audit sink<br/>(aiplatform, cloudasset, logging)"] --> BQA
  end
  subgraph K8S["<prefix>-k8s"]
    GKE["GKE Autopilot<br/>mandatory GMP + backup WIF ordered (#1298)"]
  end
  CB -.-> AI
  CB -.-> K8S
```

### Rules

1. **Standalone `hosts/terraform/gcp/billing-guard/` (`#1299`, `#1302`, `#1305`, `#1307`, `#1308`).**
   - Deploys a pure-stdlib `python312` Cloud Functions v2 subscriber (`billing-kill-switch`, `ALLOW_INTERNAL_ONLY`, `256M`, `0..1` instances) triggered by the `budget-alerts` topic as runtime SA `budget-kill-switch` (granted `roles/run.invoker` only; direct Pub/Sub Eventarc triggers require no `roles/eventarc.eventReceiver`).
   - Uses dedicated least-privilege build SA `billing-guard-builder` (`roles/logging.logWriter` on `infra_project_id`, repository-scoped `roles/artifactregistry.writer` on `${var.function_name}-images`, and bucket-scoped `roles/storage.objectViewer` on both the source bucket and managed `gcf-v2-sources-<number>-<region>`). Preserves Google-managed defaults on `gcf-v2-sources` via `lifecycle { ignore_changes = [cors, lifecycle_rule] }` (`#1307`).
   - Defaults to `dry_run = true` with zero `roles/billing.projectManager` grants until `dry_run = false` is explicitly set alongside a non-empty `allowed_budget_display_names` allowlist. Uses exact bounded `Decimal` comparisons and accepts both CloudEvent and 2-arg GCF v2 background-event signatures (`handle_budget_alert(cloud_event, context=None)`), failing closed if a top-level `message` key is present and non-dict (`#1308`).
   - Creates `US`-only BigQuery dataset `billing_export` (`delete_contents_on_destroy = false`). Linking Cloud Billing to `billing_export` remains a manual one-time Console step (`[not tested]` until enabled) because GCP provides no public API or OpenTofu resource to toggle it.
2. **Non-inference `hosts/terraform/gcp/agent-platform/` (`#1310`).**
   - Enables APIs with `disable_on_destroy = false`: `aiplatform.googleapis.com`, `cloudasset.googleapis.com`, and `logging.googleapis.com` on `<prefix>-ai-foundry`; `bigquery.googleapis.com` and `logging.googleapis.com` on `<prefix>-infra`. Destroying either `billing-guard` or `agent-platform` never disables shared `bigquery.googleapis.com`.
   - Creates `US`-only BigQuery dataset `agent_audit_logs` (`delete_contents_on_destroy = false`, `max_time_travel_hours = 168`) and partitioned Cloud Logging sinks (`activity`, `data_access`, `system_event`, `policy`) on `<prefix>-infra` and opt-in `<prefix>-ai-foundry` (`enable_ai_foundry_audit_sink = true`), granting `roles/bigquery.dataEditor` on `agent_audit_logs` only to each sink's `unique_writer_identity`.
   - Ships read-only SQL templates in `hosts/terraform/gcp/agent-platform/README.md` for `agent-platform-access-audit` and monthly `billing_export` SKU breakdowns (always time-filtered to stay inside free-tier scan limits). Live table creation waits on the first matching audit event (`[not tested]`).
3. **GKE Autopilot foundation alignment (`#1298`).** Keeps mandatory Managed Service for Prometheus enabled on `<prefix>-k8s` and orders backup Workload Identity Federation after cluster creation so fresh applies succeed deterministically.
4. **Strict `STD-0006` FOSS exit path for optional Vertex OpenMaaS.** OpenRouter, OmniRoute, and the local GPU endpoint remain the primary portable inference path. Optional Vertex AI OpenMaaS (bounded by the `$340` credit pool, `$35/mo` budget alert, and optional billing kill switch) stays strictly opt-in behind standard OpenAI-compatible client configuration. Exiting GCP audit export requires removing the sinks, archiving any needed BigQuery rows, manually emptying `agent_audit_logs` and `billing_export`, and running `tofu destroy` (`disable_on_destroy = false` preserves already-enabled APIs).

### Consequences

- Good: runaway spend containment is rehearsable in `dry_run = true` with zero live billing-detach privileges.
- Good: Cloud Audit Logs and SKU billing exports accumulate in partitioned `US`-only datasets with zero idle inference cost.
- Good: zero default Compute Engine SA abuse and zero project-wide Artifact Registry, Storage, or BigQuery grants.
- Bad: linking Cloud Billing export to `billing_export` requires one manual Console action and cannot be verified solely from OpenTofu.
- Bad: `delete_contents_on_destroy = false` requires explicit manual dataset cleanup before destroying the datasets.

### Confirmation

- Offline checks in `hosts/terraform/gcp/billing-guard/` and `hosts/terraform/gcp/agent-platform/` pass (`tofu fmt -check -recursive`, `tofu init -backend=false`, `tofu validate`, `tofu test`, and `python3 -m unittest discover -s tests -p 'test_*.py'` for `billing-guard`).
- Live population of `billing_export` and `agent_audit_logs` partitioned tables and armed `dry_run = false` billing-detach rehearsal remain `[not tested]` as of `2026-12-22`.

### Exit path

Swap any Vertex OpenMaaS endpoint back to OmniRoute, OpenRouter, or the local GPU via standard OpenAI-compatible base URL configuration; archive BigQuery exports to open Parquet/JSON; and destroy `billing-guard` and `agent-platform` independently without disabling shared project APIs.

## Pros and Cons of the Options

### 2. Unconditional `roles/billing.projectManager` and default Compute Engine SA

- Good: fewer Terraform IAM resources.
- Bad: exposes live billing-detach privilege during dry-run testing and relies on a broad or unconfigured default build SA.

### 3. Deploy live Vertex AI endpoints without audit export

- Good: faster initial model tests.
- Bad: violates `$0` idle burn, consumes promotional credits unmonitored, and drops principal-access audit trails.

## More Information

- Merged PRs cited: `#1298`, `#1299`, `#1302`, `#1305`, `#1307`, `#1308`, `#1310`.
- Paths and index rows: `hosts/terraform/gcp/billing-guard/`, `hosts/terraform/gcp/agent-platform/`, `hosts/terraform/gcp/gke-autopilot/`, and `hosts/AGENT-PICKS.md` rows `274`–`281`, `284`, and `287`.
- Placeholder naming follows [D-0013](0013-keep-central-hub-public.md) (`<prefix>-infra`, `<prefix>-ai-foundry`, `<prefix>-k8s`, `example.com`).
