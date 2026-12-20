output "folder_ids" {
  description = "Folder IDs (folders/<number>) by name: infra and ai_foundry."
  value = {
    infra      = google_folder.infra.name
    ai_foundry = google_folder.ai_foundry.name
  }
}

output "project_ids" {
  description = "Project IDs by name: infra, ai_foundry and k8s."
  value = {
    infra      = google_project.infra.project_id
    ai_foundry = google_project.ai_foundry.project_id
    k8s        = google_project.k8s.project_id
  }
}

output "k8s_project_id" {
  description = "Project ID of the GKE Autopilot project (<prefix>-k8s). Plain input for gcp/gke-autopilot."
  value       = google_project.k8s.project_id
}

output "budget_topic_id" {
  description = "Full ID of the Pub/Sub topic the budget publishes to (projects/<id>/topics/<name>)."
  value       = google_pubsub_topic.budget_alerts.id
}

output "workload_identity_pool_name" {
  description = "Full name of the Workload Identity Federation pool (projects/<number>/locations/global/workloadIdentityPools/<pool>)."
  value       = google_iam_workload_identity_pool.agents.name
}

output "workload_identity_provider_name" {
  description = "Full name of the OIDC provider, the value a client gives as the audience (projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>)."
  value       = google_iam_workload_identity_pool_provider.agents_oidc.name
}

output "github_workload_identity_provider_name" {
  description = "Full name of the opt-in GitHub Actions OIDC provider, or null when enable_github_actions_wif is false."
  value       = var.enable_github_actions_wif ? google_iam_workload_identity_pool_provider.github_actions[0].name : null
}

output "agent_service_account_email" {
  description = "Email of the service account the OIDC identity impersonates."
  value       = google_service_account.agent.email
}

output "budget_kill_switch_service_account_email" {
  description = "Email of the opt-in keyless budget kill-switch service account, or null when enable_budget_kill_switch is false."
  value       = var.enable_budget_kill_switch ? google_service_account.budget_kill_switch[0].email : null
}

output "budget_kill_switch_subscription_id" {
  description = "Full ID of the opt-in Pub/Sub kill-switch subscription, or null when enable_budget_kill_switch is false."
  value       = var.enable_budget_kill_switch ? google_pubsub_subscription.budget_kill_switch[0].id : null
}
