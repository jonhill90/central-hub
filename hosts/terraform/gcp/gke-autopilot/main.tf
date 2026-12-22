# GKE Autopilot cluster for Hermes Agent (Scenario A, one free-tier cluster), private nodes,
# DNS-based IAM control-plane endpoint only, Cloud NAT for outbound egress, keyless GitHub Actions
# deployer service account, two empty Secret Manager shells and a 30-day GCS backup bucket.
# Zero locals blocks, zero state sharing (STD-0004).

# ---- Project APIs on the GKE project ------------------------------------------------------

resource "google_project_service" "workload" {
  for_each = toset([
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "secretmanager.googleapis.com",
    "storage.googleapis.com",
  ])

  project            = var.workload_project_id
  service            = each.value
  disable_on_destroy = false
}

# ---- Private VPC, subnet and Cloud NAT ---------------------------------------------------

resource "google_compute_network" "gke" {
  project                 = var.workload_project_id
  name                    = "hermes-gke-vpc"
  auto_create_subnetworks = false

  depends_on = [google_project_service.workload]
}

resource "google_compute_subnetwork" "gke_nodes" {
  project                  = var.workload_project_id
  name                     = "hermes-gke-nodes"
  region                   = var.primary_region
  network                  = google_compute_network.gke.id
  ip_cidr_range            = var.node_subnet_cidr
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = var.pods_secondary_cidr
  }

  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = var.services_secondary_cidr
  }

  depends_on = [google_project_service.workload]
}

resource "google_compute_router" "gke_nat" {
  project = var.workload_project_id
  name    = "hermes-gke-router"
  region  = var.primary_region
  network = google_compute_network.gke.id
}

resource "google_compute_router_nat" "gke_nat" {
  project                            = var.workload_project_id
  name                               = "hermes-gke-nat"
  router                             = google_compute_router.gke_nat.name
  region                             = var.primary_region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                     = google_compute_subnetwork.gke_nodes.id
    source_ip_ranges_to_nat  = ["PRIMARY_IP_RANGE", "LIST_OF_SECONDARY_IP_RANGES"]
    secondary_ip_range_names = ["pods"]
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# ---- GKE Autopilot cluster: private nodes, DNS-only IAM control-plane endpoint -----------

resource "google_container_cluster" "hermes" {
  project             = var.workload_project_id
  name                = var.cluster_name
  location            = var.primary_region
  enable_autopilot    = true
  deletion_protection = var.deletion_protection
  network             = google_compute_network.gke.id
  subnetwork          = google_compute_subnetwork.gke_nodes.id

  release_channel {
    channel = "REGULAR"
  }

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  private_cluster_config {
    enable_private_nodes = true
  }

  # DNS-based IAM control-plane endpoint only: no public IPv4 control-plane endpoint.
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }

    ip_endpoints_config {
      enabled = false
    }
  }

  workload_identity_config {
    workload_pool = "${var.workload_project_id}.svc.id.goog"
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS"]
  }

  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]

    managed_prometheus {
      # Autopilot 1.25+ mandates Managed Service for Prometheus (cannot be disabled).
      enabled = true
    }
  }

  depends_on = [google_project_service.workload]
}

# ---- Keyless GitHub Actions deployer service account ------------------------------------

resource "google_service_account" "deployer" {
  project      = var.workload_project_id
  account_id   = "gke-hermes-deployer"
  display_name = "GKE Hermes deployer"
  description  = "Keyless GitHub Actions deployer for the hermes-agent Helm release (no JSON key)."

  depends_on = [google_project_service.workload]
}

resource "google_service_account_iam_member" "deployer_wif" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${var.workload_identity_pool_name}/attribute.repository/${var.github_repository}"
}

resource "google_project_iam_member" "deployer_gke" {
  project = var.workload_project_id
  role    = "roles/container.developer"
  member  = "serviceAccount:${google_service_account.deployer.email}"
}

# ---- Two empty Secret Manager shells (zero values in OpenTofu state) --------------------

resource "google_secret_manager_secret" "openrouter_api_key" {
  project   = var.workload_project_id
  secret_id = "hermes-openrouter-api-key"

  replication {
    user_managed {
      replicas {
        location = var.primary_region
      }
    }
  }

  labels = {
    managed_by = "opentofu"
    workload   = "hermes-agent"
  }

  depends_on = [google_project_service.workload]
}

resource "google_secret_manager_secret" "google_api_key" {
  project   = var.workload_project_id
  secret_id = "hermes-google-api-key"

  replication {
    user_managed {
      replicas {
        location = var.primary_region
      }
    }
  }

  labels = {
    managed_by = "opentofu"
    workload   = "hermes-agent"
  }

  depends_on = [google_project_service.workload]
}

resource "google_secret_manager_secret_iam_member" "deployer_openrouter_accessor" {
  project   = var.workload_project_id
  secret_id = google_secret_manager_secret.openrouter_api_key.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.deployer.email}"
}

resource "google_secret_manager_secret_iam_member" "deployer_google_accessor" {
  project   = var.workload_project_id
  secret_id = google_secret_manager_secret.google_api_key.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.deployer.email}"
}

# ---- GCS backup bucket (30-day lifecycle) and GKE Workload Identity backup SA -----------

resource "google_storage_bucket" "hermes_backups" {
  project                     = var.workload_project_id
  name                        = "${var.workload_project_id}-${var.backup_bucket_suffix}"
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
      age = 30
    }
    action {
      type = "Delete"
    }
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
    workload   = "hermes-agent"
    cost_guard = "always-free-5gib"
  }

  depends_on = [google_project_service.workload]
}

resource "google_service_account" "backup" {
  project      = var.workload_project_id
  account_id   = "hermes-backup-gcs"
  display_name = "Hermes GCS backup"
  description  = "Keyless GKE Workload Identity service account for hermes SQLite backups."

  depends_on = [google_project_service.workload]
}

resource "google_storage_bucket_iam_member" "backup_writer" {
  bucket = google_storage_bucket.hermes_backups.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.backup.email}"
}

resource "google_service_account_iam_member" "backup_gke_wif" {
  service_account_id = google_service_account.backup.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.workload_project_id}.svc.id.goog[hermes-agent/hermes-backup]"

  # The <project>.svc.id.goog Workload Identity pool is created with the cluster.
  depends_on = [google_container_cluster.hermes]
}
