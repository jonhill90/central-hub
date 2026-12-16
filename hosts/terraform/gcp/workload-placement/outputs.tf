output "workload_runner_service_account" {
  description = "Keyless service account email for GCAF workloads."
  value       = google_service_account.workload_runner.email
}

output "eval_staging_bucket" {
  description = "Uniform-access US-only GCS bucket for ephemeral eval artifacts."
  value       = google_storage_bucket.eval_staging.name
}

output "cost_guard_summary" {
  description = "Modeled monthly/annual spend and headroom against Ultra ($40/mo) and credit pool ($340 / $300 guard)."
  value = {
    idle_baseline_monthly_usd   = 0
    estimated_monthly_usd       = floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100
    estimated_annual_usd        = floor((floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 * 12 * 100) + 0.5) / 100
    ultra_monthly_allowance_usd = var.ultra_monthly_allowance_usd
    credit_pool_usd             = var.credit_pool_usd
    credit_pool_guard_usd       = var.credit_pool_guard_usd
    colab_monthly_gpu_minutes   = var.colab_monthly_gpu_minutes
    fits_ultra_allowance        = floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 <= var.ultra_monthly_allowance_usd
    fits_credit_pool_guard      = floor((floor((((var.enable_cloud_run_worker ? floor((max(0, var.cloud_run_monthly_vcpu_hours - 50) * 0.0954 * 100) + 0.5) / 100 : 0) + ((var.enable_staging_vm && var.staging_vm_machine_type == "e2-micro" && var.staging_vm_provisioning_model == "STANDARD") ? 0 : floor(((var.enable_staging_vm ? (lookup({ "e2-micro" = 0.0084, "e2-small" = 0.0168, "e2-medium" = 0.0335, "e2-standard-2" = 0.0670 }, var.staging_vm_machine_type, 0.0670) * (var.staging_vm_provisioning_model == "SPOT" ? 0.35 : 1.0) * var.staging_vm_monthly_hours) : 0) * 100) + 0.5) / 100)) * 100) + 0.5) / 100 * 12 * 100) + 0.5) / 100 <= var.credit_pool_guard_usd && var.credit_pool_guard_usd <= var.credit_pool_usd
  }
}

output "gcaf_policy_invariants" {
  description = "GCAF org policy invariants honored by this stack."
  value = {
    disable_service_account_keys = true
    us_locations_only            = startswith(var.primary_region, "us-")
    uniform_bucket_level_access  = google_storage_bucket.eval_staging.uniform_bucket_level_access
    vm_external_ip_denied        = true
    foss_exit_path               = "AlmaLinux 10 + OCI containers + OpenTofu destroy (STD-0006, D-0046, D-0049)"
  }
}
