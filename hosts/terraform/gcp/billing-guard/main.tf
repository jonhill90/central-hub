# Opt-in GCP billing guard: (1) keyless Cloud Functions v2 (Cloud Run-backed) subscriber on
# budget-alerts that detaches Cloud Billing from target workload projects at >= 100% spend,
# and (2) BigQuery dataset for manual Console-linked Cloud Billing export.
# Zero locals blocks, zero state sharing (STD-0004).

# ---- Required APIs on the infra project --------------------------------------------------

resource "google_project_service" "infra" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    "cloudbilling.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudfunctions.googleapis.com",
    "eventarc.googleapis.com",
    "run.googleapis.com",
    "storage.googleapis.com",
  ])

  project            = var.infra_project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Hardened GCS source bucket and reproducible function archive ------------------------

data "archive_file" "kill_switch_source" {
  type        = "zip"
  output_path = "${path.module}/.terraform/billing-kill-switch.zip"

  source {
    content  = file("${path.module}/function/main.py")
    filename = "main.py"
  }

  source {
    content  = file("${path.module}/function/requirements.txt")
    filename = "requirements.txt"
  }
}

resource "google_storage_bucket" "function_source" {
  project                     = var.infra_project_id
  name                        = "${var.infra_project_id}-${var.source_bucket_suffix}"
  location                    = var.primary_region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 30
    }
    action {
      type = "Delete"
    }
  }

  labels = {
    managed_by = "opentofu"
    workload   = "billing-guard"
    cost_guard = "always-free-5gib"
  }

  depends_on = [google_project_service.infra]
}

resource "google_storage_bucket_object" "kill_switch_source" {
  name   = "billing-kill-switch-${data.archive_file.kill_switch_source.output_md5}.zip"
  bucket = google_storage_bucket.function_source.name
  source = data.archive_file.kill_switch_source.output_path
}

# ---- Dedicated least-privilege Cloud Build service account -------------------------------

data "google_project" "infra" {
  project_id = var.infra_project_id
}

resource "google_service_account" "kill_switch_builder" {
  project      = var.infra_project_id
  account_id   = "billing-guard-builder"
  display_name = "Keyless Cloud Build service account for billing-kill-switch"

  depends_on = [google_project_service.infra]
}

resource "google_project_iam_member" "kill_switch_builder_log_writer" {
  project = var.infra_project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.kill_switch_builder.email}"
}

resource "google_artifact_registry_repository" "kill_switch_images" {
  project       = var.infra_project_id
  location      = var.primary_region
  repository_id = "${var.function_name}-images"
  description   = "Dedicated Docker repository for billing-kill-switch Cloud Functions v2 container images."
  format        = "DOCKER"

  labels = {
    managed_by = "opentofu"
    workload   = "billing-guard"
  }

  depends_on = [google_project_service.infra]
}

resource "google_artifact_registry_repository_iam_member" "kill_switch_builder_artifact_writer" {
  project    = google_artifact_registry_repository.kill_switch_images.project
  location   = google_artifact_registry_repository.kill_switch_images.location
  repository = google_artifact_registry_repository.kill_switch_images.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.kill_switch_builder.email}"
}

resource "google_storage_bucket_iam_member" "kill_switch_builder_source_viewer" {
  bucket = google_storage_bucket.function_source.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.kill_switch_builder.email}"
}

resource "google_storage_bucket" "gcf_v2_sources" {
  project                     = var.infra_project_id
  name                        = "gcf-v2-sources-${data.google_project.infra.number}-${var.primary_region}"
  location                    = var.primary_region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  # Preserve Google-managed defaults (Console CORS and 3-version archived delete rule).
  lifecycle {
    ignore_changes = [cors, lifecycle_rule]
  }

  depends_on = [google_project_service.infra]
}

resource "google_storage_bucket_iam_member" "kill_switch_builder_gcf_sources_viewer" {
  bucket = google_storage_bucket.gcf_v2_sources.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.kill_switch_builder.email}"
}

# ---- Keyless Cloud Functions v2 (Cloud Run-backed) budget kill-switch --------------------

resource "google_cloudfunctions2_function" "kill_switch" {
  project     = var.infra_project_id
  name        = var.function_name
  location    = var.primary_region
  description = "Keyless Pub/Sub subscriber that detaches Cloud Billing from target projects when costAmount >= budgetAmount."

  build_config {
    runtime           = "python312"
    entry_point       = "handle_budget_alert"
    service_account   = google_service_account.kill_switch_builder.id
    docker_repository = google_artifact_registry_repository.kill_switch_images.id

    source {
      storage_source {
        bucket = google_storage_bucket.function_source.name
        object = google_storage_bucket_object.kill_switch_source.name
      }
    }
  }

  service_config {
    max_instance_count             = 1
    min_instance_count             = 0
    available_memory               = "256M"
    timeout_seconds                = 60
    ingress_settings               = "ALLOW_INTERNAL_ONLY"
    all_traffic_on_latest_revision = true
    service_account_email          = var.kill_switch_sa_email

    environment_variables = {
      TARGET_PROJECT_IDS           = jsonencode(var.target_project_ids)
      ALLOWED_BUDGET_DISPLAY_NAMES = jsonencode(var.allowed_budget_display_names)
      DRY_RUN                      = tostring(var.dry_run)
    }
  }

  event_trigger {
    trigger_region        = var.primary_region
    event_type            = "google.cloud.pubsub.topic.v1.messagePublished"
    pubsub_topic          = var.budget_topic_id
    retry_policy          = "RETRY_POLICY_RETRY"
    service_account_email = var.kill_switch_sa_email
  }

  labels = {
    managed_by = "opentofu"
    workload   = "billing-guard"
  }

  lifecycle {
    precondition {
      condition     = var.dry_run || length(var.allowed_budget_display_names) > 0
      error_message = "allowed_budget_display_names must be non-empty when dry_run is false (fail-closed budget authorization)."
    }
  }

  depends_on = [
    google_project_service.infra,
    google_project_iam_member.kill_switch_builder_log_writer,
    google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer,
    google_storage_bucket_iam_member.kill_switch_builder_source_viewer,
    google_storage_bucket_iam_member.kill_switch_builder_gcf_sources_viewer,
  ]
}

# ---- Strictly least-privilege IAM (no SA keys, no org-wide billing admin) ----------------

resource "google_project_iam_member" "kill_switch_billing_project_manager" {
  for_each = var.dry_run ? toset([]) : toset(var.target_project_ids)

  project = each.value
  role    = "roles/billing.projectManager"
  member  = "serviceAccount:${var.kill_switch_sa_email}"
}

resource "google_cloud_run_v2_service_iam_member" "kill_switch_invoker" {
  project  = var.infra_project_id
  location = var.primary_region
  name     = google_cloudfunctions2_function.kill_switch.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${var.kill_switch_sa_email}"
}

# ---- BigQuery dataset for Cloud Billing export (manual one-time Console link) ------------

resource "google_bigquery_dataset" "billing_export" {
  project                     = var.infra_project_id
  dataset_id                  = var.bigquery_dataset_id
  friendly_name               = "Cloud Billing Export"
  description                 = "Destination dataset for Cloud Billing export tables (Console link toggled manually; no public GCP API or provider resource exists)."
  location                    = var.bigquery_location
  delete_contents_on_destroy  = var.bigquery_delete_contents_on_destroy
  default_table_expiration_ms = var.bigquery_default_table_expiration_ms
  max_time_travel_hours       = 168

  labels = {
    managed_by = "opentofu"
    workload   = "billing-guard"
  }

  depends_on = [google_project_service.infra]
}
