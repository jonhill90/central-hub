#!/usr/bin/env bash
# Test OpenTofu native state encryption (pbkdf2 + aes_gcm) offline using built-in terraform_data.
# Verifies: plaintext baseline -> encrypted migration (0 plaintext canary) -> fail-closed -> key rotation.
set -euo pipefail
unset TF_ENCRYPTION TF_CLI_ARGS TF_CLI_ARGS_init TF_CLI_ARGS_plan TF_CLI_ARGS_apply TF_DATA_DIR TF_VAR_state_key TF_VAR_state_key_old TF_VAR_state_key_new

TOFU_BIN="${TOFU_BIN:-tofu}"
if ! command -v "$TOFU_BIN" >/dev/null 2>&1; then
  echo "FAIL: $TOFU_BIN not found on PATH" >&2
  exit 1
fi

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/tofu-state-enc-test.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT

canary="synthetic-canary-value-not-real-01"
k_old="synthetic-passphrase-alpha-not-real-01"
k_new="synthetic-passphrase-beta-not-real-02"
k_bad="synthetic-passphrase-wrong-not-real-99"

cat >"$tmpdir/main.tf" <<EOF
terraform {
  required_version = ">= 1.7.0"
}

resource "terraform_data" "canary" {
  input = "$canary"
}

output "canary_out" {
  value     = terraform_data.canary.output
  sensitive = true
}
EOF

echo "=== tofu version ==="
tofu_ver="$("$TOFU_BIN" version)"
printf '%s\n' "${tofu_ver%%$'\n'*}"

echo "=== 1. Plaintext baseline ==="
(
  cd "$tmpdir"
  "$TOFU_BIN" init -input=false -no-color >/dev/null
  "$TOFU_BIN" apply -auto-approve -input=false -no-color >/dev/null
)
plain_bytes="$(wc -c <"$tmpdir/terraform.tfstate" | tr -d ' ')"
plain_hits="$(grep -Fc "$canary" "$tmpdir/terraform.tfstate" || true)"
if [ "$plain_hits" -lt 1 ]; then
  echo "FAIL: expected plaintext canary in baseline state, found $plain_hits" >&2
  exit 1
fi
if grep -Fq '"encrypted_data"' "$tmpdir/terraform.tfstate"; then
  echo "FAIL: baseline state unexpectedly contains encrypted_data" >&2
  exit 1
fi
echo "PASS: plaintext baseline bytes=$plain_bytes canary_hits=$plain_hits"

echo "=== 2. Migrate plaintext state to AES-GCM (with fallback) ==="
cat >"$tmpdir/encryption.override.tf" <<'EOF'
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
EOF
(
  cd "$tmpdir"
  TF_VAR_state_key="$k_old" "$TOFU_BIN" apply -refresh-only -auto-approve -input=false -no-color >/dev/null
)
enc_bytes="$(wc -c <"$tmpdir/terraform.tfstate" | tr -d ' ')"
enc_hits="$(grep -Fc "$canary" "$tmpdir/terraform.tfstate" || true)"
if [ "$enc_hits" -ne 0 ]; then
  echo "FAIL: expected 0 plaintext canary hits after encryption, found $enc_hits" >&2
  exit 1
fi
if ! grep -Fq '"encrypted_data"' "$tmpdir/terraform.tfstate"; then
  echo "FAIL: encrypted state missing encrypted_data field" >&2
  exit 1
fi
echo "PASS: encrypted migration bytes=$enc_bytes canary_hits=$enc_hits"
# Remove the pre-migration plaintext backup so later rotations do not encounter an unencrypted backup file.
rm -f "$tmpdir/terraform.tfstate.backup"

echo "=== 3. Remove fallback and verify fail-closed behavior ==="
cat >"$tmpdir/encryption.override.tf" <<'EOF'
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
      method   = method.aes_gcm.main
      enforced = true
    }
  }
}
EOF
(
  cd "$tmpdir"
  TF_VAR_state_key="$k_old" "$TOFU_BIN" plan -detailed-exitcode -input=false -no-color >/dev/null
)
echo "PASS: plan with correct passphrase exited 0 (no changes)"

set +e
(
  cd "$tmpdir"
  TF_VAR_state_key="$k_bad" "$TOFU_BIN" plan -detailed-exitcode -input=false -no-color >/dev/null 2>&1
)
bad_rc=$?
set -e
if [ "$bad_rc" -ne 1 ]; then
  echo "FAIL: plan with wrong passphrase expected exit 1, got $bad_rc" >&2
  exit 1
fi
echo "PASS: plan with wrong passphrase failed closed (exit=$bad_rc)"

set +e
(
  cd "$tmpdir"
  env -u TF_VAR_state_key "$TOFU_BIN" plan -detailed-exitcode -input=false -no-color >/dev/null 2>&1
)
missing_rc=$?
set -e
if [ "$missing_rc" -ne 1 ]; then
  echo "FAIL: plan with missing passphrase expected exit 1, got $missing_rc" >&2
  exit 1
fi
echo "PASS: plan with missing passphrase failed closed (exit=$missing_rc)"

echo "=== 4. Rotate encryption key (main -> v2) ==="
cat >"$tmpdir/encryption.override.tf" <<'EOF'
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
EOF
(
  cd "$tmpdir"
  TF_VAR_state_key_old="$k_old" TF_VAR_state_key_new="$k_new" \
    "$TOFU_BIN" apply -refresh-only -auto-approve -input=false -no-color >/dev/null
)

cat >"$tmpdir/encryption.override.tf" <<'EOF'
variable "state_key" {
  type      = string
  sensitive = true
}

terraform {
  encryption {
    key_provider "pbkdf2" "v2" {
      passphrase = var.state_key
    }
    method "aes_gcm" "v2" {
      keys = key_provider.pbkdf2.v2
    }
    state {
      method = method.aes_gcm.v2
    }
  }
}
EOF

(
  cd "$tmpdir"
  TF_VAR_state_key="$k_new" "$TOFU_BIN" plan -detailed-exitcode -input=false -no-color >/dev/null
)
echo "PASS: post-rotation plan with new passphrase exited 0 (no changes)"

set +e
(
  cd "$tmpdir"
  TF_VAR_state_key="$k_old" "$TOFU_BIN" plan -detailed-exitcode -input=false -no-color >/dev/null 2>&1
)
old_rc=$?
set -e
if [ "$old_rc" -ne 1 ]; then
  echo "FAIL: post-rotation plan with old passphrase expected exit 1, got $old_rc" >&2
  exit 1
fi
echo "PASS: post-rotation plan with old passphrase failed closed (exit=$old_rc)"

rot_bytes="$(wc -c <"$tmpdir/terraform.tfstate" | tr -d ' ')"
rot_hits="$(grep -Fc "$canary" "$tmpdir/terraform.tfstate" || true)"
if [ "$rot_hits" -ne 0 ] || ! grep -Fq '"encrypted_data"' "$tmpdir/terraform.tfstate"; then
  echo "FAIL: post-rotation state is not cleanly encrypted (hits=$rot_hits)" >&2
  exit 1
fi
echo "PASS: post-rotation state encrypted bytes=$rot_bytes canary_hits=$rot_hits"
echo "ALL_CHECKS_PASSED"
