---
title: Run Vaultwarden on c1 and make its first account
status: draft
kind: automated
trigger: Vaultwarden is added or changed on c1 (chart `hosts/kubernetes/home/c1/apps/vaultwarden`), and as part of every c1 rebuild
runner: Argo CD does the deploy; the owner makes the first account (steps 2 and 3)
outcome: https://vault.<zone>/ serves Vaultwarden's web vault; nobody can sign up on their own, and the owner's account exists by invitation
needs: Argo CD app `vaultwarden` Synced, `vault.<zone>` in the short-name DNS lists (already there), External Secrets running
private-values: [k8s_gitops_source_zone, k8s_gitops_source_gateway_address, VAULTWARDEN_CLIENT_SECRET]
files: [hosts/kubernetes/home/c1/apps/vaultwarden/, hosts/kubernetes/home/c1/root/values.yaml, hosts/kubernetes/home/c1/apps/openbao-store/values.yaml, hosts/ansible/roles/k8s_identity/, .github/hosts-check/tests/test_vaultwarden_chart.sh]
last-tested: "2026-12-13, on c1 at 8ca5595 (#1196, #1199 to #1202): Argo CD Synced/Healthy, reset-db-once exit 0, /identity/connect/authorize HTTP 307 to Keycloak, and owner confirmed Bitwarden browser extension SSO sign-in. CI renders the chart (test_vaultwarden_chart.sh) and kubeconform checks the render"
superseded-by:
---

# Run Vaultwarden on c1 and make its first account

Vaultwarden is a server for the Bitwarden clients (browser extension, desktop, phone, CLI), under AGPL-3.0 ([register row](../standards/components.yaml)). It runs as one pod with its SQLite database on a 2 Gi volume (`/data`), pinned to 1.37.5 by the multi-arch digest (STD-0003: the newest release, from 2026-11-01). Every vault is encrypted in the client with the user's master password, so the server and its volume hold only ciphertext.

| What | Where it comes from |
|---|---|
| The pod, volume, Service and routes (`vault.<zone>`, `vault.apps.c1.prod.<zone>`) | Argo CD app `vaultwarden` (`root/values.yaml`, chart `apps/vaultwarden`) |
| The name `vault.<zone>` | Vaultwarden's alone: `openbao-store`'s `routeNames` is `[openbao]`, so the store's UI is at `openbao.<zone>` only. The name is already in Unbound's and the tailnet's short-name lists, so no DNS change is needed ([Set up short app names](set-up-short-app-names.md)) |
| Who may reach it | only the Gateway, on 8080 (a NetworkPolicy and a CiliumNetworkPolicy, `templates/policy.yaml`); the pod reaches only DNS and, with `sso.enabled`, Keycloak: the Gateway's one address (`<gatewayAddress>/32`) on TCP 443 and namespace `identity` on TCP 8080, because Cilium's Gateway API hairpin hands the connection to Keycloak's pod port (cilium/cilium#47617). It downloads no website icons |
| The client `vaultwarden` (confidential, code flow with PKCE S256, redirect `/identity/connect/oidc-signin` on both names, `access.token.lifespan: "900"`, client scope `offline_access`) | `realm.yaml.j2`, so it is in every realm import; on a live realm `c1-ansible apply clients`, which also gives it `offline_access` because it is in `k8s_identity_offline_clients` ([Set up lab sign-in](set-up-lab-sign-in.md)) |
| Its secret, key `VAULTWARDEN_CLIENT_SECRET` | the values file (`identity.env`), or `c1/identity` in OpenBao; copied to `vaultwarden/vaultwarden-sso`, key `client-secret`; the Deployment restarts when it changes |
| The admin page's token | Secret `vaultwarden/vaultwarden-admin`, key `token`, made once in the cluster (External Secrets generator `Password`, `CreatedOnce`); it is in neither git nor OpenBao |
| The data's backup | c1's nightly backup, which copies every local-path volume ([Back up c1 off the box](back-up-c1-off-box.md)) |

Local signups are off (`SIGNUPS_ALLOWED=false`); without SSO, a new account needs an invitation sent from the admin page (`/admin`) or by an organization owner (no mail server is set, so the invited address creates its account on the web vault's own "Create account" page). With Keycloak SSO on (`SSO_SIGNUPS_ALLOWED=true`), any user in the private Keycloak realm is provisioned automatically on first SSO sign-in while public non-SSO signups stay refused.

## Steps

1. Merge the pull request. Argo CD syncs app `vaultwarden` by itself.
   expect: `c1-read get pods -n vaultwarden` shows `1/1 Running`; `c1-read get externalsecret -n vaultwarden vaultwarden-admin` shows `SecretSynced`; `curl -s https://vault.<zone>/alive` prints a timestamp.
   why: the ExternalSecret is wave -1, so the token Secret exists before the pod (wave 0) needs it; the routes are wave 2.

2. The owner reads the admin token with the owner's own kubeconfig, never through an agent: `kubectl -n vaultwarden get secret vaultwarden-admin -o jsonpath='{.data.token}' | base64 -d`.
   expect: 48 letters and digits.
   why: the token opens the admin page, which can invite users and change settings. `c1-read` never reads Secrets.

3. The owner opens `https://vault.<zone>/admin`, signs in with the token, and invites the owner's own e-mail address under "Users". Then the owner opens `https://vault.<zone>/`, picks "Create account" with that address and sets the master password.
   expect: the account signs in on the web vault and in a Bitwarden client whose server URL is `https://vault.<zone>`; "Create account" with any other address is refused.
   why: a master password is the owner's own; nobody else ever sees it.

4. Optional, after the invitations: by pull request, `admin.enabled: false` in `apps/vaultwarden/values.yaml`. The admin page then answers that it is off; the Secret stays (Argo CD does not prune this app).

## Sign-in through Keycloak

Vaultwarden's own SSO (values `sso`) signs a user in through Keycloak's client `vaultwarden` in realm lab, issuer `https://sso.<zone>/realms/lab`. It only proves who the user is: the vault still opens with the user's master password, which Keycloak never sees, so an SSO user still sets and keeps one.

- `SSO_ONLY=false` (`sso.only: false`): the e-mail and master password sign-in stays next to "Use single sign-on". It is the break-glass way in when Keycloak is down; keep it off unless that way in is no longer wanted.
- `SSO_SIGNUPS_ALLOWED=true` and `SSO_SIGNUPS_MATCH_EMAIL=true`: a Keycloak user in the private realm is auto-provisioned on first SSO sign-in (or linked to an existing account whose e-mail matches). Vaultwarden requires a verified e-mail for that, so the user needs a real address with `emailVerified: true`, not the realm's `<username>@lab.invalid` stand-in: set it with `k8s_identity_owner_email` or `k8s_identity_user_emails` and `c1-ansible apply users <clearance id>`, which changes it in place ([Set up lab sign-in](set-up-lab-sign-in.md), "Change a password or add a user").
- Scopes `email profile offline_access`, and the client's access tokens live 15 minutes (`access.token.lifespan: "900"`). Bitwarden clients take a token of 5 minutes or less (Keycloak's default is 300 s) as already expired and fire refresh calls in a loop; Vaultwarden logs `Raise access_token lifetime to more than 5min`.

Since #1200 the chart's default is `sso.enabled: true` (`apps/vaultwarden/values.yaml`), and c1 runs it so. The pod can't start until Secret `vaultwarden-sso` exists, so a live c1 that lacks the client secret needs step 1 below first; step 2 is how it was turned on (and how to turn it on again after the way back), and step 3 proves it.

1. On a live c1, from the agent box once the box has installed this change (`c1-ansible.sh` lists `vaultwarden` in its clients): `c1-ansible apply identity-values <clearance id>` (adds a random `VAULTWARDEN_CLIENT_SECRET` to the box's own `identity.env`, only the key's name printed), then `secrets-store-prod put-apps` (writes it to SOPS and OpenBao at `c1/identity`), then `c1-ansible check clients` and `c1-ansible apply clients <clearance id>` (tags `secrets,clients`, no realm replace).
   expect: `client vaultwarden: ok`, `failed=0`; `c1-read get externalsecret -n vaultwarden vaultwarden-sso` shows `SecretSynced`.
   why: the realm's Secret reads every key from the store, so the store must hold the key before `apply clients`; a realm replace would end every open sign-in. A rebuilt c1 needs none of this: its `identity` stage imports the realm with the client.
2. By pull request, `sso.enabled: true` in `apps/vaultwarden/values.yaml` (done in #1200). Argo CD syncs; the pod restarts with the `SSO_*` settings and the policy gains its two egress rules, the Gateway's address on 443 and namespace `identity` on 8080 (the root passes the Gateway's address as `sso.gatewayAddress`; with none, only this app fails to render).
   expect: `c1-read get pods -n vaultwarden` shows `1/1 Running`; `c1-read logs -n vaultwarden deploy/vaultwarden` shows no SSO discovery error; the web vault's sign-in page shows "Use single sign-on".
3. The owner signs in once with "Use single sign-on" and the owner's lab account, then unlocks with the master password.
   expect: the same vault as with the master password sign-in.

The way back: `sso.enabled: false` by pull request. The accounts and vaults stay; users sign in with e-mail and master password.

### The Bitwarden browser extension

In the extension, set the server URL to `https://vault.<zone>` (self-hosted), pick "Use single sign-on" and type any non-empty SSO identifier, such as `lab`. The field can't be left empty, and a single-tenant Vaultwarden ignores its value; the extension then opens Keycloak, and the master password unlocks the vault after it. The Keycloak user needs the real, verified e-mail above.

## Starting the database again (`storage.resetDbEpoch`)

`storage.resetDbEpoch` in `apps/vaultwarden/values.yaml` (letters, digits and dashes; it is `"2026-12-13"` since #1202, which cleared accounts made before the SSO fixes) adds an init container, `reset-db-once`, that runs before Vaultwarden once per epoch. If `/data/.reset-<epoch>` is missing it moves `/data/db.sqlite3`, `db.sqlite3-shm` and `db.sqlite3-wal` into `/data/db-archive-<epoch>/`, then creates `/data/.reset-<epoch>`, so a later restart with the same epoch does nothing. It never overwrites: an archive path that is a symlink, or an existing archive file/symlink matching a source file still present in `/data`, stops the pod with an error. It reads no Secret, deletes no file and leaves the volume's claim, the attachments and the RSA key as they are. The Deployment's `strategy: Recreate` stops the old pod before the new one starts, so nothing writes the database while it moves.

To start again by GitOps: export every vault first, then set a new epoch by pull request; Argo CD's sync restarts the pod and Vaultwarden makes an empty database, so every account and vault goes out of service. Treat it as a delete in prod: the owner's typed go (CLAUDE.md rule 1). Afterwards `c1-read logs -n vaultwarden deploy/vaultwarden -c reset-db-once` prints nothing (the script is silent when it works), the web vault knows no account, and SSO sign-in provisions each user again.

To go back to an archived database, it is moved back by hand while the pod is stopped; no step here does it. Removing an archive is a delete.

## Leaving it

Any Bitwarden client exports the vault (Tools, Export vault) as Bitwarden JSON, encrypted or not, which Bitwarden's own server and most password managers import. That is the exit path the register names.

The way back: delete Application `vaultwarden` and its namespace. That deletes the volume's claim, which is a delete in prod: the owner's typed go (CLAUDE.md rule 1). Export first.

## If it fails

- **The pod restarts, with "Permission denied" on `/data`:** the volume was made before `fsGroup` 1000 applied. `c1-read describe pod -n vaultwarden`.
- **The page loads but the client says the server is wrong:** the client's server URL must be `https://vault.<zone>` exactly, the chart's `DOMAIN`.
- **SSO says the server can't reach the provider:** the pod reaches Keycloak only through the Gateway's address on 443 and, through Cilium's hairpin, namespace `identity` on 8080. `c1-read get networkpolicy -n vaultwarden vaultwarden -o yaml` must show both egress rules, the address as a `/32`; `c1-read logs -n vaultwarden deploy/vaultwarden` names the discovery error.
- **SSO sign-in makes a second account instead of linking, or is refused for the e-mail:** the Keycloak user's e-mail is not the invited account's, is not verified, or is still `<username>@lab.invalid`. Set the real one with `k8s_identity_user_emails` and `c1-ansible apply users <clearance id>`.
- **A Bitwarden client signs in, then loops on token refresh, and the log says `Raise access_token lifetime to more than 5min`:** the live client `vaultwarden` still has Keycloak's 300 s tokens. `c1-ansible apply clients <clearance id>` sets `access.token.lifespan` to 900.
- **The browser extension won't start SSO:** the SSO identifier field is empty; type any value, such as `lab`.
- **The pod is stuck in `Init` after a new `storage.resetDbEpoch`:** `c1-read logs -n vaultwarden deploy/vaultwarden -c reset-db-once` says which archive path it refused to overwrite. Pick an unused epoch rather than removing the archive.
- **`vault.<zone>` shows OpenBao:** an older `openbao-store` route still claims the name. `c1-read get httproute -A` should list `vault.<zone>` under `vaultwarden` only; `openbao-store` does not prune, so an old object stays until deleted.

## Related

- [Run loop-engine on c1](run-loop-engine-on-c1.md), "The vault in OpenBao": a different vault, the workbench's keys in OpenBao, not this app
- Vaultwarden's settings: <https://github.com/dani-garcia/vaultwarden/blob/1.37.5/.env.template> ("SSO settings")
- [Set up lab sign-in](set-up-lab-sign-in.md): every client in realm lab
