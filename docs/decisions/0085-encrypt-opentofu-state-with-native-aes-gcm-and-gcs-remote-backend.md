---
id: D-0085
title: Encrypt OpenTofu state with native AES-GCM and GCS remote backend
status: accepted
date: 2026-12-26
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0048]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-26T09:13:49Z
  approved-commit: b48d5eabdbe35f824abd76cdf1ae9079620d7f3e
  approval-ref: "owner approval directive at 2026-12-26T09:13:49Z"
  approval-names: "accepts D-0085 (together with D-0084 and D-0086) from proposed"
  check: "verified offline against .github/docs-check/check_docs.py and .github/docs-check/check_adr_guards.py"
  merged: "cf793d83 docs(adr): accept D-0084 through D-0086 (W31-S1b) (#1376)"
revisit-when: jumpbox-wrapper roots need multi-workstation remote state locking, OpenTofu deprecates pbkdf2 or aes_gcm providers, or an OpenBao-backed KMS key provider replaces local passphrase files
---

# Encrypt OpenTofu state with native AES-GCM and GCS remote backend

## Context and Problem Statement

[D-0048](0048-build-the-lab-with-opentofu-and-ansible-core.md) selects OpenTofu and `ansible-core` without defining state encryption or remote state locking. Merged PRs `#1356` (`38ea0fff`) and `#1362` (`32f211a2`) add native client-side state encryption tests, runbook [encrypt-opentofu-state.md](../runbooks/encrypt-opentofu-state.md), and migrate controller-managed roots to encrypted remote GCS state.

## Decision Drivers

- **Security:** cloud storage holds only opaque AES-GCM ciphertext (`enforced = true`), failing closed on missing or incorrect `TF_VAR_state_key`.
- **Reliability:** GCS object versioning, uniform bucket-level access, public access prevention, and lifecycle rules protect state history across workstations.
- **Cost Optimization:** native OpenTofu `pbkdf2` + `aes_gcm` requires `$0` external KMS cost (`STD-0006`).
- **Operational Excellence & Understandability:** deterministic offline verification (`test_opentofu_state_encryption.sh`) covers baseline, migration, fail-closed, and key rotation.
- **Performance Efficiency:** client-side encryption adds negligible overhead to OpenTofu plan/apply runs.
- **Sustainability & Replaceability:** standard OpenTofu state format with zero vendor-locked KMS dependency and a documented exit path to local or S3-compatible backends.

## Considered Options

1. **Native OpenTofu `pbkdf2` + `aes_gcm` (`enforced = true`) on GCS for controller-managed roots; opt-in local encryption for jumpbox-wrapper roots.**
2. **Unencrypted GCS or local state relying solely on provider-managed encryption at rest.**
3. **Paid cloud KMS-backed state encryption across all roots.**

## Decision Outcome

Proposed option: **1**.

### Rules

1. **Controller-managed roots use enforced encrypted GCS.** `home/dns`, `gcp/foundation`, `gcp/billing-guard`, `gcp/gke-autopilot`, `gcp/agent-platform`, and `gcp/workload-placement` declare partial `backend "gcs" {}` with client-side `pbkdf2` + `aes_gcm` encryption and `enforced = true` in `backend.tf`.
2. **Jumpbox-wrapper roots stay local.** `home/tailnet-policy`, `home/tailnet`, `home/desktop`, `home/ci-runner`, `home/k8s`, `home/lab-test`, `home/opnsense-test`, and `azure/backup` remain on `backend "local" {}` with opt-in encryption so existing `-backend-config="path=..."` wrappers stay intact.
3. **Out-of-repo passphrases.** Store `TF_VAR_state_key` outside git in a `0600` file (or OpenBao). Never commit passphrases or overwrite an active key file.
4. **Zero-downtime rotation.** Retain the prior `key_provider` label as `fallback` during re-encryption, refresh state, then remove the old label.

### Consequences

- Good: prevents plaintext state leakage in remote object storage and blocks unauthenticated reads/writes on missing or wrong keys.
- Good: provides shared state locking for controller-managed roots at `$0` extra KMS cost.
- Bad: losing the out-of-repo passphrase renders encrypted state unreadable unless an offline backup exists.

### Confirmation

- `bash .github/hosts-check/tests/test_opentofu_state_encryption.sh` passes in CI (`#1356`, `#1362`).

### Exit path

To return to plaintext state, remove `enforced = true`, declare `method "unencrypted" "migrate" {}`, select `method = method.unencrypted.migrate` in the `state` block, and retain the active `aes_gcm` method and key as `fallback`. Then run `tofu apply -refresh-only`. Alternatively, migrate to another OpenTofu-supported backend such as local disk or S3-compatible storage while retaining encryption.

## Pros and Cons of the Options

### 2. Unencrypted state relying on provider encryption at rest

- Good: fewer operator inputs.
- Bad: exposes plaintext values to anyone with bucket read permissions or local disk access.

### 3. Paid cloud KMS-backed encryption

- Good: automated cloud key rotation.
- Bad: adds recurring spend and cloud-provider lock-in contrary to `$0` budget and `STD-0006` replaceability goals.

## More Information

- Merged PRs cited: `#1356` (`38ea0fff`), `#1362` (`32f211a2`).
- Spec: [SPEC-0027](../specs/0027-encrypted-gcs-opentofu-state.md).
- Runbook: [encrypt-opentofu-state.md](../runbooks/encrypt-opentofu-state.md).
