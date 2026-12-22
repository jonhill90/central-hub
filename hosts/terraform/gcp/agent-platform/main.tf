# Non-inference Google-native foundation for Vertex AI / Agent Platform:
# (1) enables required APIs on ai_foundry_project_id and infra_project_id with disable_on_destroy = false,
# (2) creates the US-only BigQuery dataset agent_audit_logs with delete_contents_on_destroy = false, and
# (3) routes Cloud Audit Logs via partitioned BigQuery sinks with dataset-scoped roles/bigquery.dataEditor.
# Zero live inference resources deployed ($0 idle cost). Zero locals blocks, zero state sharing (STD-0004).

# ---- Required APIs on the AI foundry project --------------------------------------------

resource "google_project_service" "ai_foundry" {
  for_each = toset([
    "aiplatform.googleapis.com",
    "cloudasset.googleapis.com",
    "logging.googleapis.com",
  ])

  project            = var.ai_foundry_project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Required APIs on the infra project -------------------------------------------------
# Note: bigquery.googleapis.com is also managed with disable_on_destroy = false in gcp/billing-guard.
# Keeping disable_on_destroy = false prevents destroying one folder from disabling APIs for the other.

resource "google_project_service" "infra" {
  for_each = toset([
    "bigquery.googleapis.com",
    "logging.googleapis.com",
  ])

  project            = var.infra_project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- US-only BigQuery dataset for partitioned Cloud Audit Logs --------------------------

resource "google_bigquery_dataset" "agent_audit_logs" {
  project                     = var.infra_project_id
  dataset_id                  = var.audit_dataset_id
  friendly_name               = "Agent Platform Audit Logs"
  description                 = "Partitioned Cloud Audit Logs exported from infra and optional AI foundry projects for read-only agent-platform-access-audit queries."
  location                    = var.audit_dataset_location
  delete_contents_on_destroy  = false
  default_table_expiration_ms = var.audit_default_table_expiration_ms
  max_time_travel_hours       = 168

  labels = {
    managed_by = "opentofu"
    workload   = "agent-platform"
    purpose    = "audit-logs"
  }

  depends_on = [google_project_service.infra]
}

# ---- Partitioned Cloud Audit Logs sinks and dataset-scoped writer IAM -------------------

resource "google_logging_project_sink" "infra_audit" {
  project                = var.infra_project_id
  name                   = "${var.audit_sink_name}-infra"
  description            = "Exports infra project Cloud Audit Logs into partitioned BigQuery tables."
  destination            = "bigquery.googleapis.com/projects/${var.infra_project_id}/datasets/${google_bigquery_dataset.agent_audit_logs.dataset_id}"
  filter                 = "log_id(\"cloudaudit.googleapis.com/activity\") OR log_id(\"cloudaudit.googleapis.com/data_access\") OR log_id(\"cloudaudit.googleapis.com/system_event\") OR log_id(\"cloudaudit.googleapis.com/policy\")"
  unique_writer_identity = true

  bigquery_options {
    use_partitioned_tables = true
  }

  depends_on = [
    google_project_service.infra,
    google_bigquery_dataset.agent_audit_logs,
  ]
}

resource "google_bigquery_dataset_iam_member" "infra_audit_sink_writer" {
  project    = google_bigquery_dataset.agent_audit_logs.project
  dataset_id = google_bigquery_dataset.agent_audit_logs.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_logging_project_sink.infra_audit.writer_identity
}

resource "google_logging_project_sink" "ai_foundry_audit" {
  count = var.enable_ai_foundry_audit_sink ? 1 : 0

  project                = var.ai_foundry_project_id
  name                   = "${var.audit_sink_name}-ai-foundry"
  description            = "Exports AI foundry project Cloud Audit Logs into partitioned BigQuery tables."
  destination            = "bigquery.googleapis.com/projects/${var.infra_project_id}/datasets/${google_bigquery_dataset.agent_audit_logs.dataset_id}"
  filter                 = "log_id(\"cloudaudit.googleapis.com/activity\") OR log_id(\"cloudaudit.googleapis.com/data_access\") OR log_id(\"cloudaudit.googleapis.com/system_event\") OR log_id(\"cloudaudit.googleapis.com/policy\")"
  unique_writer_identity = true

  bigquery_options {
    use_partitioned_tables = true
  }

  depends_on = [
    google_project_service.ai_foundry,
    google_bigquery_dataset.agent_audit_logs,
  ]
}

resource "google_bigquery_dataset_iam_member" "ai_foundry_audit_sink_writer" {
  count = var.enable_ai_foundry_audit_sink ? 1 : 0

  project    = google_bigquery_dataset.agent_audit_logs.project
  dataset_id = google_bigquery_dataset.agent_audit_logs.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_logging_project_sink.ai_foundry_audit[0].writer_identity
}
