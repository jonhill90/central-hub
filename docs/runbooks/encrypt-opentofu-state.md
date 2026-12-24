---
title: Encrypt OpenTofu state with native AES-GCM (GCS remote and local)
status: tested
kind: automated
trigger: when initializing or migrating a controller-managed remote GCS root, before storing sensitive outputs in local state, or when rotating a state encryption passphrase
runner: an operator or agent lane on the controller
outcome: state files are AES-GCM encrypted client-side with zero plaintext values, fail closed on missing or wrong passphrases, and support zero-downtime key rotation
needs: OpenTofu 1.7 or newer (tested on 1.13.2); a 0600 passphrase file stored outside the repository (or an OpenBao secret); for remote roots, a private versioned GCS bucket with uniform bucket-level access and public access prevention
private-values: [state_encryption_passphrase, state_encryption_passphrase_old, state_encryption_passphrase_new, state_bucket_name]
files: [hosts/terraform/README.md, .github/hosts-check/tests/test_opentofu_state_encryption.sh, hosts/terraform/home/dns/backend.tf, hosts/terraform/gcp/foundation/backend.tf, hosts/terraform/gcp/billing-guard/backend.tf, hosts/terraform/gcp/gke-autopilot/backend.tf, hosts/terraform/gcp/agent-platform/backend.tf, hosts/terraform/gcp/workload-placement/backend.tf]
last-tested: 2026-12-24, an agent lane on macOS with OpenTofu v1.13.2, running test_opentofu_state_encryption.sh offline and live GCS AES-GCM migration for home/dns and gcp/* roots
superseded-by:
---

# Encrypt OpenTofu state with native AES-GCM (GCS remote and local)

OpenTofu 1.7+ ships native, FOSS client-side state encryption (`pbkdf2` key derivation + `aes_gcm` authenticated encryption) with zero external KMS cost (STD-0006). Controller-managed roots (`home/dns` and `gcp/*`) use `backend "gcs" {}` with client-side AES-GCM encryption (`enforced = true`) so the cloud provider stores only opaque ciphertext while providing shared remote state locking across workstations. Jumpbox-wrapper-managed roots (`home/tailnet-policy`, `home/tailnet`, `home/desktop`, `home/ci-runner`, `home/k8s`, `home/lab-test`, `home/opnsense-test`, `azure/backup`) remain on `backend "local" {}` with opt-in encryption so existing `-backend-config="path=..."` wrappers stay intact.

```mermaid
flowchart LR
  plain["Plaintext state<br/>(baseline)"] --> migrate["Add encryption.override.tf<br/>with unencrypted fallback"]
  migrate --> refresh["tofu apply -refresh-only<br/>(AES-GCM ciphertext written)"]
  refresh --> lock["Remove fallback<br/>(fail-closed on bad/missing key)"]
  lock --> rotate["Rotate key: keep old label,<br/>add new label (v2), refresh, drop old"]
```

| Stage | Behavior verified in CI | Result |
|---|---|---|
| Plaintext baseline | `terraform_data` canary written in plaintext to `terraform.tfstate` | Expected before migration |
| Migrate with fallback | `method "unencrypted" "migrate" {}` lets OpenTofu read plaintext and write `encrypted_data` | `0` plaintext canary matches |
| Fail-closed | Removing `fallback` succeeds (`0` changes) with correct key, exits non-zero with wrong or missing key | Blocks unauthenticated access |
| Key rotation | Keeping the prior `key_provider` label as fallback while adding a new label (`v2`) re-encrypts cleanly | Old key fails after cleanup |

## Remote GCS backend (controller-managed roots)

Controller-managed roots (`home/dns`, `gcp/foundation`, `gcp/billing-guard`, `gcp/gke-autopilot`, `gcp/agent-platform`, `gcp/workload-placement`) declare partial `backend "gcs" {}` configuration with client-side AES-GCM encryption (`enforced = true`) committed directly in `backend.tf`. Because enforcement lives in `backend.tf`, running `tofu plan` or `tofu apply` without `TF_VAR_state_key` fails closed instead of writing plaintext state. Bucket requirements: Standard class, uniform bucket-level access enabled, public access prevention enforced, object versioning enabled, and a lifecycle rule deleting noncurrent versions after 10 newer versions or 90 days.

1. Authenticate to GCS without interactive browser ADC when `gcloud` already holds a session:

   ```sh
   export GOOGLE_OAUTH_ACCESS_TOKEN="$(gcloud auth print-access-token --quiet)"
   export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
   ```

2. Initialize with the bucket and prefix for the run folder. On a fresh checkout, run `tofu init`; on an already-initialized checkout where you want to push state manually and keep the old local `.tfstate` untouched as a backup, pass `-reconfigure`:

   ```sh
   tofu init -input=false -reconfigure \
     -backend-config="bucket=<state-bucket>" \
     -backend-config="prefix=<prefix>"
   ```

   If you instead want OpenTofu itself to copy and convert an existing local state file during initialization, use `tofu init -migrate-state` (with a temporary `unencrypted` fallback block if the source state is plaintext).

3. Migrate an existing local state file into encrypted remote GCS state (leaving the old local `.tfstate` untouched as an offline backup):

   ```sh
   tofu state push ~/.local/state/central-hub/<folder>.tfstate
   tofu plan -detailed-exitcode -var-file=<folder-tfvars>
   ```

4. Confirm the remote object contains `"meta"` and `"encrypted_data"` with zero plaintext resource or hostname strings:

   ```sh
   gcloud storage cp "gs://<state-bucket>/<prefix>/default.tfstate" /tmp/check.tfstate --quiet
   chmod 600 /tmp/check.tfstate
   # Verify JSON has "meta" and "encrypted_data" and 0 plaintext matches, then:
   rm -f /tmp/check.tfstate
   ```

## What needs the owner's hands

Nothing for the automated CI proof. For remote GCS roots, `gcloud` authentication and the `0600` passphrase file `~/.config/central-hub/tofu-state-key-v1.txt` (outside the repository) are required on any workstation that runs `tofu plan` or `tofu apply`. Keep old local `.tfstate` files untouched only as offline fallback backups; remote GCS is authoritative for migrated roots.

## Before you start

- Verify `tofu version` reports OpenTofu `v1.7.0` or newer.
- Confirm the run folder's real state file lives outside the repository (for example `~/.local/state/central-hub/<folder>.tfstate`, mode `0600`).
- Back up the existing state file to an encrypted off-box location before migrating (spec 0007).
- Confirm `encryption.override.tf` is git-ignored (or use the `TF_ENCRYPTION` environment variable instead of creating a file).

## Steps

1. Create the state passphrase outside the repository with mode `0600` only if it does not already exist (never overwrite an existing key file used by another migrated folder; use a dedicated filename per folder if you prefer separate keys):

   ```sh
   umask 077
   mkdir -p ~/.config/central-hub
   key_file=~/.config/central-hub/tofu-state-key-v1.txt
   if [ ! -e "$key_file" ]; then
     openssl rand -base64 32 > "$key_file"
   fi
   ```

   why: the passphrase must never be committed to git or stored beside the state file without access control, and overwriting an existing key file makes previously encrypted state files unreadable.
   expect: the file exists with mode `0600` and pre-existing keys are preserved.

2. Enable opt-in encryption with an explicit `unencrypted` fallback in the target run folder by creating an untracked `encryption.override.tf` (or passing the same HCL through `TF_ENCRYPTION`):

   ```hcl
   variable "state_key" {
     type      = string
     sensitive = true
   }

   terraform {
     encryption {
       key_provider "pbkdf2" "main" {
         passphrase = var.state_key
       }
       method "aes_gcm" "main" {
         keys = key_provider.pbkdf2.main
       }
       method "unencrypted" "migrate" {}
       state {
         method = method.aes_gcm.main
         fallback {
           method = method.unencrypted.migrate
         }
       }
     }
   }
   ```

   why: OpenTofu requires an explicit static `method` reference inside `fallback {}` to read an existing plaintext state file and rewrite it as AES-GCM ciphertext. Using `encryption.override.tf` avoids breaking other operators who have not yet migrated.
   expect: `git status` does not show `encryption.override.tf` (it is git-ignored).

3. Re-encrypt the state file in place (passing the run folder's normal `-var-file=...` and any other required input arguments) and verify zero plaintext remnants:

   ```sh
   TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)" \
     tofu apply -refresh-only -auto-approve -input=false -var-file=<folder-tfvars>
   ```

   why: `-refresh-only` writes the state file using the active `aes_gcm` method without modifying managed infrastructure, while keeping the folder's required variables supplied so `-input=false` succeeds.
   expect: the state file contains `"encrypted_data"` and zero plaintext resource values. Note that the pre-migration `*.tfstate.backup` file written during this step is still plaintext; remove it securely (or archive it encrypted off-box) once you verify the new state reads cleanly.

4. Remove the `fallback` block and the `method "unencrypted" "migrate" {}` line from `encryption.override.tf`, leaving only `method = method.aes_gcm.main`:

   ```hcl
   variable "state_key" {
     type      = string
     sensitive = true
   }

   terraform {
     encryption {
       key_provider "pbkdf2" "main" {
         passphrase = var.state_key
       }
       method "aes_gcm" "main" {
         keys = key_provider.pbkdf2.main
       }
       state {
         method = method.aes_gcm.main
       }
     }
   }
   ```

   why: leaving the unencrypted fallback enabled weakens fail-closed protection.
   expect: `TF_VAR_state_key="$(cat ...)" tofu plan -detailed-exitcode -var-file=<folder-tfvars>` exits `0` with no changes, while running without `TF_VAR_state_key` or with a wrong passphrase fails with exit `1`.

5. Rotate the passphrase by keeping the active `key_provider` label in `fallback` while introducing a new label (`v2`):

   ```hcl
   variable "state_key_old" {
     type      = string
     sensitive = true
   }

   variable "state_key_new" {
     type      = string
     sensitive = true
   }

   terraform {
     encryption {
       key_provider "pbkdf2" "main" {
         passphrase = var.state_key_old
       }
       key_provider "pbkdf2" "v2" {
         passphrase = var.state_key_new
       }
       method "aes_gcm" "main" {
         keys = key_provider.pbkdf2.main
       }
       method "aes_gcm" "v2" {
         keys = key_provider.pbkdf2.v2
       }
       state {
         method = method.aes_gcm.v2
         fallback {
           method = method.aes_gcm.main
         }
       }
     }
   }
   ```

   Run `TF_VAR_state_key_old=... TF_VAR_state_key_new=... tofu apply -refresh-only -auto-approve -input=false -var-file=<folder-tfvars>`, then remove `main` and keep only `v2`.
   why: OpenTofu stores the `key_provider` block label inside encrypted state metadata. Renaming the old provider in place causes decryption to fail with `no decryption key available`.
   expect: `tofu plan -detailed-exitcode -var-file=<folder-tfvars>` exits `0` with the new passphrase and fails with exit `1` with the old passphrase.

## Automated verification

CI executes `.github/hosts-check/tests/test_opentofu_state_encryption.sh` as part of `.github/hosts-check/run.sh terraform`. It runs completely offline using OpenTofu's built-in `terraform_data` resource inside a temporary directory and asserts all four stages above.

## If it fails

- **`Invalid expression` on `fallback {}`:** declare `method "unencrypted" "migrate" {}` and set `method = method.unencrypted.migrate` inside `fallback {}`.
- **`no decryption key available` during rotation:** keep the exact `key_provider` label that encrypted the current state (`main`) in the fallback block while introducing the new label (`v2`).
- **Pre-migration backup file error:** delete the plaintext `*.tfstate.backup` written before encryption (after confirming the encrypted state passes `tofu plan -detailed-exitcode`).

## Exit path

OpenTofu native encryption is standard, documented, and reversible: to return to plaintext state temporarily, invert step 2 by setting `method = method.unencrypted.migrate` with the active `aes_gcm` key in `fallback {}`, then run `tofu apply -refresh-only`. No external KMS or vendor lock-in is involved.
