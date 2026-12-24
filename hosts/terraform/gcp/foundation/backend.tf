# State for this run folder only. Encrypted remote GCS state (client-side pbkdf2 + aes_gcm,
# enforced = true; see docs/runbooks/encrypt-opentofu-state.md). Pass the private bucket, prefix,
# and passphrase via TF_VAR_state_key:
#   tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/foundation"
# No secret lands in this state, and ciphertext hides organisation, billing and project IDs.
terraform {
  backend "gcs" {}

  encryption {
    key_provider "pbkdf2" "main" {
      passphrase = var.state_key
    }
    method "aes_gcm" "main" {
      keys = key_provider.pbkdf2.main
    }
    state {
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}
