output "function_name" {
  description = "Name of the billing kill-switch Cloud Functions v2 resource."
  value       = google_cloudfunctions2_function.kill_switch.name
}

output "function_uri" {
  description = "Internal-only HTTPS URI of the Cloud Run service backing the kill-switch function."
  value       = google_cloudfunctions2_function.kill_switch.service_config[0].uri
}

output "function_state" {
  description = "Lifecycle state reported for the Cloud Functions v2 resource."
  value       = google_cloudfunctions2_function.kill_switch.state
}

output "source_bucket_name" {
  description = "Name of the private GCS bucket storing the kill-switch source archive."
  value       = google_storage_bucket.function_source.name
}

output "bigquery_dataset_id" {
  description = "Dataset ID of the BigQuery billing export destination in infra_project_id."
  value       = google_bigquery_dataset.billing_export.dataset_id
}

output "bigquery_dataset_self_link" {
  description = "Self link of the BigQuery billing export dataset."
  value       = google_bigquery_dataset.billing_export.self_link
}

output "kill_switch_sa_email" {
  description = "Email of the keyless service account bound to the kill-switch function."
  value       = var.kill_switch_sa_email
}

output "kill_switch_builder_sa_email" {
  description = "Email of the dedicated least-privilege Cloud Build service account for billing-kill-switch."
  value       = google_service_account.kill_switch_builder.email
}

output "target_project_ids" {
  description = "Workload project IDs configured for billing detach (roles/billing.projectManager is granted only when dry_run is false)."
  value       = var.target_project_ids
}

output "dry_run" {
  description = "Whether the kill-switch function is running in dry-run mode (true logs only; false detaches billing)."
  value       = var.dry_run
}
