# Keycloak realms

Each environment has its own Keycloak, and each Keycloak has one realm for people and apps, with a client for every app. There is no separate realm for staging or for management: there is no staging environment, and the people who administer the lab are already in that realm's `lab-admins` group (D-0025, D-0037).

![Prod and dev each have their own Keycloak with a master realm and one lab realm; prod's lab realm has a client for each app](images/keycloak-realms.svg)

*In words:* prod and dev are two clusters, so they are two Keycloak servers. Each one has the same realm, made from the same code, with its own users and its own secrets. Inside one environment every app is a client of that one realm, so one sign-in works for all of them.

## Why the boundary is the Keycloak server, not a realm

Keycloak's Server Administration Guide describes a realm as a space where users, applications, roles and groups are managed, isolated from other realms, and leaves the number of realms to how much isolation is needed ("Configuring realms", read 2026-11-19, [Keycloak docs](https://www.keycloak.org/docs/latest/server_admin/index.html)). It gives no rule for separating development, test and production, so the split here is a choice made for this lab.

It follows the machines. Dev and prod are separate clusters, and the dev rebuild's `identity-keycloak` stage runs only on dev (`hosts/rebuild-k8s.sh`). A dev realm beside the prod one in prod's Keycloak would couple them: a change to the realm's code or values runs a realm import, which ends open sign-ins (D-0037). A dev rehearsal would then risk prod's sign-ins. Microsoft's Active Directory planning guide reasons the same way about separate forests for data isolation ([Mapping Design Requirements to Forest Design Models](https://learn.microsoft.com/windows-server/identity/ad-ds/plan/mapping-design-requirements-to-forest-design-models)). Here the cluster is that boundary.

## One realm per environment, with a client per app

- Every app of an environment is a client of its realm (`hosts/ansible/roles/k8s_identity/templates/realm.yaml.j2`): `grafana`, `argocd`, `argocd-cli`, `jellyfin`, `proxmox`, `opnsense`, `openbao`, `central-hub-app`, `hill90-app`, `mealie`, `headlamp`, `vaultwarden`, `homeassistant`, and `hub-mcp` (a public PKCE S256 client with optional `offline_access`, D-0073). One realm is what makes one sign-in work across them.
- The groups are in the realm: `lab-admins` and `lab-viewers`, with a one-time-code seed for every admin (`hosts/ansible/roles/k8s_identity/defaults/main.yml`; D-0037 rule 6). Moving the user store to lldap is proposed (D-0039).
- Both environments use the same realm name and the same code, so what dev proves is what prod gets. They differ in users and secrets.

## Why no staging realm and no management realm

- **Staging.** On 2026-11-08 the owner said that realistically only two environments can be managed, a dev and a prod. The repository has dev and prod and nothing between them. If a staging cluster appears, it gets its own Keycloak with the same realm, not a new realm inside prod's.
- **Management.** Keycloak already has one realm for that. The guide keeps the master realm for creating and managing the other realms and advises against making users in it ("The master realm"). Its break-glass admin Secret stays in the cluster and nothing reads it (`hosts/ansible/roles/k8s_identity/templates/keycloak.yaml.j2`). People who administer Proxmox, OPNsense or Argo CD sign in through the app realm, in `lab-admins`, with a second factor (D-0037 rule 6), so a management realm would only duplicate that group.

## The name

The realm is `lab` today (`hosts/ansible/roles/k8s_identity/defaults/main.yml`). The accepted rebuild spec renames it `home` in its row P9 ([0007-c1-rebuild](../specs/0007-c1-rebuild.md)). The rename ends open sign-ins and re-runs `proxmox_sso`, so it runs when prod is rebuilt. Until it lands, runbooks and checks still say `lab`.

## What would change this

- A real staging or QA cluster: its own Keycloak, same realm.
- A second user population that must not share people, groups or sign-in with the lab (guests, a business): another realm in the same Keycloak, as the guide's own example has it.
- Realm config kept by code across several Keycloak servers: the realm's code is already the one source, as an Ansible role; Terraform or keycloak-config-cli would replace the role, not the layout.

## Sources

- In this repository: D-0025, D-0037 and D-0039 in [decisions/](../decisions/README.md), [Set up lab sign-in](../runbooks/set-up-lab-sign-in.md), the `k8s_identity` role under `hosts/ansible/roles/`, and the spec [0007-c1-rebuild](../specs/0007-c1-rebuild.md).
- Upstream: Keycloak [Server Administration Guide](https://www.keycloak.org/docs/latest/server_admin/index.html); Microsoft [Mapping Design Requirements to Forest Design Models](https://learn.microsoft.com/windows-server/identity/ad-ds/plan/mapping-design-requirements-to-forest-design-models).
