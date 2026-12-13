---
title: Set up sign-in for lab apps on c1
status: draft
kind: automated
trigger: on request; again after any change to role k8s_identity or the values file
runner: the owner, or an agent lane with cluster-admin on c1
outcome: realm lab in Keycloak matches the code; Grafana, Argo CD, Jellyfin and the Central Hub app each have their client and their client secret in their own namespace; every user signs in with the password in the values file
needs: the filled-in inventory, SSH to the c1 control plane, HTTPS on Gateway apps (playbooks/k8s-gateway.yml, k8s-certs.yml)
private-values: [k8s_identity_zone, k8s_identity_owner_username, k8s_identity_owner_email, k8s_identity_proxmox_hosts, PASSWORD_USER_NAME, GRAFANA_CLIENT_SECRET, ARGOCD_CLIENT_SECRET, JELLYFIN_CLIENT_SECRET, PROXMOX_CLIENT_SECRET, CENTRAL_HUB_APP_CLIENT_SECRET, TOTP_USER_NAME]
files: [hosts/ansible/playbooks/k8s-identity.yml, hosts/kubernetes/home/c1/apps/login-probe/, hosts/ansible/roles/k8s_identity/, hosts/ansible/bootstrap/show-totp-qr.sh, ~/.config/central-hub/identity.env]
last-tested: 2026-11-09, the owner on the Mac, step 4 at https://grafana.<zone>/ after an agent lane ran steps 1-3 on c1 (2026-11-08 at b20c975; again 2026-11-09 for the owner's renamed user and the sign-in theme); step 5 not yet done, step 6 ran on 2026-11-18 at 06:11 UTC from c1 with no password and 7 of 8 checks passed, only Jellyfin's SSO start failed (Provider does not exist); that was before #511 and #517, and at 2026-11-18 13:13 UTC the orchestrator read through c1-read the probe job login-probe-29916790: RESULT: PASS, 8 of 8 checks, Jellyfin's SSO start included (after #558 and #563); a typed sign-in to Jellyfin through to a session has not been run
superseded-by:
---

# Set up sign-in for lab apps on c1

Realm `lab` in Keycloak is code: its groups, users and the OIDC clients of every lab app are in `hosts/ansible/roles/k8s_identity/templates/realm.yaml.j2`, and every password and client secret is a line in `~/.config/central-hub/identity.env` on the machine that runs Ansible, outside the repository. This runbook applies them to c1. Run it from `hosts/ansible` in the lab clone.

```mermaid
flowchart LR
  env["~/.config/central-hub/identity.env<br/>(on the controller, outside the repo)"] --> s1["identity/realm-lab-secrets"]
  env --> g["monitoring/grafana-sso"]
  env --> a["argocd/argocd-sso"]
  env --> j["media/jellyfin-sso"]
  env --> h["central-hub-app/central-hub-app-sso"]
  code["realm.yaml.j2<br/>(groups, users, clients)"] --> imp["KeycloakRealmImport realm-lab"]
  s1 --> imp
  imp --> kc["Keycloak realm lab"]
  kc --> Grafana & ArgoCD["Argo CD"] & Jellyfin & Hub["Central Hub app"]
```

| Client | Type | Redirects to | App reads its secret from |
|---|---|---|---|
| `grafana` | confidential, PKCE S256 | `https://grafana.apps.c1.prod.<zone>/login/generic_oauth` | `monitoring/grafana-sso`, key `client-secret` |
| `argocd` | confidential | `https://argocd.apps.c1.prod.<zone>/auth/callback` | `argocd/argocd-sso`, key `clientSecret` |
| `central-hub-app` | confidential, PKCE S256 | `https://hub.apps.c1.prod.<zone>/auth/callback` and the short name's | `central-hub-app/central-hub-app-sso`, key `client-secret`; the issuer and origins in `central-hub-app/central-hub-app-oidc` ([runbook](sign-in-to-the-central-hub-app-with-keycloak.md)) |
| `mealie` | confidential | `https://mealie.apps.c1.prod.<zone>/login` and the short name's | `mealie/mealie-sso`, key `client-secret` ([runbook](use-mealie-recipe-manager.md)) |
| `vaultwarden` | confidential, PKCE S256, access tokens 15 minutes (`access.token.lifespan: "900"`), scope `offline_access` (in `k8s_identity_offline_clients`, given by `apply clients`) | `https://vault.apps.c1.prod.<zone>/identity/connect/oidc-signin` and the short name's | `vaultwarden/vaultwarden-sso`, key `client-secret` ([runbook](use-vaultwarden-password-manager.md)) |
| `argocd-cli` | public, PKCE S256 | `http://localhost:8085/auth/callback` | none (public) |
| `jellyfin` | confidential | `https://jellyfin.apps.c1.prod.<zone>/sso/OID/redirect/keycloak` and `/sso/OID/r/keycloak` | `media/jellyfin-sso`, key `client-secret` |
| `proxmox` (only with `k8s_identity_proxmox_hosts`) | confidential | `https://<web UI name>` for each name | the controller's `identity.env`, read by role `proxmox_sso` ([runbook](sign-in-to-proxmox-through-keycloak.md)) |

Issuer for every app: `https://sso.<zone>/realms/lab` (short names on, `k8s_identity_short_names: true`, the default; with them off, `https://sso.apps.c1.prod.<zone>/realms/lab`). Claims: `groups` (`lab-admins`, `lab-viewers`) and `roles` (`admin`, `viewer`).

## Before you start

1. Keycloak runs: `kubectl -n identity get keycloak sso` shows `Ready` True.
   why: this runbook changes the realm, not Keycloak itself; a first install is the same playbook with tags `operator,secrets,database` first (`hosts/ansible/README.md`, "Sign-in on c1").
2. The filled-in inventory sets `k8s_identity_owner_username`, and `k8s_identity_extra_users` if anyone else needs an account.
   why: the role stops without the owner's user name, and each listed user gets a password line in the values file.

## Steps

1. See what would change: `ansible-playbook -i inventories/home/ playbooks/k8s-identity.yml --tags secrets,keycloak --check --diff`
   why: the first run writes `~/.config/central-hub/identity.env` (mode 0600) with a random value for each missing key, even in check mode, because nothing after it can be checked without the values; it never changes a line that is there.
   ※ `hosts/AGENT-PICKS.md` pick 154.
   expect: `identity.env` exists, mode 0600, with `GRAFANA_CLIENT_SECRET`, `ARGOCD_CLIENT_SECRET`, `JELLYFIN_CLIENT_SECRET`, `PROXMOX_CLIENT_SECRET`, `CENTRAL_HUB_APP_CLIENT_SECRET`, one `TOTP_<USER NAME>` per member of `lab-admins` (base32), and one `PASSWORD_<USER NAME>` per user.
2. Apply: `ansible-playbook -i inventories/home/ playbooks/k8s-identity.yml --tags secrets,keycloak`
   why: the Secrets are made from the values file, then the realm import. When the import differs from the one on c1, the role deletes realm `lab` in Keycloak (`files/delete-realm.sh`, inside the Keycloak pod) and imports it again, because a KeycloakRealmImport never updates a realm that exists. Open sessions end; nothing else is lost, since every part of the realm is code.
   ※ `hosts/AGENT-PICKS.md` picks 153 and 157.
   expect: `kubectl -n identity get keycloakrealmimport realm-lab` shows condition `Done` True; Grafana's pod restarts if its secret changed (with the secrets store openbao, once per new version of the `grafana-sso` Secret, noted on its ExternalSecret as `central-hub/restarted-for-version`; before this, only the store-off path restarted it, and a Grafana started before the realm import kept a client secret Keycloak refused, seen on prod 2026-11-22 at the sign-in check's step 5).
3. Run it again: same command as step 2.
   why: proves the run is idempotent.
   expect: `changed=0`.
4. Sign in: open `https://grafana.<zone>/` (or `https://grafana.apps.c1.prod.<zone>/` without short names), choose "Hub sign-in", and sign in with your user name and the `PASSWORD_<USER NAME>` line from `identity.env`. A member of `lab-admins` is then asked for a code: first scan their seed into an authenticator app with `bootstrap/show-totp-qr.sh <user name>` on the controller, which shows it as a QR code on the controller's own screen for 120 seconds and then deletes the image; close the image window after scanning.
   why: proves the user, the password and Grafana's client end to end.
   expect: Grafana opens with the Admin role for a member of `lab-admins`.
5. Argo CD and Jellyfin: this role makes their clients and secrets; it doesn't configure the apps. Argo CD's side is role `k8s_gitops`, tag `sso` ([runbook](sign-in-to-argo-cd-with-keycloak.md)). Jellyfin's side is its Argo CD chart: [the SSO section of move-jellyfin-to-argo-cd.md](move-jellyfin-to-argo-cd.md#sign-in-through-keycloak) installs the plugin and writes the provider. Sign in to each the same way.
   expect: Argo CD shows your groups under "User info"; Jellyfin's login page shows a "Sign in with Keycloak" button (the setup Job writes it into Jellyfin's branding, [move-jellyfin-to-argo-cd.md](move-jellyfin-to-argo-cd.md), step 4 of "Prove it without typing a password"), and it signs you in.

6. Prove it without a password: CronJob `login-probe` in namespace `login-probe` (Argo CD app `login-probe`) runs every 10 minutes inside c1. Its checks ask Keycloak for its sign-in page for the argocd, jellyfin and grafana clients and each client's redirect, check that Argo CD lists the provider Hub sign-in and sends its login to Keycloak, and check that Jellyfin's SSO plugin starts a login at Keycloak. Read the newest Job's log with `c1-read logs -n login-probe job/<newest job>` (list them with `c1-read get jobs -n login-probe`).
   expect: the log ends with `RESULT: PASS`. A failed check prints `FAIL:` with the HTTP code and the redirect path (no host name), the last line is `RESULT: FAIL (n checks)` and the Job fails, which marks the app Degraded until the next run passes.

## Change the button name

The sign-in is called "Hub sign-in" (renamed from "Lab sign-in" on 2026-11-24). The name lives in four places, and each goes live on its own path:

| Where it shows | Set in | Goes live |
|---|---|---|
| Grafana's button | `hosts/kubernetes/home/c1/apps/kube-prometheus-stack/values-sso.yaml` (and `k8s_observability` `vars/main.yml` for an Ansible install) | on merge, Argo CD syncs |
| Home Assistant's button | `hosts/kubernetes/home/c1/apps/home-assistant/values.yaml` `sso.displayName` | on merge, Argo CD syncs |
| Argo CD's button | `k8s_gitops_sso_name` | `c1-ansible apply gitops <id>`; the login probe and the rebuild's `argocd_signin_listed` check look for the same name |
| Keycloak's own sign-in page | the realm's `displayName` in `k8s_identity` `templates/realm.yaml.j2` | a new realm only: the import never changes a live realm, so a live realm needs `kcadm.sh update realms/lab -s 'displayName=Hub sign-in'` with the admin sign-in |

## Change the realm's name

The realm's name is set in two places, and only there:

- `k8s_identity_realm` in the inventory, for Keycloak and the roles. `k8s_observability`'s Grafana endpoints, `k8s_gitops`' Argo CD issuer and the box's SSH CA issuer follow it.
- The root chart's `ssoRealm`, for the apps. `k8s_gitops` passes it only when it is not `lab`, from `k8s_gitops_source_sso_realm`, which defaults to `k8s_identity_realm`.

Every issuer, token, userinfo and JWKS URL and every Keycloak metrics label in the charts is built from that value (spec [0015](../specs/0015-one-keycloak-realm-name-brokered-sign-in-and-openbao-vault.md)). CI fails on a `realms/lab` written out under `hosts/` (`.github/hosts-check/check-sso-realm.py`). It also renders every sign-in app for realm `lab` and realm `home` (`.github/hosts-check/tests/test_sso_realm.sh`).

A new name is a new realm. `KeycloakRealmImport` never renames one, so the role imports realm `<new name>` beside the old one, and every client's issuer changes. Every session ends, and each app's own Secret that names the issuer (`central-hub-app-oidc`, `hill90-app-oidc`) is made again by step 2. So the rename is the owner's decision, with a maintenance window. Set both values in one change: the inventory first, then `c1-ansible apply gitops <id>` for the root parameter, then step 2. **Not run on c1**: c1 stays on realm `lab`.

## Sign in with Entra ID, authentik or GitHub

People may also sign in with an upstream account through Keycloak (brokered sign-in), while Keycloak stays the one issuer every app trusts (D-0025). It is off by default: with `k8s_identity_identity_providers: []` the realm has no `identityProviders` and its import is unchanged. **Not run on c1**: CI renders it (`.github/hosts-check/tests/test_realm_idps.sh`) and checks its ExternalSecret against a stand-in cluster (`test_identity_external_secrets.sh`, case 10).

1. The owner registers a client at the provider with the callback `https://sso.<zone>/realms/<realm>/broker/<alias>/endpoint`.
   - Entra ID: an app registration, a client secret and the tenant ID.
   - authentik: an OAuth2/OpenID provider and its application's slug.
   - GitHub: an OAuth app.
2. The owner writes each client secret to OpenBao: key `c1/identity-idps`, property `<alias>-client-secret` (a secret, rule 1).
   expect: `secrets-store-prod compare` lists the key.
3. In the inventory, `k8s_identity_secrets_store` (or `k8s_gitops_source_app_secrets_store`) is `openbao`, and `k8s_identity_identity_providers` has one item per provider:
   - Entra ID: `{alias: entra, kind: entra, client_id: <id>, tenant_id: <tenant>}`
   - authentik: `{alias: authentik, kind: authentik, client_id: <id>, url: https://<authentik>, slug: <slug>}`
   - GitHub: `{alias: github, kind: github, client_id: <id>}`

   Then run step 2 above.
   expect: ExternalSecret `identity/realm-<realm>-idp-secrets` is Ready, the realm import is `Done`, and the sign-in page shows one button per provider.
   why: the role refuses the list unless the store is `openbao`, before it makes any Secret. A random value from the values file would be a secret the provider never issued.

A brokered user lands in no group, so it sees nothing until an admin adds it to `lab-admins` or `lab-viewers`. `trustEmail` is off, so an upstream email never links to an account here by itself. A rotated provider secret reaches Keycloak at the next realm import (step 2).

## Change a password or add a user

- Password: edit its line in `identity.env`, then step 2. The realm is imported again with the new value.
- New user: add it to `k8s_identity_extra_users` in the inventory, then step 2. The role adds a random password line for it.
- New app on a live realm without ending sessions: add its client to `realm.yaml.j2` (below), then `ansible-playbook -i inventories/home/ playbooks/k8s-identity.yml --tags secrets,clients -e '{"k8s_identity_ensure_clients":["<client id>"]}'`. The run adds or updates only that client in Keycloak; the realm is not replaced. CI proves it in `.github/hosts-check/identity/test_realm.sh`.
- New user on a live realm without ending sessions: add it to `k8s_identity_extra_users` (an admin gets a TOTP seed line too), then `ansible-playbook -i inventories/home/ playbooks/k8s-identity.yml --tags secrets,users -e '{"k8s_identity_ensure_users":["<user name>"]}'`. The `secrets` tag first adds the user's `PASSWORD_` and `TOTP_` lines to `identity.env`. The run creates only that user in Keycloak (`files/ensure-user.sh`, with its groups, password and, for an admin, its TOTP credential), and a user that is already there is left as it is, so a changed password still needs the realm replace. From the box, once `c1-ansible list` there prints `users`: `c1-ansible check users`, then `c1-ansible apply users <clearance id>` adds the sign-in test user `signin-test` the same way (see [Set up the agent box](set-up-the-agent-box.md), the `users` name); the Mac command above stays for any other user. Creating a user is an access right, which waits on the owner's own go. CI proves the create path in `.github/hosts-check/identity/test_realm.sh` by deleting the admin and adding it back through the script, then checking it signs in with the password and a code; nothing has run on c1.
- Email of a user already in a live realm: set `k8s_identity_owner_email`, or the user's entry in `k8s_identity_user_emails` (user name to email, private), then `c1-ansible check users` and `c1-ansible apply users <clearance id>`. For each pair, `files/ensure-user-email.sh` (email on stdin, never in the arguments) sets the email and `emailVerified: true` in place and prints `updated`, `unchanged` or `absent` (`check users` skips it); the realm is not replaced and passwords, TOTP, groups and sessions stay. Apps that link accounts by email (Vaultwarden's SSO) need a real verified address, not `<user name>@lab.invalid`. CI checks the script in `.github/hosts-check/tests/test_ensure_user_email.sh`.
- New app: add a client to `realm.yaml.j2`, a `*_CLIENT_SECRET` key to `k8s_identity_client_secret_keys`, and a copy to the app's namespace in `tasks/secrets.yml`; CI's `identity` job checks the import.
- Rotate everything at a lab rebuild: delete `identity.env`, then step 2.
- Change the sign-in look: set `k8s_identity_theme_dir` in the inventory to a Keycloak theme folder on the controller (for example the owner's branding repository, cloned next to the lab clone), then step 2. Only its `login/` files below 500 KB are used; they go into ConfigMap `identity/keycloak-theme`, the Keycloak pod restarts with them, and the realm is imported again with `loginTheme` set to the folder's name. The path is private because the theme's name can name the zone. Empty goes back to Keycloak's own look.

## Metrics and alerts

With `k8s_identity_metrics: true` (the default), the Keycloak object sets the server options `metrics-enabled` and `event-metrics-user-enabled`, so Keycloak serves `/metrics` on its management port (9000), with `keycloak_user_events_total` counting logins and their errors per realm (Keycloak 26.8.1 guides "Gaining insights with metrics" and "Monitoring user activities with event metrics"). Changing the setting restarts the Keycloak pod once; it does not touch the realm. App `monitoring-extras` reads it through ServiceMonitor `keycloak` (Service `sso-service`, port `management`), raises `C1KeycloakDown`, `C1KeycloakNotScraped` and `C1KeycloakLoginFailures`, and shows the dashboard's **Keycloak (sign-in)** row ([check-c1-alerts-and-dashboard.md](check-c1-alerts-and-dashboard.md)). Order: first a run of this role with `k8s_identity_metrics: true` reaches c1 (on prod, the agent box's `c1-ansible apply identity`), then a pull request sets `keycloak.metrics: true` in `apps/monitoring-extras/values.yaml`. In the other order `C1KeycloakNotScraped` fires until the role's run. `C1KeycloakDown` and the pod-ready panel need no metrics and are on from the start.

expect: the role's run ends with Keycloak Ready, and Keycloak's start log (`kubectl -n identity logs sso-0`) shows no error for either option. After the values pull request, within an hour the panel check prints `Keycloak metrics read: 1` and a `Logins, 24h` line (`c1-read logs -n monitoring job/<newest panel-check job>`).

## If it fails

- The realm import never reaches `Done`: `kubectl -n identity logs job/realm-lab` shows Keycloak's import error. Fix the template; CI's `identity` job reproduces most import errors without a cluster (`.github/hosts-check/run.sh identity`).
- The delete step fails to sign in: the operator's first admin account (Secret `identity/sso-initial-admin`) was removed or changed in Keycloak. Set `k8s_identity_realm_replace: false` to stop the delete, and tell the owner.
- The operator step stops at "Upstream files, checked against their pinned sha256": upstream rebuilt or changed a file at the pinned tag. Don't just copy the new hash. Download the file at the tag, diff it against the pinned content (from the earlier download in `/root/central-hub/identity/operator/` on the control plane, which the next run overwrites, or the live objects on c1), and move the pin in `vars/main.yml` by pull request only when the diff is harmless, such as build annotations. Write what changed in the comment above the pins and in the pull request.
- To undo: check out the previous commit of the role and run step 2; the realm is imported again from that code.

## Afterwards

Fill in `last-tested` above with the date, who ran it and on what, and set `status: tested` once steps 1 to 4 pass on c1.

## Related

- D-0025, Keycloak behind OIDC for sign-in to lab apps on c1.
- `hosts/ansible/README.md`, "Sign-in on c1".
- `hosts/AGENT-PICKS.md`, picks 153 to 159.
- `.github/hosts-check/identity/`, the realm test.
