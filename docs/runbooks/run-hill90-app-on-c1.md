---
title: Run hill90-app on c1
status: draft
kind: manual
trigger: when the app's commit changes, after a c1 rebuild, or when the app does not start
runner: an agent on the agent box, with the owner's say for any apply
outcome: the hill90-app UI answers on its Gateway name, signs in through the lab's Keycloak, and talks to its API and database
needs: the agent box's read-only c1 account (c1-read); c1's Argo CD reading central-hub main; realm lab with client hill90-app
private-values: [k8s_gateway_zone]
files: [docs/specs/2026-11-hill90-app-on-c1.md, docs/specs/2026-11-hill90-knowledge-on-c1.md, docs/specs/2026-11-hill90-model-router-on-c1.md, docs/specs/2026-11-hill90-s3-on-c1.md, hosts/kubernetes/home/c1/apps/hill90-app/, hosts/kubernetes/home/c1/root/values.yaml, hosts/kubernetes/home/c1/apps/gateway/values.yaml, hosts/ansible/roles/k8s_identity/]
last-tested: never, written with the change before its first sync
superseded-by:
---

# Run hill90-app on c1

hill90-app (public repository `jonhill90/hill90-app`) is the owner's earlier agent platform. On c1 it runs three pods in namespace `hill90-app` (Argo CD app `hill90-app`): a Postgres 16 for its own data, the API, and the UI. Each of the API and the UI has an init container that fetches the commit named in `apps/hill90-app/values.yaml` (`source.commit`, a full sha) by git, runs `npm ci` and the build, and the app container runs the output; there is no image of its own, the same way as the Central Hub app ([run-the-central-hub-app-on-c1.md](run-the-central-hub-app-on-c1.md)). Name: `hill90.apps.c1.prod.<zone>` (gateway route key `hill90`).

What runs and what does not: the UI, the API, Postgres and the knowledge manager (a second container in the API's pod, with its own pgvector Postgres `hill90-app-akmdb`; spec `2026-11-hill90-knowledge-on-c1`) and the model router (a third container there; no LiteLLM behind it yet) and the MCP gateway (a stub in the app's code). LiteLLM (blocked by STD-0006), the agent runtime, the CLI and the Discord bridge are not on c1, so pages that need them (chat, agents that start containers, knowledge search) show errors. Not tested when this was written.

Sign-in: realm lab's client `hill90-app` (confidential). The API authorises on client roles, so the client has roles `admin` and `user`, and group `lab-admins` gets both and `lab-viewers` gets `user`. The client secret reaches the namespace as Secret `hill90-app-sso` and the realm address and origin as `hill90-app-oidc` (the identity role, as for the Central Hub app, [sign-in-to-the-central-hub-app-with-keycloak.md](sign-in-to-the-central-hub-app-with-keycloak.md)). Until they exist a stand-in answers 503 and `/api/health` 200.

## Steps

1. Add the client to the live realm without ending any session, from the agent box: `c1-ansible check clients`, then `c1-ansible apply clients <clearance id>`. The wrapper's client list (`hosts/ansible/roles/agent_box/files/c1-ansible.sh`, `fixed_json`) must name `hill90-app`; that file is a box limit, so it is its own change and installs only on the reviewer's digest pass (D-0044). The run creates the client, makes its roles `admin` and `user` and gives them to the groups (`lab-admins` both, `lab-viewers` `user`) in place, because the realm import that carries them never runs on a live realm. The `secrets` tag adds `HILL90_APP_CLIENT_SECRET` to the box's `identity.env` if it is missing; then run `secrets-store put-apps`.
   expect: `client hill90-app: ok`, a `roles ok: ... created, ... mapped` line and `failed=0`; Secrets `hill90-app-sso` and `hill90-app-oidc` exist (`c1-read get externalsecrets -n hill90-app`).
2. After Argo CD syncs, read the pods: `c1-read -n hill90-app get pods`, then `c1-read -n hill90-app logs deploy/hill90-app-api -c build --tail=3` and the same for `hill90-app-ui`.
   expect: `hill90-app-db-0`, the API and the UI `Running 1/1`; the build logs end with `built api <sha>` and `built ui <sha>`.
3. Open `https://hill90.apps.c1.prod.<zone>/` from the lab network or the tailnet and sign in with a lab account.
   expect: the app's dashboard; `curl -s https://hill90.apps.c1.prod.<zone>/api/health` answers 200.

## If it fails

- Build init container `OOMKilled`: raise `resources.build.limits.memory` in values; the worker has about 5 GiB free, check `c1-read top nodes`.
- API crash loop: `c1-read -n hill90-app logs deploy/hill90-app-api --tail=30`; a `[startup]` line names the cause (database, migrations).
- Keycloak says "Invalid parameter: redirect_uri": the client is not in the realm yet; run step 1.
- Signed in, API answers 403: the token has no client role `admin` or `user` for client `hill90-app`. Check that the step 1 run printed its `roles ok` line, that the account is in `lab-admins` or `lab-viewers`, and that the API container has `KEYCLOAK_CLIENT_ID=hill90-app` (`c1-read -n hill90-app get deploy hill90-app-api -o yaml`).

## The knowledge manager

- State: `c1-read -n hill90-app get pods` shows the API pod `2/2` and `hill90-app-akmdb-0` `1/1`; `c1-read -n hill90-app logs deploy/hill90-app-api -c build-knowledge --tail=3` ends with `built knowledge <sha>`; `c1-read -n hill90-app logs deploy/hill90-app-api -c knowledge --tail=20` shows it serving on its port.
- Embeddings are skipped until a model router and a provider key exist (`No embedding credentials configured`); full-text search works without them.
- Knowledge container crash loop: read its log. `database_url` or connection errors mean `hill90-app-akmdb-0` is not Ready yet (it retries). A failed `CREATE EXTENSION` means the database image is not the pgvector one.
- Build init `build-knowledge` fails on a wheel: the lockfile of the pinned commit asks for something without a Linux wheel; the image has no compiler by design.

## The model router

- A third container in the API's pod (`model-router`, spec `2026-11-hill90-model-router-on-c1`). State: the API pod shows `3/3`; `c1-read -n hill90-app logs deploy/hill90-app-api -c build-ai --tail=3` ends with `built model-router <sha>`; `c1-read -n hill90-app logs deploy/hill90-app-api -c model-router --tail=20` shows it serving on port 8000.
- LiteLLM is not deployed, so no model answers and `/health/ready` on the router reports `litellm_unreachable`. That is expected until LiteLLM and a provider key exist; the provider key is the owner's, added in the app's Connections page.
- Crash loop with a `DATABASE_URL` or table error: the API has not finished its migrations yet; the container retries.

## S3 (Garage)

- Two more containers in the API's pod, `s3` (Garage) and `s3-setup` (spec `2026-11-hill90-s3-on-c1`); state: the API pod shows `5/5`; `c1-read -n hill90-app logs deploy/hill90-app-api -c s3-setup` shows `layout applied`, `key imported` and `bucket created` lines (later lines are quiet; it rechecks every five minutes).
- `garage setup waiting: ...` lines repeat while Garage starts; if they never stop, read `-c s3`: a refused secret file means `/state/garage-rpc` is not mode 0600 or not owned by the pod's user.
- The app's own variable names are `MINIO_*`; they point at Garage.

## The MCP gateway

- One more container in the API's pod (`mcp-gateway`, spec `2026-11-hill90-mcp-gateway-on-c1`), from hill90-app's `services/mcp`, which at the pinned commit is a stub (`/health` and `/me`). State: `c1-read -n hill90-app logs deploy/hill90-app-api -c build-mcp --tail=3` ends with `built mcp-gateway <sha>`; `-c mcp-gateway --tail=20` shows it serving on port 8001. The UI reaches it through the API's Service port `mcp`.
- It waits for the issuer file of Secret `hill90-app-oidc`, so after a rebuild it starts when the identity stage has run.
- LiteLLM stays off c1: it fails STD-0006 rule 2 (paid Enterprise tier). Options for whenever Chat comes back: list it in `foss-exceptions.yaml` as pending (owner-only), or write a small OpenAI-compatible forwarder.

## The dashboard's System Health

- The panel asks four services for health from the UI pod: the API, the model router (the API's Service port `model-router`, 8000), Keycloak (its Service without the realm path, plus the realm name) and the MCP gateway (port `mcp`). All four are values the chart sets for the UI (`AI_URL`, `KEYCLOAK_INTERNAL_URL`, `KC_REALM`, `MCP_URL`); with any one unset the app falls back to `localhost` or realm `platform` and the panel shows it down.

## Take it off

Delete `apps/hill90-app/`, its entry in `root/values.yaml` and its route in `apps/gateway/values.yaml`; delete namespace `hill90-app` with the owner's say (it holds the Postgres volume, lab data only).
