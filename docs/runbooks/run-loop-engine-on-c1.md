---
title: Run loop-engine on c1 with live model runs and its own database role
status: draft
kind: manual
trigger: when the owner decides loop-engine should call model providers for real, should stop sharing facts_loader with the graph's load, should keep the keys saved in /connect, should take harness jobs from the agent box's worker over its own route, should launch live agent boxes (with their own tokens and a terminal), should start scheduled loops on their own, should run Paperclip's actions, should run more loops at once, or should seed the starter workbench
runner: the owner for each store write (rule 1, a secret); an agent lane for the pull requests and the reads
outcome: loop-engine starts live runs through its workbench agents (`/healthz` says `live_enabled` true), and connects to facts-db as its own role `loop_app`, which has facts_loader's rights on schema `loop` and none on schema `public`, and keeps the keys saved in `/connect` in its own Secret; the agent box's worker takes its harness jobs through acpx over a route that admits only its own calls, and agent boxes launch as Jobs in namespace `hub-agents`; the scheduler starts each enabled scheduled trigger's run every interval; the starter workbench's rows exist after each pod start
needs: the agent box's prod store wrapper (`secrets-store-prod`) and read-only c1 account (`c1-read`); c1's Argo CD reading central-hub main
private-values: [c1/loop-engine-providers, c1/facts-db]
files: [hosts/kubernetes/home/c1/apps/loop-engine/, hosts/kubernetes/home/c1/apps/facts-db/, hosts/kubernetes/home/c1/apps/vps-egress/values.yaml, hosts/ansible/roles/k8s_gitops/templates/source-argocd.yaml.j2, .github/hosts-check/tests/test_openbao_container.sh, hosts/kubernetes/home/c1/root/values.yaml, hosts/ansible/roles/agent_box/templates/central-hub-harness-worker.service.j2, hosts/ansible/roles/agent_box/defaults/main.yml, .github/hosts-check/tests/test_loop_engine_chart.sh, .github/hosts-check/tests/test_loop_engine_openbao_vault.sh, .github/hosts-check/tests/test_facts_db_charts.sh, .github/hosts-check/tests/test_secret_store_conditions.sh]
last-tested: not yet replayed as a whole, so still draft. Parts 1 (liveWorkbench), 3 (the k8s-secret vault), 5 (live boxes) and 6 (the scheduler) were turned on in c1's values by pull request with the owner's go of 2026-12-06, and no receipt of those steps on c1 is recorded here. Part 4 step 1 was done by the owner (`secrets-store-prod compare` reported SOPS and OpenBao equal, and the box's token file is in place), and steps 2 and 3 were set in c1's values by pull request with the owner's go of 2026-12-08, with no receipt on c1 recorded here; step 4 has not run. Part 2 and "The vault in OpenBao" have never run on c1. CI rehearses and does not run c1; it renders c1's live values, every switch on and off and the worker's route, runs files/loop-schema.sql twice and files/loop-app.sql on PostgreSQL 16, and (spec 0018) runs the app's OpenBao vault against a real OpenBao container. Spec 0020 set Part 5's box tokens and terminal, Part 7's Paperclip adapter and Part 8's run limit in c1's values by pull request, with no receipt on c1 recorded here. Spec 0024 set Part 9's starter seed in c1's values by pull request; its command ran twice on a scratch PostgreSQL 16 with c1's own loop-schema.sql (19 rows, then 0), with no receipt on c1 recorded here
superseded-by:
---

# Run loop-engine on c1 with live model runs and its own database role

`loop-engine` (namespace `loop-engine`, [its chart](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)) starts with every switch below off: every run dry, no provider key, and checkpoints in `facts-db`'s schema `loop` as `facts_loader`, the role that also owns the graph's tables in schema `public`. On c1, ten of them are on now ([Where c1 stands](#where-c1-stands)), so live runs are on. Each part below is one switch, opt-in and reversible, and changes nothing until its pull request merges. The parts are independent; do any first, except that the worker's route (Part 4) waits for the worker token.

## Where c1 stands

The owner's go of 2026-12-06 turned on the four switches that need no secret and no command on a machine. Spec 0020, with the owner's go, turned on three more (box tokens, the box terminal and the Paperclip adapter) and raised the run limit from 2 to 8. Spec 0024 turned on the starter seed. The owner's go of 2026-12-08, after the worker token was put in OpenBao, turned on the worker token and the worker's route (Part 4, steps 2 and 3). Each one is live once its pull request merges and Argo CD syncs.

| Switch | c1 | Still waits |
|---|---|---|
| `secretVault.backend` (Part 3) | `k8s-secret`, with the root's `ignoreDifferences` on `workbench-secrets` `/data` | the owner's keys, saved in `/connect` |
| `liveWorkbench.enabled` (Part 1, step 3) | `true`, with the vault as its key source | a provider key in the vault or in OpenBao |
| `liveBoxes.enabled` (Part 5) | `true`, with `hub-agents` in `c1Project.extraNamespaces` and `liveBoxes.image` pinned by digest | a real box image (the stock Python image stands in, step 3) |
| `liveBoxes.boxTokens` (Part 5, step 4) | `true`; the box Role gets `create` and `delete` on Secrets | nothing: the key is derived from `api-token` |
| `liveBoxes.tty` (Part 5, step 5) | `k8s`, through `pods/exec` | nothing; the watch relay needs `pods/portforward`, which is not granted |
| `scheduler.enabled` (Part 6) | `true`, `tickSeconds: 30` | an enabled trigger |
| `paperclip.enabled` (Part 7) | `true` | `vpsEgress.enabled`, before a call reaches the VPS |
| `vpsEgress.enabled` (Part 7, step 2) | `false` in the file; `true` on c1, passed by the root with `vpsEgressEnabled` on and `vpsEgressHost` set, and `loop-engine` in vps-egress's `allowedClients` | nothing more on c1; a cluster with no `vpsEgressHost` (dev) leaves it off |
| `maxConcurrentRuns` (Part 8) | `8` | nothing |
| `starterSeed.enabled` (Part 9) | `true`; init container `starter-seed` | nothing: the rows are keyless and off |
| `workerToken.enabled` (Part 4, step 2) | `true`; ExternalSecret `loop-engine-worker-token` reads `worker-token` of `c1/loop-engine` | nothing in the cluster |
| `workerRoute.enabled` (Part 4, step 3) | `true`; HTTPRoute `loop-engine-worker` and CiliumNetworkPolicy `loop-engine-gateway-ingress` | the box's worker (step 4) |
| `providerSecrets.enabled` (Part 1) | `false` | the store key, then a pull request |
| `localLlm.enabled` (Part 10) | `false` in the file; switched on by the root with `localLlmEnabled` and `localLlmCidr` (`k8s_gitops_source_local_llm_cidr`) | `c1/loop-engine#local-llm-api-key` in OpenBao, then `k8s_gitops_source_local_llm_cidr` in private inventory and `gitops` apply |
| `loopApp.enabled`, in `apps/facts-db` (Part 2) | `false` | the owner's `loop-app-password` in the store, then a pull request |
| `factsDb.user` (Part 2) | `facts_loader` | `loopApp.enabled: true` first; then `loop_app` |

## The switches in plain words, and what can cost money

**On (11).** The worker token's and the proxy's secrets are already in OpenBao; the others need none:

- **The vault** keeps keys the owner saves in `/connect`.
- **Live workbench runs** may call a model for real. A run is still dry unless it asks to be live.
- **Live agent boxes** may start a box as a Job in `hub-agents`.
- **Box tokens** give each live box its own short-lived token, so it can post its heartbeat and its own lines.
- **The box terminal** opens a shell in a running box's container, for an admin.
- **The Paperclip adapter** answers its connector's actions, and its calls reach Paperclip on the VPS through the proxy.
- **The VPS egress proxy for loop-engine** (`vpsEgress`, from the root's `vpsEgressEnabled` and `vpsEgressHost`) carries calls to Paperclip, OmniRoute and OpenClaw on the VPS, one way.
- **The scheduler** starts each enabled trigger's run on time. That run is dry unless its payload says `"dry_run": false`.
- **The starter seed** writes the starter agents, tasks and templates once, all off or drafts, at each pod start.
- **The worker token** (`workerToken`) lets the agent box's harness worker call the four worker routes, and nothing else.
- **The worker's route** (`workerRoute`) opens those routes and `GET /healthz` on the Gateway's https listener. No harness job reaches the agent box until its worker runs (Part 4, step 4).

**Off (3).** Each waits for a secret the owner makes, or for the switch before it:

- **Provider keys from OpenBao** (`providerSecrets`).
- **loop-engine's own role**: `loopApp` in `apps/facts-db`, then `factsDb.user`.

**What c1 costs.** c1 runs on the Proxmox host at home, so it costs nothing beyond the home's electricity. None of the eleven switches that are on spends money by itself.

**What can cost money.** Each of these is something a person sets up on purpose:

- **A live run on a paid API key.** This is a run that isn't dry, on a model whose key is billed per call, such as an Anthropic or OpenAI API key saved in `/connect` or in OpenBao. An agent's daily dollar ceiling (`daily_cost_usd_limit`) is optional, and with none set there is no cap. Set a ceiling on every agent that uses a paid key, and give its model a price (`input_cost_per_mtok` and `output_cost_per_mtok`). Once a ceiling is set, the policy gate refuses any model with no price.
- **A subscription harness.** A flat-rate plan run through `acpx` on the agent box's worker, such as `claude-acpx` on Claude Max or `codex-acpx` on Codex Plus, costs nothing beyond the plan's own fee.
- **A cloud apply.** A cloud resource made on purpose, such as an OpenTofu apply through an Azure connector, is billed by that cloud. Nothing on c1 makes one on its own.

## How the switches depend on each other

Every switch with its file, its value on `main`, what it needs first and who flips it, and the full list of what can cost money, are on [Live switches and costs on c1](../reference/live-switches-and-costs.md).

```mermaid
flowchart LR
  LE["loopEngineEnabled + confirmed<br/>ON"] --> TOK["api-token in c1/loop-engine<br/>present"]
  TOK --> HM["hub-mcp loopControl<br/>ON"]
  TOK --> CHA["central-hub-app loopControl<br/>ON"]
  PS["providerSecrets<br/>OFF"] --> LW["liveWorkbench<br/>ON"]
  SV["secretVault k8s-secret<br/>ON"] --> LW
  WT["workerToken<br/>ON"] --> LW
  WT --> WR["workerRoute<br/>ON"]
  WR --> ACPX["acpx harness worker<br/>on the agent box: waits for step 4"]
  SCH["scheduler<br/>ON"] -->|"dry_run false"| LW
  LW --> RUNS["live runs<br/>maxConcurrentRuns 8"]
  OIC["openbaoInCluster<br/>OFF in the file"] -.->|"only for backend openbao"| SV
  LB["liveBoxes<br/>ON"] --> HA["namespace hub-agents<br/>D-0014"]
  HA -->|"hub-agent-box pods on 8090"| LE
  LB --> BT["liveBoxes.boxTokens<br/>ON"]
  LB --> TTY["liveBoxes.tty k8s<br/>ON"]
  PC["paperclip<br/>ON"] -->|"through the proxy"| LVE["loop-engine vpsEgress<br/>ON from the root"]
  TP["tailnet policy vps_egress_enabled<br/>applied ON"] --> VE["vpsEgressEnabled<br/>ON"]
  AK["c1/vps-egress-authkey<br/>+ authKey.confirmed ON"] --> VE
  HOST["vpsEgressHost<br/>set by Ansible on c1, empty on dev"] --> VE
  HOST -->|"vpsEgress.host"| LVE
  HOST -->|"vpsEgress.host"| CV
  VE --> CV["central-hub-app vpsEgress<br/>ON from the root"]
  VE --> LVE
  CV --> VPS["Paperclip, OmniRoute, OpenClaw<br/>on the VPS tailnet name"]
  LVE --> VPS
  L16["D-0046 rule 16 tailnet listener<br/>Docker Compose, not rootless Podman"] --> VPS
```

*In words:* `loopEngineEnabled` and the chart's `confirmed` (both on) make loop-engine, and its `api-token` feeds the loop controls of hub-mcp and central-hub-app (both on). Live workbench runs (on) need at least one key or worker source: provider keys from OpenBao (off, Part 1), the vault in a Kubernetes Secret (on, Part 3) or the worker token (on, Part 4). The worker token is also what the worker's route needs (on, Part 4), and the route is what the acpx harness worker on the agent box calls; that worker waits for its own apply (Part 4, step 4). The scheduler (on, Part 6) starts runs that are live only when the trigger's payload says `"dry_run": false` and live runs are on; every run counts against `maxConcurrentRuns` (8, Part 8). The vault in OpenBao would need `openbaoInCluster` first. Live boxes (on, Part 5) make namespace `hub-agents` (D-0014), and loop-engine's NetworkPolicy admits that namespace's `hub-agent-box` pods on 8090. Over the boxes, box tokens (on) give each box its own token in a Secret there, and the terminal (`tty` `k8s`, on) execs into a box's pod. The Paperclip adapter (on, Part 7) calls the VPS through loop-engine's own `vpsEgress` (on, Part 7 step 2), which is listed in the proxy's `allowedClients`. The tailnet policy's `vps_egress_enabled` (applied), the proxy's auth key and its `authKey.confirmed` (on), and the VPS's tailnet name in `vpsEgressHost` (set by Ansible, `k8s_gitops_source_vps_egress_host`) all come before `vpsEgressEnabled` (on). With that name set, the root also turns on loop-engine's and central-hub-app's `vpsEgress`; on a cluster without it (dev), the proxy renders only its namespace and both clients stay off. The call lands only where the VPS listens on its tailnet address (D-0046 rule 16), which its Docker Compose project does (`hosts/vps-apps/compose.yaml`, spec 0023) and rootless Podman never did (D-0032).

## Part 1: live model runs

1. Put each provider's API key in prod's store, one property per provider of key `c1/loop-engine-providers`, on the agent box: `secrets-store-prod put c1/loop-engine-providers anthropic`, with the key on stdin, never as an argument. Then `secrets-store-prod compare`.
   expect: `compare` reports the keys equal in SOPS and OpenBao.
   why: a provider key is a secret, so this step is the owner's own, with a typed go (rule 1). ※ [Set up the secrets store](set-up-the-secrets-store.md)

2. By pull request, in `apps/loop-engine/values.yaml`: `providerSecrets.enabled: true`, with one entry per property, for example `{secretKey: c1__loop-engine-providers__anthropic, key: c1/loop-engine-providers, property: anthropic}`. In the workbench, that provider's `secret_ref` is then `openbao:c1/loop-engine-providers/anthropic`.
   expect: the hosts check passes; after Argo CD's sync, `c1-read get externalsecret -n loop-engine loop-engine-providers` shows `SecretSynced`, and the pod is `Running 1/1`.
   why: the chart mounts the keys read-only into the server container only, and the pod waits for them; with the switch off, nothing waits on the key. ※ [values.yaml, providerSecrets](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

3. By pull request: `liveWorkbench.enabled: true`. The chart refuses it unless at least one source of a live call's key or worker is on: `providerSecrets.enabled: true` (this part), `secretVault.backend: k8s-secret` (Part 3) or `workerToken.enabled: true` (Part 4). c1 has it on with the vault.
   expect: `c1-read logs -n loop-engine deploy/loop-engine --tail=5` ends with `POST /runs on, dry and live (workbench, gated) runs`; `/healthz` answers `"live_enabled": true`, which the web app's `/runs` page shows as `Live runs: on (gated)`.
   why: the switch adds `--allow-live-workbench` to `serve` and nothing else (app spec 0040). The pod's egress already allows public HTTPS on 443 with every private and special-purpose range excepted, so a provider at a public address needs no new rule, and one at a lab address stays blocked. ※ [test_loop_engine_chart.sh](../../.github/hosts-check/tests/test_loop_engine_chart.sh)

The way back: `liveWorkbench.enabled: false` (dry runs again), then `providerSecrets.enabled: false`; delete the store key last. With `liveWorkbench` on, the chart refuses to turn off its last key or worker source first.

## Part 2: loop-engine's own role, loop_app

1. Put a new password for `loop_app` in prod's store: `openssl rand -hex 24 | tr -d '\n' | secrets-store-prod put-new c1/facts-db loop-app-password`, then `secrets-store-prod compare`.
   expect: `compare` reports the keys equal; the other three properties of `c1/facts-db` are unchanged.
   why: a secret, so the owner's typed go (rule 1). It goes first: once `facts-db` reads the property, a missing one stops its credentials Secret from refreshing.

2. By pull request, in `apps/facts-db/values.yaml`: `loopApp.enabled: true` (the chart refuses it while `loopSchema.enabled` is false).
   expect: after Argo CD's sync, `c1-read get jobs -n facts-db` shows `facts-db-loop-schema` `Complete`, and `facts-db-0` restarted once and is `Running 1/1`.
   The same Job provisions `loop.operator_rules` and `loop.idea_ledger` for the workbench and allows Antigravity jobs. Verify both tables deny `facts_reader` access. On app rollback, retain these tables and the broader harness constraint to preserve existing rows.
   why: the loop-schema Job runs `files/loop-app.sql` right after `files/loop-schema.sql`, in one transaction. It makes `loop_app` (LOGIN, NOINHERIT, member of no role), gives it CONNECT, USAGE on schema `loop` and exactly `facts_loader`'s grants on `loop`'s tables and sequences, read from the catalog, and takes away anything it holds on schema `public`. It checks both before it commits. The append-only triggers bind `loop_app` as they bind every role. `pg_hba.conf` gains `loop_app` over TLS, so the database restarts to read it. ※ [files/loop-app.sql](../../hosts/kubernetes/home/c1/apps/facts-db/files/loop-app.sql)

3. By pull request, in `apps/loop-engine/values.yaml`: `factsDb.user: loop_app` and `factsDb.property: loop-app-password`, together (the chart refuses either role with the other's property).
   expect: after the sync, the pod is `Running 1/1` and its log has the `loop-engine serve: listening` line; `serve` stops at start when it can't reach its store, so that line means `loop_app` signed in.
   why: the DSN's user and the password file change, and nothing else; the NetworkPolicies are the same pods on the same port.

The way back: set `factsDb.user: facts_loader` and `factsDb.property: loader-password` first, then `loopApp.enabled: false`. The next loop-schema run takes every right on `loop` from `loop_app` and `pg_hba.conf` no longer lets it in; the role itself stays, with no rights, until someone drops it by hand.

## Part 3: the workbench's secret vault

1. By pull request: in `apps/loop-engine/values.yaml`, `secretVault.backend: k8s-secret`; in `root/values.yaml`, under `apps.loop-engine`, `ignoreDifferences: [{kind: Secret, name: workbench-secrets, namespace: loop-engine, jsonPointers: [/data]}]`. The test refuses either without the other.
   expect: after Argo CD's sync, `c1-read get role,rolebinding,ciliumnetworkpolicy -n loop-engine` lists `loop-engine-vault` twice and `loop-engine-kube-apiserver`, the pod is `Running 1/1`, and its log has `loop-engine serve: secret vault k8s-secret`.
   why: the server keeps each key saved in `/connect` as one entry of Secret `workbench-secrets` in its own namespace, through the API server with its ServiceAccount token (app spec 0045). The chart makes the Secret empty and gives that account `get`, `patch` and `update` on it alone: no `list`, no `create`, no other Secret, nothing cluster-wide. A CiliumNetworkPolicy lets the pod reach the API server, as hub-mcp's does. Argo CD writes no data into the Secret, and `ignoreDifferences` keeps it from counting the saved keys as drift. ※ [values.yaml, secretVault](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

2. The owner saves each key in the web app's `/connect`, on a provider or connector.
   expect: the key field reads as saved, never the value; the provider's or connector's `secret_ref` is `vault:providers/<slug>` or `vault:connectors/<slug>`, and `loop.workbench_changes` has a `secret` row with no value in it.
   why: a key is a secret, so saving one is the owner's own (rule 1).

The way back: `secretVault.backend: disabled`. The Role, its binding and the API server egress go, and the server stops reading the vault; the Secret and its keys stay, since Argo CD neither prunes nor deletes it. Deleting it is a delete in prod, so the owner's typed go (rule 1); remove the `ignoreDifferences` entry after that.

### The vault in OpenBao

`secretVault.backend: openbao` keeps each key in OpenBao's KV v2 instead of `workbench-secrets` (D-0010 names this move; spec [0015](../specs/0015-one-keycloak-realm-name-brokered-sign-in-and-openbao-vault.md)). It needs the store in the cluster (root `openbaoInCluster`). c1 stays on `k8s-secret` until the owner moves it. **Not run on c1 yet**: CI renders it (`.github/hosts-check/tests/test_loop_engine_openbao_vault.sh`) and, since spec 0018, runs the app's own `OpenBaoVault` against a real OpenBao container with this part's policy and role (`.github/hosts-check/tests/test_openbao_container.sh`, job `openbao-smoke`); c1's store has not taken a login from it.

1. The owner writes the policy and the login role in the store, through the admin AppRole from the box (a secrets step, rule 1). The policy `loop-engine-vault` holds `path "kv/data/c1/workbench/*" { capabilities = ["create", "update", "read", "delete"] }` and `path "kv/metadata/c1/workbench/*" { capabilities = ["list", "read", "delete"] }`. The role `auth/kubernetes/role/loop-engine` sets `bound_service_account_names=loop-engine`, `bound_service_account_namespaces=loop-engine`, `token_policies=loop-engine-vault` and `token_ttl=15m`. The policy's text is also the file [`apps/openbao-store/policies/loop-engine-vault.hcl`](../../hosts/kubernetes/home/c1/apps/openbao-store/policies/loop-engine-vault.hcl), in ConfigMap `openbao/openbao-policies` as `loop-engine-vault.hcl`; neither self-init nor `openbao-prod refresh` writes it.
   expect: `bao read auth/kubernetes/role/loop-engine` shows that one account, namespace and policy.
   why: the server signs in with its own ServiceAccount token at `auth/kubernetes/login` and may touch only `c1/workbench/` (the chart's `secretVault.openbao.prefix`), nothing else in the store.

2. The owner puts the store's CA (public) into ConfigMap `openbao-ca`, key `ca.crt`, in namespace `loop-engine`. The CA is the `ca.crt` of Secret `openbao/openbao-tls`, the same file `openbao-prod ca` copies into `openbao-ca-bundle`.
   expect: `c1-read get configmap openbao-ca -n loop-engine` lists it.
   why: the server checks the store's certificate against that CA only. The pod waits for the ConfigMap rather than start a vault it can't check.

3. By pull request: `secretVault.backend: openbao` in `apps/loop-engine/values.yaml`, and `clients: [{namespace: loop-engine, name: loop-engine}]` in `apps/openbao-store/values.yaml`. The test refuses either without the other.
   expect: after Argo CD's sync the pod is `Running 1/1`, its log has `loop-engine serve: secret vault openbao`, and `c1-read get networkpolicy -n openbao` lists `openbao-clients`.
   why: the chart gives the server the seven `LOOP_ENGINE_VAULT_*` variables and one egress rule to the store's server pods on 8200, and `openbao-store` lets those pods in. No Secret, Role or API server egress is made for the vault. ※ [values.yaml, secretVault](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

4. The owner saves each key in `/connect` again. Keys saved in `workbench-secrets` don't move by themselves.
   expect: each `secret_ref` still reads `vault:providers/<slug>` or `vault:connectors/<slug>`, and the key is under `kv/c1/workbench/` in the store.

The way back: `secretVault.backend: k8s-secret` and `clients: []`. The keys in the store stay until the owner deletes them.

## Part 4: the harness worker on the agent box

The worker (app spec 0044) polls `loop-engine` for queued harness jobs and runs each one through acpx as the box's session user, with that user's own claude and codex logins. It reaches `loop-engine` at `https://loop-worker.apps.c1.prod.<zone>`, the chart's `workerRoute` (step 3). On c1, steps 1 to 3 are done (the owner's go of 2026-12-08); step 4 waits.

1. The owner makes the worker token, at least 32 random characters that differ from the API token, and puts it in OpenBao on the box: `secrets-store-prod put c1/loop-engine worker-token`, with the value on stdin and never as an argument, then `secrets-store-prod compare`. The owner writes the same value to `/var/lib/agent-box-harness-worker/worker-token` on the box, owned by the session user, mode `0600`.
   expect: `secrets-store-prod compare` lists `c1/loop-engine` as equal, and never prints a value.
   why: a token is a secret, so this is the owner's own, with a typed go (rule 1). Kept in OpenBao (D-0038), it comes back after `rebuild-prod` with no hand-made object in prod.

2. By pull request, in `apps/loop-engine/values.yaml`: `workerToken.enabled: true`.
   expect: after Argo CD's sync, `c1-read get externalsecret -n loop-engine loop-engine-worker-token` shows `SecretSynced`, the pod is `Running 1/1`, and its command ends with `--worker-token-env LOOP_ENGINE_WORKER_TOKEN`.
   why: the chart makes ExternalSecret `loop-engine-worker-token` (`creationPolicy: Owner`), which reads property `worker-token` of `c1/loop-engine` only into key `worker-token`, and the server container alone gets `LOOP_ENGINE_WORKER_TOKEN` from it, which reaches only the worker routes. The chart refuses the API token's property and its own Secrets as the source, so the worker token never equals the API token. If the property is missing, the ExternalSecret is not Ready and the pod waits in `CreateContainerConfigError`, so do step 1 first. ※ [values.yaml, workerToken](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

3. By pull request, in `apps/loop-engine/values.yaml`: `workerRoute.enabled: true` (the chart refuses it while `workerToken.enabled` is false).
   expect: after Argo CD's sync, `c1-read get httproute,ciliumnetworkpolicy -n loop-engine` lists `loop-engine-worker` and `loop-engine-gateway-ingress`, the route's `Accepted` and `ResolvedRefs` conditions are `True`, and from the agent box `curl -sS https://loop-worker.apps.c1.prod.<zone>/healthz` answers `{"status": "ok", "live_enabled": true}` with the certificate verified. `curl -sS -o /dev/null -w '%{http_code}' https://loop-worker.apps.c1.prod.<zone>/runs` answers `404` from the Gateway, as does every path but the two below.
   why: the route takes `POST` under `/workbench/harness` (a PathPrefix matches whole path segments: `/workbench/harness/` and below, never `/workbench/harnessx`) and `GET /healthz` exactly, on the Gateway's `https` listener only. `/workbench/secrets`, `/workbench/boxes`, `/runs` and every admin path find no route, so they stay inside the cluster. There is no http route and no redirect, so a token sent over plain http gets nothing back. `serve` still asks a bearer token on every harness path, and the worker token reaches only the four worker `POST`s. The name is under the lab's wildcard `*.apps.c1.prod.<zone>`: Unbound's wildcard override and the tailnet's split-DNS entry `c1.prod` resolve it, and the Gateway's wildcard certificate covers it, so no DNS, tailnet or certificate change is needed. A CiliumNetworkPolicy lets the Gateway's reserved `ingress` identity reach port 8090, as hub-mcp's does. ※ [values.yaml, workerRoute](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

4. In the box's private inventory: `agent_box_harness_worker_enabled: true` and `agent_box_harness_worker_hub_url: https://loop-worker.apps.c1.prod.<zone>`. Then apply the `agent_box` role from the controller, or run `box-apply` once an approval line covers the change, since the role is one of the box's limits.
   expect: `systemctl status central-hub-harness-worker` is `active (running)`, and the worker shows online in `/connect`.
   Check `systemctl is-active central-hub-studio-worker` and confirm the worker with the `-studio` suffix accepts an Antigravity Studio job. Both services share the token. Each Studio start clears `/tmp/wt-studio` and `/tmp/studio-bare.git` inside the service’s private `/tmp` and creates `feat/studio-edit` at the pinned commit. Publish work before restarting. To stop only Studio, set `agent_box_studio_worker_enabled: false` and reapply. ※ [Studio unit](../../hosts/ansible/roles/agent_box/templates/central-hub-studio-worker.service.j2)
   The system worker appends `antigravity,claude-code,codex` to the inventory harness list and removes duplicates. Set `agent_box_harness_worker_extra_harnesses: []` to use only the base list.
   The worker sends pack telemetry to `/workbench/harness/packs/telemetry` by default. To disable it, set `agent_box_harness_worker_push_pack_telemetry: false` and reapply the role.
   why: the unit runs `python3 -m loop_engine worker` from a root-owned clone at the pinned commit, as the session user, with `NoNewPrivileges`, `PrivateTmp` and `ProtectSystem=strict`. It may write only its own folder and the session user's home. Without the token file it doesn't start. ※ [central-hub-harness-worker.service.j2](../../hosts/ansible/roles/agent_box/templates/central-hub-harness-worker.service.j2)

The way back: `agent_box_harness_worker_enabled: false` stops and disables both system workers on the next apply. Then set `workerRoute.enabled: false` (Argo CD prunes the route and the Gateway's ingress), then `workerToken.enabled: false` (Argo CD prunes the ExternalSecret, and its owned Secret goes with it). Deleting the `worker-token` property from OpenBao is a delete in prod, so it needs the owner's typed go (rule 1).

## Part 5: live agent boxes

1. By pull request: in `apps/loop-engine/values.yaml`, `liveBoxes.enabled: true` and `liveBoxes.image`, pinned by digest (`name@sha256:<64 hex>`); in `root/values.yaml`, add `hub-agents` to `c1Project.extraNamespaces`. The test refuses either without the other, and the chart refuses the switch without a pinned image.
   expect: after Argo CD's sync, `c1-read get ns hub-agents --show-labels` shows `pod-security.kubernetes.io/enforce=restricted`, `c1-read get role,rolebinding -n hub-agents` lists `loop-engine-boxes` twice, and the pod's log has `loop-engine serve: agent boxes live on c1, namespace hub-agents`.
   why: `serve --allow-live-boxes` applies an agent's hardened Job and default-deny NetworkPolicy in `hub-agents` (app spec 0046). The Role there allows only `create`, `get`, `list`, `watch` and `delete` on Jobs and NetworkPolicies, `get`, `list` and `watch` on pods, `get` on `pods/log` and `create` on `pods/exec`. Without box tokens (step 4) it grants no Secret; it never grants a pod `create` or anything cluster-wide. No ClusterSecretStore lets `hub-agents` in, and `test_secret_store_conditions.sh` checks that. ※ [values.yaml, liveBoxes](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

2. Launch a dry-run box from the web app's agent page first, then a live one.
   expect: the dry run applies nothing; the live box's Job and NetworkPolicy appear in `c1-read get jobs,networkpolicy -n hub-agents`, and stopping it removes both.

3. Know what the image does. `liveBoxes.image` reaches `serve` as `LOOP_ENGINE_BOX_IMAGE`, and every box without a template runs it. On c1 it is the stock Python image and digest `serve` already runs, so no new image is pulled and the app's pinned-image check passes. The app's Job runs the argv `["sleep", "1800"]` (app spec 0050), so the box's pod stays `Running` for the terminal until its 30-minute deadline.
   expect: `c1-read get pods -n hub-agents` shows the box's pod `Running`, not `Completed` or `ErrImagePull`, and `c1-read get networkpolicy -n hub-agents -o yaml` shows its egress rule naming namespace `loop-engine`.
   why: the chart sets `LOOP_ENGINE_NAMESPACE` to its own release namespace, which the box's `HUB_LOOP_ENGINE_URL` and egress rule name. loop-engine's own NetworkPolicy admits `hub-agents`' `hub-agent-box` pods on 8090. A box built from a box template on the agents page runs that template's own digest-pinned image, command, bounds and egress policy instead, and an `https_allowlist` template lets it reach public HTTPS ([D-0014](../decisions/0014-run-live-agent-boxes-in-their-own-restricted-hub-agents-namespace.md)).

4. Box tokens (app spec 0058). By pull request, in `apps/loop-engine/values.yaml`: `liveBoxes.boxTokens: true`. The chart refuses it without `liveBoxes.enabled: true`.
   expect: after Argo CD's sync, the pod's env has `LOOP_ENGINE_BOX_TOKENS=1`, `c1-read get role -n hub-agents loop-engine-boxes -o yaml` has one more rule, `create` and `delete` on `secrets`, and the log's agent boxes line says `box tokens on (1800 s)`. A live box's lifecycle shows `box token minted`, `c1-read get secret -n hub-agents` lists its `<job>-token`, and stopping the box removes it.
   why: a live launch mints the box's own token and makes an immutable Secret `<job>-token` with it, mounted read-only in the box, so the box can post its heartbeat and its own lines; stop deletes it. `serve` only creates and deletes them, so the rule has no `get`, `list` or `watch`, and RBAC can't bound `create` by name. The key is derived from `api-token`, so no new secret is stored. This loosens [D-0014](../decisions/0014-run-live-agent-boxes-in-their-own-restricted-hub-agents-namespace.md) rule 2 (no Secret in the Role). No ClusterSecretStore lets `hub-agents` in, still. ※ [values.yaml, liveBoxes](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

5. The box terminal (app spec 0058). By pull request: `liveBoxes.tty: k8s`. The chart takes `off` or `k8s` only, `k8s` only with live boxes; the app's `local`, a shell on loop-engine's own pod, is refused.
   expect: after Argo CD's sync, the pod's env has `LOOP_ENGINE_BOX_TTY=k8s` and the log's agent boxes line ends `terminal k8s; watch sidecar off`. Opening a running live box's terminal in the web app gives a shell as uid 1000.
   why: the terminal is the box pod's `exec` with stdin and a tty, which the Role already grants (`create` on `pods/exec`), so no rule changes. The watch relay would need `pods/portforward`, which is not granted, so it answers `unreachable`. The way back: `liveBoxes.tty: off`.

The way back: `liveBoxes.boxTokens: false` and `liveBoxes.tty: off` drop the variables and the Secret rule. A box token Secret left in `hub-agents` goes with its box. `liveBoxes.enabled: false` stops new live launches. Argo CD then prunes the Role, its binding and the namespace, along with any box still in it. Deleting a namespace is a delete in prod, so do this only with the owner's typed go (rule 1). Remove `hub-agents` from `extraNamespaces` after that.

## Part 6: the loop scheduler

The scheduler (app spec 0047) starts each enabled trigger in `loop.scheduled_triggers` once every `interval_seconds`, through the same dispatcher, slots and checks as `POST /runs`. A trigger's run is a dry run unless its payload says `"dry_run": false` and Part 1 is on. With the scheduler off, nothing starts on its own, and Run Now in the web app still starts a trigger's run.

1. By pull request, in `apps/loop-engine/values.yaml`: `scheduler.enabled: true`. Leave `scheduler.tickSeconds` at `30` unless there is a reason to change it; the chart takes a whole number from 1 to 3600.
   expect: after Argo CD's sync, the pod is `Running 1/1`, its command ends with `--enable-scheduler --scheduler-tick-seconds 30`, and its log has `loop-engine serve: scheduler on, a tick every 30 s`.
   why: the switch adds the two flags to `serve` and nothing else: no new object, variable, Secret or egress. `facts-db`'s `files/loop-schema.sql` already makes the table, and `facts_loader` (or `loop_app`) may read, add, change and delete its rows. ※ [values.yaml, scheduler](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

2. Make one trigger in the web app's loops page, on a graph from the pinned commit's `graphs/`, with the shortest interval (60 seconds), and enable it.
   expect: within one interval and a tick, the trigger's last run shows a run id that starts with its `sch-` id, the run appears in the runs list as a dry run, and `last_error` stays empty. Disable or delete the trigger after that.
   why: a tick claims a due trigger by compare and set on `next_run_at`, so one firing starts one run, even with two ticks at once. A firing missed while the pod was down isn't repeated; the next one is an interval after the pod is back.

The way back: `scheduler.enabled: false`. The pod restarts without the flags, and no trigger fires on its own. The triggers stay in the table, so turning the scheduler back on fires every enabled one again; disable them first if they shouldn't.

## Part 7: the Paperclip adapter

1. By pull request, in `apps/loop-engine/values.yaml`: `paperclip.enabled: true`.
   expect: after Argo CD's sync, the pod's env has `LOOP_ENGINE_PAPERCLIP_ENABLED=1`, and `GET /workbench/paperclip/status` says `enabled` true and `proxy` not configured.
   why: the switch (app spec 0059) lets the `paperclip` connector's five actions run like any connector's; a write is queued for a person's approval on an approval-gated connector and refused on a read-only one. Paperclip runs on the VPS, which c1 reaches only through the vps-egress proxy; until step 2 loop-engine is given no proxy, so a call answers `egress_not_allowed`. Nothing else renders. ※ [values.yaml, paperclip](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

2. The proxy. First the root's `vpsEgressEnabled: true` with vps-egress's `authKey.confirmed: true` (after the owner's tailnet policy apply and the auth key in `c1/vps-egress-authkey`), and the VPS's tailnet name (its MagicDNS name, never a `100.x` address) in the prod inventory as `k8s_gitops_source_vps_egress_host`, applied with `c1-ansible apply gitops <id>`; the VPS's Paperclip must allow that name too (`vps-apply host`, which reads it from `tailscale status --self --json`). With both set, the root passes `vpsEgress.enabled: true` to loop-engine and central-hub-app (its `switchAllParameters`); their own values files keep `false`, so a cluster with no `vpsEgressHost` (dev) renders them as before. All of it is on c1 since 2026-12-08.
   expect: after Argo CD's sync, the pod's env has `LOOP_ENGINE_VPS_EGRESS_PROXY=http://vps-egress.vps-egress.svc.cluster.local:1056` and `LOOP_ENGINE_VPS_EGRESS_HOSTS` with the VPS's tailnet name, `GET /workbench/paperclip/status` says `proxy` configured, and a read action on a `paperclip` connector at `http://<tailnet name>:3100` answers 200, not `egress_not_allowed` and not 403.
   why: the root passes `vpsEgressHost` to both charts as `vpsEgress.host` and, with `vpsEgressEnabled`, the switch, which adds the two variables and one egress rule to the vps-egress pods on 1056; vps-egress's `allowedClients` already lists `loop-engine`, and the test refuses the switch without it. The chart refuses a host that is an IP (the app refuses address literals) and a proxy URL in the short `.svc` form (the app accepts only `.svc.cluster.local`). ※ [values.yaml, vpsEgress](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

The way back: the root's `vpsEgressEnabled: false` removes the proxy's Application and stops passing `vpsEgress.enabled` to both clients, and a call answers `egress_not_allowed` again. `paperclip.enabled: false`; every Paperclip action then answers `paperclip_disabled`.

## Part 8: the run limit

1. By pull request, in `apps/loop-engine/values.yaml`: `maxConcurrentRuns`, a whole number from 1 to 64 (the app's own ceiling). It is `8` on c1.
   expect: after Argo CD's sync, the pod's command has `--max-concurrent-runs 8`, and its log's listening line says `at most 8 at once`.
   why: `POST /runs` and the scheduler share these slots; a run asked for with every slot busy is refused (`429`). 8 is also `serve`'s own default (app `dispatch.py`). One pod (`replicas: 1`, `Recreate`) keeps the limit a real one. More runs at once use more of the pod's memory (`resources.run`), so watch the pod after raising it.

The way back: set it lower; a running run is not stopped.

## Part 9: the starter workbench

`loop-engine seed-starter` (app spec 0053) writes the starter rows into schema `loop`: three box templates, the `jonhill90/skills` source, three providers (off, no key reference), one model on the off subscription provider, six draft agents (planner, reviewer, builder, researcher, synthesizer and operator), one scheduled trigger (off, a dry run) and four starter tasks on `/work`. Nothing it writes calls a model.

1. By pull request, in `apps/loop-engine/values.yaml`: `starterSeed.enabled: true`. It is `true` on c1 (spec 0024).
   expect: after Argo CD's sync, the pod is `Running 1/1`, and `c1-read logs -n loop-engine deploy/loop-engine -c starter-seed` shows seven lines such as `loop-engine seed-starter: workbench_agents: wrote 6, 6 present`. `/agents` lists the six agents as drafts and `/work` the four tasks. After any later restart, each line says `wrote 0`.
   why: the chart adds init container `starter-seed` after `facts-pgpass`, with `serve`'s image, user, code, DSN and password file and no API token. It runs `seed-starter --pg-dsn-env LOOP_ENGINE_PG_DSN` before `serve` starts. Each row is `INSERT ... ON CONFLICT DO NOTHING` in one transaction, so a second start writes nothing and an admin's edits stay. `facts-db`'s `files/loop-schema.sql` already grants `facts_loader` (and `loop_app`) `INSERT` on every table it writes. ※ [values.yaml, starterSeed](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

2. Know what a delete does. A starter agent, provider, model, template, source or trigger that an admin deletes comes back at the next pod start, as the seed finds it missing. Disable or edit a starter row rather than delete it. To delete one for good, set `starterSeed.enabled: false` first.

The way back: `starterSeed.enabled: false`. The init container goes, and the rows it wrote stay until an admin changes them.

## Part 10: local GPU server (embeddings and System-1)

`localLlm` wires `loop-engine` (`serve` only; never `starter-seed`, `fetch`, or `rag-sync`) to the local GPU server's Hybrid Dense Embeddings (`:8080/v1`) and System-1 Pre-Triage (`:8082`) endpoints. `localLlm.enabled` stays `false` in `apps/loop-engine/values.yaml` so standalone and dev renders stay clean; the root chart turns it on via `switchAllParameters` only when both `localLlmEnabled: true` and `localLlmCidr` (set by Ansible from `k8s_gitops_source_local_llm_cidr`) are set.

1. Seed OpenBao + SOPS first (owner-gated, rule 1). On the agent box, pipe the local GPU server's API key on stdin into OpenBao (never as an argument or printed to stdout): `secrets-store-prod put c1/loop-engine local-llm-api-key`, then verify with `secrets-store-prod compare`.
   expect: `compare` reports `c1/loop-engine` equal in SOPS and OpenBao, and prints no value.
   why: `ExternalSecret/loop-engine-local-llm` mounts the key non-optionally (`0400`, read-only) at `/var/run/loop-engine/local-llm/api-key`; if the property is missing when `localLlm` activates, the ExternalSecret stays not Ready and the new pod waits.

2. Activate via private inventory and `gitops` apply. Add `k8s_gitops_source_local_llm_cidr: "<local-llm-ip>/32"` (an IPv4 `/32` CIDR) to the private prod inventory and run `c1-ansible apply gitops <clearance-id>`.
   expect: Argo CD reconciles `Application/c1` -> `Application/loop-engine`, `c1-read get externalsecret,networkpolicy -n loop-engine` shows `ExternalSecret/loop-engine-local-llm` `SecretSynced` and `NetworkPolicy/loop-engine-local-llm`, and `Deployment/loop-engine` is `Running 1/1` with `HUB_EMBEDDINGS_URL`, `HUB_EMBEDDINGS_API_KEY_FILE`, `HUB_SYSTEM1_URL`, `HUB_SYSTEM1_API_KEY_FILE`, and `HUB_SYSTEM1_POLICY_MODE` (`advisory`).
   why: `k8s_gitops` passes `localLlmCidr` to the root Application; the root passes `localLlm.cidr` and `localLlm.enabled: true` to `loop-engine`, keeping the private host IP out of git (`CLAUDE.md` rule 4). Dedicated `NetworkPolicy/loop-engine-local-llm` selects only `app.kubernetes.io/name: loop-engine` on TCP `8080` and `8082` to `localLlm.cidr`, leaving `NetworkPolicy/loop-engine` intact and keeping `rag-sync` pods isolated from the GPU host. ※ [values.yaml, localLlm](../../hosts/kubernetes/home/c1/apps/loop-engine/values.yaml)

The way back: remove `k8s_gitops_source_local_llm_cidr` from the private inventory and run `c1-ansible apply gitops <clearance-id>` (or set `localLlmEnabled: false` in `root/values.yaml`). Argo CD prunes `ExternalSecret/loop-engine-local-llm` and `NetworkPolicy/loop-engine-local-llm`. Deleting `local-llm-api-key` from OpenBao is a delete in prod and needs the owner's typed go (rule 1).

## If it fails

- The pod waits in `Init` or `ContainerCreating`: an ExternalSecret can't read its property. Read `c1-read describe externalsecret -n loop-engine` (or `-n facts-db`) and check the property's name in the store.
- The loop-schema Job fails: `c1-read logs -n facts-db job/facts-db-loop-schema`. The run is one transaction, so a failure changes nothing; `loop_app holds a privilege on schema public` means a grant on a `public` table to PUBLIC or to `loop_app` that must go first.
- The vault's pod log says `the secret vault:` and the pod restarts: the server could not read its ServiceAccount token or reach the API server. Check `c1-read get pod -n loop-engine -o yaml` for `automountServiceAccountToken: true`, and that the CiliumNetworkPolicy `loop-engine-kube-apiserver` exists.
- The pod restarts with `--worker-token-env` or `the agent boxes:` in its log: Secret `loop-engine-worker-token` or its key `worker-token` is missing, or the API server isn't reachable. Check `c1-read get secret -n loop-engine` and the CiliumNetworkPolicy `loop-engine-kube-apiserver`.
- The pod restarts with `--enable-scheduler` or `--scheduler-tick-seconds` in its log: `serve` refused the flags. The scheduler needs `--graphs-dir`, which the chart always passes, and a tick from 1 to 3600 seconds. A trigger that never fires but shows `last_error` was refused by the dispatcher, for example with every slot busy or a graph the pinned commit lacks.
- The worker's calls answer `404` from the Gateway: the path or method is not one the route takes (only `POST /workbench/harness/...` and `GET /healthz`), or the route is not `Accepted`; read `c1-read get httproute -n loop-engine loop-engine-worker -o yaml`. A `401` or `403` comes from `serve`: the worker token doesn't match the Secret, or the call is not one of the four worker routes.
- The worker's calls time out: check `c1-read get ciliumnetworkpolicy -n loop-engine loop-engine-gateway-ingress`, and that the box reaches the Gateway on 443 at all (`curl https://hub.<zone>/` from the box).
- `central-hub-harness-worker` keeps restarting: `journalctl -u central-hub-harness-worker` names the cause without the token. Usually the token file is readable by group or others, or the hub URL isn't https.
- The pod stops in `Init:Error` or `Init:CrashLoopBackOff` at `starter-seed`: `c1-read logs -n loop-engine deploy/loop-engine -c starter-seed` names the cause without the DSN. `the database has no schema loop tables for the seed` means schema `loop` lacks a table (check the loop-schema Job), and `SQLSTATE 42501` means the role lacks a grant. Nothing was written. Set `starterSeed.enabled: false` to start `serve` without it.
- A live run fails at its first model call: the workbench provider's `secret_ref` doesn't match a mounted file (`openbao:<key>/<property>`, with each `/` of the path as `__` in `secretKey`), or the provider's address is not public HTTPS.
