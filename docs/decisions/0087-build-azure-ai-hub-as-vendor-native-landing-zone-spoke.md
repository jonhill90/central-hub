---
id: D-0087
title: Build Azure AI Hub as a vendor-native landing zone spoke
status: proposed
date: 2026-12-26
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0048, D-0085]
supersedes: []
superseded-by:
revisit-when: the owner authorizes live Azure AI Foundry spend, Microsoft retires azurerm_ai_foundry in favor of a replacement resource, or the lab moves all AI workloads exclusively on-premises
---

# Build Azure AI Hub as a vendor-native landing zone spoke

## Context and Problem Statement

Central Hub's core platform runs strictly on Free and Open Source Software (`STD-0006`). When optional cloud spokes are deployed on Azure, re-implementing cloud-native networking, identity, and AI workspace isolation with custom shims increases operational risk and maintenance burden. We need a clear boundary between the FOSS core and an Azure AI Landing Zone (`Azure Hub`) spoke authored in OpenTofu ([D-0048](0048-build-the-lab-with-opentofu-and-ansible-core.md)).

## Decision Drivers

- **Security:** private endpoints, deny-all-inbound NSGs, RBAC-only Key Vault with purge protection and default-deny network ACLs, disabled storage shared keys, and keyless User-Assigned Managed Identity / OIDC (`D-0013`).
- **Cost Optimization:** blueprint validation stays strictly `$0` offline via `tofu test` mock providers; live deployments are gated by a monthly spend alert threshold (`azurerm_consumption_budget_resource_group`, notification-only until wired to an Action Group or automation runbook).
- **Operational Excellence & Understandability:** follows Microsoft's official Azure AI Landing Zone (CAF/WAF) architecture so operators and tooling rely on standard vendor-native patterns and a dedicated runbook ([deploy-azure-ai-hub-spoke.md](../runbooks/deploy-azure-ai-hub-spoke.md)).
- **Reliability:** native OpenTofu client-side state encryption (`pbkdf2` + `aes_gcm`, `enforced = true`) on partial `backend "gcs" {}` per [D-0085](0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md).
- **Replaceability & Sustainability:** isolates vendor-native Azure resources into a standalone spoke root (`hosts/terraform/azure/ai-hub/`) with zero coupling to `c1` or `azure/backup`, preserving a clean teardown and exit path back to the FOSS core.

## Considered Options

1. **Vendor-native Azure AI Landing Zone spoke (`hosts/terraform/azure/ai-hub/`) separated from the strict-FOSS core.**
2. **Avoid vendor-native Azure AI Foundry resources and run only self-hosted OSS stacks on Azure VMs.**
3. **Fold Azure AI Hub resources directly into `hosts/terraform/azure/backup/`.**

## Decision Outcome

Proposed option: **1**.

### Rules

1. **Core stays strict FOSS; cloud spokes are vendor-native.** `central-hub` core infrastructure and `c1` remain strict FOSS (`STD-0006`). Optional cloud spokes follow vendor-native CAF/WAF baselines.
2. **Keyless and private by default.** No static client secrets, no storage shared keys, and `public_network_access` disabled on Key Vault, Storage Account, and AI Foundry Hub.
3. **Encrypted state and hard budget guard.** State uses enforced native OpenTofu `pbkdf2` + `aes_gcm` encryption ([D-0085](0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md)), and every deployment requires a monthly budget alert cap.
4. **Offline-first validation.** Changes to `hosts/terraform/azure/ai-hub/` are validated offline with `tofu fmt -check`, `tofu validate`, and `tofu test` mock providers. Live `tofu apply` requires explicit owner authorization.

### Consequences

- Good: clean security posture (private networking, keyless identity, default-deny ACLs) aligned with Microsoft CAF/WAF.
- Good: zero blast radius on `hosts/terraform/azure/backup/` and `c1`.
- Bad: adds a vendor-native cloud surface that requires ongoing `azurerm` provider updates if deployed live.

### Confirmation

- `cd hosts/terraform/azure/ai-hub && tofu fmt -check -recursive && tofu init -backend=false && tofu validate && tofu test` passes offline.

### Exit path

Run `tofu destroy -var-file=ai-hub.tfvars` (noting Key Vault soft-delete retention requires waiting out the retention window or manual purge if decommissioning permanently) and keep all workloads on the strict-FOSS core (`c1` / local GPU).

## Pros and Cons of the Options

### 2. Self-hosted OSS stacks on Azure VMs only

- Good: maximizes software uniformity with `c1`.
- Bad: forfeits managed Azure AI Foundry isolation, native RBAC integration, and CAF/WAF baselines while adding VM patching overhead.

### 3. Fold into `hosts/terraform/azure/backup/`

- Good: fewer root folders.
- Bad: couples critical off-box backup state with optional AI experimentation workloads, violating blast-radius isolation.

## More Information

- Spec: [SPEC-0029](../specs/0029-azure-ai-landing-zone-spoke-blueprint.md).
- Runbook: [deploy-azure-ai-hub-spoke.md](../runbooks/deploy-azure-ai-hub-spoke.md).
- Related decisions: [D-0048](0048-build-the-lab-with-opentofu-and-ansible-core.md), [D-0085](0085-encrypt-opentofu-state-with-native-aes-gcm-and-gcs-remote-backend.md).
