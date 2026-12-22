# Offline mocked OpenTofu tests for gcp/agent-platform (STD-0005).
# Zero GCP API calls, zero paid resources created. Values are made up (example names only, D-0013).

mock_provider "google" {
  mock_resource "google_bigquery_dataset" {
    defaults = {
      id        = "projects/prj-example-infra/datasets/agent_audit_logs"
      self_link = "https://bigquery.example.com/bigquery/v2/projects/prj-example-infra/datasets/agent_audit_logs"
    }
  }
  mock_resource "google_logging_project_sink" {
    defaults = {
      id              = "projects/prj-example-infra/sinks/agent-audit-logs-to-bq-infra"
      writer_identity = "serviceAccount:audit-sink@example.iam.gserviceaccount.com"
    }
  }
}

variables {
  infra_project_id      = "prj-example-infra"
  ai_foundry_project_id = "prj-example-ai-foundry"
  primary_region        = "us-central1"
}

run "required_apis_enabled_without_disable_on_destroy" {
  command = apply

  assert {
    condition     = toset(keys(google_project_service.ai_foundry)) == toset(["aiplatform.googleapis.com", "cloudasset.googleapis.com", "logging.googleapis.com"])
    error_message = "AI foundry project must enable aiplatform, cloudasset, and logging APIs."
  }
  assert {
    condition     = alltrue([for svc in values(google_project_service.ai_foundry) : svc.project == "prj-example-ai-foundry" && svc.disable_on_destroy == false])
    error_message = "All AI foundry project APIs must target ai_foundry_project_id with disable_on_destroy=false."
  }
  assert {
    condition     = toset(keys(google_project_service.infra)) == toset(["bigquery.googleapis.com", "logging.googleapis.com"])
    error_message = "Infra project must enable bigquery and logging APIs."
  }
  assert {
    condition     = alltrue([for svc in values(google_project_service.infra) : svc.project == "prj-example-infra" && svc.disable_on_destroy == false])
    error_message = "All infra project APIs must target infra_project_id with disable_on_destroy=false."
  }
}

run "audit_dataset_us_only_and_protected" {
  command = apply

  assert {
    condition     = google_bigquery_dataset.agent_audit_logs.project == "prj-example-infra" && google_bigquery_dataset.agent_audit_logs.dataset_id == "agent_audit_logs"
    error_message = "Audit dataset must default to agent_audit_logs in infra_project_id."
  }
  assert {
    condition     = google_bigquery_dataset.agent_audit_logs.location == "US" && google_bigquery_dataset.agent_audit_logs.delete_contents_on_destroy == false
    error_message = "Audit dataset must be in US with delete_contents_on_destroy=false."
  }
  assert {
    condition     = google_bigquery_dataset.agent_audit_logs.max_time_travel_hours == "168"
    error_message = "Audit dataset must keep 168-hour BigQuery time travel."
  }
}

run "partitioned_audit_sinks_and_dataset_scoped_iam" {
  command = apply

  override_resource {
    target = google_logging_project_sink.infra_audit
    values = {
      id              = "projects/prj-example-infra/sinks/agent-audit-logs-to-bq-infra"
      writer_identity = "serviceAccount:audit-sink-infra@example.iam.gserviceaccount.com"
    }
  }

  override_resource {
    target = google_logging_project_sink.ai_foundry_audit[0]
    values = {
      id              = "projects/prj-example-ai-foundry/sinks/agent-audit-logs-to-bq-ai-foundry"
      writer_identity = "serviceAccount:audit-sink-ai-foundry@example.iam.gserviceaccount.com"
    }
  }

  assert {
    condition     = google_logging_project_sink.infra_audit.project == "prj-example-infra" && google_logging_project_sink.infra_audit.name == "agent-audit-logs-to-bq-infra"
    error_message = "Infra audit sink must target infra_project_id with the expected name."
  }
  assert {
    condition     = google_logging_project_sink.infra_audit.destination == "bigquery.googleapis.com/projects/prj-example-infra/datasets/agent_audit_logs"
    error_message = "Infra audit sink destination must point to agent_audit_logs in infra_project_id."
  }
  assert {
    condition     = google_logging_project_sink.infra_audit.filter == "log_id(\"cloudaudit.googleapis.com/activity\") OR log_id(\"cloudaudit.googleapis.com/data_access\") OR log_id(\"cloudaudit.googleapis.com/system_event\") OR log_id(\"cloudaudit.googleapis.com/policy\")"
    error_message = "Infra audit sink filter must capture activity, data_access, system_event, and policy Cloud Audit Logs."
  }
  assert {
    condition     = google_logging_project_sink.infra_audit.unique_writer_identity == true && google_logging_project_sink.infra_audit.bigquery_options[0].use_partitioned_tables == true
    error_message = "Infra audit sink must enable unique_writer_identity and use_partitioned_tables."
  }
  assert {
    condition     = google_bigquery_dataset_iam_member.infra_audit_sink_writer.project == "prj-example-infra" && google_bigquery_dataset_iam_member.infra_audit_sink_writer.dataset_id == "agent_audit_logs" && google_bigquery_dataset_iam_member.infra_audit_sink_writer.role == "roles/bigquery.dataEditor" && google_bigquery_dataset_iam_member.infra_audit_sink_writer.member == "serviceAccount:audit-sink-infra@example.iam.gserviceaccount.com"
    error_message = "Infra audit sink writer must receive dataset-scoped roles/bigquery.dataEditor on agent_audit_logs only."
  }
  assert {
    condition     = length(google_logging_project_sink.ai_foundry_audit) == 1 && google_logging_project_sink.ai_foundry_audit[0].project == "prj-example-ai-foundry" && google_logging_project_sink.ai_foundry_audit[0].name == "agent-audit-logs-to-bq-ai-foundry"
    error_message = "AI foundry audit sink must be created by default on ai_foundry_project_id."
  }
  assert {
    condition     = google_logging_project_sink.ai_foundry_audit[0].destination == "bigquery.googleapis.com/projects/prj-example-infra/datasets/agent_audit_logs" && google_logging_project_sink.ai_foundry_audit[0].unique_writer_identity == true && google_logging_project_sink.ai_foundry_audit[0].bigquery_options[0].use_partitioned_tables == true
    error_message = "AI foundry audit sink must export partitioned tables to agent_audit_logs with unique_writer_identity=true."
  }
  assert {
    condition     = google_logging_project_sink.ai_foundry_audit[0].filter == "log_id(\"cloudaudit.googleapis.com/activity\") OR log_id(\"cloudaudit.googleapis.com/data_access\") OR log_id(\"cloudaudit.googleapis.com/system_event\") OR log_id(\"cloudaudit.googleapis.com/policy\")"
    error_message = "AI foundry audit sink filter must capture activity, data_access, system_event, and policy Cloud Audit Logs."
  }
  assert {
    condition     = length(google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer) == 1 && google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer[0].project == "prj-example-infra" && google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer[0].dataset_id == "agent_audit_logs" && google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer[0].role == "roles/bigquery.dataEditor" && google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer[0].member == "serviceAccount:audit-sink-ai-foundry@example.iam.gserviceaccount.com"
    error_message = "AI foundry audit sink writer must receive dataset-scoped roles/bigquery.dataEditor on agent_audit_logs only."
  }
  assert {
    condition     = output.infra_audit_sink_writer_identity == "serviceAccount:audit-sink-infra@example.iam.gserviceaccount.com" && output.ai_foundry_audit_sink_writer_identity == "serviceAccount:audit-sink-ai-foundry@example.iam.gserviceaccount.com"
    error_message = "Outputs must expose both distinct sink writer identities."
  }
}

run "allows_disabling_ai_foundry_audit_sink" {
  command = apply

  variables {
    enable_ai_foundry_audit_sink = false
  }

  assert {
    condition     = length(google_logging_project_sink.ai_foundry_audit) == 0 && length(google_bigquery_dataset_iam_member.ai_foundry_audit_sink_writer) == 0
    error_message = "Setting enable_ai_foundry_audit_sink=false must omit the AI foundry sink and its dataset IAM binding."
  }
  assert {
    condition     = output.ai_foundry_audit_sink_name == null && output.ai_foundry_audit_sink_writer_identity == null
    error_message = "AI foundry sink outputs must be null when disabled."
  }
}

run "rejects_non_us_audit_dataset_location_eu" {
  command = plan

  variables {
    audit_dataset_location = "EU"
  }

  expect_failures = [var.audit_dataset_location]
}

run "rejects_non_us_audit_dataset_location_region" {
  command = plan

  variables {
    audit_dataset_location = "europe-west1"
  }

  expect_failures = [var.audit_dataset_location]
}

run "rejects_invalid_infra_project_id" {
  command = plan

  variables {
    infra_project_id = "INVALID_PROJECT"
  }

  expect_failures = [var.infra_project_id]
}

run "rejects_invalid_ai_foundry_project_id" {
  command = plan

  variables {
    ai_foundry_project_id = "bad"
  }

  expect_failures = [var.ai_foundry_project_id]
}

run "rejects_empty_audit_dataset_id" {
  command = plan

  variables {
    audit_dataset_id = ""
  }

  expect_failures = [var.audit_dataset_id]
}

run "rejects_invalid_audit_dataset_id_chars" {
  command = plan

  variables {
    audit_dataset_id = "agent-audit-logs"
  }

  expect_failures = [var.audit_dataset_id]
}

run "rejects_non_us_primary_region" {
  command = plan

  variables {
    primary_region = "europe-west1"
  }

  expect_failures = [var.primary_region]
}

run "rejects_invalid_audit_sink_name" {
  command = plan

  variables {
    audit_sink_name = "a"
  }

  expect_failures = [var.audit_sink_name]
}

run "rejects_short_table_expiration" {
  command = plan

  variables {
    audit_default_table_expiration_ms = 1000
  }

  expect_failures = [var.audit_default_table_expiration_ms]
}
