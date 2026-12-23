---
id: SPEC-0015
kind: spec
title: Build c1's sign-in from one Keycloak realm name, add opt-in brokered sign-in, and let loop-engine's vault and the store's web sign-in run on OpenBao, all off on c1
status: proposed
created: 2026-12-06
updated: 2026-12-06
supersedes: []
superseded-by:
---

# Build c1's sign-in from one Keycloak realm name, add opt-in brokered sign-in, and let loop-engine's vault and the store's web sign-in run on OpenBao, all off on c1

## What and why

c1's sign-in, its secrets and its vault have three gaps that block later owner decisions. Each part below closes one gap with code and CI only. Every part keeps today's c1 render: realm `lab`, no brokered sign-in, loop-engine's vault in `k8s-secret`, and the store's route exactly as `openbao-prod gitops` sets it now. Nothing goes live on merge. Each later switch is its own pull request, or the owner's own step where it touches a secret. It serves the PRD's goals of one sign-in for every lab app and secrets kept in one store ([PRD](../PRD.md)).

1. **One realm name.** The realm's name `lab` was written out at 24 places under `hosts/`, in chart values, root parameters, Ansible defaults, messages and one script. Grafana's dashboard file also named it in its Keycloak metric labels. So renaming the realm (open pull request #180, and D-0037's later rename) meant editing every one of those places by hand. Now:
   - The root chart's `ssoRealm` (default `lab`) is the one name for the apps. `zoneParameters` replace `{ssoRealm}` with it, and a new `realmParameters` map passes it to each chart that names the realm, only when it is not `lab`.
   - Each local chart builds its URLs from its own `realm` value. `central-hub-app`, `hub-mcp` and `hill90-app` used to hold whole URLs; they now hold `keycloakURL` plus `realm`.
   - On the Ansible side, `k8s_identity_realm` drives the realm. `k8s_gitops` passes `ssoRealm` to the root only when it is not `lab`, and `k8s_observability`, `k8s_gitops`' Argo CD issuer and the box's SSH CA issuer all follow it.
   - A grep guard fails CI on any `realms/lab` under `hosts/` outside a two-line allowlist: Grafana's upstream `values-sso.yaml`, whose two in-cluster URLs `realmParameters` replace for any other realm.
2. **Brokered sign-in.** `k8s_identity_identity_providers` adds an opt-in `identityProviders` block to `realm.yaml.j2` for Microsoft Entra ID (OIDC v2.0), authentik (OIDC) and GitHub. It is empty by default, so the realm's import, its Secret and its hash stay as they are.
   - Each client secret is a `${IDP_<ALIAS>_CLIENT_SECRET}` placeholder. It is read from Secret `realm-<realm>-idp-secrets`, which an ExternalSecret fills from OpenBao (`c1/identity-idps`, property `<alias>-client-secret`). It never comes from git or from the values file.
   - The role refuses the list without `k8s_identity_secrets_store: openbao`, before it makes any Secret.
   - `trustEmail` is off and a brokered user lands in no group. Every OIDC provider uses PKCE S256 and checks signatures against its JWKS.
   - Keycloak stays the one issuer every app trusts (D-0025).
3. **loop-engine's vault in OpenBao.** The chart refused `secretVault.backend: openbao`, though the app has had an OpenBao KV v2 backend since app spec 0045 (D-0010 names this move). The chart now accepts `openbao`, and the change is fail closed:
   - The server gets the seven `LOOP_ENGINE_VAULT_*` variables the app reads.
   - The pod gets its own ServiceAccount token as its OpenBao login, and a read-only, non-optional mount of the store's CA from an existing ConfigMap.
   - The NetworkPolicy gets one egress rule to OpenBao's server pods on 8200.
   - No vault Secret, Role or API server egress renders for it.
   - `openbao-store` gets an opt-in `clients` list for the matching ingress. A test refuses loop-engine on `openbao` while that list leaves it out.
   - A bad address, mount, role, prefix, CA ConfigMap, namespace or port is refused at render.
4. **The store's web sign-in route.** `openbaoRoute` already exists as a root switch, and `openbao-prod gitops` sets it on prod. Reshaping it would change what prod renders, so it keeps its shape. This change hardens it instead:
   - The root refuses `openbaoRoute` without `openbaoInCluster`.
   - The chart refuses route names that are not single DNS labels, and a Gateway or CA ConfigMap that is not a Kubernetes name.
   - A test pins everything else end to end. Off renders nothing new. On renders exactly the HTTPS route, the 301 redirect, the backend TLS policy against the store's CA, and Cilium's ingress identity on 8200 only. Keycloak client `openbao`'s UI callback is on a name the route serves.

## Out of scope

- Renaming c1's realm. A new name is a new realm: `KeycloakRealmImport` never renames one, so it is a delete and import that ends every session. That is the owner's decision (pull request #180), with a maintenance window.
- Turning on any brokered provider. An app registration at Entra ID, authentik or GitHub, and its client secret in OpenBao, are the owner's (CLAUDE.md rule 1).
- Moving loop-engine's vault to OpenBao on c1. That needs a login role and policy in the store and the CA ConfigMap in `loop-engine`, a secrets step for the owner; the runbook has the steps. D-0010 stays `proposed`.
- A real Keycloak or OpenBao container test of the new parts. CI checks them by render and with stand-ins. The identity job's Keycloak import still runs without brokered providers.

## Acceptance criteria

### Automated

- [ ] `python3 .github/hosts-check/check-sso-realm.py .`: no `realms/lab` under `hosts/` beyond its two allowed lines.
- [ ] `.github/hosts-check/tests/test_sso_realm.sh`: the guard fails on a planted literal and on a stale allowlist. Every sign-in URL and Keycloak metrics label in the renders names only realm `lab` (no realm parameter is passed), then only realm `home` (no `realms/lab` left). `k8s_gitops`, `k8s_observability` and `realm.yaml.j2` follow `k8s_identity_realm`, and bad realm names are refused.
- [ ] `.github/hosts-check/tests/test_realm_idps.sh`: no providers by default, byte for byte. With Entra ID, authentik and GitHub, the exact endpoints, PKCE and a placeholder-only secret from `realm-lab-idp-secrets`, and nothing else changes. Missing fields are refused.
- [ ] `.github/hosts-check/tests/test_identity_external_secrets.sh` cases 10 and 10b: the ExternalSecret `realm-lab-idp-secrets` from `c1/identity-idps`. The store off, a missing field or a repeated alias stops the run before any Secret.
- [ ] `.github/hosts-check/tests/test_loop_engine_openbao_vault.sh`: c1's values render no OpenBao part. `openbao` adds exactly its variables, mount and egress, and no Secret, Role or API server egress. Refusals hold, and `openbao-store`'s `clients` and the cross-chart check pass.
- [ ] `.github/hosts-check/tests/test_openbao_route.sh`: off renders nothing new, on renders exactly the route set, the `openbao` client's callback is on a routed name, and refusals hold.
- [ ] `.github/hosts-check/run.sh manifests`: all of the above, the existing chart tests, parity, the project check and kubeconform pass.

### Manual (what the owner checks)

- [ ] After merge, Argo CD shows no change on c1's apps: no new parameter on any child Application, and the same objects.

## Points to (read when)

- [root/values.yaml, `ssoRealm`](../../hosts/kubernetes/home/c1/root/values.yaml): read when renaming the realm.
- [Set up sign-in for lab apps on c1](../runbooks/set-up-lab-sign-in.md), "Change the realm's name" and "Sign in with Entra ID, authentik or GitHub": read when doing either.
- [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md), "The vault in OpenBao": read when moving the vault.
- [Set up the secrets store](../runbooks/set-up-the-secrets-store.md): read for the store's route and its callers.
- [D-0010](../decisions/0010-keep-keys-saved-in-connect-in-a-write-only-vault-backed-by-a-kubernetes-secret-until-openbao-takes-it.md), [D-0025](../decisions/0025-use-keycloak-behind-oidc-for-sign-in-to-lab-apps-on-c1.md), [D-0037](../decisions/0037-sign-in-to-proxmox-and-opnsense-through-keycloak.md): read for why.

## Decision log

- 2026-12-06: `openbaoRoute` keeps its true/false shape instead of becoming `openbaoRoute.enabled`. Prod's Ansible passes `openbaoRoute=true` as a root parameter, so a new shape would change what prod renders.
- 2026-12-06: `realmParameters` pass nothing for realm `lab`, because `lab` is every chart's own default. The root's Applications on c1 stay byte for byte.
- 2026-12-06: Brokered providers' secrets live in their own Secret, filled from OpenBao only. The values file makes a random value for any missing key, which would be a secret the provider never issued.
- 2026-12-06: The dashboard file keeps `realm="lab"` as Grafana exports it. The template swaps it for `keycloak.realm`, so a re-export needs no edit.
