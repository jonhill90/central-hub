# Hosts checks

Lints and offline tests for the code under `hosts/` (STD-0005). Workflow `hosts` runs them on every PR, one job per part, with the same command you run locally.

| Path | What it is |
|---|---|
| `run.sh` | The one command: `run.sh terraform`, `run.sh ansible`, `run.sh manifests`, `run.sh identity`, `run.sh scripts`, `run.sh backup`, `run.sh proxy`, or no argument for all seven; also `run.sh plugin-pin`, `run.sh vps`, `run.sh vps-alma`, `run.sh starter-hub` and `run.sh openbao` (a real OpenBao container and the app's own vault client, spec 0018), which `all` leaves out (the last three need Docker with buildx, and `vps` changes the machine's Docker settings and network, so it runs on a throwaway CI runner only). |
| `install-tools.sh` | Builds tofu, tflint, kubeconform and helm from source at pinned versions. |
| `requirements.in`, `requirements.txt` | ansible-core, ansible-lint, ShellCheck and actionlint, pinned with hashes. |
| `check_hosts.py` | The STD-0004 rules a script can see: run folder files, no `locals`, no tracked real variable files or inventories, `meta/argument_specs.yml` in every role and no `meta/main.yml`. |
| `tests/test_backup.sh` | The c1 backup and restore-test scripts (role `k8s_backup`) end to end: etcd 3.7.0 with test keys, a local restic repository, a volume folder; plus a missing key and a damaged pack file, which must fail. |
| `tests/test_proxy.sh`, `proxy/` | Role `proxmox_proxy` against a stand-in Proxmox host in a container (`proxy/Dockerfile`, a stand-in `pveproxy` in `standin_pveproxy.py`, nginx as the old role left it in `nginx-today.conf`). |
| `tests/test_check_hosts.sh` | Test cases: each breaks a copy of `hosts/` one way and expects `check_hosts.py` to fail. |
| `tests/test_facts_db_charts.sh` | Part of `manifests`: renders app `facts-db` and the facts-db connection of `hub-mcp` and `central-hub-app` with every new flag off and on, checks that the defaults render nothing new and the "on" objects exactly, and that invalid combinations are refused; its "on" renders go to kubeconform too. |
| `tests/test_loop_engine_chart.sh` | Part of `manifests`: renders the root with `loopEngineEnabled` on (the default, with the zone, the vault's `ignoreDifferences` and `hub-agents` in the project) and off (no `loop-engine` Application or namespace), and app `loop-engine` with `confirmed` off (namespace and ServiceAccount only), with every switch off (the exact Deployment, ClusterIP-only Service, NetworkPolicy, Certificate and ExternalSecrets), with c1's live values (that baseline plus `secretVault`, `liveWorkbench`, `liveBoxes` and `scheduler`, byte for byte), with each switch on alone, and with `workerRoute` (an HTTPRoute that takes `POST /workbench/harness/...` and `GET /healthz` only, refused without `workerToken`), a two-entry `clients` list, and the `loopControl` of `hub-mcp` off (nothing added; both charts on one commit), enabled and confirmed (the token `ExternalSecret`, read-only mount, `HUB_MCP_LOOP_API_*` and `HUB_MCP_ADMIN_GROUPS`, and one egress rule to the `loop-engine` pods on 8090), the same `loopControl` of `central-hub-app` (on its own pin, with `LOOP_ENGINE_*` in the app container only), and checks that quoted booleans, `confirmed` without `enabled`, a URL other than the `loop-engine` `Service`, a short commit and bad ports or limits are refused; its "on" renders go to kubeconform too. |
| `check-sso-realm.py` | Part of `manifests`: fails on a Keycloak realm path written out with the name `lab` (`realms/lab`) anywhere under `hosts/`, outside its allowlist of exact lines, each with its reason, and on an allowed line that is gone. Every sign-in URL is built from the root's `ssoRealm`, a chart's own `realm` value or `k8s_identity_realm` (spec 0015). |
| `tests/test_sso_realm.sh`, `tests/sso_realm_render.py` | Part of `manifests`: the guard above against planted literals and a stale allowlist; the root and every child that signs in through Keycloak rendered as Argo CD does, for realm `lab` (no realm parameter passed) and realm `home` (every issuer, auth, token, userinfo and JWKS URL and every Keycloak metrics label names only that realm, and no `realms/lab` is left); bad realm names refused; `k8s_gitops`, `k8s_observability` and `realm.yaml.j2` following `k8s_identity_realm`. |
| `tests/test_realm_idps.sh` | Part of `manifests`: brokered sign-in in `realm.yaml.j2` (`k8s_identity_identity_providers`): none by default, byte for byte; Entra ID, authentik and GitHub with their exact endpoints, PKCE S256, `trustEmail` off and each client secret only a placeholder read from Secret `realm-<realm>-idp-secrets`; items without their kind's fields refused. |
| `tests/test_loop_engine_openbao_vault.sh` | Part of `manifests`: loop-engine's `secretVault.backend: openbao` (off on c1): the seven `LOOP_ENGINE_VAULT_*` variables, the store's CA mounted from an existing ConfigMap, one egress rule to OpenBao's server pods on 8200 and no vault Secret, Role or API server egress; bad values refused; `openbao-store`'s `clients` policy, and loop-engine on `openbao` refused unless that list names it. |
| `tests/test_openbao_container.sh` | `run.sh openbao`, its own CI job `openbao-smoke` (spec 0018): c1's digest-pinned OpenBao image in dev TLS mode, given the KV v2 mount, the `loop-engine-vault` policy (the runbook's own lines) and a login role bound to ServiceAccount `loop-engine/loop-engine`; the app's own `OpenBaoVault`, at the commit `apps/loop-engine` pins, signs in over HTTPS against the store's CA and stores, reads back and deletes a value; no token, another ServiceAccount's JWT and the scoped token outside its prefix are refused. The login method is OpenBao's `jwt` mounted at `kubernetes`, as there is no Kubernetes API to review a token: the call the app makes is the same. |
| `tests/test_openbao_route.sh` | Part of `manifests`: the store's web UI route (`openbaoRoute`): nothing new off; exactly the two HTTPRoutes, the BackendTLSPolicy and the ingress policy on 8200 when on; the root refusing it without the store in the cluster; Keycloak client `openbao`'s callback on a routed name; bad names refused. |
| `tests/test_secret_store_conditions.sh` | Part of `manifests`: each ClusterSecretStore of app `secret-store` names the namespaces that may read through it (`spec.conditions`, by name only) and never `default`, `agent-boxes` or `sandbox`; every store-backed ExternalSecret the c1 apps render, with the root as on c1, with OpenBao on and with every switch on, and every one roles `k8s_identity` and `k8s_certs` make, is in a namespace its store allows; a planted ExternalSecret in `agent-boxes` is caught, and an empty list is refused. |
| `tests/test_vps_compose_config.sh`, `vps/check_compose_render.py`, `vps/stub-env.sh` | Part of `vps` (spec 0016): `hosts/vps-apps/compose.yaml` rendered by real `docker compose config` with a stub `.env`, with and without profile `edge` and with the tailnet draft; the checker reads Compose's JSON and fails closed on any port not on 127.0.0.1 or the tailnet address, the wrong ports off loopback, an image not pinned by digest, a memory cap unlike its swap cap or another service on `egress`; every required variable left out fails the render; two planted ports are caught. |
| `tests/test_vps_caddy_validate.sh`, `vps/check_caddy_json.py` | Part of `vps`: Caddy's image built from `hosts/vps-apps/caddy/Dockerfile`, `caddy validate` and `caddy adapt` inside it as Compose runs it; the adapted JSON has the admin API off, 8443 only, the 403 first for addresses outside `100.64.0.0/10`, each route repeating the range and the token read at run time; an `apps.caddy` without the 403 is caught. `CADDY_BIN=<caddy>` runs the checks against a local binary. |
| `tests/test_vps_network_smoke.sh`, `vps/smoke_project.py` | Part of `vps`: the project's networks and ports with BusyBox stand-ins, under Docker with the role's `daemon.json` and DOCKER-USER guard, and network namespaces for the tailnet and the public side; checks before and after the guard, from outside and from inside each container. Refuses to run outside CI unless `VPS_SMOKE_OK=1`. |
| `tests/test_vps_alma_rollback.sh`, `vps-alma/` | Job `vps-alma`: role `vps_app_host` through `playbooks/vps-app-host-rehearsal.yml` on a stand-in AlmaLinux 10 host (`vps-alma/Dockerfile`, systemd as PID 1, a stand-in `tailscale` and tailnet interface, and a container-only PAM stack for the user managers, `vps-alma/systemd-user.pam`): `podman`, the cutover to `docker`, `docker` again, the rollback to `podman`, with the stand-in apps and a stand-in `vps-backup` (`vps-alma/vps-backup-standin.py`, through `vps_app_host_backup_src`). |
| `tests/test_vps_rehearsal_plan.sh` | Part of `terraform`: a real `tofu plan` of `hosts/terraform/home/vps-rehearsal` with the real provider and a stand-in endpoint: no change off, one create on (VM 260, dev, 8 GiB, 80 GB), prod refused. |
| `tests/test_vps_tailnet_draft.sh` | Part of `ansible`: `hosts/vps-apps/compose.tailnet.draft.yaml` is marked a draft, changes Paperclip's ports and origin only, adds no network, and is neither copied nor named by the role. |
| `tests/test_starter_hub_image.sh`, `starter-hub/pve_standin.py` | Job `starter-hub`: the Starter-Hub image built for linux/amd64 from the committed tree (no cache, no push), its tools and commit, its entrypoint signed in, the connection check, and three dry-runs through its API that run the real `rebuild-k8s.sh --fit` against a stand-in Proxmox API that answers reads only; every request it saw must be a GET with the rebuild's token. |
| `tflint.hcl` | tflint settings: every bundled Terraform rule. |
| `ansible-lint.yml` | ansible-lint settings: the production profile, with two style rules off and the reason. |
| `identity/` | The realm test: `test_realm.sh` imports the rendered realm `lab` into Keycloak 26.8.2 in a container (pinned by digest), `realm_to_json.py` turns the KeycloakRealmImport into the JSON Keycloak reads and fails on a placeholder that is used but not declared or the other way round, `check_realm.py` checks every client, every user's password, the claims in each app's ID token, the `aud` and `groups` of the access token of a client with an audience mapper (`hub-mcp`) and that a client with loopback redirects takes any port of 127.0.0.1 and refuses other hosts, and `check_theme.py` checks that the sign-in page loads the test theme in `theme/lab` (mounted the way the role mounts `k8s_identity_theme_dir`). |
| `manifests/` | How the Kubernetes templates in the roles are rendered (`render.yml`, `cases.txt`, made-up `values.yml`) and the pinned schemas kubeconform checks them against (`schemas.lock`). `parity.txt` and `values-dump.yml` feed the parity check. |
| `parity.py` | The parity check: for each line of `manifests/parity.txt`, renders what an Ansible role applies today and what Argo CD will apply from `hosts/kubernetes/<place>/<cluster>/`, and fails on any difference. |
| `project_check.py` | The project check: renders every app in each root chart's values as Argo CD does, and fails when the cluster's AppProject (`root/templates/project.yaml`) does not allow an object's namespace, a cluster-scoped kind or a chart repository. |

The tests themselves sit next to the code: `hosts/terraform/<place>/<workload>/tests/*.tftest.hcl`.

## What each part runs

| Part | Runs |
|---|---|
| `terraform` | `check_hosts.py` and its tests; `tofu fmt -check`; then for each run folder, in a copy without `imports.tf`: `tofu init -backend=false`, `tofu validate`, tflint and `tofu test`; then `tests/test_vps_rehearsal_plan.sh`, a real plan of `vps-rehearsal` |
| `ansible` | `ansible-playbook --syntax-check` on every playbook; ansible-lint on playbooks and roles |
| `manifests` | renders each line of `manifests/cases.txt`, each `hosts/kubernetes/*/*/root` chart and each local chart under `hosts/kubernetes/*/*/apps/` (`helm lint`, `helm template`); runs `parity.py` and `project_check.py` (downloads the upstream charts named in the root values, with retries; `PARITY_CHART_CACHE=<dir>` keeps them, and CI caches that folder); then `kubeconform -strict` on the output |
| `identity` | renders realm `lab` with an extra user, imports it into Keycloak in a container, checks clients, passwords and the `groups` and `roles` claims and the sign-in theme, then runs the role's `files/delete-realm.sh` and imports it again, then deletes one client and adds it back and updates it through `files/ensure-client.sh` (STD-0005 level 3) |
| `scripts` | ShellCheck (warnings and errors) on every tracked `*.sh`; actionlint on every workflow |
| `backup` | `tests/test_backup.sh`: downloads restic and etcd from their releases, each checked against a SHA-256 (the role's own versions), and runs the role's scripts |
| `proxy` | `tests/test_proxy.sh`: builds the stand-in Proxmox host in `proxy/` (Debian trixie pinned by digest, systemd as PID 1, nginx serving as role `proxmox_nginx` left it, a stand-in `pveproxy`) and runs role `proxmox_proxy` against a fresh container per case: the install beside nginx, the move, a failing proof, a stopped move, a killed run, an open WebSocket across a graceful reload, a host with no nginx. Needs a Docker that can run a privileged container |
| `vps` | `tests/test_vps_compose_config.sh`, `tests/test_vps_caddy_validate.sh` (builds Caddy's image, which fetches its Go modules) and `tests/test_vps_network_smoke.sh` (needs sudo and changes the runner's Docker settings) |
| `vps-alma` | `tests/test_vps_alma_rollback.sh`: builds the stand-in AlmaLinux 10 host and runs the role four times; the role downloads its packages from AlmaLinux's and Docker's repositories. Needs a Docker that can run a privileged container |
| `starter-hub` | `tests/test_starter_hub_image.sh`: builds the Starter-Hub image with buildx for linux/amd64 and runs it; needs sudo to hand the test config to the image's uid |

## Run it locally

```sh
.github/hosts-check/install-tools.sh            # needs Go; builds into .github/hosts-check/.tools/bin
python3 -m venv .venv && .venv/bin/pip install --require-hashes -r .github/hosts-check/requirements.txt
PATH=".venv/bin:$PATH" .github/hosts-check/run.sh
```

`tofu init` downloads each run folder's providers and checks them against its lock file. On a machine that can't download them, build them and pass the folder with `TOFU_PLUGIN_DIR`; the copies then skip the lock file's hash check, so CI stays the check of record.

After you change `requirements.in`, compile `requirements.txt` with the command at its top.

## Spec criteria and their tests today

The two specs on `main` were written before STD-0005, so their criteria don't name tests yet. Their bodies are frozen once accepted (D-0007 rule 5), so the map is kept here.

| Spec criterion | Test | Level |
|---|---|---|
| Home lab and c1: nodes on VNet `prod` (decision log 2026-10-26) | `hosts/terraform/home/k8s/tests/k8s.tftest.hcl::nodes_on_prod_with_gateway_dot_one` | 2 |
| Home lab and c1: one pool per workload (decision log 2026-10-26) | `k8s.tftest.hcl::everything_in_pool_k8s`, `firewall.tftest.hcl::fresh_build_keeps_wan_down` | 2 |
| Home lab and c1: a pinned node image (decision log 2026-10-26) | `k8s.tftest.hcl::image_pinned_with_checksum` | 2 |
| Home lab and c1: one VLAN file read by both tools (decision log 2026-10-26) | `network.tftest.hcl::one_vnet_per_vlan`, `.github/docs-check/check_vlans.py` | 2 |
| Home lab and c1: `tofu plan` after apply shows "No changes" | the command, on the lab | 4 |
| Home lab and c1: `ansible-playbook --check` shows `changed=0` | the command, on the lab | 4 |
| Home lab and c1: nodes `Ready`, server version, `cilium status`, API name resolves | the commands, on the lab | 5 |
| Home lab and c1: no real hostname, domain, address, MAC or token in the diff | none yet; a reviewing agent searches the diff | |
| Web traffic: the DNS-01 token can change only the zone's records (manual 3) | `hosts/terraform/home/certificates/tests/certificates.tftest.hcl::token_limited_to_one_zone` | 2 |
| Web traffic: Gateway, routes, issuers and certificate are valid manifests | `run.sh manifests` (kubeconform) | 2 |
| Web traffic: Gateway `PROGRAMMED`, issuers and certificate `Ready`, smoke test, `openssl s_client` | the role smoke tests and commands, on the lab | 5 |
