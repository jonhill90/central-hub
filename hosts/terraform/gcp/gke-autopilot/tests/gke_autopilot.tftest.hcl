# Offline mocked OpenTofu tests for gcp/gke-autopilot (STD-0005).
# Zero GCP API calls, zero paid resources created. Values are made up (RFC 5737 / example names).

mock_provider "google" {
  mock_resource "google_compute_network" {
    defaults = {
      id = "projects/prj-example-k8s/global/networks/hermes-gke-vpc"
    }
  }
  mock_resource "google_compute_subnetwork" {
    defaults = {
      id = "projects/prj-example-k8s/regions/us-central1/subnetworks/hermes-gke-nodes"
    }
  }
  # Mock defaults may only set computed attributes. `name` is configured in main.tf
  # (`var.cluster_name`), so OpenTofu returns that real configured value without a mock.
  mock_resource "google_container_cluster" {
    defaults = {
      id = "projects/prj-example-k8s/locations/us-central1/clusters/hermes-autopilot"
    }
  }
  mock_resource "google_service_account" {
    defaults = {
      name  = "projects/prj-example-k8s/serviceAccounts/hermes@prj-example-k8s.iam.gserviceaccount.com"
      email = "hermes@prj-example-k8s.iam.gserviceaccount.com"
    }
  }
  # `name` is configured in main.tf (`${var.workload_project_id}-${var.backup_bucket_suffix}`),
  # so assertions on the bucket name read the real configured value; only the computed `url` is mocked.
  mock_resource "google_storage_bucket" {
    defaults = {
      url = "gs://prj-example-k8s-hermes-backups"
    }
  }
}

variables {
  infra_project_id            = "prj-example-infra"
  workload_project_id         = "prj-example-k8s"
  workload_identity_pool_name = "projects/222222222222/locations/global/workloadIdentityPools/agent-pool"
  github_repository           = "example/central-hub"
  primary_region              = "us-central1"
  node_subnet_cidr            = "192.0.2.0/24"
  pods_secondary_cidr         = "198.51.100.0/19"
  services_secondary_cidr     = "203.0.113.0/22"
}

run "autopilot_cluster_private_nodes_and_dns_only_control_plane" {
  command = apply

  assert {
    condition     = google_container_cluster.hermes.enable_autopilot == true
    error_message = "The cluster must be GKE Autopilot."
  }
  assert {
    condition     = google_container_cluster.hermes.private_cluster_config[0].enable_private_nodes == true
    error_message = "The Autopilot cluster must use private nodes (compute.vmExternalIpAccess deny_all)."
  }
  assert {
    condition     = google_container_cluster.hermes.control_plane_endpoints_config[0].ip_endpoints_config[0].enabled == false
    error_message = "The IP control-plane endpoint must be disabled; DNS-based IAM endpoint only."
  }
  assert {
    condition     = google_container_cluster.hermes.control_plane_endpoints_config[0].dns_endpoint_config[0].allow_external_traffic == true
    error_message = "The DNS-based endpoint must allow external traffic from GitHub-hosted runners."
  }
  assert {
    condition     = google_container_cluster.hermes.release_channel[0].channel == "REGULAR"
    error_message = "The cluster must use the REGULAR release channel."
  }
  assert {
    condition     = google_container_cluster.hermes.ip_allocation_policy[0].cluster_secondary_range_name == "pods" && google_container_cluster.hermes.ip_allocation_policy[0].services_secondary_range_name == "services"
    error_message = "The cluster must use the pods and services secondary ranges."
  }
  assert {
    condition     = google_container_cluster.hermes.workload_identity_config[0].workload_pool == "prj-example-k8s.svc.id.goog"
    error_message = "GKE Workload Identity must be bound to <project>.svc.id.goog."
  }
  assert {
    condition     = google_container_cluster.hermes.logging_config[0].enable_components == toset(["SYSTEM_COMPONENTS"])
    error_message = "Logging must stay at SYSTEM_COMPONENTS only."
  }
  assert {
    condition     = google_container_cluster.hermes.monitoring_config[0].enable_components == toset(["SYSTEM_COMPONENTS"]) && google_container_cluster.hermes.monitoring_config[0].managed_prometheus[0].enabled == true
    error_message = "Monitoring must stay at SYSTEM_COMPONENTS only with managed Prometheus enabled (required on Autopilot 1.25+)."
  }
  assert {
    condition     = google_container_cluster.hermes.deletion_protection == true
    error_message = "Deletion protection must default to true."
  }
}

run "private_vpc_subnet_and_cloud_nat" {
  command = apply

  assert {
    condition     = google_compute_network.gke.auto_create_subnetworks == false
    error_message = "The VPC must not create default subnets."
  }
  assert {
    condition     = google_compute_subnetwork.gke_nodes.private_ip_google_access == true
    error_message = "The node subnet must enable Private Google Access."
  }
  assert {
    condition     = google_compute_subnetwork.gke_nodes.ip_cidr_range == "192.0.2.0/24"
    error_message = "The node subnet must use node_subnet_cidr."
  }
  assert {
    condition     = toset([for r in google_compute_subnetwork.gke_nodes.secondary_ip_range : r.range_name]) == toset(["pods", "services"])
    error_message = "The subnet must declare pods and services secondary ranges."
  }
  assert {
    condition     = google_compute_router_nat.gke_nat.nat_ip_allocate_option == "AUTO_ONLY" && google_compute_router_nat.gke_nat.source_subnetwork_ip_ranges_to_nat == "LIST_OF_SUBNETWORKS"
    error_message = "Cloud NAT must auto-allocate one IP and scope to the node subnet."
  }
  assert {
    condition     = length(google_compute_router_nat.gke_nat.subnetwork) == 1 && alltrue([for s in google_compute_router_nat.gke_nat.subnetwork : contains(s.source_ip_ranges_to_nat, "PRIMARY_IP_RANGE") && contains(s.source_ip_ranges_to_nat, "LIST_OF_SECONDARY_IP_RANGES") && contains(s.secondary_ip_range_names, "pods")])
    error_message = "Cloud NAT must cover the node primary range and the pods secondary range."
  }
  assert {
    condition     = google_compute_router_nat.gke_nat.log_config[0].enable == true && google_compute_router_nat.gke_nat.log_config[0].filter == "ERRORS_ONLY"
    error_message = "Cloud NAT logging must be enabled with ERRORS_ONLY filter."
  }
}

run "deployer_wif_least_privilege_and_empty_secret_shells" {
  command = apply

  assert {
    condition     = google_service_account.deployer.account_id == "gke-hermes-deployer"
    error_message = "The deployer service account must be gke-hermes-deployer."
  }
  assert {
    condition     = google_service_account_iam_member.deployer_wif.role == "roles/iam.workloadIdentityUser" && google_service_account_iam_member.deployer_wif.member == "principalSet://iam.googleapis.com/projects/222222222222/locations/global/workloadIdentityPools/agent-pool/attribute.repository/example/central-hub"
    error_message = "The deployer must bind roles/iam.workloadIdentityUser to the GitHub repository principal set."
  }
  assert {
    condition     = google_project_iam_member.deployer_gke.role == "roles/container.developer"
    error_message = "The deployer must hold roles/container.developer only (not container.admin or Owner)."
  }
  assert {
    condition     = google_secret_manager_secret.openrouter_api_key.secret_id == "hermes-openrouter-api-key" && google_secret_manager_secret.google_api_key.secret_id == "hermes-google-api-key"
    error_message = "Both empty Secret Manager shells must exist with the expected secret IDs."
  }
  assert {
    condition     = google_secret_manager_secret.openrouter_api_key.replication[0].user_managed[0].replicas[0].location == "us-central1" && google_secret_manager_secret.google_api_key.replication[0].user_managed[0].replicas[0].location == "us-central1"
    error_message = "Secrets must replicate only in the US primary region (gcp.resourceLocations)."
  }
  assert {
    condition     = google_secret_manager_secret_iam_member.deployer_openrouter_accessor.role == "roles/secretmanager.secretAccessor" && google_secret_manager_secret_iam_member.deployer_openrouter_accessor.secret_id == "hermes-openrouter-api-key"
    error_message = "The deployer must have secretAccessor on the OpenRouter secret only."
  }
  assert {
    condition     = google_secret_manager_secret_iam_member.deployer_google_accessor.role == "roles/secretmanager.secretAccessor" && google_secret_manager_secret_iam_member.deployer_google_accessor.secret_id == "hermes-google-api-key"
    error_message = "The deployer must have secretAccessor on the Google API secret only."
  }
}

run "backup_bucket_and_gke_workload_identity" {
  command = apply

  assert {
    condition     = google_storage_bucket.hermes_backups.name == "prj-example-k8s-hermes-backups"
    error_message = "The backup bucket must be <workload_project_id>-hermes-backups."
  }
  assert {
    condition     = google_storage_bucket.hermes_backups.uniform_bucket_level_access == true && google_storage_bucket.hermes_backups.public_access_prevention == "enforced"
    error_message = "The backup bucket must enforce uniform access and public access prevention."
  }
  assert {
    condition     = google_storage_bucket.hermes_backups.versioning[0].enabled == true && google_storage_bucket.hermes_backups.force_destroy == false
    error_message = "The backup bucket must enable versioning and keep force_destroy false."
  }
  assert {
    condition     = length(google_storage_bucket.hermes_backups.lifecycle_rule) == 2 && contains(flatten([for r in google_storage_bucket.hermes_backups.lifecycle_rule : [for c in r.condition : c.age]]), 30)
    error_message = "The backup bucket must delete aged objects after 30 days (plus noncurrent versions)."
  }
  assert {
    condition     = google_storage_bucket_iam_member.backup_writer.role == "roles/storage.objectUser" && google_storage_bucket_iam_member.backup_writer.bucket == "prj-example-k8s-hermes-backups"
    error_message = "hermes-backup-gcs must hold roles/storage.objectUser on the backup bucket only."
  }
  assert {
    condition     = google_service_account_iam_member.backup_gke_wif.role == "roles/iam.workloadIdentityUser" && google_service_account_iam_member.backup_gke_wif.member == "serviceAccount:prj-example-k8s.svc.id.goog[hermes-agent/hermes-backup]"
    error_message = "The backup SA must bind GKE Workload Identity for hermes-agent/hermes-backup."
  }
  assert {
    condition     = output.secret_ids.openrouter_api_key == "hermes-openrouter-api-key" && output.secret_ids.google_api_key == "hermes-google-api-key"
    error_message = "Secret IDs must be exported."
  }
}

run "rejects_non_us_region_violating_gcaf_org_policy" {
  command = plan

  variables {
    primary_region = "europe-west1"
  }

  expect_failures = [var.primary_region]
}

run "rejects_invalid_node_subnet_cidr" {
  command = plan

  variables {
    node_subnet_cidr = "not-a-cidr"
  }

  expect_failures = [var.node_subnet_cidr]
}

run "rejects_invalid_github_repository" {
  command = plan

  variables {
    github_repository = "not-a-repository"
  }

  expect_failures = [var.github_repository]
}
