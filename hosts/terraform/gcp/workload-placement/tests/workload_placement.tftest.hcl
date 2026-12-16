# Offline mocked OpenTofu tests for gcp/workload-placement (STD-0005).
# Zero GCP API calls, zero paid resources created.

mock_provider "google" {
  mock_resource "google_service_account" {
    defaults = {
      email = "workload-runner@prj-example-ai-foundry.iam.gserviceaccount.com"
      name  = "projects/prj-example-ai-foundry/serviceAccounts/workload-runner@prj-example-ai-foundry.iam.gserviceaccount.com"
    }
  }
  mock_resource "google_compute_network" {
    defaults = {
      id = "projects/prj-example-ai-foundry/global/networks/gcaf-staging-vpc"
    }
  }
  mock_resource "google_compute_subnetwork" {
    defaults = {
      id = "projects/prj-example-ai-foundry/regions/us-central1/subnetworks/gcaf-staging-us-central1"
    }
  }
}

variables {
  infra_project_id      = "prj-example-infra"
  ai_foundry_project_id = "prj-example-ai-foundry"
  primary_region        = "us-central1"
  primary_zone          = "us-central1-a"
}

run "default_zero_idle_cloud_run_and_uniform_bucket" {
  command = apply

  assert {
    condition     = google_storage_bucket.eval_staging.uniform_bucket_level_access == true
    error_message = "Staging bucket must enforce uniform bucket-level access."
  }
  assert {
    condition     = google_storage_bucket.eval_staging.public_access_prevention == "enforced"
    error_message = "Staging bucket must enforce public access prevention."
  }
  assert {
    condition     = length(google_cloud_run_v2_job.eval_worker) == 1
    error_message = "Default placement must deploy the scale-to-zero Cloud Run v2 worker job."
  }
  assert {
    condition     = length(google_compute_instance.staging_runner) == 0
    error_message = "Staging VM must remain opt-in (disabled by default for $0 idle baseline)."
  }
  assert {
    condition     = output.cost_guard_summary.estimated_monthly_usd == 0 && output.cost_guard_summary.fits_ultra_allowance && output.cost_guard_summary.fits_credit_pool_guard
    error_message = "Default 40 vCPU-hr Cloud Run job + staging bucket must model at $0/mo inside free tier and guards."
  }
}

run "opt_in_ephemeral_almalinux_staging_vm_has_zero_external_ip" {
  command = apply

  variables {
    enable_staging_vm             = true
    staging_vm_machine_type       = "e2-standard-2"
    staging_vm_provisioning_model = "STANDARD"
    staging_vm_monthly_hours      = 100
  }

  assert {
    condition     = length(google_compute_instance.staging_runner) == 1
    error_message = "Opt-in staging VM must be created."
  }
  assert {
    condition     = length(google_compute_instance.staging_runner[0].network_interface[0].access_config) == 0
    error_message = "Staging VM must have zero access_config blocks (no external IP per compute.vmExternalIpAccess)."
  }
  assert {
    condition     = google_compute_instance.staging_runner[0].boot_disk[0].initialize_params[0].image == "almalinux-cloud/almalinux-10"
    error_message = "Staging VM must use AlmaLinux 10 (D-0049)."
  }
  assert {
    condition     = output.cost_guard_summary.estimated_monthly_usd <= 40 && output.cost_guard_summary.estimated_annual_usd <= 300
    error_message = "100 hrs/mo e2-standard-2 staging runner ($6.70/mo, $80.40/yr) must fit inside Ultra $40/mo and $300/$340 credit guard."
  }
}

run "rejects_non_us_region_violating_gcaf_org_policy" {
  command = plan

  variables {
    primary_region = "europe-west1"
  }

  expect_failures = [var.primary_region]
}

run "rejects_credit_pool_guard_above_340_usd" {
  command = plan

  variables {
    credit_pool_guard_usd = 500
  }

  expect_failures = [var.credit_pool_guard_usd]
}

run "rejects_staging_vm_cost_exceeding_300_annual_credit_guard" {
  command = plan

  variables {
    enable_cloud_run_worker       = false
    enable_staging_vm             = true
    staging_vm_machine_type       = "e2-standard-2"
    staging_vm_provisioning_model = "STANDARD"
    staging_vm_monthly_hours      = 500
  }

  expect_failures = [
    google_compute_instance.staging_runner,
    check.budget_and_credit_pool_guard,
  ]
}
