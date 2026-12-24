---
id: STD-0010
title: Azure resource naming and hierarchy
status: proposed
scope: every Azure management group, subscription, resource group, and Azure resource provisioned under this platform and adopting Azure repositories
owner-system: 8 Platform
why: "STD-0001 left Azure resource-name wrappers and subscription naming words open, and STD-0002 locked Azure IP prefixes for East US 2 (10.16.0.0/16) and Central US (10.17.0.0/16); this standard establishes a clean-room naming taxonomy, management group blast-radius isolation, and an ephemeral networking cost boundary grounded in Microsoft Cloud Adoption Framework guidance"
follows: ["Microsoft Cloud Adoption Framework (Resource naming conventions)", "Microsoft Cloud Adoption Framework (Resource abbreviations)", "Microsoft Cloud Adoption Framework (Azure landing zone management group hierarchy)", "Azure resource name rules and restrictions", "RFC 2119 and RFC 8174 (BCP 14)"]
check: "none yet in this repo; a reviewing agent checks Azure resource names, subscription names, management group placement, and ephemeral networking declarations in PRs; .github/docs-check/check_docs.py, gen_index.py --check, and check_repo_standard.py validate front matter, register sync, and STD-0008 structure"
---

# STD-0010: Azure resource naming and hierarchy

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" in this document are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only when, they appear in all capitals.

## Naming format

Every standard Azure resource name uses a seven-element lowercase hyphenated pattern:

`<org>-<type>-<descriptor>-<subDescriptor>-<env>-<region>-<nn>`

| Element | Rule | Allowed values / examples |
|---|---|---|
| `org` | Short fixed organization prefix supplied at apply time (`D-0013` rule 2); lowercase `a-z` and `0-9` | `<org>` (public docs use `example`) |
| `type` | Canonical Microsoft Cloud Adoption Framework (CAF) resource abbreviation | `rg`, `st`, `kv`, `rsv`, `mg`, `vnet`, `snet`, `nsg`, `pip`, `vwan`, `vhub`, `dnspr`, `id`, `log`, `vm` |
| `descriptor` | Short lowercase function or workload word; for `vm` resources, SHOULD match the OS computer name defined in `STD-0001` (rule 8) | `backup`, `core`, `hub`, `default`, `pubapdemo01` |
| `subDescriptor` | Short lowercase label (no internal hyphens) matching the owning subscription's purpose word or an agreed short form (such as `chub`) | `identity`, `management`, `connectivity`, `security`, `chub` |
| `env` | Environment code | `prod`, `qa`, `dev`, `snd` (sandbox), `lab` |
| `region` | Short Azure region code matching `STD-0002` | `eus2` (East US 2, primary, `10.16.0.0/16`), `cus` (Central US, DR, `10.17.0.0/16`) |
| `nn` | Two-digit zero-padded sequential instance number | `01` to `99` |

## Canonical CAF abbreviations

These abbreviations match the Microsoft Learn Cloud Adoption Framework resource abbreviations table and MUST be used as `<type>` unless Microsoft updates the table:

| Azure resource | Resource provider type | CAF abbreviation |
|---|---|---|
| Management group | `Microsoft.Management/managementGroups` | `mg` |
| Resource group | `Microsoft.Resources/resourceGroups` | `rg` |
| Storage account | `Microsoft.Storage/storageAccounts` | `st` |
| Key vault | `Microsoft.KeyVault/vaults` | `kv` |
| Recovery Services vault | `Microsoft.RecoveryServices/vaults` | `rsv` |
| Log Analytics workspace | `Microsoft.OperationalInsights/workspaces` | `log` |
| User-assigned managed identity | `Microsoft.ManagedIdentity/userAssignedIdentities` | `id` |
| Virtual machine | `Microsoft.Compute/virtualMachines` | `vm` |
| Virtual network | `Microsoft.Network/virtualNetworks` | `vnet` |
| Virtual network subnet | `Microsoft.Network/virtualNetworks/subnets` | `snet` |
| Network security group | `Microsoft.Network/networkSecurityGroups` | `nsg` |
| Public IP address | `Microsoft.Network/publicIPAddresses` | `pip` |
| Virtual WAN | `Microsoft.Network/virtualWans` | `vwan` |
| Virtual WAN Hub | `Microsoft.Network/virtualHubs` | `vhub` |
| DNS Private Resolver | `Microsoft.Network/dnsResolvers` | `dnspr` |
| DNS Private Resolver inbound endpoint | `Microsoft.Network/dnsResolvers/inboundEndpoints` | `in` |
| DNS Private Resolver outbound endpoint | `Microsoft.Network/dnsResolvers/outboundEndpoints` | `out` |

Source: Microsoft Learn, "Abbreviation recommendations for Azure resources" (<https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/ready/azure-best-practices/resource-abbreviations>).

## Management group hierarchy

```text
Tenant Root Group
├── homelab-standalone                  (isolated: homelab backup/lab subscription only)
└── <org>-mg-landingzones-root          (CAF/ALZ policy & sandbox experiments)
    ├── <org>-mg-identity               (hosts <org>-sub-identity)
    ├── <org>-mg-management             (hosts <org>-sub-management)
    ├── <org>-mg-connectivity           (hosts <org>-sub-connectivity)
    ├── <org>-mg-security               (hosts <org>-sub-security)
    └── <org>-mg-workloads              (application landing zones)
```

## Rule

1. **Seven-element lowercase format.** Standard Azure resource names MUST follow `<org>-<type>-<descriptor>-<subDescriptor>-<env>-<region>-<nn>` using only lowercase ASCII letters `a-z`, digits `0-9`, and hyphens `-` (with zero internal hyphens inside `<descriptor>` or `<subDescriptor>`), except where an Azure service imposes stricter character or length limits (rules 2 and 3). Tenant-global management groups (`<org>-mg-<scope>`, plus the isolated `homelab-standalone` management group) and subscriptions (`<org>-sub-<purpose>` or `<org>-sub-<purpose>-<env>`) use their own hierarchy formats and are exempt from the regional seven-element resource format.
2. **Storage account compaction.** Azure Storage account names (`st`) MUST be 3 to 24 characters, lowercase `a-z` and `0-9` only, and hyphen-free: `<org>st<descriptor><subDescriptor><env><region><nn>`. Evaluate the 24-character limit against the resulting hyphen-free string; if it exceeds 24 characters, apply rule 3's deterministic compaction order.
3. **Key Vault and global 24-character compaction order.** Azure Key Vault names (`kv`) MUST be 3 to 24 characters, start with a letter, end with a letter or digit, and avoid consecutive hyphens; evaluate the 24-character limit against the resulting hyphenated string. Whenever an `st` (hyphen-free) or `kv` (hyphenated) name exceeds 24 characters, apply these steps in strict order until its length is 24 characters or fewer: (a) truncate `<descriptor>` and `<subDescriptor>` to their first 3 characters; (b) if still over 24 characters, omit `<subDescriptor>`; (c) if still over 24 characters, truncate `<org>` to its first 4 characters; (d) NEVER shorten `<type>`, `<region>` (`eus2`/`cus`), or `<nn>`; (e) if compaction causes two distinct resources in the same scope to collide on the same name, increment `<nn>` (`01`, `02`, ...) deterministically and record the assignment in the IaC definition.
4. **Canonical CAF abbreviations and region codes.** The `<type>` element MUST use the exact lowercase CAF abbreviation published by Microsoft Learn (for example `log` for Log Analytics workspaces, `dnspr` for DNS Private Resolvers, `rsv` for Recovery Services vaults). The `<region>` element MUST be `eus2` for primary East US 2 deployments (`10.16.0.0/16` per `STD-0002`) or `cus` for DR Central US deployments (`10.17.0.0/16` per `STD-0002`). Any additional region code MUST be added to this standard and `STD-0002` before use.
5. **Subscription naming excludes vague umbrella words.** Every Azure subscription name MUST follow `<org>-sub-<purpose>` (or `<org>-sub-<purpose>-<env>` for isolated workload/lab subscriptions). Subscription names MUST NOT contain the words `platform` or `shared`; name each subscription after its explicit responsibility (for example `<org>-sub-identity`, `<org>-sub-management`, `<org>-sub-connectivity`, `<org>-sub-security`, or `<org>-sub-centralhub-lab`).
6. **Management group isolation for homelab workloads.** The homelab subscription MUST sit under the dedicated `homelab-standalone` management group directly beneath the Tenant Root Group, outside all CAF/ALZ landing zone management groups. Policy assignments, deny rules, and architecture experiments in CAF/ALZ management groups MUST NOT target `homelab-standalone`.
7. **Ephemeral Azure networking cost guardrail.** High-cost always-on Azure networking components—specifically Virtual WAN (`vwan`), Virtual WAN hubs and connections (`vhub`), and Azure DNS Private Resolvers (`dnspr`)—MUST be deployed strictly as ephemeral infrastructure-as-code (`apply`, verify, then `destroy` within the same working session). Persistent 24/7 deployment of these services MUST NOT occur without explicit owner approval and an updated budget cap; as a planning baseline, an ephemeral stack costs roughly `$0.83/hr` while active versus roughly `~$606/mo ($0.83/hr x 730h)` left running 24/7.
8. **VM descriptor alignment.** When provisioning an Azure virtual machine (`vm`), the `<descriptor>` element SHOULD match the 15-character-or-shorter OS hostname defined in `STD-0001` so the Azure resource name and guest hostname correlate one-to-one without drifting.
9. **Public repository hygiene.** Real organization prefixes, tenant UUIDs, subscription UUIDs, billing account IDs, and private hostnames MUST NOT be committed to this public repository (`D-0013` rule 2). Documentation and examples in this repository MUST use `<org>` or `example` placeholders and supply real values only through untracked variables, secrets, or apply-time inputs.

## Example that passes

Using placeholder `<org>` = `example`:

- **Subscriptions (no `platform` or `shared`):**
  - `example-sub-identity`
  - `example-sub-management`
  - `example-sub-connectivity`
  - `example-sub-security`
  - `example-sub-centralhub-lab` (placed inside `homelab-standalone` MG)
- **Standard 7-element resources (`eus2` primary, `cus` DR; no internal hyphens in elements):**
  - Resource group: `example-rg-backup-chub-lab-eus2-01`
  - Recovery Services vault: `example-rsv-backup-chub-lab-eus2-01`
  - Log Analytics workspace: `example-log-audit-management-prod-eus2-01`
  - Virtual network (`10.16.0.0/16`): `example-vnet-core-connectivity-prod-eus2-01`
  - DR virtual network (`10.17.0.0/16`): `example-vnet-core-connectivity-prod-cus-01`
  - Subnet: `example-snet-dns-connectivity-prod-eus2-01`
  - Network security group: `example-nsg-dns-connectivity-prod-eus2-01`
  - Public IP: `example-pip-egress-connectivity-prod-eus2-01`
  - User-assigned managed identity: `example-id-backup-chub-lab-eus2-01`
  - Ephemeral Virtual WAN (destroyed after test): `example-vwan-lab-connectivity-snd-eus2-01`
  - Ephemeral Virtual WAN hub (destroyed after test): `example-vhub-lab-connectivity-snd-eus2-01`
  - Ephemeral DNS Private Resolver (destroyed after test): `example-dnspr-lab-connectivity-snd-eus2-01`
  - Virtual machine aligned with `STD-0001`: `example-vm-pubapdemo01-management-prod-eus2-01`
- **Compacted resources (24-character limit, deterministic rule 3 order applied to `<org>` = `example`):**
  - Storage account (hyphen-free per rule 2; uncompacted `examplestbackupcentralhublabeus201` = 34 chars > 24): step (a) `examplestbaccenlabeus201` (24 chars)
  - Key vault (hyphenated per rule 3; uncompacted `example-kv-backup-centralhub-lab-eus2-01` = 40 chars > 24): step (a) `example-kv-bac-cen-lab-eus2-01` (30 chars) -> step (b) `example-kv-bac-lab-eus2-01` (26 chars) -> step (c) `exam-kv-bac-lab-eus2-01` (23 chars)

## Exit and revisit criteria

- **Revisit when:** Microsoft Learn deprecates or changes any CAF abbreviation listed above, a new Azure region beyond `eus2` and `cus` is approved in `STD-0002`, an always-on hybrid networking design receives an explicit budget allocation replacing the ephemeral rule, or an automated naming validator replaces manual PR review.
- **Exit path:** every name convention maps directly to plain Terraform/OpenTofu variables and Azure CAF standards with zero proprietary governance service dependency; retiring or replacing this standard requires only updating this document and the resource-naming inputs in IaC run folders.

## Not covered here

- OS hostnames, Kubernetes cluster labels, and service DNS names (covered by `STD-0001`).
- Azure private IPv4 and IPv6 CIDR allocations (covered by `STD-0002`).
- Terraform/OpenTofu run folder layout and Ansible conventions (covered by `STD-0004` and `D-0011`).
- Automated naming-generator/validator CLI implementation (lives in a portable Agent Skills repository per `STD-0008`).
- Real organization prefixes, tenant UUIDs, and subscription UUIDs (kept out of this public repository per `D-0013`).
