# Concrete strict-FOSS Google Cloud workload placement built on top of hosts/terraform/gcp/foundation.
# Enforces all four GCAF org policies (zero SA keys, US locations, uniform bucket access, zero VM external IPs)
# and verifies modeled burn stays inside the $40/mo Google AI Ultra allowance and $300/$340 credit-pool guard.

# ---- Keyless workload identity (zero JSON keys) ------------------------------------------

resource "google_service_account" "workload_runner" {
  project      = var.ai_foundry_project_id
  account_id   = "workload-runner"
  display_name = "Keyless GCAF workload runner"
  description  = "Least-privilege keyless service account for Cloud Run jobs and optional ephemeral staging VMs."
}

# ---- Artifact & eval staging bucket (uniform access, US-only, auto-expiring) -------------

resource "google_storage_bucket" "eval_staging" {
  project                     = var.ai_foundry_project_id
  name                        = "${var.ai_foundry_project_id}-${var.staging_bucket_suffix}"
  location                    = var.primary_region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  lifecycle_rule {
    condition {
      age = var.staging_bucket_retention_days
    }
    action {
      type = "Delete"
    }
  }

  labels = {
    managed_by = "opentofu"
    gcaf_tier  = "ai-foundry"
    cost_guard = "always-free-5gib"
  }
}

resource "google_storage_bucket_iam_member" "runner_staging_admin" {
  bucket = google_storage_bucket.eval_staging.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.workload_runner.email}"
}

# ---- Lane 1: Scale-to-zero Cloud Run v2 batch worker ($0 idle) ---------------------------

resource "google_cloud_run_v2_job" "eval_worker" {
  count    = var.enable_cloud_run_worker ? 1 : 0
  project  = var.ai_foundry_project_id
  name     = "gcaf-stateless-eval-worker"
  location = var.primary_region

  labels = {
    managed_by = "opentofu"
    gcaf_tier  = "ai-foundry"
    cost_guard = "scale-to-zero"
  }

  template {
    task_count = 1
    template {
      service_account = google_service_account.workload_runner.email
      timeout         = "900s"
      max_retries     = 1

      containers {
        image = var.cloud_run_worker_image
        resources {
          limits = {
            cpu    = "1"
            memory = "1Gi"
          }
        }
        env {
          name  = "STAGING_BUCKET"
          value = google_storage_bucket.eval_staging.name
        }
        env {
          name  = "GCAF_PRIMARY_REGION"
          value = var.primary_region
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition = (
        floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 <= var.ultra_monthly_allowance_usd
        && floor((floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 * 12 * 100) + 0.5) / 100 <= var.credit_pool_guard_usd
        && var.credit_pool_guard_usd <= var.credit_pool_usd
      )
      error_message = "Modeled workload cost exceeds the $40/mo Ultra allowance or $300/$340 credit-pool guard."
    }
  }
}

# ---- Lane 2: Opt-in zero-external-IP AlmaLinux 10 staging runner (D-0049) ----------------

resource "google_compute_network" "staging_vpc" {
  count                   = var.enable_staging_vm ? 1 : 0
  project                 = var.ai_foundry_project_id
  name                    = "gcaf-staging-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "staging_subnet" {
  count                    = var.enable_staging_vm ? 1 : 0
  project                  = var.ai_foundry_project_id
  name                     = "gcaf-staging-us-central1"
  region                   = var.primary_region
  network                  = google_compute_network.staging_vpc[0].id
  ip_cidr_range            = var.staging_subnet_cidr
  private_ip_google_access = true
}

resource "google_compute_instance" "staging_runner" {
  count        = var.enable_staging_vm ? 1 : 0
  project      = var.ai_foundry_project_id
  name         = "gcaf-almalinux-staging"
  zone         = var.primary_zone
  machine_type = var.staging_vm_machine_type

  boot_disk {
    initialize_params {
      image = "almalinux-cloud/almalinux-10"
      size  = 30
      type  = "pd-standard"
    }
  }

  # Strictly NO access_config block: complies with org policy compute.vmExternalIpAccess (deny_all).
  network_interface {
    subnetwork = google_compute_subnetwork.staging_subnet[0].id
  }

  scheduling {
    provisioning_model  = var.staging_vm_provisioning_model
    preemptible         = var.staging_vm_provisioning_model == "SPOT"
    automatic_restart   = var.staging_vm_provisioning_model == "STANDARD"
    on_host_maintenance = var.staging_vm_provisioning_model == "SPOT" ? "TERMINATE" : "MIGRATE"
  }

  service_account {
    email  = google_service_account.workload_runner.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
  }

  labels = {
    managed_by = "opentofu"
    os_family  = "almalinux-10"
    cost_guard = "ephemeral-no-public-ip"
  }

  lifecycle {
    precondition {
      condition = (
        floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 <= var.ultra_monthly_allowance_usd
        && floor((floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 * 12 * 100) + 0.5) / 100 <= var.credit_pool_guard_usd
        && var.credit_pool_guard_usd <= var.credit_pool_usd
      )
      error_message = "Modeled staging VM cost exceeds the $40/mo Ultra allowance or $300/$340 credit-pool guard."
    }
  }
}

# ---- Continuous budget & policy assertions -----------------------------------------------

check "budget_and_credit_pool_guard" {
  assert {
    condition     = floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 <= var.ultra_monthly_allowance_usd
    error_message = "Estimated monthly spend exceeds Ultra monthly allowance (${var.ultra_monthly_allowance_usd} USD)."
  }
  assert {
    condition     = floor((floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 * 12 * 100) + 0.5) / 100 <= var.credit_pool_guard_usd && var.credit_pool_guard_usd <= var.credit_pool_usd
    error_message = "Estimated annual spend exceeds credit pool guard (${var.credit_pool_guard_usd} / ${var.credit_pool_usd} USD)."
  }
}
