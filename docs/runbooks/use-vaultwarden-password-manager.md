---
title: Run Vaultwarden on c1 and make its first account
status: draft
kind: automated
trigger: Vaultwarden is added or changed on c1 (chart `hosts/kubernetes/home/c1/apps/vaultwarden`), and as part of every c1 rebuild
runner: Argo CD does the deploy; the owner makes the first account (steps 2 and 3)
outcome: https://vault.<zone>/ serves Vaultwarden's web vault; nobody can sign up on their own, and the owner's account exists by invitation
needs: Argo CD app `vaultwarden` Synced, `vault.<zone>` in the short-name DNS lists (already there), External Secrets running
private-values: [k8s_gitops_source_zone]
files: [hosts/kubernetes/home/c1/apps/vaultwarden/, hosts/kubernetes/home/c1/root/values.yaml, hosts/kubernetes/home/c1/apps/openbao-store/values.yaml, .github/hosts-check/tests/test_vaultwarden_chart.sh]
last-tested: not run on c1 yet; CI renders it (test_vaultwarden_chart.sh) and kubeconform checks the render
superseded-by:
---

# Run Vaultwarden on c1 and make its first account

Vaultwarden is a server for the Bitwarden clients (browser extension, desktop, phone, CLI), under AGPL-3.0 ([register row](../standards/components.yaml)). It runs as one pod with its SQLite database on a 2 Gi volume (`/data`), pinned to 1.37.5 by the multi-arch digest (STD-0003: the newest release, from 2026-11-01). Every vault is encrypted in the client with the user's master password, so the server and its volume hold only ciphertext.

| What | Where it comes from |
|---|---|
| The pod, volume, Service and routes (`vault.<zone>`, `vault.apps.c1.prod.<zone>`) | Argo CD app `vaultwarden` (`root/values.yaml`, chart `apps/vaultwarden`) |
| The name `vault.<zone>` | Vaultwarden's alone: `openbao-store`'s `routeNames` is `[openbao]`, so the store's UI is at `openbao.<zone>` only. The name is already in Unbound's and the tailnet's short-name lists, so no DNS change is needed ([Set up short app names](set-up-short-app-names.md)) |
| Who may reach it | only the Gateway, on 8080 (a NetworkPolicy and a CiliumNetworkPolicy, `templates/policy.yaml`); the pod reaches only DNS, so it downloads no website icons |
| The admin page's token | Secret `vaultwarden/vaultwarden-admin`, key `token`, made once in the cluster (External Secrets generator `Password`, `CreatedOnce`); it is in neither git nor OpenBao |
| The data's backup | c1's nightly backup, which copies every local-path volume ([Back up c1 off the box](back-up-c1-off-box.md)) |

Signups are off (`SIGNUPS_ALLOWED=false`); a new account needs an invitation, sent from the admin page (`/admin`) or by an organization owner. No mail server is set, so an invitation sends no e-mail: the invited address can then make its account on the web vault's own "Create account" page.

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

## Leaving it

Any Bitwarden client exports the vault (Tools, Export vault) as Bitwarden JSON, encrypted or not, which Bitwarden's own server and most password managers import. That is the exit path the register names.

The way back: delete Application `vaultwarden` and its namespace. That deletes the volume's claim, which is a delete in prod: the owner's typed go (CLAUDE.md rule 1). Export first.

## If it fails

- **The pod restarts, with "Permission denied" on `/data`:** the volume was made before `fsGroup` 1000 applied. `c1-read describe pod -n vaultwarden`.
- **The page loads but the client says the server is wrong:** the client's server URL must be `https://vault.<zone>` exactly, the chart's `DOMAIN`.
- **`vault.<zone>` shows OpenBao:** an older `openbao-store` route still claims the name. `c1-read get httproute -A` should list `vault.<zone>` under `vaultwarden` only; `openbao-store` does not prune, so an old object stays until deleted.

## Related

- [Run loop-engine on c1](run-loop-engine-on-c1.md), "The vault in OpenBao": a different vault, the workbench's keys in OpenBao, not this app
- Vaultwarden's settings: <https://github.com/dani-garcia/vaultwarden/blob/1.37.5/.env.template>
