---
id: SPEC-0027
kind: spec
title: Encrypt OpenTofu state with native AES-GCM and migrate controller roots to GCS
status: proposed
created: 2026-12-26
updated: 2026-12-26
supersedes: []
superseded-by:
---

# Spec 0027: Encrypt OpenTofu state with native AES-GCM and migrate controller roots to GCS

## Context

OpenTofu state files can hold sensitive resource metadata and outputs. Prior to `#1356` (`38ea0fff`) and `#1362` (`32f211a2`), controller-managed Terraform/OpenTofu roots lacked both enforced client-side encryption and shared remote state locking across workstations. [D-0048](../decisions/0048-build-the-lab-with-opentofu-and-ansible-core.md) selects OpenTofu and `ansible-core` without specifying state encryption or backend split.

This spec formalizes the client-side `pbkdf2` + `aes_gcm` state encryption contract and the remote GCS versus local backend boundary documented in [encrypt-opentofu-state.md](../runbooks/encrypt-opentofu-state.md) and [D-0085](../decisions/0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md).

## Approach

- Use OpenTofu 1.7+ native FOSS client-side state encryption (`pbkdf2` key derivation + `aes_gcm` authenticated encryption, `$0` external KMS cost per `STD-0006`).
- Enforce `enforced = true` in `backend.tf` with partial `backend "gcs" {}` configuration on controller-managed roots (`hosts/terraform/home/dns`, `hosts/terraform/gcp/foundation`, `hosts/terraform/gcp/billing-guard`, `hosts/terraform/gcp/gke-autopilot`, `hosts/terraform/gcp/agent-platform`, and `hosts/terraform/gcp/workload-placement`) so missing or wrong `TF_VAR_state_key` fails closed instead of writing plaintext state.
- Require the GCS state bucket to use Standard class, uniform bucket-level access, public access prevention, object versioning, and lifecycle pruning of noncurrent versions after 10 newer versions or 90 days.
- Keep jumpbox-wrapper-managed roots (`home/tailnet-policy`, `home/tailnet`, `home/desktop`, `home/ci-runner`, `home/k8s`, `home/lab-test`, `home/opnsense-test`, `azure/backup`) on `backend "local" {}` with opt-in encryption so existing `-backend-config="path=..."` wrappers stay intact.
- Document zero-downtime key rotation (`key_provider` old label retained as `fallback` during re-encryption, then removed) and keep state passphrases strictly outside git in `0600` files (or OpenBao).

## Acceptance criteria

- [ ] `bash .github/hosts-check/tests/test_opentofu_state_encryption.sh` exits `0` (verifying plaintext canary baseline, AES-GCM migration with zero plaintext matches, fail-closed rejection on wrong or missing key, and zero-downtime key rotation).
- [ ] Controller-managed `backend.tf` files declare `backend "gcs" {}` with `enforced = true` and `aes_gcm` encryption.
- [ ] `.github/docs-check/run.sh front-matter` and `.github/docs-check/run.sh guards` exit `0`.

## Out of scope

- Migrating jumpbox-wrapper-managed local roots onto GCS in this spec.
- Storing state encryption passphrases in git or introducing paid external KMS services.
- Changing any Terraform resource definitions or backend configurations in this docs-only spec.
