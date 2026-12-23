---
id: SPEC-0024
kind: spec
title: Seed loop-engine's starter workbench on c1 at each pod start, with the app's idempotent, keyless seed-starter
status: proposed
created: 2026-12-07
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Seed loop-engine's starter workbench on c1 at each pod start, with the app's idempotent, keyless seed-starter

## What and why

c1's web app shows an empty workbench: no agent, no task on `/work` and almost no runs. central-hub-app's spec 0053 added `loop-engine seed-starter`, which c1 already runs at the pinned commit `27eaec4e`, but nothing runs the command on c1. This change runs it from the loop-engine chart, so the starter rows exist without anyone running a command on a pod. It serves the PRD's goal of running the hub's loops on c1, and AGENTS.md rule 7 (each change ships on its own path).

1. **The switch.** `starterSeed.enabled`, a real boolean, `true` on c1. `true` adds init container `starter-seed` after `facts-pgpass`: `python -m loop_engine seed-starter --pg-dsn-env LOOP_ENGINE_PG_DSN`. It uses `serve`'s image, `workingDir`, `securityContext`, mounts, `PYTHONPATH`, DSN and `PGPASSFILE`, and never the API token. `false` adds nothing.
2. **What it writes** (`starter_seed.py` at `27eaec4e`). It writes three box templates on public images pinned by digest and the `jonhill90/skills` source at its pinned commit. It adds three providers, all off, with no `secret_ref` or `key_hint`, and one model on the off subscription provider. It adds six agents as drafts, one scheduled trigger (`enabled` false, `next_run_at` NULL, payload `dry_run` true) and four starter tasks on `/work`. A row that holds anything shaped like a key is refused before the write.
3. **Safe on every start.** Each row goes in with `INSERT ... ON CONFLICT DO NOTHING` in one transaction. A second start writes nothing, and a row an admin changed is left as it is. Exit 1 (the database refused, nothing written) keeps `serve` from starting, as `serve` itself stops without its store.
4. **Rights.** The seed connects as `factsDb.user` (`facts_loader` on c1). facts-db's `files/loop-schema.sql` already grants it `INSERT` on all seven tables, on `workbench_changes` and `work_events`, and on their sequences. The schema there is the app's at `374f43ca`, and `loop_schema.sql` is unchanged from `374f43ca` to `27eaec4e`. So facts-db and the grants don't change.
5. **No spend.** Every provider is off and keyless, the trigger is off and dry, and the agents are drafts, so nothing the seed writes calls a model. `scheduler.enabled` stays `true` as the owner set it; it starts enabled triggers only, and the starter one is not enabled.
6. **Docs.** [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md) gets Part 9 and its row in "Where c1 stands", and [Live switches and costs on c1](../reference/live-switches-and-costs.md) gets the row.

## Out of scope

- Turning on any starter provider, agent or trigger. That stays an admin's choice on `/connect`, `/agents` and `/runs`.
- Changing app spec 0053, where `serve` and `migrate` never write the starter rows. Here the chart runs the command, as an admin would.
- `vpsEgressEnabled` and giving loop-engine the vps-egress proxy (spec 0020, Out of scope).

## Acceptance criteria

### Automated

- [ ] `.github/hosts-check/tests/test_loop_engine_chart.sh`: PASS. c1's live values equal the baseline with every live switch, `starterSeed` too, set by hand. `starterSeed` off adds nothing. On adds only init container `starter-seed`, last, with `serve`'s image, `workingDir`, `securityContext`, mounts, resources and env minus `LOOP_ENGINE_API_TOKEN`. A quoted `true` or `false`, or `null`, is refused for its own reason.
- [ ] `.github/hosts-check/tests/test_loop_engine_openbao_vault.sh`: PASS, with its baseline turning `starterSeed` off.
- [ ] `.github/docs-check/run.sh front-matter`, `links`, `markdown`, `runbooks` and `guards`: exit 0.

### Manual (what the owner checks)

- [ ] After the merge and Argo CD's sync, `c1-read logs -n loop-engine deploy/loop-engine -c starter-seed` shows seven `loop-engine seed-starter:` lines, and the pod is `Running 1/1`.
- [ ] `/agents` lists the six starter agents as drafts, and `/work` shows the four starter tasks.
- [ ] After a pod restart, the same log says `wrote 0` on each line.

## Points to (read when)

- [run-loop-engine-on-c1.md](../runbooks/run-loop-engine-on-c1.md), Part 9: read before changing `starterSeed` or deleting a starter row.

## Decision log

- 2026-12-07: this spec is `proposed`, like specs 0013 to 0023. `done` needs the owner's acceptance evidence (D-0016 rule 6), which no agent can give itself.
- 2026-12-07: an init container, not a Job or an Argo CD hook. It runs from the same fetched code and password file as `serve`, at each start, and adds no object. A failed seed writes nothing (one transaction) and stops the pod, so the failure shows in Argo CD instead of hiding in a log. `starterSeed.enabled: false` is the way back.
- 2026-12-07: proven on a scratch PostgreSQL 16.16 with c1's own `files/loop-schema.sql` applied twice, the app at `27eaec4e` signing in as `facts_loader` through `PGPASSFILE`. The first run wrote 19 rows and the second wrote 0. An admin's rename was kept. The providers stayed off with no key reference, and the trigger stayed off and dry. A deleted starter agent came back on the next run, which Part 9 says.
