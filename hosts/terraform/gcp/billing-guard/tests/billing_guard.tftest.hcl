# Offline mocked OpenTofu tests for gcp/billing-guard (STD-0005).
# Zero GCP API calls, zero paid resources created. Values are made up (RFC 5737 / example names).

mock_provider "google" {
  mock_data "google_project" {
    defaults = {
      number = "111111111111"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      id    = "projects/prj-example-infra/serviceAccounts/billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
      name  = "projects/prj-example-infra/serviceAccounts/billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
      email = "billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_artifact_registry_repository" {
    defaults = {
      id   = "projects/prj-example-infra/locations/us-central1/repositories/billing-kill-switch-images"
      name = "billing-kill-switch-images"
    }
  }
  mock_resource "google_storage_bucket" {
    defaults = {
      url = "gs://prj-example-infra-billing-guard-src"
    }
  }
  mock_resource "google_cloudfunctions2_function" {
    defaults = {
      id    = "projects/prj-example-infra/locations/us-central1/functions/billing-kill-switch"
      state = "ACTIVE"
      url   = "https://billing-kill-switch.example.com"
      service_config = {
        service = "projects/prj-example-infra/locations/us-central1/services/billing-kill-switch"
        uri     = "https://billing-kill-switch.example.com"
      }
    }
  }
  mock_resource "google_bigquery_dataset" {
    defaults = {
      id        = "projects/prj-example-infra/datasets/billing_export"
      self_link = "https://bigquery.example.com/bigquery/v2/projects/prj-example-infra/datasets/billing_export"
    }
  }
}

variables {
  infra_project_id             = "prj-example-infra"
  target_project_ids           = ["prj-example-ai-foundry", "prj-example-k8s"]
  budget_topic_id              = "projects/prj-example-infra/topics/budget-alerts"
  kill_switch_sa_email         = "budget-kill-switch@prj-example-infra.iam.gserviceaccount.com"
  primary_region               = "us-central1"
  allowed_budget_display_names = ["monthly-budget-35-usd", "credit-pool-budget-300-usd"]
}

run "kill_switch_function_and_dry_run_zero_billing_iam" {
  command = apply

  assert {
    condition     = google_cloudfunctions2_function.kill_switch.name == "billing-kill-switch"
    error_message = "The function name must default to billing-kill-switch."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.build_config[0].runtime == "python312" && google_cloudfunctions2_function.kill_switch.build_config[0].entry_point == "handle_budget_alert"
    error_message = "The function must use python312 runtime and handle_budget_alert entry point."
  }
  assert {
    condition     = google_service_account.kill_switch_builder.account_id == "billing-guard-builder" && google_service_account.kill_switch_builder.project == "prj-example-infra" && google_cloudfunctions2_function.kill_switch.build_config[0].service_account == "projects/prj-example-infra/serviceAccounts/billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The function build_config must use the dedicated billing-guard-builder service account."
  }
  assert {
    condition     = google_artifact_registry_repository.kill_switch_images.project == "prj-example-infra" && google_artifact_registry_repository.kill_switch_images.location == "us-central1" && google_artifact_registry_repository.kill_switch_images.repository_id == "billing-kill-switch-images" && google_artifact_registry_repository.kill_switch_images.format == "DOCKER" && google_cloudfunctions2_function.kill_switch.build_config[0].docker_repository == "projects/prj-example-infra/locations/us-central1/repositories/billing-kill-switch-images"
    error_message = "The function build_config must target the dedicated billing-kill-switch-images Docker repository."
  }
  assert {
    condition     = google_project_iam_member.kill_switch_builder_log_writer.project == "prj-example-infra" && google_project_iam_member.kill_switch_builder_log_writer.role == "roles/logging.logWriter" && google_project_iam_member.kill_switch_builder_log_writer.member == "serviceAccount:billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The dedicated build SA must hold roles/logging.logWriter on infra_project_id."
  }
  assert {
    condition     = google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer.project == "prj-example-infra" && google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer.location == "us-central1" && google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer.repository == "billing-kill-switch-images" && google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer.role == "roles/artifactregistry.writer" && google_artifact_registry_repository_iam_member.kill_switch_builder_artifact_writer.member == "serviceAccount:billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The dedicated build SA must hold repository-scoped roles/artifactregistry.writer on kill_switch_images."
  }
  assert {
    condition     = google_storage_bucket_iam_member.kill_switch_builder_source_viewer.bucket == "prj-example-infra-billing-guard-src" && google_storage_bucket_iam_member.kill_switch_builder_source_viewer.role == "roles/storage.objectViewer" && google_storage_bucket_iam_member.kill_switch_builder_source_viewer.member == "serviceAccount:billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The dedicated build SA must hold bucket-scoped roles/storage.objectViewer on function_source."
  }
  assert {
    condition     = google_storage_bucket.gcf_v2_sources.project == "prj-example-infra" && google_storage_bucket.gcf_v2_sources.name == "gcf-v2-sources-111111111111-us-central1" && google_storage_bucket.gcf_v2_sources.location == "us-central1" && google_storage_bucket.gcf_v2_sources.storage_class == "STANDARD" && google_storage_bucket.gcf_v2_sources.uniform_bucket_level_access == true && google_storage_bucket.gcf_v2_sources.public_access_prevention == "enforced" && google_storage_bucket.gcf_v2_sources.force_destroy == false
    error_message = "Managed GCF v2 staging bucket must enforce uniform access, public access prevention, and force_destroy=false."
  }
  assert {
    condition     = google_storage_bucket_iam_member.kill_switch_builder_gcf_sources_viewer.bucket == google_storage_bucket.gcf_v2_sources.name && google_storage_bucket_iam_member.kill_switch_builder_gcf_sources_viewer.bucket == "gcf-v2-sources-111111111111-us-central1" && google_storage_bucket_iam_member.kill_switch_builder_gcf_sources_viewer.role == "roles/storage.objectViewer" && google_storage_bucket_iam_member.kill_switch_builder_gcf_sources_viewer.member == "serviceAccount:billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The dedicated build SA must hold bucket-scoped roles/storage.objectViewer on the managed GCF v2 staging bucket."
  }
  assert {
    condition     = output.kill_switch_builder_sa_email == "billing-guard-builder@prj-example-infra.iam.gserviceaccount.com"
    error_message = "kill_switch_builder_sa_email output must expose the dedicated builder service account email."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].max_instance_count == 1 && google_cloudfunctions2_function.kill_switch.service_config[0].min_instance_count == 0 && google_cloudfunctions2_function.kill_switch.service_config[0].available_memory == "256M"
    error_message = "The function must cap max_instance_count=1, min_instance_count=0, available_memory=256M."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].ingress_settings == "ALLOW_INTERNAL_ONLY"
    error_message = "The function must restrict ingress to ALLOW_INTERNAL_ONLY."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].service_account_email == "budget-kill-switch@prj-example-infra.iam.gserviceaccount.com"
    error_message = "The function must run as the existing keyless budget-kill-switch service account."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].environment_variables["DRY_RUN"] == "true"
    error_message = "DRY_RUN must default safely to true."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].environment_variables["ALLOWED_BUDGET_DISPLAY_NAMES"] == "[\"monthly-budget-35-usd\",\"credit-pool-budget-300-usd\"]"
    error_message = "ALLOWED_BUDGET_DISPLAY_NAMES must be passed as JSON."
  }
  assert {
    condition     = google_cloudfunctions2_function.kill_switch.event_trigger[0].event_type == "google.cloud.pubsub.topic.v1.messagePublished" && google_cloudfunctions2_function.kill_switch.event_trigger[0].pubsub_topic == "projects/prj-example-infra/topics/budget-alerts" && google_cloudfunctions2_function.kill_switch.event_trigger[0].service_account_email == "budget-kill-switch@prj-example-infra.iam.gserviceaccount.com"
    error_message = "Eventarc trigger must subscribe to budget_topic_id using kill_switch_sa_email."
  }
  assert {
    condition     = length(google_project_iam_member.kill_switch_billing_project_manager) == 0
    error_message = "Dry-run deployments must hold zero roles/billing.projectManager grants."
  }
  assert {
    condition     = google_cloud_run_v2_service_iam_member.kill_switch_invoker.role == "roles/run.invoker"
    error_message = "The kill-switch SA must hold roles/run.invoker on the function service."
  }
  assert {
    condition     = contains(keys(google_project_service.infra), "cloudbilling.googleapis.com") && contains(keys(google_project_service.infra), "cloudfunctions.googleapis.com") && contains(keys(google_project_service.infra), "bigquery.googleapis.com")
    error_message = "Required APIs (cloudbilling, cloudfunctions, bigquery) must be enabled on infra_project_id."
  }
}

run "source_bucket_and_bigquery_export_hygiene" {
  command = apply

  assert {
    condition     = google_storage_bucket.function_source.uniform_bucket_level_access == true && google_storage_bucket.function_source.public_access_prevention == "enforced" && google_storage_bucket.function_source.force_destroy == false
    error_message = "Source bucket must enforce uniform access, public access prevention, and force_destroy=false."
  }
  assert {
    condition     = google_storage_bucket.gcf_v2_sources.uniform_bucket_level_access == true && google_storage_bucket.gcf_v2_sources.public_access_prevention == "enforced" && google_storage_bucket.gcf_v2_sources.force_destroy == false
    error_message = "Managed GCF v2 staging bucket must enforce uniform access, public access prevention, and force_destroy=false."
  }
  assert {
    condition     = google_bigquery_dataset.billing_export.dataset_id == "billing_export" && google_bigquery_dataset.billing_export.location == "US" && google_bigquery_dataset.billing_export.delete_contents_on_destroy == false
    error_message = "BigQuery export dataset must default to billing_export in US with delete_contents_on_destroy=false."
  }
  assert {
    condition     = data.archive_file.kill_switch_source.output_md5 != ""
    error_message = "archive_file must package the Cloud Function Python source."
  }
}

run "allows_live_arming_with_billing_grants_when_dry_run_false" {
  command = apply

  variables {
    dry_run = false
  }

  assert {
    condition     = google_cloudfunctions2_function.kill_switch.service_config[0].environment_variables["DRY_RUN"] == "false"
    error_message = "Setting dry_run=false must propagate DRY_RUN=false."
  }
  assert {
    condition     = toset(keys(google_project_iam_member.kill_switch_billing_project_manager)) == toset(["prj-example-ai-foundry", "prj-example-k8s"]) && alltrue([for m in values(google_project_iam_member.kill_switch_billing_project_manager) : m.role == "roles/billing.projectManager" && m.member == "serviceAccount:budget-kill-switch@prj-example-infra.iam.gserviceaccount.com"])
    error_message = "When dry_run=false, each target project must grant roles/billing.projectManager only to kill_switch_sa_email."
  }
}

run "rejects_live_arming_without_budget_allowlist" {
  command = plan

  variables {
    dry_run                      = false
    allowed_budget_display_names = []
  }

  expect_failures = [google_cloudfunctions2_function.kill_switch]
}

run "rejects_whitespace_padded_budget_allowlist_entry" {
  command = plan

  variables {
    allowed_budget_display_names = [" monthly-budget-35-usd "]
  }

  expect_failures = [var.allowed_budget_display_names]
}

run "rejects_non_us_primary_region" {
  command = plan

  variables {
    primary_region = "europe-west1"
  }

  expect_failures = [var.primary_region]
}

run "rejects_non_us_bigquery_location" {
  command = plan

  variables {
    bigquery_location = "EU"
  }

  expect_failures = [var.bigquery_location]
}

run "rejects_empty_target_project_ids" {
  command = plan

  variables {
    target_project_ids = []
  }

  expect_failures = [var.target_project_ids]
}

run "rejects_invalid_budget_topic_id" {
  command = plan

  variables {
    budget_topic_id = "not-a-topic-id"
  }

  expect_failures = [var.budget_topic_id]
}

run "rejects_invalid_kill_switch_sa_email" {
  command = plan

  variables {
    kill_switch_sa_email = "not-a-service-account"
  }

  expect_failures = [var.kill_switch_sa_email]
}
