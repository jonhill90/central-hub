# State for this run folder only. Encrypted remote GCS state (client-side pbkdf2 + aes_gcm,
# enforced = true; see docs/runbooks/encrypt-opentofu-state.md). Pass the private bucket, prefix,
# and passphrase via TF_VAR_state_key:
#   tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=home/dns"
# The state holds every record of the zone (names and values, no secrets) as AES-GCM ciphertext.
# If state is lost, recreate it from the live zone via export-records.sh and imports.tf from git
# history (docs/runbooks/manage-public-dns-records.md).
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
