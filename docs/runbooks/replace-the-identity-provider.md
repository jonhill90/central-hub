---
title: Replace the identity provider behind the Central Hub app and hub-mcp
status: draft
kind: manual
trigger: on request, when the owner decides that people should sign in with another account source (for example Microsoft Entra ID through Keycloak), or that another free and open-source OIDC provider should replace Keycloak
runner: the owner for each client secret, each store write (rule 1, a secret) and the realm import from the controller; an agent lane for the pull requests and the reads
outcome: central-hub-app and hub-mcp sign people in through the chosen provider, with no change to either app's code; only `lab-admins` and `lab-viewers` get in; the way back to Keycloak's own accounts is one revert
needs: the agent box's prod store wrapper (`secrets-store-prod`), read-only c1 account (`c1-read`) and `signin-check` wrapper; for path B's realm import, the controller with the lab clone and `identity.env` (a realm replace, which ends every sign-in); c1's Argo CD reading central-hub main; for path B, an app registration in the owner's Entra ID tenant
private-values: [k8s_identity_zone, CENTRAL_HUB_APP_CLIENT_SECRET, c1/identity, c1/identity-idps]
files: [hosts/ansible/roles/k8s_identity/templates/realm.yaml.j2, hosts/ansible/roles/k8s_identity/defaults/main.yml, hosts/ansible/roles/k8s_identity/tasks/secrets.yml, hosts/kubernetes/home/c1/apps/central-hub-app/values.yaml, hosts/kubernetes/home/c1/apps/central-hub-app/templates/app.yaml, hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml, hosts/kubernetes/home/c1/apps/hub-mcp/templates/app.yaml, hosts/kubernetes/home/c1/root/values.yaml, hosts/ansible/roles/agent_box/files/signin-check.sh]
last-tested: not yet; written from the code at main 953298fd. Path B's realm block is rendered in CI (`.github/hosts-check/tests/test_realm_idps.sh`) and has never run on c1; path C has never run anywhere
superseded-by:
---

# Replace the identity provider behind the Central Hub app and hub-mcp

Both apps trust a standard protocol, not a product (D-0025 rule 1, REQ-0011). Neither app's code knows the provider's name. Each one takes the same few inputs from the deployment, and swapping the provider means changing only those inputs:

| Input | central-hub-app | hub-mcp |
|---|---|---|
| `issuer` | file `issuer` in Secret `central-hub-app-oidc`, made by role `k8s_identity` from the zone | `auth.issuer`, passed by the root Application as `https://sso.<zone>/realms/<realm>` |
| `client-secret` | file `client-secret` in Secret `central-hub-app-sso` (`CENTRAL_HUB_APP_CLIENT_SECRET`, from `c1/identity` in OpenBao) | none: it checks bearer tokens and holds no client secret |
| `public-urls` | file `public-urls` in Secret `central-hub-app-oidc`: the app's short and long origins, comma-separated | `auth.publicURL`, `https://mcp.<zone>` |
| `groups` claim | `HUB_OIDC_ALLOWED_GROUPS`: `lab-admins,lab-viewers` | `HUB_MCP_ALLOWED_GROUPS`: `lab-admins,lab-viewers`; write tools for `lab-admins` only |
| Audience | client `central-hub-app` | `hub-mcp` in `aud` (or as `azp`) |

The `groups` claim is a flat list of plain group names, not paths (`full.path: "false"` in `realm.yaml.j2`). Any provider must send it the same way, or nobody gets in.

## Pick a path

| Path | Who issues tokens | What changes | App code | Chart |
|---|---|---|---|---|
| A. Keycloak (today) | Keycloak, realm `lab`, Apache-2.0 | nothing | none | none |
| B. Entra ID through Keycloak | Keycloak, still | one item in `k8s_identity_identity_providers` and one OpenBao property | none | none |
| C. Another FOSS OIDC provider (Dex, Pocket ID, Zitadel or similar) | the new provider | the three inputs, the groups and the audience, plus a chart pull request first | none | yes, see "Path C" |

Path B is the one to use when people should sign in with their Microsoft account: Keycloak stays the one issuer every app trusts, so nothing downstream changes. Path C replaces Keycloak itself. Use it only if Keycloak has to go.

```mermaid
flowchart LR
  U["person's browser"] -->|"auth code + PKCE"| KC["Keycloak, realm lab<br/>issuer today (path A)"]
  AG["agent's MCP client"] -->|"bearer token"| MCP["hub-mcp<br/>aud hub-mcp, groups"]
  KC -.->|"path B: brokered sign-in<br/>alias entra, trustEmail off"| ENTRA["Microsoft Entra ID<br/>hosted, optional"]
  KC -->|"issuer, client-secret, public-urls<br/>groups: lab-admins, lab-viewers"| HUB["central-hub-app"]
  KC -->|"issuer, JWKS, groups"| MCP
  ALT["path C: Dex, Pocket ID, Zitadel<br/>must pass STD-0006"] -.->|"same three inputs<br/>same groups claim"| HUB
  ALT -.->|"same issuer, JWKS, aud, groups"| MCP
```

*In words:* today Keycloak's realm `lab` issues every token. central-hub-app reads three inputs (`issuer`, `client-secret`, `public-urls`) and lets in only `lab-admins` and `lab-viewers` from the `groups` claim. hub-mcp checks each bearer token's issuer, its keys, `aud` `hub-mcp` and the same groups. In path B, Keycloak adds a "Microsoft Entra ID" button and hands the person back to the apps as a Keycloak user, so both apps see the same issuer as before. In path C, another provider takes Keycloak's place and must give both apps the same inputs and the same `groups` claim.

## The FOSS rule (STD-0006)

- **Keycloak** passes: Apache-2.0, and Red Hat's paid build holds no features back (STD-0006's own example).
- **Entra ID** is a hosted service, not software we run. It passes STD-0006 test 3 only if its register row names an exit path. The `Azure` row in [`components.yaml`](../standards/components.yaml) covers app registrations; extend its `used-for` in the pull request that turns brokering on. The exit path is this runbook's way back: remove the broker, and people sign in with their Keycloak accounts again.
- **Path C candidates** (Dex, Pocket ID, Zitadel or another) need their own row in `components.yaml` with a licence and paid-edition check from sources opened for it (STD-0006 rules 1, 3 and 6), and a decision record that supersedes D-0025, before any pull request installs one.
- **Open-core providers do not meet STD-0006.** A provider whose company holds features back in a paid edition fails test 2, whatever its licence. authentik is one: its paid tier keeps agent accounts and mTLS client auth (D-0025, "Decision Drivers"), so running authentik as the lab's own provider is ruled out. The `authentik` kind in `realm.yaml.j2` only brokers to an authentik someone else runs; it adds nothing to the lab's own components.

## Before you start

- central-hub-app and hub-mcp sign in through Keycloak today: `curl -s https://hub.<zone>/api/v1/health` says `"signIn":"on"`, and `hub-mcp`'s `auth.confirmed` is `true` in `hosts/kubernetes/home/c1/apps/hub-mcp/values.yaml`.
  why: this runbook changes a working sign-in. If it is not working now, fix that first ([sign-in-to-the-central-hub-app-with-keycloak.md](sign-in-to-the-central-hub-app-with-keycloak.md)).
- The secrets store is OpenBao on prod: `secrets-store-prod compare` reports SOPS and OpenBao equal.
  why: a brokered provider's client secret is read from OpenBao only, and role `k8s_identity` refuses the list otherwise.
- A browser session is still open in Keycloak's admin console as a `lab-admins` member, and break-glass access works ([use-break-glass-access.md](use-break-glass-access.md)).
  why: a mistake in the realm can lock out every app at once, so keep a way back in.

## Steps

### Path B: Microsoft Entra ID through Keycloak

1. The owner registers an app in the Entra ID tenant: a web redirect URI `https://sso.<zone>/realms/<realm>/broker/entra/endpoint`, a client secret, and the tenant ID.
   why: Keycloak is the client here; Entra ID never sees central-hub-app or hub-mcp.
   ※ [Set up sign-in for lab apps on c1](set-up-lab-sign-in.md), "Sign in with Entra ID, authentik or GitHub"
   expect: the portal shows the application (client) ID and the tenant ID; the secret is shown once.
2. The owner writes the client secret to OpenBao on the agent box, with the value on stdin, never as an argument: `secrets-store-prod put c1/identity-idps entra-client-secret`. Then `secrets-store-prod compare`.
   why: a client secret is a secret, so this step is the owner's own, with a typed go (rule 1).
   expect: `compare` lists `c1/identity-idps` equal in SOPS and OpenBao.
3. In the private inventory the identity run reads, set `k8s_identity_identity_providers` to `[{alias: entra, kind: entra, client_id: <id>, tenant_id: <tenant>}]`.
   why: the client and tenant IDs are not secret, but they name the owner's tenant, so they stay out of this public repository.
4. Import the realm again from the controller: `ansible-playbook -i inventories/home/ playbooks/k8s-identity.yml --tags secrets,keycloak`, first with `--check --diff` ([set-up-lab-sign-in.md](set-up-lab-sign-in.md), steps 1 and 2). Or let the next c1 rebuild's `identity` stage import it.
   why: `identityProviders` is part of the realm import, and a KeycloakRealmImport never updates a realm that exists, so the role deletes realm `lab` and imports it again, and every open sign-in ends once. The agent box's `c1-ansible apply identity` can't do this step: its wrapper fixes `k8s_identity_realm_replace=false` ([set-up-the-agent-box.md](set-up-the-agent-box.md)).
   expect: ExternalSecret `identity/realm-<realm>-idp-secrets` is Ready, the import is `Done`, and Keycloak's sign-in page has a "Microsoft Entra ID" button.
5. Put each person who signs in through Entra ID into a group. After their first sign-in, a `lab-admins` member adds them to `lab-viewers` or `lab-admins` in Keycloak's admin console.
   why: a brokered user lands in no group, and `trustEmail` is off, so they see nothing until they are given a group.
   expect: before, the app says the account is not in a group that may open it; after, the home page opens.

Nothing changes in either app's values. Both still see Keycloak's issuer, client and `groups` claim.

### Path C: another FOSS OIDC provider in Keycloak's place

1. Record the decision: a decision record that supersedes D-0025, with the new provider's STD-0006 check and its row in `components.yaml`.
   why: Keycloak is a recorded choice (D-0025), and STD-0006 rule 6 needs the licence and paid-edition check before anything installs it.
2. Make both charts provider-neutral in a pull request, before any swap. Today they build two internal addresses Keycloak's way:
   - central-hub-app: `HUB_OIDC_INTERNAL_URL` is `<auth.keycloakURL>/realms/<auth.realm>` (`templates/app.yaml`).
   - hub-mcp: `HUB_MCP_OIDC_JWKS_URL` is `<auth.keycloakURL>/realms/<auth.realm>/protocol/openid-connect/certs`, and the chart refuses an `auth.issuer` that does not end in `/realms/<auth.realm>`.
   - both: the egress NetworkPolicy allows only `auth.identityNamespace` on `auth.identityPort`.

   The change takes the internal base and the JWKS address as values, keeps today's output byte for byte when they are left at their defaults, and has CI render both cases.
   why: neither app's code needs a change, but its chart does. Without this pull request, path C can't be done by changing deployment inputs alone.
3. Set up the new provider with two clients and two groups, the same as realm `lab`:
   - client `central-hub-app`: confidential, PKCE S256, redirect `https://<app host>/auth/callback` for each origin in `public-urls`;
   - audience `hub-mcp` in the access tokens of the agents' MCP clients;
   - groups `lab-admins` and `lab-viewers`, sent as a flat `groups` claim of plain names in both the ID token and the access token.
   why: both apps let people in by the `groups` claim alone. A provider that sends roles under another claim name, or sends group paths, locks everyone out.
   expect: a decoded ID token and access token for a test user both carry `"groups": ["lab-viewers"]`.
4. Give the apps the three inputs. With the store on OpenBao, write the new client secret as `CENTRAL_HUB_APP_CLIENT_SECRET` in `c1/identity` (the owner's, rule 1). Then point `issuer` and `public-urls` in Secret `central-hub-app-oidc` (role `k8s_identity`, `tasks/secrets.yml`), and hub-mcp's `auth.issuer` in the root's values, at the new provider.
   why: these are the only places the provider's address is set; the apps read the Secret's files on every request.
5. Merge, let Argo CD sync, and run the checks below.

## Check it works

- [ ] `curl -s https://hub.<zone>/api/v1/health` says `"signIn":"on"`.
- [ ] `curl -sI https://hub.<zone>/auth/login` answers 307 to the provider's authorization endpoint with `client_id=central-hub-app` and `code_challenge_method=S256`.
- [ ] `curl -s -o /dev/null -w '%{http_code}' https://hub.<zone>/api/v1/catalog` is 401 without a session.
- [ ] `curl -s -o /dev/null -w '%{http_code}' https://mcp.<zone>/mcp` is 401 without a token, and the 401 names `https://mcp.<zone>/.well-known/oauth-protected-resource`.
- [ ] `sudo -n -u keys /usr/local/libexec/agent-box/signin-check.sh run` on the agent box: every line for the hub passes. It signs in as the test user in a headless browser.
- [ ] Signed in as a `lab-viewers` member, the app's `/connect/identity` page (if the pinned app commit has it) shows that account and its groups; signed in as an account in neither group, the app refuses it.
- [ ] An agent's MCP client with a `lab-viewers` token can call a read tool; it can't call a write tool, which needs `lab-admins`.

## If it fails

- **Nobody gets in, "not in a group that may open the app":** the `groups` claim is missing, named differently, or holds paths like `/lab-viewers`. Fix the provider's mapper. In path B, the person was not given a group yet (step 5).
- **503 on every page, `signIn: not configured`:** a file in `central-hub-app-oidc` or `central-hub-app-sso` is missing. Check with `c1-read get secrets -n central-hub-app`.
- **hub-mcp answers 401 to a good token:** the issuer, the JWKS address or `aud` doesn't match. Decode the token and compare `iss` and `aud` with `auth.issuer` and `hub-mcp`.
- **"Invalid parameter: redirect_uri":** the app's origin is not in the client's redirect list, or not in `public-urls`.
- **The way back (rollback).** Path B: set `k8s_identity_identity_providers: []` and import the realm again from the controller (step 4); the Entra button goes, and Keycloak accounts work as before. Path C: revert the pull request of step 4, which puts back Keycloak's issuer, secret and origins, and Argo CD syncs it. Keycloak stays installed until the checks have passed for a week. Last resort: set `auth.mode: "off"` in central-hub-app's values (the app is open again, with nothing private served) and `auth.confirmed: false` in hub-mcp's. Tell the owner.

## Afterwards

- Set `last-tested` here, with the date, who ran it and on what.
- For path B, extend the `Azure` row's `used-for` in `components.yaml`. For path C, add the provider's row and mark the decision record accepted.
- When Keycloak is gone (path C), mark the Keycloak runbooks `superseded` with `superseded-by` pointing here.

## Related

- [D-0025](../decisions/0025-use-keycloak-behind-oidc-for-sign-in-to-lab-apps-on-c1.md): Keycloak behind OIDC, and rule 1's protocol seam.
- [STD-0006](../standards/0006-free-and-open-source-components.md): free and open-source components, with no open core.
- [Set up sign-in for lab apps on c1](set-up-lab-sign-in.md), brokered sign-in.
- [Turn on sign-in to the Central Hub app through the lab's Keycloak](sign-in-to-the-central-hub-app-with-keycloak.md).
- Spec 0015 (`docs/specs/0015-one-keycloak-realm-name-brokered-sign-in-and-openbao-vault.md`): one realm name, brokered sign-in.
