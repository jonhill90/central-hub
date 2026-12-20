output "cluster_name" {
  description = "Name of the GKE Autopilot cluster."
  value       = google_container_cluster.hermes.name
}

output "cluster_location" {
  description = "Region of the GKE Autopilot cluster."
  value       = google_container_cluster.hermes.location
}

output "cluster_workload_identity_pool" {
  description = "GKE Workload Identity pool bound to the cluster (<project>.svc.id.goog)."
  value       = google_container_cluster.hermes.workload_identity_config[0].workload_pool
}

output "dns_endpoint_allow_external_traffic" {
  description = "Whether the DNS-based IAM control-plane endpoint accepts traffic from GitHub-hosted runners."
  value       = google_container_cluster.hermes.control_plane_endpoints_config[0].dns_endpoint_config[0].allow_external_traffic
}

output "deployer_service_account_email" {
  description = "Email of the keyless GitHub Actions deployer service account."
  value       = google_service_account.deployer.email
}

output "github_deploy_environment" {
  description = "GitHub Actions environment expected to match foundation's OIDC attribute condition (default gcp-gke-deploy)."
  value       = var.github_deploy_environment
}

output "backup_service_account_email" {
  description = "Email of the keyless GKE Workload Identity backup service account."
  value       = google_service_account.backup.email
}

output "backup_bucket_name" {
  description = "Name of the uniform-access, private, 30-day lifecycle GCS backup bucket."
  value       = google_storage_bucket.hermes_backups.name
}

output "secret_ids" {
  description = "Secret Manager secret IDs (empty shells; values are seeded out of band, never in OpenTofu state)."
  value = {
    openrouter_api_key = google_secret_manager_secret.openrouter_api_key.secret_id
    google_api_key     = google_secret_manager_secret.google_api_key.secret_id
  }
}
