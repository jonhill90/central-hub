---
title: Set up the Google Cloud GCAF foundation with OpenTofu
status: draft
kind: manual
trigger: on request; once when onboarding a Google Cloud organisation, then again when changing organisation policies, budgets or Workload Identity Federation
runner: the owner (steps 1-5); an agent or the owner plans and checks the foundation (steps 6-7)
outcome: a Cloud Identity Free organisation guarded by two FIDO2 emergency accounts, four baseline organisation policies, two isolated projects under a 35 USD monthly budget alert topic, and keyless Workload Identity Federation for agent-gcp
needs: control of a DNS sub-zone for Cloud Identity Free verification; Google Cloud CLI (gcloud) and OpenTofu (tofu) on the owner's Mac; two FIDO2 security keys or passkeys; an active Google Cloud billing account
private-values: [gcp-org-id, gcp-billing-account-id, gcp-bootstrap-project-id, gcp-project-id-prefix, gcp-oidc-issuer-uri, gcp-oidc-allowed-subject, gcp-break-glass-1-upn, gcp-break-glass-2-upn]
files: [hosts/terraform/gcp/foundation/versions.tf, hosts/terraform/gcp/foundation/providers.tf, hosts/terraform/gcp/foundation/variables.tf, hosts/terraform/gcp/foundation/main.tf, hosts/terraform/gcp/foundation/outputs.tf, hosts/terraform/gcp/foundation/backend.tf, hosts/terraform/gcp/foundation/gcp.tfvars.example]
last-tested:
superseded-by:
---

# Set up the Google Cloud GCAF foundation with OpenTofu

This runbook stands up the Google Cloud Architecture Framework (GCAF) foundation from [hosts/terraform/gcp/foundation/](../../hosts/terraform/gcp/foundation/README.md) with OpenTofu ([D-0048](../decisions/0048-build-the-lab-with-opentofu-and-ansible-core.md), [STD-0004](../standards/0004-hosts-code.md)) and keeps workloads portable under [STD-0006](../standards/0006-free-and-open-source-components.md). Service account JSON keys are disabled at the organisation root, spend is capped behind a `$35/mo` budget alert topic, and agents authenticate through keyless Workload Identity Federation.

```mermaid
flowchart TB
  org["Cloud Identity Free Organisation<br/>+ 2 FIDO2 emergency super-admins"] --> pol["4 baseline Org Policies<br/>no SA keys, US locations, uniform buckets, deny VM external IPs"]
  org --> f1["fldr-infra"] --> p1["&lt;prefix&gt;-infra<br/>Pub/Sub topic + WIF pool + agent-gcp"]
  org --> f2["fldr-ai-foundry"] --> p2["&lt;prefix&gt;-ai-foundry<br/>isolated AI quotas + artifact staging"]
  bill["35 USD/mo Billing Budget<br/>50% / 80% / 95% / 100%"] --> topic["budget-alerts (Pub/Sub)"]
```

The folder names `fldr-infra` and `fldr-ai-foundry`, the `$35/mo` default cap, the service account ID `agent-gcp` and the local state file name `gcp-foundation.tfstate` are agent picks listed in [hosts/AGENT-PICKS.md](../../hosts/AGENT-PICKS.md).

## Before you start

- `gcloud version` and `tofu version` (`>= 1.8.0`) work on the owner's Mac.
- You have a dedicated subdomain (for example `gcp.<zone>`) ready for Cloud Identity Free verification, so the primary mail domain stays untouched.
- You have two separate FIDO2 hardware keys or passkeys for emergency super-admin accounts.

Stop if you do not have an active Google Cloud billing account ID (`XXXXXX-XXXXXX-XXXXXX`) or a verified Cloud Identity Free organisation node: the folder, organisation policy and budget resources require both.

## Steps

1. Register **Cloud Identity Free** (`$0/mo`) on the dedicated subdomain, verify domain ownership with a DNS `TXT` record, and confirm the Google Cloud organisation node exists:

   ```sh
   gcloud auth login
   gcloud organizations list
   ```

   why: without an organisation node, projects float ungrouped and organisation policies (`iam.disableServiceAccountKeyCreation`, `compute.vmExternalIpAccess`) have no root to attach to ([Creating and managing organizations](https://cloud.google.com/resource-manager/docs/creating-managing-organization)).
   expect: one row with `DISPLAY_NAME` and the numeric `ID` (`<org-id>`).

2. Create two cloud-only emergency super-admin accounts in the Google Admin console, enroll a distinct FIDO2 key on each, and store the keys apart from your daily device.
   why: if daily sign-in or federated SSO fails, these break-glass accounts recover the organisation without depending on any lab service.
   expect: direct sign-in succeeds for both accounts with their FIDO2 keys.

3. Grant your administrative user the organisation and billing roles needed for the foundation apply, using `<org-id>` and `<billing-account-id>`:

   ```sh
   for role in \
     roles/resourcemanager.organizationAdmin \
     roles/resourcemanager.folderAdmin \
     roles/resourcemanager.projectCreator \
     roles/orgpolicy.policyAdmin; do
     gcloud organizations add-iam-policy-binding "<org-id>" \
       --member="user:<admin-email>" --role="$role"
   done
   gcloud billing accounts add-iam-policy-binding "<billing-account-id>" \
     --member="user:<admin-email>" --role="roles/billing.admin"
   ```

   why: OpenTofu creates folders, projects, organisation policies and a billing budget under your short-lived application-default session; explicit bindings on the organisation and billing account replace super-admin console clicks with auditable IAM roles.
   expect: each command prints the updated IAM policy binding.

4. Create one small bootstrap project (or pick the starter project created with the account), attach billing to it, and enable the four control-plane APIs that `user_project_override` bills quota against:

   ```sh
   gcloud projects create "<bootstrap-project-id>" --organization="<org-id>"
   gcloud billing projects link "<bootstrap-project-id>" --billing-account="<billing-account-id>"
   gcloud services enable \
     cloudresourcemanager.googleapis.com \
     cloudbilling.googleapis.com \
     billingbudgets.googleapis.com \
     orgpolicy.googleapis.com \
     iam.googleapis.com \
     --project="<bootstrap-project-id>"
   ```

   why: Google Cloud's Org Policy, Resource Manager and Billing Budgets APIs require a quota project (`billing_project` in `providers.tf`) that already has those APIs enabled before OpenTofu creates the workload projects.
   expect: `gcloud services list --enabled --project="<bootstrap-project-id>"` lists all five services.

5. Create an isolated `gcloud` CLI profile and refresh short-lived application-default credentials on the Mac:

   ```sh
   gcloud config configurations create agent-gcp
   gcloud config set project "<bootstrap-project-id>"
   gcloud auth application-default login
   ```

   why: a named CLI profile keeps Google Cloud settings isolated, and application-default credentials let OpenTofu run with zero service account JSON keys on disk.
   expect: `gcloud config configurations list` shows `agent-gcp` active.

6. Fill the git-ignored `gcp.tfvars` from `gcp.tfvars.example`, lock down file permissions to `0600`, initialize the external local state file, and run `tofu plan`:

   ```sh
   cd hosts/terraform/gcp/foundation
   install -d -m 0700 "$HOME/.local/state/central-hub"
   cp gcp.tfvars.example gcp.tfvars
   chmod 0600 gcp.tfvars
   # Edit gcp.tfvars with the real org_id, billing_account_id, bootstrap_project_id,
   # project_id_prefix, oidc_issuer_uri and oidc_allowed_subject.
   export TF_VAR_state_key="$(cat ~/.config/central-hub/tofu-state-key-v1.txt)"
   tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/foundation"
   tofu plan -var-file=gcp.tfvars
   ```

   State is AES-GCM encrypted client-side in GCS (`enforced = true` in `backend.tf`); see [encrypt-opentofu-state.md](encrypt-opentofu-state.md).

   why: real IDs stay out of git ([STD-0004](../standards/0004-hosts-code.md) rules 1, 4 and 5), and reviewing the plan before apply verifies all four organisation policies, both folders, both projects, the `$35/mo` budget and the Workload Identity Federation pool.
   ※ State lives outside the repository in `$HOME/.local/state/central-hub/gcp-foundation.tfstate`; set `chmod 0600` on the state file right after the first `tofu apply`.
   expect: a clean plan adding the two folders, two projects, six project APIs, four organisation policies, one Pub/Sub topic, one `$35/mo` billing budget and the Workload Identity Federation pool, OIDC provider and `agent-gcp` service account.

7. Apply the plan, tighten state file permissions, and verify the enforced organisation policy and budget topic:

   ```sh
   tofu apply -var-file=gcp.tfvars
   chmod 0600 "$HOME/.local/state/central-hub/gcp-foundation.tfstate"*
   gcloud org-policies describe iam.disableServiceAccountKeyCreation --organization="<org-id>"
   tofu output
   ```

   why: confirms live enforcement of keyless IAM at the organisation root and prints the Workload Identity Federation provider audience (`workload_identity_provider_name`) and `budget_topic_id` for downstream consumers.
   expect: `iam.disableServiceAccountKeyCreation` shows `enforce: true`, and `ls -l "$HOME/.local/state/central-hub/gcp-foundation.tfstate"` shows `-rw-------`.

## If it fails

- **`PERMISSION_DENIED` on `orgpolicy.googleapis.com` or `billingbudgets.googleapis.com`:** confirm step 3's roles are bound on `<org-id>` and `<billing-account-id>`, and confirm step 4 enabled `orgpolicy.googleapis.com` and `billingbudgets.googleapis.com` on `<bootstrap-project-id>`. If `gcloud auth application-default login` ran before step 4, run `gcloud auth application-default set-quota-project "<bootstrap-project-id>"`.
- **Project ID collision (`already exists`):** Google Cloud project IDs share one global namespace. Change `project_id_prefix` in `gcp.tfvars` and re-run `tofu plan -var-file=gcp.tfvars`.
- **Exit path ([STD-0006](../standards/0006-free-and-open-source-components.md) rule 3):** any compute host added later runs AlmaLinux 10 ([D-0049](../decisions/0049-run-almalinux-on-lab-vms-and-debian-where-it-comes-with-the-platform.md)) with the existing `vps_app_host` Ansible role ([D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md), [set-up-the-vps-app-host.md](set-up-the-vps-app-host.md)). Leaving Google Cloud takes `vps-backup backup`, copying the archive over the tailnet to another VPS or Proxmox, running `vps-backup restore`, and running `tofu destroy -var-file=gcp.tfvars`.

## Afterwards

- **Important:** `google_billing_budget` only publishes notifications to `output.budget_topic_id` (`budget-alerts`) and does **not** cap or stop spend by itself. Layer the sibling run folders on top of `gcp/foundation` outputs:
  - [`hosts/terraform/gcp/billing-guard/`](../../hosts/terraform/gcp/billing-guard/README.md): Cloud Functions v2 `billing-kill-switch` subscriber (`dry_run = true` by default; billing detachment untested) and the BigQuery `billing_export` dataset (requires the one-time Console Billing Export link).
  - [`hosts/terraform/gcp/gke-autopilot/`](../../hosts/terraform/gcp/gke-autopilot/README.md): private-node GKE Autopilot portability target (`hermes-autopilot` deployed via keyless GitHub WIF at zero steady-state replicas) and GCS backup bucket.
  - [`hosts/terraform/gcp/agent-platform/`](../../hosts/terraform/gcp/agent-platform/README.md): non-inference Google-native foundation (`$0` idle cost; Cloud Logging sinks into BigQuery `agent_audit_logs`, D-0076).
  - [`hosts/terraform/gcp/workload-placement/`](../../hosts/terraform/gcp/workload-placement/README.md): strict-FOSS workload placement and GCAF assimilation adapter.
- Grant `output.agent_service_account_email` (`agent-gcp`) only project-level or bucket-level roles needed for a specific workload, never organisation-wide admin roles.
- Sign your human super-admin session out of `gcloud` (`gcloud auth revoke`) once Workload Identity Federation credentials replace interactive bootstrap access.

## Related

- [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md): portable VPS Docker Compose and tailnet-only Caddy contract
- [D-0048](../decisions/0048-build-the-lab-with-opentofu-and-ansible-core.md): OpenTofu and Ansible Core for machine code
- [D-0049](../decisions/0049-run-almalinux-on-lab-vms-and-debian-where-it-comes-with-the-platform.md): AlmaLinux 10 on VMs
- [D-0076](../decisions/0076-stand-up-gke-autopilot-billing-guard-and-gcp-agent-platform-audit-foundation.md): GKE Autopilot, billing guard, and non-inference GCP `agent-platform` Cloud Audit Logs BigQuery sink
- [STD-0004](../standards/0004-hosts-code.md): code layout and no-private-values rules under `hosts/`
- [STD-0006](../standards/0006-free-and-open-source-components.md): FOSS component register and hosted exit paths
