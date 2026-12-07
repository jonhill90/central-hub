---
title: Close the post-deploy audit's central-hub items, with figures at 13 px or more and live counts, the remaining doc fixes, a real OpenBao in CI, and c1's apps rolled to 374f43ca on an idempotent loop schema
status: proposed
date: 2026-12-06
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Close the post-deploy audit's central-hub items, with figures at 13 px or more and live counts, the remaining doc fixes, a real OpenBao in CI, and c1's apps rolled to 374f43ca on an idempotent loop schema

## What and why

A read-only audit on 2026-12-06, after central-hub `ab62723d` and central-hub-app `374f43ca`, left these items open in this repository. Each is closed here with a check that fails if it comes back. It serves the PRD's goal that a reader can trust the docs and figures, and AGENTS.md rule 7 (each change ships on its own path).

1. **Figures (`SVG-STYLE`, `SVG-COUNTS`, `SVG-LAB-OVERVIEW`, `SVG-C1-DATA`, `SVG-ARGO-ANSIBLE`, `SVG-KEYCLOAK-REALMS`, `SVG-RUNTIME`).** `docs/reference/images/build.py` drew connector labels at 12.5 px (`T_PILL`), so five of the seven figures had 1 to 11 text runs under the 13 px floor. `T_PILL` is now 13, and the build fails when any `font-size` in any drawn SVG is under `MIN_TEXT_PX` (13), with or without `--check`. The runtime figure and the canonical counts follow central-hub-app at `374f43ca`, the commit c1 pins after part 4: 19 loop definitions (12 delivery, 7 operational), hub-mcp's 29 tools (18 read, 11 admin-gated), 13 pages and a `/dictionary` of 2,449 cards (1,453 words and 996 PDF terms). D-0069 (proposed) says 19 too, so the count guard passes.
2. **Docs (`DOC-C03`, `DOC-C17`, `DOC-C24`, `DOC-C28`, `DOC-MERMAID-GLOSSARY-CONCEPTS`).**
   - Proposed D-0010 says the OpenBao vault backend is built: the app's `secret_vault.py` has had `openbao` since spec 0045, and this repository's chart can turn it on since spec 0015. What remains is the owner's go to set `secretVault.backend: openbao` on c1. It stays `proposed`.
   - `run-loop-engine-on-c1.md`'s `last-tested` says which parts c1's values turned on with the owner's go, that no receipt of them is recorded, which parts never ran on c1, and what CI rehearses, so it no longer reads `never` for steps that are live. It stays `draft`.
   - `docs/glossary.md` takes the app glossary's preferred words for the shared runtime: loop graph (operational graph admitted), run (loop admitted, in the app's sense), plus operational loop, loop definition, topology, receipt, task graph, runtime fact, subscription harness, agent box, live box, connector, vault, workerRoute and visual dictionary. It also carries the app glossary's concept map, byte for byte, as a GitHub-rendered `flowchart` with quoted labels and no HTML.
3. **OpenBao and Traefik (`INFRA-BAO-BACKEND`, `INFRA-BAO-ROUTE`, `INFRA-VPS-TRAEFIK-COMPARE`).**
   - `.github/hosts-check/tests/test_openbao_container.sh`, `run.sh openbao` and a new `openbao-smoke` job in `.github/workflows/hosts.yml` run c1's own OpenBao image, by the digest `apps/openbao-store` pins, in dev TLS mode. The run gets a random root token of its own.
   - The store gets the KV v2 mount, the runbook's `loop-engine-vault` policy (read from the runbook, so the two can't drift) and a login role bound to ServiceAccount `loop-engine/loop-engine` with a 15-minute token.
   - The app's own `OpenBaoVault`, at the commit `apps/loop-engine` pins, then signs in over HTTPS against the store's CA, stores a value, reads it back and deletes it.
   - Refused: no token, another ServiceAccount's JWT, the scoped token outside its prefix (another path, the dev mount, the policy list, a new mount), no CA and an http address.
   - The login method is OpenBao's `jwt` mounted at the chart's `authMount`. With no Kubernetes API to review a token, it takes the same `{role, jwt}` login call the app makes.
   - The comparison page gets the Traefik v3 `traefik.yml` and `dynamic.yml` a move would use. `.github/docs-check/check_traefik_draft.py`, run in `front-matter`, fails if they break the Caddy layout's rules or differ from `apps.caddy`'s routes and backends.
4. **The c1 roll (`C1-PIN-ROLL-WAVES-5-8`).**
   - `apps/central-hub-app`, `apps/hub-mcp` and `apps/loop-engine` pin `f4fb05550c8582bcd3e1e07feab369d157356e03` (includes Spec 0062 on top of `374f43ca`, identical `loop-schema.sql`), as #1125 and #1128 did for earlier commits. No switch changes.
   - `apps/facts-db/files/loop-schema.sql` is the app's `services/loop-engine/sql/loop_schema.sql` at `374f43ca`, without its `BEGIN` and `COMMIT`, with this repository's grants. It adds `loop.effect_ledger`, `loop.agent_messages`, `loop.ontology_versions`, `loop.ontology_history`, `loop.connector_approvals`, `loop.runs.parent_run_id`, the `WAITING_CHILDREN` status, the `agent_message` event kind, and their indexes and triggers. Every statement is `IF NOT EXISTS`, a CHECK dropped if it exists and added again, or `OR REPLACE`.
   - facts_loader gets what the app grants it. facts_reader reads the effect ledger and the ontology history and versions, but not the runs' messages or the connector approvals: the app never grants those, and the web app reads them through loop-engine.
   - The loop-schema Job, an Argo CD `Sync` hook in wave 0, runs the file on the next facts-db sync, which this change's new ConfigMap triggers.
   - `test_facts_db_charts.sh` adds the roll c1 takes: main's file at `ab62723d` (kept as `loop-schema-ab62723d.sql`), rows in every kind of table, then the new file twice. Every row stays, and the digest, tables, triggers and grants are a new database's.

## Out of scope

- Turning on any switch: `maxConcurrentRuns` stays 2, and `secretVault.backend` stays `k8s-secret`. `workerToken`, `workerRoute`, `providerSecrets` and central-hub-app's `vpsEgress` stay off. Switches already on (`liveWorkbench`, `liveBoxes`, `scheduler`) stay as they are. The app's own off-by-default switches (Paperclip, box tokens, the terminal) get no value here.
- Accepting D-0010, D-0069 or any other record.
- The app glossary's rows that still call operational graph the platform's preferred word, and its `check_drift.py`: central-hub-app's to change.
- A Traefik container in CI: STD-0006 fails Traefik today, and the `foss` check refuses its image.
- Ordering the roll's two syncs: if loop-engine's new code starts before facts-db's sync adds the tables, it can't use them until that sync runs, and the next sync adds them.

## Acceptance criteria

### Automated

- [x] `python3 -I docs/reference/images/build.py --check`: exit 0, and no `font-size` under 13 in the seven SVGs; with `T_PILL` set back to 12.5 the build fails on five figures (2, 4, 2, 1 and 11 runs).
- [x] `.github/docs-check/run.sh guards` and `front-matter`: exit 0, with `check_traefik_draft.py` and its 13 test cases.
- [x] `test_openbao_container.sh`: PASS against OpenBao 2.7.2 (run locally with `OPENBAO_BIN`, as Docker was not running).
- [x] `test_facts_db_charts.sh` on PostgreSQL 16: the file three times, `df76f9f9`'s and `ab62723d`'s files each rolled forward twice with every row kept, `loop_app`, and the backup restore.
- [x] `test_loop_engine_chart.sh`, `test_loop_engine_openbao_vault.sh`, `test_openbao_route.sh`, `test_sso_realm.sh` and `test_realm_idps.sh`: PASS at the new pin.
- [ ] CI's `openbao-smoke` job: PASS on the pull request's head, with Docker.

### Manual (what the owner checks)

- [ ] After the merge, `c1-read get jobs -n facts-db` shows `facts-db-loop-schema` `Complete`, and loop-engine's log has its `listening` line at the new commit.
- [ ] `/loops` lists 19 loop definitions.

## Points to (read when)

- [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md), "The vault in OpenBao": read before moving the vault.
- [D-0010](../decisions/0010-keep-keys-saved-in-connect-in-a-write-only-vault-backed-by-a-kubernetes-secret-until-openbao-takes-it.md): read before accepting the vault's custody.
- [VPS proxy comparison](../reference/vps-proxy-caddy-vs-traefik-draft.md): read before choosing a proxy.

## Decision log

- 2026-12-06: this spec is `proposed`, like specs 0013 to 0017. `done` needs approval evidence (D-0016 rule 6), which no agent can give itself.
- 2026-12-06: the OpenBao test signs in through the `jwt` method, not `kubernetes`, because a runner has no Kubernetes API to review a ServiceAccount token. The app's request is the same; only the store's check differs.
- 2026-12-06: facts_reader does not get `loop.agent_messages` or `loop.connector_approvals`, following the app's own grants at `374f43ca`, which name neither for it.
