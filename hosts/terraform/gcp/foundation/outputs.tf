output "folder_ids" {
  description = "Folder IDs (folders/<number>) by name: infra and ai_foundry."
  value = {
    infra      = google_folder.infra.name
    ai_foundry = google_folder.ai_foundry.name
  }
}

output "project_ids" {
  description = "Project IDs by name: infra and ai_foundry."
  value = {
    infra      = google_project.infra.project_id
    ai_foundry = google_project.ai_foundry.project_id
  }
}

output "budget_topic_id" {
  description = "Full ID of the Pub/Sub topic the budget publishes to (projects/<id>/topics/<name>)."
  value       = google_pubsub_topic.budget_alerts.id
}

output "workload_identity_provider_name" {
  description = "Full name of the OIDC provider, the value a client gives as the audience (projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>)."
  value       = google_iam_workload_identity_pool_provider.agents_oidc.name
}

output "agent_service_account_email" {
  description = "Email of the service account the OIDC identity impersonates."
  value       = google_service_account.agent.email
}
