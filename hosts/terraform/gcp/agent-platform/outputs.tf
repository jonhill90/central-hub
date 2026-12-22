output "enabled_ai_foundry_apis" {
  description = "APIs enabled on ai_foundry_project_id (disable_on_destroy = false)."
  value       = sort(keys(google_project_service.ai_foundry))
}

output "enabled_infra_apis" {
  description = "APIs enabled on infra_project_id (disable_on_destroy = false)."
  value       = sort(keys(google_project_service.infra))
}

output "audit_dataset_id" {
  description = "Dataset ID of the BigQuery Cloud Audit Logs destination in infra_project_id."
  value       = google_bigquery_dataset.agent_audit_logs.dataset_id
}

output "audit_dataset_self_link" {
  description = "Self link of the BigQuery Cloud Audit Logs dataset."
  value       = google_bigquery_dataset.agent_audit_logs.self_link
}

output "infra_audit_sink_name" {
  description = "Name of the Cloud Logging sink exporting infra_project_id Cloud Audit Logs."
  value       = google_logging_project_sink.infra_audit.name
}

output "infra_audit_sink_writer_identity" {
  description = "Unique writer identity granted dataset-scoped roles/bigquery.dataEditor for the infra audit sink."
  value       = google_logging_project_sink.infra_audit.writer_identity
}

output "ai_foundry_audit_sink_name" {
  description = "Name of the optional Cloud Logging sink exporting ai_foundry_project_id Cloud Audit Logs, or null when disabled."
  value       = var.enable_ai_foundry_audit_sink ? google_logging_project_sink.ai_foundry_audit[0].name : null
}

output "ai_foundry_audit_sink_writer_identity" {
  description = "Unique writer identity granted dataset-scoped roles/bigquery.dataEditor for the AI foundry audit sink, or null when disabled."
  value       = var.enable_ai_foundry_audit_sink ? google_logging_project_sink.ai_foundry_audit[0].writer_identity : null
}
