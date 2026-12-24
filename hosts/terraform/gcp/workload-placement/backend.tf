# State for this run folder only. Encrypted remote GCS state (client-side pbkdf2 + aes_gcm via
# encryption.override.tf or TF_ENCRYPTION; see docs/runbooks/encrypt-opentofu-state.md).
# Pass the private bucket and prefix at init:
#   tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/workload-placement"
terraform {
  backend "gcs" {}
}
