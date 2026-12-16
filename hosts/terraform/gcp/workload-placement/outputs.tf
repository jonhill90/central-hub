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
    idle_baseline_monthly_usd   = local.idle_baseline_monthly_usd
    estimated_monthly_usd       = local.estimated_monthly_usd
    estimated_annual_usd        = local.estimated_annual_usd
    ultra_monthly_allowance_usd = var.ultra_monthly_allowance_usd
    credit_pool_usd             = var.credit_pool_usd
    credit_pool_guard_usd       = var.credit_pool_guard_usd
    colab_monthly_gpu_minutes   = var.colab_monthly_gpu_minutes
    fits_ultra_allowance        = local.fits_ultra_allowance
    fits_credit_pool_guard      = local.fits_credit_pool_guard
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
