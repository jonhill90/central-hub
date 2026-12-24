---
title: Give agents their own access to the owner's Azure tenant
status: draft
kind: manual
trigger: on request; once per tenant, then again when the agent's secret expires
runner: the owner (steps 1-6); an agent checks the result (step 7)
outcome: two emergency access accounts protect the tenant, and agents sign in to Azure as their own service principal, never as a person
needs: the owner's Global Administrator account and its MFA; Azure CLI on the owner's Mac; two FIDO2 security keys or passkeys
private-values: [azure-tenant-id, azure-agent-client-id, azure-agent-client-secret, azure-break-glass-1-upn, azure-break-glass-2-upn]
files: []
last-tested: 2026-11-09, an agent on the owner's Mac, step 7 only (steps 1-6 run by the owner); the service principal signed in, and its one role was Contributor on the subscription
superseded-by:
---

# Give agents their own access to the owner's Azure tenant

Agents should build in Azure and write the runbooks as they go, but they must not sign in as the owner. This runbook makes two things once, with the owner's own admin account: emergency access accounts for the owner, and one service principal for the agents. After that, agents work through `az` with their own identity.

```mermaid
flowchart LR
  owner["owner's Global Admin<br/>(used once here)"] --> bg["2 emergency access accounts<br/>cloud-only, passkey"]
  owner --> sp["app registration agent-azure<br/>+ service principal"]
  sp -- "Contributor on one scope" --> scope["subscription or resource group"]
  sp -- "3 values" --> cloud["cloud agent environment"]
  sp -- "3 values" --> mac["~/.config/central-hub/azure.env"]
```

Why a service principal and not a "burner" user account: Azure requires MFA for every user account that changes resources through the portal, CLI, SDKs or REST, with no exception for test tenants; workload identities (service principals, managed identities) are not in scope, and Microsoft says user identities aren't recommended for automation ([Mandatory MFA](https://learn.microsoft.com/entra/identity/authentication/concept-mandatory-multifactor-authentication)). An agent can't answer an MFA prompt, so its login has to be a workload identity.

The name `agent-azure`, the Contributor role and the env variable names are agent picks, not the owner's decisions.

## Before you start

- You can sign in to the Entra admin center as a Global Administrator, with MFA.
- `az version` works on the Mac. Sign in once as yourself: `az login`. ※ This is the only time your own login is used; step 6 makes sure no agent keeps it.
- Decide the scope the agents get: the whole subscription, or one resource group in it. Write it down as `<scope>`:
  - subscription: `/subscriptions/<subscription id>`
  - resource group: `/subscriptions/<subscription id>/resourceGroups/<name>` (create the group first with `az group create`).

Stop if you can't sign in as a Global Administrator: nothing below works without it.

## Steps

1. Create two emergency access accounts in the Entra admin center: cloud-only users on the `*.onmicrosoft.com` domain, each with the Global Administrator role assigned permanently.
   why: if your normal admin account or its MFA fails, these get you back in. Microsoft recommends at least two, cloud-only, never federated or synced, so they don't depend on Keycloak or anything else in the lab ([Manage emergency access accounts](https://learn.microsoft.com/entra/identity/role-based-access-control/security-emergency-access)).
   ※ If the custom domain is ever federated to Keycloak, these accounts are what still works when Keycloak is down.
   expect: two new users under Users, each with Global Administrator.

2. Give each emergency account a passkey (FIDO2) as its sign-in method, different from the method on your daily admin account. Keep the keys apart, not on your phone.
   why: these accounts must pass the mandatory MFA too; Microsoft recommends a passkey or certificate-based authentication for them, not the same method as your daily account ([Manage emergency access accounts](https://learn.microsoft.com/entra/identity/role-based-access-control/security-emergency-access)).
   expect: sign in once with each account and its key; it works without your phone.

3. Exclude both accounts from any Conditional Access policy that blocks or restricts sign-in, if the tenant has any.
   why: a policy that blocks them would lock you out in exactly the emergency they exist for (same page, "Conditional Access considerations").

4. Create the agents' service principal, with a role only on `<scope>`:

   ```sh
   az ad sp create-for-rbac --name agent-azure --role Contributor --scopes <scope>
   ```

   why: `create-for-rbac` makes the app registration, its service principal, a client secret and the role assignment in one step ([Azure CLI service principal](https://learn.microsoft.com/azure/developer/java/sdk/authentication/service-principal)). Contributor can create and change resources in the scope but can't grant roles, so an agent can't raise its own rights.
   expect: JSON with `appId`, `password` and `tenant`. The `password` is shown only now. Don't paste it into any chat.

5. Put the three values where agents run, under these names:

   | From the JSON | Variable |
   |---|---|
   | `tenant` | `AZURE_TENANT_ID` |
   | `appId` | `AZURE_CLIENT_ID` |
   | `password` | `AZURE_CLIENT_SECRET` |

   - Cloud agent sessions: the project's cloud environment settings, as environment variables. New sessions pick them up.
   - The Mac: `~/.config/central-hub/azure.env`, one `KEY=value` per line, then `chmod 600 ~/.config/central-hub/azure.env`.

   why: each place an agent runs reads its own copy. Any agent in those places can read the secret, so what limits the risk is the role's scope (step 4) and that the secret can be removed in one command (see "If it fails").
   expect: `ls -l ~/.config/central-hub/azure.env` shows `-rw-------`. A new file starts as `-rw-r--r--`, readable by every account on the Mac, so the `chmod` is not optional.

6. Sign your own account out of the CLI: `az logout`.
   why: from now on the Mac's `az` must only ever hold the agent's login, so nothing an agent runs acts as you.

7. (Agent) Sign in as the service principal and check what it can reach:

   ```sh
   set -a; . ~/.config/central-hub/azure.env; set +a
   az login --service-principal --username "$AZURE_CLIENT_ID" --password="$AZURE_CLIENT_SECRET" --tenant "$AZURE_TENANT_ID"
   az role assignment list --assignee "$AZURE_CLIENT_ID" --all -o table
   ```

   why: proves the agent's own login works without MFA and shows exactly one role assignment, Contributor on `<scope>` ([Sign in with a service principal](https://learn.microsoft.com/cli/azure/authenticate-azure-cli-service-principal)). The `--password=` form keeps a secret that starts with `-` from being read as a flag.
   expect: one row, `Contributor`, on `<scope>`.

## If it fails

- Lost or leaked secret: `az ad app credential reset --id <appId>` makes a new one and voids the old; then repeat step 5.
- Remove agent access completely: `az ad sp delete --id <appId>` (the role assignment goes with it). Nothing else in the tenant changes.
- Locked out of your admin account: sign in with an emergency account from step 1.

## Afterwards

- The secret from step 4 expires; note its end date (`az ad app credential list --id <appId>`) and reset it before then.
- On 2026-11-09 at 03:33 UTC the owner also gave `agent-azure` **Owner** on the subscription, so agents can assign the roles their code needs (for example the backup app's data role in `hosts/terraform/azure/backup`). The owner said (2026-11-09 03:32-03:33 UTC) that the agents need this role to flesh out their work, that the subscription has no payment card attached, and that nothing beyond this storage account should be charged. So agents make no other billable resource there without the owner's yes. To go back to Contributor plus the backup roles only, see [Narrow agent-azure's rights](#narrow-agent-azures-rights).
- Each new kind of job (for example an Entra app registration for Keycloak) needs its own Microsoft Graph permission, added by the owner with admin consent, one at a time. Record each one here:

  | Graph application permission | Given | For | What it allows |
  |---|---|---|---|
  | `Application.ReadWrite.OwnedBy` (`18a4783c-866b-4cc7-a460-3d5e5662c884`) | the owner, 2026-11-09 07:09 UTC, with admin consent | c1's backup app `c1-backup` ([Back up c1 off the box](back-up-c1-off-box.md#azure-blob-without-a-key), steps A1-A3) | make app registrations, and change only the ones `agent-azure` owns, such as uploading a node's first certificate |

  The owner ran, on the Mac:

  ```sh
  az ad app permission add --id <agent-azure appId> --api 00000003-0000-0000-c000-000000000000 \
    --api-permissions 18a4783c-866b-4cc7-a460-3d5e5662c884=Role
  az ad app permission admin-consent --id <agent-azure appId>
  ```

- This secret is a bootstrap step, not the end state. The owner wants no plaintext secret that a person or an agent can read once the infrastructure exists (owner, 2026-11-08 23:42 UTC). The way off it is workload identity federation: a federated identity credential on an app registration trusts an outside token issuer, so nothing in Azure holds a secret (research batch RB-0087, "Workload identity federation"):

  | Who signs in | Token issuer Entra trusts | Replaces |
  |---|---|---|
  | c1 workloads (restic backups first) | c1's service-account token issuer | the backup app's node certificates, which roll themselves (since 2026-11-09; revisit in TASK-0224) |
  | agents (immediate path) | GitHub Actions OIDC (`https://token.actions.githubusercontent.com`), locked to one protected environment | `AZURE_CLIENT_SECRET` (see [Retire AZURE_CLIENT_SECRET with GitHub Actions OIDC](#retire-azure_client_secret-with-github-actions-oidc)) |
  | agents (future private-lab path) | Keycloak, through a client in the realm | GitHub Actions OIDC once a public discovery/JWKS path exists |

  Entra ID fetches the issuer's discovery document and signing keys over the public internet. Because the lab's Keycloak realm is private-only (Split DNS, no public DNS record), Keycloak cannot serve JWKS to Entra today; GitHub Actions OIDC scoped to a single protected deployment environment is the immediate compensating control per [D-0013](../decisions/0013-keep-central-hub-public.md). Azure Arc is the fallback for c1 if federation can't be used.

## Narrow agent-azure's rights

Owner and subscription Contributor let agent-azure write across the whole subscription, and Owner lets it give any account any role, itself included, so it can read every backup and the vault. Narrowing replaces both subscription write roles with read-only subscription Reader, resource-group Contributor on the backup resource group only, a conditioned RBAC right that can give roles only to the three backup apps, and two deny rules for the whole subscription. It is code in `hosts/terraform/azure/backup` (agent pick 247), off until `narrow_agent_access = true`, and the script `narrow-agent-access.sh` beside it runs every step. Agents run it in the Mac lane, where this root's state lives (its `backend.tf`). It starts only on the owner's tap on a card that names the merge commit and the saved plan's sha256 (an access right, a step the owner keeps). For this RBAC narrowing path (`narrow-agent-access.sh`), the owner runs no CLI commands once approved, with one last resort: if the Mac's permission check refuses the script after the tap, as it refused installs after card taps on 2026-11-14 and 2026-11-15, the owner types one line naming the exact script command, the merge commit and the plan's sha256, in words the reviewer cleared with the card. Agents never route around a refusal; they report it. (The separate optional GitHub Actions OIDC bootstrap below requires a one-time Entra ID administrator sign-in by the owner.)

What changes:

| Before | After |
|---|---|
| Owner and Contributor on the subscription | Reader on the subscription (read-only, so `tofu plan` refreshes the subscription deny rules and `precheck` can list accounts and vaults), Contributor on `rg-c1-backup` only, and Role Based Access Control Administrator on `rg-c1-backup` with a condition: only Storage Blob Data Contributor, Storage Blob Data Reader and the OPNsense escrow role, only for the backup, reader and OPNsense apps, for both adding and removing ([constrained delegation](https://learn.microsoft.com/azure/role-based-access-control/delegate-role-assignments-examples)) |
| Contributor or Owner could turn the storage account's keys back on and read every blob with a key ([Learn](https://learn.microsoft.com/azure/storage/common/shared-key-authorization-prevent)) | Built-in policy "Storage accounts should prevent shared key access", effect Deny, on the subscription |
| Contributor could switch the vault to access lists and grant itself a secret ([Learn](https://learn.microsoft.com/azure/key-vault/general/assign-access-policy)) | Built-in policy "Azure Key Vault should use RBAC permission model", effect Deny, on the subscription |

What stays: agent-azure owns the three apps (Graph `Application.ReadWrite.OwnedBy`), so it can still add a credential to one of them and read both backup containers through it, but not a vault secret's value, because the escrow role can only set a secret and read its metadata.

Steps, each a subcommand of `hosts/terraform/azure/backup/narrow-agent-access.sh`, which logs what it runs and stops on the first result it did not expect:

0. In the Mac's `azure.tfvars`, set `narrow_agent_access = true` and `agent_object_id` (agent-azure's service principal object ID: `az ad sp show --id <appId> --query id -o tsv`), and remove any `keep_sas_signer` line. Then `precheck`: read only; stops if any storage account in the subscription allows shared key access or any key vault uses access lists, since the deny rules would block their updates, or if `agent_object_id` is not the signed-in account's own service principal. It reads each vault with `az keyvault show`, because `az keyvault list` without a resource group returns no vault properties.
1. `plan`, before the card: saves the plan (which must create only the 5 narrowing resources: `agent_rg_contributor[0]`, `agent_sub_reader[0]`, `agent_role_admin[0]`, `deny_shared_key[0]`, and `deny_vault_access_policies[0]`) and prints its sha256 for the card. After the tap: `apply <sha256>` applies that saved file only if its sha256 matches; tofu refuses a stale plan.
2. `deny-check`, Owner still held: validates, in the backup resource group, a new storage account with shared keys and a new vault on access lists; both must be refused by policy. Validate creates nothing. If either passes, the script stops before the backups. A new Deny assignment can take 30 minutes on average and an hour at worst to start refusing ([Learn](https://learn.microsoft.com/azure/key-vault/general/azure-policy#feature-limitations)), so within an hour of `apply` the script says when to run `deny-check` again; after that it stops as unproven.
3. Run both backups with their own jobs: a c1 backup and an OPNsense copy, and a restore read through the reader app. If either fails, stop here; Owner is still held.
4. `remove-owner <c1 run> <OPNsense run>`: removes agent-azure's subscription Contributor first (while Owner still holds subscription RBAC write) and then removes subscription Owner, confirming zero assignments remain for both: `az role assignment delete --assignee <appId> --role Contributor --scope /subscriptions/<id>` followed by `--role Owner`.
5. `verify`, at least 10 minutes after `remove-owner`, since a role change can take that long to apply ([Learn](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting#azure-role-assignments)); the script refuses to start sooner and says when. Then agent-azure giving itself a data role, giving the OPNsense app Key Vault Secrets User, deleting either deny rule, exempting the backup group from either, and creating a new resource group at subscription scope must each be refused with `AuthorizationFailed`. Next, one allowed grant that adds no reach (Storage Blob Data Reader for the backup app on its own container, where it already holds Contributor) must work and is removed at once, and `tofu plan` must show no changes. If anything it made cannot be removed, it stops and names it. A refusal with a code other than `AuthorizationFailed` also stops it: read the message before calling it a failure.
6. Run both backups again.

If any of steps 5 or 6 fails: stop and ask the owner to give Owner back, which agents cannot do: `az role assignment create --assignee <appId> --role Owner --scope /subscriptions/<id>`.

Once narrowed, agent-azure cannot remove its own Role Based Access Control Administrator assignment (that role is not in its condition), so turning `narrow_agent_access` back to false, and any change to the escrow role's definition or the deny rules, needs the owner's login.

## Retire AZURE_CLIENT_SECRET with GitHub Actions OIDC

Once narrowing is verified, you can attach an opt-in GitHub Actions federated identity credential (`azuread_application_federated_identity_credential.agent_github_oidc[0]` in `hosts/terraform/azure/backup/main.tf`) so future CI runs authenticate without `AZURE_CLIENT_SECRET`.

**Compensating control (`D-0013`):** The lab's Keycloak realm has no public DNS record, so Entra ID cannot fetch its OIDC discovery document or JWKS. Trusting GitHub Actions OIDC (`https://token.actions.githubusercontent.com`, audience `api://AzureADTokenExchange`) scoped to one repository and one protected GitHub Actions environment (using Entra ID's immutable format `subject = "repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<env>"` when `oidc_github_owner_id` and `oidc_github_repository_id` are set, or the legacy mutable `repo:<owner>/<repo>:environment:<env>` when both are omitted; used only from `workflow_dispatch` jobs and never `pull_request`) removes the long-lived client secret for CI without exposing the private lab.

**Owner-bootstrapped boundary & approval:** `agent-azure` holds `Application.ReadWrite.OwnedBy` only for the backup apps it owns, and must **never** be added as an owner of its own app registration (otherwise a compromised agent could mint new federated credentials or static secrets for itself). Creating the federated identity credential is therefore a one-time Entra ID administrator action by the owner, run only after a typed owner approval answering the copy-block that names the exact action and commit.

**Local-state & workflow prerequisite:** `hosts/terraform/azure/backup/backend.tf` currently uses local Mac state (`$HOME/.local/state/central-hub/azure-backup.tfstate`) and this repository does not yet ship a GitHub Actions workflow for this root. GitHub Actions OIDC (`ARM_USE_OIDC=true` with `azure/login`) serves future CI workflows once a remote state backend and `workflow_dispatch` workflow targeting the protected environment are added.

Steps:

1. (Owner) In the GitHub repository settings, create the protected environment matching `oidc_github_environment` (default `azure-backup-deploy`) with required reviewers and branch protection restricted to `main`.
2. (Owner) In the local git-ignored `azure.tfvars`, set:

   ```hcl
   enable_agent_oidc_federation = true
   agent_application_object_id  = "<agent-azure app registration object ID>"
   oidc_github_repository       = "example/repo"
   oidc_github_owner_id         = "12345678" # numeric GitHub owner/org ID (set together with repository ID)
   oidc_github_repository_id    = "87654321" # numeric GitHub repository ID (set together with owner ID)
   oidc_github_environment      = "azure-backup-deploy"
   ```

   **Never run an untargeted owner `tofu apply` on this root:** `hosts/terraform/azure/backup/main.tf` sets `owners = [data.azuread_client_config.current.object_id]` on all six backup Entra objects (`backup`, `reader`, and `opnsense` app registrations and service principals), so an untargeted apply signed in as the owner would replace `agent-azure` as their owner and break `Application.ReadWrite.OwnedBy`.

   Sign in once as the Entra ID administrator (`az login`), initialize the local Mac state backend per `backend.tf`, run a **targeted** plan on the federated credential only, verify the plan summary is **exact: `1 to add, 0 to change, 0 to destroy`**, then apply and immediately sign out:

   ```sh
   tofu init -backend-config="path=$HOME/.local/state/central-hub/azure-backup.tfstate"
   tofu plan -var-file=azure.tfvars \
     -target='azuread_application_federated_identity_credential.agent_github_oidc[0]' \
     -out=oidc.tfplan
   # Stop unless the plan says exactly: Plan: 1 to add, 0 to change, 0 to destroy.
   tofu apply oidc.tfplan
   rm -f oidc.tfplan
   az logout
   ```

   **Post-bootstrap state note:** Because `agent-azure` does not own its own app registration, check whether `agent-azure` can refresh `azuread_application_federated_identity_credential.agent_github_oidc[0]` during a routine `tofu plan`. If Microsoft Graph refuses read access on that resource, do not leave `enable_agent_oidc_federation = true` in `agent-azure`'s normal `azure.tfvars` — either manage the federated credential in a separate owner-admin root (or via `az ad app federated-credential create`) and remove it from this root's state (`tofu state rm 'azuread_application_federated_identity_credential.agent_github_oidc[0]'`) while keeping `enable_agent_oidc_federation = false` for routine `agent-azure` plans.
3. (Owner / CI, once remote state and a `workflow_dispatch` workflow exist) Verify keyless sign-in from a `workflow_dispatch` job targeting that protected environment using `azure/login` (OIDC) and `ARM_USE_OIDC=true` with `ARM_TENANT_ID`, `ARM_CLIENT_ID`, and `ARM_SUBSCRIPTION_ID` (with `ARM_CLIENT_SECRET` unset).
4. (Owner — only after **every** active caller has a verified keyless sign-in path) Retire the static client secret everywhere. Do **not** delete `AZURE_CLIENT_SECRET` while a Mac or cloud agent lane still relies on it; verify both CI (GitHub Actions OIDC) and any Mac operator path (interactive `az login` or client-certificate auth) work without a static secret first:
   - Remove `AZURE_CLIENT_SECRET` from cloud agent environment settings.
   - Remove the `AZURE_CLIENT_SECRET=` line from `~/.config/central-hub/azure.env` on the Mac (`narrow-agent-access.sh` leaves `ARM_CLIENT_SECRET` unset when absent, assuming the Mac CLI session is already signed in keylessly).
   - Delete the static password credential from `agent-azure`'s app registration in Entra ID:

     ```sh
     az ad app credential list --id <appId> --query '[].{keyId:keyId,endDateTime:endDateTime}' -o table
     az ad app credential delete --id <appId> --key-id <keyId>
     ```

   expect: `az ad app credential list --id <appId>` returns `[]`, and every remaining active caller authenticates through its verified keyless path.

## Related

- [Use break-glass access](use-break-glass-access.md): the emergency paths for central-hub, c1 and the Proxmox host.
- [D-0025](../decisions/0025-use-keycloak-behind-oidc-for-sign-in-to-lab-apps-on-c1.md): Keycloak for sign-in.
- The agent-account record, retired on 2026-11-30 (its line is in [the decisions corrections log](../decisions/CORRECTIONS.md)): the same idea for GitHub, agents with an identity of their own.
