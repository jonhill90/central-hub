---
title: Read the fact graph from a read-only PostgreSQL 16 database in hub-mcp, and deliver the graph to hub-mcp and central-hub-app on c1
status: proposed
date: 2026-12-01
system: 8
accepted-evidence:
done-evidence:
supersedes: []
superseded-by:
---

# Read the fact graph from a read-only PostgreSQL 16 database in hub-mcp, and deliver the graph to hub-mcp and central-hub-app on c1

## What and why

`hub-mcp` reads the agents' bi-temporal fact graph from one SQLite file named in `HUB_MCP_GRAPH_DB` ([the graph read spec](0012-hub-mcp-bitemporal-graph-read.md), built in `hosts/hub-mcp/src/hub_mcp/graph.py`, which moved with the whole server to `services/mcp` of `jonhill90/central-hub-app` on 2026-12-01), and `central-hub-app` reads the same file through `HUB_FACTS_DB` (that repository's spec 0014). Neither has a graph on c1: the `hub-mcp` chart sets no `HUB_MCP_GRAPH_DB` and stays off (`hubMcpEnabled: false` in `hosts/kubernetes/home/c1/root/values.yaml`), and the `central-hub-app` chart sets no `HUB_FACTS_DB`. The graph read spec left two things for later under Out of scope: a read-only PostgreSQL reader behind the same tool contracts, and a database on c1 of its own.

This spec proposes both, in two tracks, and changes no code, chart or host:

- **Track A:** a second reader in `hub-mcp`, for a PostgreSQL 16 database named in `HUB_MCP_GRAPH_DSN`, behind the exact `graph_query` and `graph_stats` contracts of the graph read spec.
- **Track B:** how c1 will give `hub-mcp` and `central-hub-app` a graph: first, optionally, the SQLite file through the notebook checkout both pods already sync; then a PostgreSQL 16 database of its own, reachable only from those two pods, off until c1's worker has a larger disk (Phase 4B in the agents' plan) and the owner's typed go for the secrets (rule 1 of `AGENTS.md`).

Goals served: the current state and the next step are always visible (goal 7, REQ-0006), and every piece can be replaced without data loss (goal 4, REQ-0002), from the [PRD](../PRD.md). The PostgreSQL reader for `central-hub-app` is that repository's own spec (0015); this spec names only what the platform gives its pod.

## Track A: the PostgreSQL reader in hub-mcp

Nothing in this section exists yet. It is the contract the implementing change must meet; each "will" is what that change will do, and each enforcer named is the part that will enforce the rule once it is built.

### Which store, and when there is none

| `HUB_MCP_GRAPH_DB` | `HUB_MCP_GRAPH_DSN` | Both tools will |
|---|---|---|
| unset or empty | unset or empty | answer `{"available": false, "reason": "..."}` and raise nothing, as today |
| set | unset or empty | read the SQLite file exactly as `graph.py` does today |
| unset or empty | set | read the PostgreSQL database the DSN names |
| set | set | refuse with an error that names both variables and asks for one; neither store will be opened |

- The DSN will be a libpq connection string (`host=... dbname=... user=... sslmode=...`) with no password in it. The password will come from a libpq password file the deployer mounts, named in `PGPASSFILE`, so the DSN in the pod's environment will hold no secret.
- An unreachable server, a refused sign-in, a failed TLS check and a timeout will each be an error, never `available: false`: a configured store that does not answer is broken, not absent (the graph read spec's decision log, 2026-12-01).
- No reason or error will contain the DSN, the host, the port, the user, the password, the password file's path or the driver's own message text, which for a refused connection names the server's address. The reader will catch the driver's errors and raise fixed messages instead (for example "the graph database cannot be reached", "the graph database refused the query"). The test that will prove it is listed under Acceptance criteria.

### The same two tools, unchanged

`graph_query` and `graph_stats` will keep every parameter, bound, order and answer field of the graph read spec, whichever store is read:

- `subject` and `predicate` 1 to 256 characters with no NUL; `valid_at` and `recorded_at` ISO 8601 with whole seconds and `Z` or `+HH:MM`/`-HH:MM`, normalised to UTC `YYYY-MM-DDTHH:MM:SSZ`; `min_trust` one of the four grades; `limit` an integer from 1 to 200, a boolean refused. The checks will be the ones `graph.py` already runs, before any store is opened.
- **G3**, world time: `valid_from <= valid_at AND (valid_to IS NULL OR valid_to > valid_at)`; system time: `recorded_at <= recorded_at AND (superseded_at IS NULL OR superseded_at > recorded_at)`; with neither given, `recorded_at` defaults to the current UTC time. The reader will only compare these columns; closing a replaced fact in both ranges stays the loader's rule.
- **G4**: the statement will join `facts` to `evidence` with an `INNER JOIN`, so a fact whose evidence row is missing will never be returned. In PostgreSQL the `REFERENCES evidence` constraint is always on, so the database itself will refuse such a row on write; the inner join stays, so both stores answer the same way.
- **G5**: the `CHECK` on `facts.trust_grade`, which PostgreSQL enforces on every write, keeps the four grades; the reader will rank with those four values only (`measured_live > sourced > inferred > not_tested`), filter with `min_trust`, and order by grade first, then `subject_id`, `predicate`, `valid_from`, `recorded_at` and `fact_id`, with the limit applied after that order.
- Answers: `{"available": true, "filters": {...}, "limit": n, "count": n, "truncated": bool, "facts": [...]}` and the `graph_stats` counts with all four grades in `by_trust`, byte for byte the same fields as the SQLite reader.
- Schema check: before reading, the reader will look up the three tables and their columns in `information_schema.columns` for the connection's schema, and refuse with an error naming the first missing table or column, as `check_schema` does for SQLite.

### Read-only, and who enforces it

Each layer will stop something the others do not, so none is the only guard:

| Rule | Enforced by |
|---|---|
| The reader's role can only read the three tables | the database: role `facts_reader` will have `CONNECT` on the database, `USAGE` on its schema and `SELECT` on `entities`, `evidence` and `facts`, and no other privilege; `TEMPORARY` on the database will be revoked from `PUBLIC`, so the role cannot make a temporary table either |
| Every transaction starts read-only | the database: `ALTER ROLE facts_reader SET default_transaction_read_only = on`; and the reader: it will pass the same setting in the connection's `options` and open each transaction with `BEGIN READ ONLY` (psycopg's `read_only` connection attribute). A session can turn `default_transaction_read_only` off again, so the grant above is the guard that holds against a reader bug |
| No statement runs longer than 5 seconds | the database: `ALTER ROLE facts_reader SET statement_timeout = '5s'`; and the reader: `statement_timeout=5000` in the connection's `options`, plus a 5-second `connect_timeout` |
| No caller-written SQL | the reader: one fixed statement per tool, every caller value passed as a bound parameter with psycopg's `%s` placeholder, each placeholder cast to its type (`%s::text`, `%s::integer`) so PostgreSQL knows the type of a NULL; no value is ever joined into the statement's text. `x' OR '1'='1` and `x'; DROP TABLE facts; --` will be compared as data and match nothing |
| The server is who it says it is | libpq: `sslmode=verify-full` with `sslrootcert` naming the lab CA's `ca.crt` on c1, so a wrong certificate or host name fails the connection. Local tests may set `sslmode=disable` against a throwaway server on loopback; the reader will not force a mode, the DSN chooses it |
| Each call is short-lived | the reader: a new connection per call, closed when the call ends, as the SQLite reader does; no pool |
| `hub-mcp` stays read-only ([D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md) rule 21) | the chart: the pod will get only `facts_reader`'s password file, never the loader's or the database owner's |

### The driver: psycopg 3 (STD-0006, STD-0003)

Read on 2026-12-01 from PyPI's JSON API and GitHub's API:

| Driver | Version, release date | Licence | Paid edition | Fit for `hub-mcp` |
|---|---|---|---|---|
| `psycopg` (pure Python) | 3.3.9, 2026-11-12, 19 days old; newest release | `LGPL-3.0-only` (PyPI `license_expression`; `LICENSE.txt` in `psycopg/psycopg` is the GNU LGPL v3) | none found: the README and PyPI project links name a funding page and no paid edition, plan or hosted-only feature | **chosen**: a synchronous API, so the two tools stay plain `def` functions as the other four are in `server.py` |
| `psycopg-binary` | 3.3.9, 2026-11-12, the same release | `LGPL-3.0-only` | the same project | **chosen with it**: the chart installs wheels only into the stock `python:3.12.12-slim-bookworm` image, which installs no `libpq` package of its own `[inferred, not tested]`, so the reader will need the self-contained wheel |
| `asyncpg` | 0.32.0, 2026-10-06, 56 days old | `Apache-2.0` (PyPI and `MagicStack/asyncpg`'s `LICENSE`) | none found | not chosen: asyncio only, so each synchronous tool would have to run its own event loop |
| `pg8000` | 1.31.7, 2026-11-29, 2 days old | `BSD-3-Clause` (PyPI classifier) | none found | not chosen now: STD-0003 rule 1 would pin an older release; kept as the exit path if the bundled native libraries of `psycopg-binary` become a problem |

- `psycopg-binary` 3.3.9 publishes `cp312` wheels for `manylinux2014_x86_64` and `manylinux_2_28_aarch64` (PyPI's file list). Its `cp312 manylinux2014_x86_64` wheel bundles, under `psycopg_binary.libs/`, `libpq.so.5.18` with OpenSSL 3 (`libssl`, `libcrypto`), MIT Kerberos (`libkrb5`, `libgssapi_krb5`, `libk5crypto`, `libkrb5support`, `libcom_err`), OpenLDAP (`libldap`, `liblber`), Cyrus SASL (`libsasl2`), `libcrypt` and `libkeyutils` `[measured: the wheel's file list, 2026-12-01]`. The implementing change will record each bundled library's licence from its own licence file in the register row; they are `[not tested]` here.
- psycopg is LGPL-3.0, a library licence: `hub-mcp` (MIT) will import it unmodified from PyPI at pod start, as the chart already installs its other wheels, so anyone can swap the library without rebuilding the server.
- **What this spec PR does not change:** `hosts/hub-mcp/pyproject.toml`, `uv.lock`, `requirements.txt` and the `hub-mcp Python packages` row of `docs/standards/components.yaml` stay as they are. The implementing change will add `psycopg[binary]` at the newest release at least two weeks old on the day it is pinned (3.3.9 if no newer one by then), export `requirements.txt` from `uv.lock` with every hash, and extend that register row with both packages, their licences and the bundled libraries, in the same pull request (STD-0006 rule 3).

## Track B: delivering the graph on c1

Nothing in this section exists yet either. Every flag below will default to off, so merging the charts will make nothing run; turning anything on is a later, reviewed pull request.

### Stage 1, optional: the SQLite file through the notebook checkout

The `central-hub-app` chart already clones the private agent notebook into the pod and pulls it every `feed.syncSeconds` (it reads its work graph that way, `feed.workFile`); the `hub-mcp` chart does the same once its `feed.notebookRepo` is set. The agents' loader can commit the graph file into the notebook, and each chart can point its reader at that path:

- The `hub-mcp` chart will gain `feed.graphFile` and the `central-hub-app` chart `feed.factsFile`, both `""` by default. Only when one is set will the chart set `HUB_MCP_GRAPH_DB` or `HUB_FACTS_DB` to that file inside the read-only checkout. With `""` the pod's environment will be exactly as it is today.
- No new secret, database or network path: the token is the existing `c1/hub-feed` one. The readers will open the file read-only (`mode=ro`, `query_only`), and each call opens a new connection, so a call after the sync sidecar's `git pull` will open whichever file is then in place `[inferred, not tested]`.
- It adds a binary file to the notebook's history on every change of the graph (331,776 bytes on 2026-12-01 `[measured locally]`), which is why Stage 2 replaces it.

### Stage 2: a PostgreSQL 16 database of its own

| Part | Will be |
|---|---|
| Where | a new app `hosts/kubernetes/home/c1/apps/facts-db/`, namespace `facts-db`, made only when a new root value `factsDbEnabled` is `true`; it will be `false`, as `hubMcpEnabled` is |
| Image | `docker.io/library/postgres:16.10-bookworm@sha256:38471f330eb885e04de130b768d6db4e10469e2311879c7e5c699f6d2d8a1c74`, the digest `hill90-app` already runs on c1 (`hosts/kubernetes/home/c1/apps/hill90-app/values.yaml`), under the existing `PostgreSQL` register row (`verdict: pass`), so no new image source |
| Locale | `POSTGRES_INITDB_ARGS="--locale=C --encoding=UTF8"`, so text comparison is byte order and the times compare in time order, as in SQLite |
| Schema | the three `CREATE TABLE` statements of the graph read spec, owned by role `facts_loader`; `REFERENCES` and `CHECK` are always enforced by PostgreSQL |
| Roles | `facts_loader` (owner of the three tables, writes them), `facts_reader` (read-only, as in Track A); made by an init script on the first start of an empty volume |
| Storage | one `local-path` volume, `1Gi`, on c1's worker |
| Service | ClusterIP only, port 5432, no Gateway route, no `LoadBalancer`, no `NodePort` |
| TLS | a cert-manager `Certificate` from the lab's `ClusterIssuer` for the Service's in-cluster name; the server will run with `ssl=on`, and clients will verify it with `sslmode=verify-full` and the issuing CA's `ca.crt` |
| Loading | a `Job` in the same namespace, off by default (`load.enabled: false`), that will run `psql --single-transaction -v ON_ERROR_STOP=1` as `facts_loader` on a plain-SQL export of the graph (`TRUNCATE` then `INSERT`) the agents' loader writes into the notebook. Readers will see the old graph or the new one, never half of it (one transaction) |

**Credentials, behind the A1 boundary.** One OpenBao key, `c1/facts-db`, will hold three properties: the database owner's password, `facts_loader`'s and `facts_reader`'s. External Secrets will copy them into Kubernetes Secrets: all three into `facts-db`, and only `facts_reader`'s, as a libpq password file, into `hub-mcp` and `central-hub-app`. Each `ExternalSecret` will render only when its chart's own `confirmed` value is `true`, so Argo CD stays Healthy while the key is empty, as the `hub-mcp` chart's `auth.confirmed` does. Writing the three passwords into OpenBao is a secrets action, so it waits for the owner's typed go (rule 1 of `AGENTS.md`); no password will be in this repository.

**Network, who can reach port 5432.** Enforced by Kubernetes `NetworkPolicy` (Cilium) in each namespace:

- `facts-db` ingress: TCP 5432 only from pods in namespaces `hub-mcp` and `central-hub-app` (selected by `kubernetes.io/metadata.name`) and from the namespace's own load `Job`; nothing from any other namespace, the Gateway or outside the cluster.
- `facts-db` egress: DNS only.
- `hub-mcp` and `central-hub-app` egress: today each `NetworkPolicy` allows DNS, Keycloak's Service, public addresses outside the private ranges, and (for `central-hub-app` with `vpsEgress.enabled`) the VPS egress proxy, so `facts-db` would be unreachable. Each will gain one rule, TCP 5432 to namespace `facts-db`, rendered only when its own new value `factsDb.enabled` is `true` (default `false`), as `central-hub-app`'s `vpsEgress.enabled` adds its one rule today.

**Order of turning it on.** The worker's disk first: c1's worker had about 5 GB free on its root disk on 2026-11-30, and an image pull set it to `DiskPressure` ([D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md), "Measured on 2026-11-30"). c1's nodes were built with 40 GB disks ([the c1 spec](0001-home-lab-and-c1.md), decision log 2026-10-26); the agents' plan (Phase 4B) grows the worker's to 60 GB with a `tofu apply` on the owner's Mac, which waits for the owner's typed go (rule 1 of `AGENTS.md`). Then the owner's go for the OpenBao key; then one pull request sets `factsDbEnabled`, the `confirmed` values and `factsDb.enabled` in the two client charts, and `HUB_MCP_GRAPH_DSN` / `HUB_FACTS_DSN`.

### Footprint

| | Memory | Disk |
|---|---|---|
| PostgreSQL 16, idle | 102.8 MB in one idle rootless Podman reading on 2026-11-30 (D-0046, "Measured on 2026-11-30"), 279 to 301 MiB in Docker Desktop on 2026-12-01 ([the VPS spec](0011-vps-docker-compose-caddy.md), Footprint) `[sourced]` | image already on c1 for `hill90-app`, same digest, so no new pull `[inferred, not tested on the node]` |
| Its limits | request 128 MiB, limit 512 MiB, the same cap as the VPS's `paperclip-db` `[estimate, to be configured]` | volume `1Gi` `[estimate, to be configured]` |
| The graph | | 331,776 bytes as SQLite on 2026-12-01, 165 entities, 101 evidence rows and 499 facts `[measured locally]`; tens of MB with PostgreSQL's own catalog and WAL `[estimate]` |

D-0046 ("Paperclip P1: on c1") records 4.29 GiB of unused allocatable memory on the worker, shared with `hill90-app`'s build init containers, so a 512 MiB limit fits `[estimate]`; the implementing change will read the node's allocatable memory again before it sets the limits.

## Exit path (REQ-0002, STD-0006)

- **The data.** The three tables are plain SQL with `TEXT` columns, the same in SQLite and PostgreSQL 16, so moving either way needs no type change:
  - From PostgreSQL to SQLite: for each table, `psql -At -c "SELECT json_agg(t) FROM <table> t"` writes the rows as one JSON array, with NULL as `null` `[not tested]`. In the `sqlite3` shell, after the three `CREATE TABLE` statements of the graph read spec, `INSERT INTO <table> SELECT json_extract(value, '$.<column>'), ... FROM json_each(readfile('<table>.json'))` loads each file, and a `null` stays NULL, so `valid_to IS NULL` still finds the open facts (the SQLite half ran on a two-row sample in `sqlite3` 3.54.0 on 2026-12-01 `[measured locally]`). A CSV export is not used: `.import` reads an empty field as an empty string, not NULL, and a header line as data.
  - From SQLite to PostgreSQL: the loader's plain-SQL export that Stage 2's `Job` loads.
  - `pg_dump` is the backup from one PostgreSQL to another, not a route to SQLite. The JSON array per table is also the store-neutral form if a third store is chosen.
- **The reader.** Track A keeps the tool contract, so a client of `graph_query` and `graph_stats` cannot tell which store answered; dropping PostgreSQL means unsetting `HUB_MCP_GRAPH_DSN` and setting `HUB_MCP_GRAPH_DB`.
- **The driver.** psycopg is used in one module; `pg8000` (BSD-3-Clause, pure Python) or `asyncpg` (Apache-2.0) could replace it there.
- **The database.** PostgreSQL License, no paid edition (the `PostgreSQL` register row); the app is one chart folder, removed with its root entry.

## Out of scope

- `central-hub-app`'s PostgreSQL reader, its driver and its tests: that repository's spec 0015.
- Any change to a chart, the root values, OpenBao, a host or a register row in this pull request; any apply.
- Writing the graph from `hub-mcp` or the app: neither will hold `facts_loader`'s password.
- How the agents' loader writes the plain-SQL export: it lives outside this repository, as the PRD's non-goals keep agent working knowledge out of it.
- A shared database with `hill90-app`, Keycloak or Paperclip: each keeps its own.

## Acceptance criteria

These name the tests the implementing changes will add. None exists yet.

### Track A, automated

- [ ] `uv run pytest` in `hosts/hub-mcp`, and CI job `hub-mcp` in workflow `hosts`: every existing test passes unchanged, including `tests/test_graph_read.py`'s SQLite cases.
- [ ] A new `hosts/hub-mcp/tests/test_graph_pg.py` shows, without a server:
  - both variables set: an error naming `HUB_MCP_GRAPH_DB` and `HUB_MCP_GRAPH_DSN`, and no store opened;
  - neither set: `available: false`;
  - a driver error carrying a host, port, user and password in its text: the tool's error contains none of them, nor the DSN;
  - every caller value reaches the driver as a parameter of one fixed statement with `%s` placeholders, and none appears in the statement's text.
- [ ] The same file, against a real PostgreSQL 16 server (CI's `hub-mcp` job will run `postgres:16.10-bookworm` by the digest above as a service container), shows:
  - the G3, G4, G5, `limit`, time and SQL-injection cases of `tests/test_graph_read.py` give the same answers from PostgreSQL as from SQLite for the same rows;
  - as `facts_reader`: `INSERT`, `UPDATE`, `DELETE`, `DROP`, `CREATE TABLE` and `CREATE TEMP TABLE` are refused, also after `SET default_transaction_read_only = off`;
  - a statement longer than 5 seconds (`pg_sleep(6)` from a test-only role with the same settings) is cancelled;
  - a missing table or column is an error naming it;
  - `sslmode=verify-full` with the wrong CA fails the connection.
- [ ] `git diff` of that change touches no file under `hosts/kubernetes/`.

### Track B, automated

- [ ] `.github/hosts-check/run.sh` renders the `facts-db` chart and the two client charts with every new flag off and on, and checks: with the defaults, no `facts-db` Application, no `ExternalSecret`, no egress rule to 5432 and no `HUB_MCP_GRAPH_DSN`, `HUB_FACTS_DSN`, `HUB_MCP_GRAPH_DB` or `HUB_FACTS_DB` in any pod; with them on, the `facts-db` ingress policy names only the two client namespaces and its own `Job` on TCP 5432, and its Service is `ClusterIP`.
- [ ] `.github/foss-check/check_components.py` passes with the image under the existing `PostgreSQL` row.

### Manual (what the owner checks after the go)

- [ ] `graph_stats` from a signed-in `hub-mcp` and `GET /api/v1/facts/stats` from the app give the same counts as the agents' loader for the same graph.
- [ ] From a pod in another namespace, a connection to `facts-db` on 5432 times out.

## Not tested

- `[not tested]` Nothing here has run: no reader, chart, database, role or policy exists until the implementing changes.
- `[not tested]` No PostgreSQL 16 server has run the graph's schema or the role grants above.
- `[not tested]` The licences of the libraries bundled in `psycopg-binary`; the implementing change will read them.
- `[not tested]` Whether c1's worker still has the image of the digest above when Stage 2 starts, and its free memory then.
- `[not tested]` Stage 1's file swap while a reader has the file open.

## Points to (read when)

- [The graph read spec](0012-hub-mcp-bitemporal-graph-read.md): read for the tool contracts this keeps.
- [STD-0006](../standards/0006-free-and-open-source-components.md) and [STD-0003](../standards/0003-version-choice.md): read before pinning the driver.
- [D-0046](../decisions/0046-run-omniroute-openclaw-and-hermes-agent-on-the-vps-in-rootless-podman-with-no-lab-reach.md) rule 21: read for why `hub-mcp` stays read-only.
- psycopg's install guide, <https://www.psycopg.org/psycopg3/docs/basic/install.html>, and PyPI, <https://pypi.org/project/psycopg/3.3.9/> and <https://pypi.org/project/psycopg-binary/3.3.9/>: read for the binary wheel and the licence.
- PostgreSQL's `default_transaction_read_only` and `statement_timeout`, <https://www.postgresql.org/docs/16/runtime-config-client.html>, and libpq's `sslmode`, <https://www.postgresql.org/docs/16/libpq-ssl.html>: read for the read-only and TLS settings.

## Decision log

- 2026-12-01: psycopg 3 with its binary wheel, not asyncpg, because the tools are synchronous and the chart installs wheels only into a slim image.
- 2026-12-01: both variables set is an error, not a precedence rule, so a deploy never reads a store its operator did not mean.
- 2026-12-01: read-only is enforced by the grant first, and by the role's settings and the reader's `BEGIN READ ONLY` as well, because a session can turn the setting off and a grant it cannot.
- 2026-12-01: Stage 1 (the file through the notebook) is optional and needs no secret; Stage 2 waits for Phase 4B's disk and the owner's go for the OpenBao key.
- 2026-12-02: the load `Job` is on (`load.enabled: true`), loading `04-resources/04a-assets/04ad-data/facts-graph.sql` from the notebook, because the notebook now holds the loader's plain-SQL export.
- 2026-12-03: a `facts-db-refresh` `CronJob` (`refresh.enabled: true`, `15 */6 * * *` UTC, `concurrencyPolicy: Forbid`) clones the notebook, runs its exporter `99-meta/tools/vocabulary/facts_export.py dump --notebook-sha <HEAD>` in the `python:3.12.12-slim-bookworm` digest `hub-mcp` already runs, and loads that export in one transaction, so the graph follows the notebook between syncs; its pods carry the load `Job`'s label, so they reuse its token and egress and no new network path, secret or image source is added.
- 2026-12-03: an opt-in `facts-db-loop-schema` Sync `Job` (`loopSchema.enabled: false` by default, which renders nothing new) runs `files/loop-schema.sql`, loop-engine's checkpoint schema `loop` from `central-hub-app` (`services/loop-engine/sql/loop_schema.sql`), made idempotent and additive, as the database owner in one transaction over TLS (`verify-full`), at wave 0 before the load `Job`; `facts_reader` reads `loop`, `facts_loader` writes it but never updates or deletes steps or events, and turning it on adds the owner to `pg_hba.conf` for TLS (the database restarts once to read it) and gives the `Job`'s pods egress to 5432 only, with no new image, secret or OpenBao key.
- 2026-12-03: the loop-schema `Job` is on (`loopSchema.enabled: true`), and `hub-mcp` and `central-hub-app` both pin `central-hub-app` commit `8248e18e`, whose `hub-mcp` reads `loop` with `loop_runs` and `loop_run_detail` and whose web app serves `/runs`, `/runs/<runId>`, `/api/v1/runs` and `/api/v1/runs/[runId]`, because the readers of `loop` now exist; that commit changes no Python or npm dependency file.
- 2026-12-03: an opt-in app `loop-engine` (root `loopEngineEnabled: false` and the chart's `confirmed: false` by default, so merging changes no live object) runs `central-hub-app` commit `8853173f`'s `python -m loop_engine serve` as `facts_loader` against schema `loop` over TLS (`verify-full`), with a bearer token from OpenBao key `c1/loop-engine` (property `api-token`) and `--graphs-dir` for dry runs only, in the `python` and `node` digests `hub-mcp` already runs; a ClusterIP `Service` with no route, ingress on 8090 from `hub-mcp`'s pods only, and egress to DNS, the `facts-db` pods on 5432 and public HTTPS only (every special-purpose IPv4 block of RFC 6890 excepted). Turning it on needs the owner's go for that key, `{namespace: loop-engine, name: loop-engine}` in `apps/facts-db/values.yaml` `clients`, and an egress rule in `hub-mcp` before `hub-mcp` can call it.
- 2026-12-03: `hub-mcp` and `loop-engine` both pin `central-hub-app` commit `2dddc2b4`, whose `hub-mcp` adds that repository's spec 0024 loop control tools (13 tools, still `read-only` until `HUB_MCP_LOOP_API_URL` is set) and whose `services/loop-engine` is unchanged from `8853173f`; that commit changes no Python dependency file. `hub-mcp`'s opt-in `loopControl` (`enabled: false` and `confirmed: false` by default, so merging changes only the pin) adds, when enabled, `HUB_MCP_LOOP_API_URL` (exactly the `loop-engine` `Service` on 8090), `HUB_MCP_ADMIN_GROUPS` (`lab-admins`), `HUB_MCP_LOOP_API_TOKEN_FILE` naming the token mounted read-only at `/run/secrets/loop-engine` in the server container only, and one egress rule, TCP 8090 to the `loop-engine` pods; `confirmed` adds the `ExternalSecret` that reads OpenBao key `c1/loop-engine` (property `api-token`), the same token `loop-engine` checks. `loop-engine`'s ingress stays rendered from its `clients` list, so another caller is one more entry there.
- 2026-12-03: `central-hub-app` pins `central-hub-app` commit `57d39a52`, whose web app adds that repository's spec 0025 loop control routes on `/runs` (start, steer, approve and resume, admin-only, `503` `loop_control_not_configured` until `LOOP_ENGINE_API_URL` is set); that commit changes no npm dependency file, and `hub-mcp` and `loop-engine` stay on `2dddc2b4`. Its opt-in `loopControl`, the same values as `hub-mcp`'s (`enabled: false` and `confirmed: false` by default, so merging changes only the pin), adds, when enabled with sign-in on, `LOOP_ENGINE_API_URL` (exactly the `loop-engine` `Service` on 8090), `LOOP_ENGINE_ADMIN_GROUPS` (`lab-admins`), `LOOP_ENGINE_API_TOKEN_FILE` naming the token mounted read-only at `/run/secrets/loop-engine` in the app container only (mode `0444`, not `0400`: the pod has no `fsGroup`, as for its facts-db password file), and one egress rule, TCP 8090 to the `loop-engine` pods; `confirmed` adds the `ExternalSecret` that reads OpenBao key `c1/loop-engine` (property `api-token`). Calling it also needs `{namespace: central-hub-app, name: central-hub-app}` in `loop-engine`'s `clients`.
- 2026-12-03: `hub-mcp` and `loop-engine` both pin `central-hub-app` commit `bd10198d` (its PR 29), whose `hub-mcp` maps a malformed or cut-short loop API response (`http.client.IncompleteRead` and other `HTTPException`s) to `loop_api_bad_response`; `services/loop-engine` and every dependency file are unchanged from `2dddc2b4`, and `central-hub-app` stays on `57d39a52`. Every `0.0.0.0/0` egress block in `hub-mcp`, `central-hub-app` and the facts-db load `Job` (whose policy the refresh `CronJob` shares) now excepts `loop-engine`'s list, every IPv4 special-purpose block (RFC 6890) and nothing public, where before it excepted only the private, link-local and CGNAT blocks; `test_loop_engine_chart.sh` holds the four charts' lists equal. Ports stay as they were (443, and any port for `central-hub-app`), and a `NetworkPolicy` change restarts no pod.
- 2026-12-03: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `0b3adab8` (its PR 30, that repository's spec 0026), which adds two loop graphs (five in `services/loop-engine/graphs`, the `--graphs-dir` the chart already fetches), `loop-engine`'s `GET /graphs`, `hub-mcp`'s read-only `loop_graphs` (fourteen tools) and the web app's `/runs` graph picker with `GET /api/v1/runs/graphs`; no dependency file changes from `bd10198d` or `57d39a52`, `loopEngineEnabled` and every `loopControl` stay off, and `test_loop_engine_chart.sh` holds the three pins equal.
- 2026-12-03: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `c0afccd4` (its PRs 31 and 32, that repository's spec 0027), whose `loop-engine` `POST /runs` and `hub-mcp` `loop_start` take an optional, checked `changed_files` for a dry run, proven by a zero-mock end-to-end job over real HTTP and PostgreSQL 16; the web app is unchanged, no dependency file changes from `0b3adab8`, and `loopEngineEnabled` and every `loopControl` stay off.
- 2026-12-03: with the owner's typed go (rule 1), `secrets-store-prod put-new c1/loop-engine api-token` wrote `loop-engine`'s bearer token to SOPS and OpenBao (`compare`: 40 keys equal), so `loop-engine` and both callers are on: the root's `loopEngineEnabled` and the chart's `confirmed` are `true`, `loop-engine`'s `clients` list `hub-mcp` and `central-hub-app`, `apps/facts-db/values.yaml` lists `{namespace: loop-engine, name: loop-engine}` in its `clients`, and `hub-mcp`'s and `central-hub-app`'s `loopControl` have `enabled` and `confirmed` `true`. `test_loop_engine_chart.sh` now asserts these live values and still renders each switch set `false`, the rollback path (`loopControl` off in both callers first, then `confirmed`, then `loopEngineEnabled`), with no loop-engine object, variable or egress left.
- 2026-12-04: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `8b321004` (its PR 33, that repository's spec 0028), which adds a sixth graph, `supervised-lane-loop.json`, `loop-engine`'s `GET /graphs/<name>` (one graph's nodes and edges), a fail-closed host pressure gate that stays off unless `--pressure-gate` is passed (the chart passes nothing new), and a `409` when a run's `changed_files` collide with a live run's; no dependency file changes from `c0afccd4`. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`, the grants kept): `loop.runs` gains `changed_files_json` (`NOT NULL DEFAULT '[]'`) and the nullable `harness`, `session_id`, `base_sha`, `head_sha` and `cost_usd`, `loop.steps` the nullable `cost_usd` and `by_model_json`, all by `ADD COLUMN IF NOT EXISTS`; `runs_status_check` is dropped and added again so `UNKNOWN` (a run whose end was not observed, not final) is accepted, and `events_kind_check` the same for `collision_override`; an advisory lock makes two runs of it take turns. Existing rows are kept, and `test_facts_db_charts.sh`'s schema digest is the new file's.
- 2026-12-04: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `36933fbf` (its PR 34, that repository's spec 0029), which changes only the web app: a Command Center at `/`, a `/runs` loop cockpit (graph, terminal tree, night-shift grid, and verdict and table views, fed by a new `GET /api/v1/runs/graphs/[name]` proxy of one graph's topology), `/runs/[runId]` with its graph and event timeline, live account and bell menus in the top bar, and `/profile` (Keycloak account link, sign out, avatar studio, preferences). No dependency file, schema, `loop-engine` or `hub-mcp` changes from `8b321004`, so `files/loop-schema.sql` stays as it is.
- 2026-12-04: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `d227982d` (its PR 35, that repository's spec 0030), which changes only the web app: a multi-view `/facts` knowledge graph (graph with verb tags and a neighbour spotlight, evidence cells with a proof trail, a table, and trust-grade and freshness disclosure), a character spec at `/agents/[agent]` (soul, rules, skills, tools and autonomy with a `sha256` chip, a stat sheet, and an activity and runs timeline), and a `/harness` capability catalog. No dependency file, schema, `loop-engine` or `hub-mcp` changes from `36933fbf`, so `files/loop-schema.sql` stays as it is.
- 2026-12-04: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `005e0ad8` (its PRs 36 to 39, that repository's specs 0031 to 0033): numbered standards and three deterministic SVG figures (PR 36); `loop-engine`'s live `POST /runs/<id>/reclaim` and `GET /pressure`, and an audited `force_reason` collision override through `hub-mcp` and the web app (PR 37); an AI policy gate with delegation narrowing, a budget check and an append-only usage ledger (PR 38); and a 500-token, 50-overlap chunker, an SSRF-pinned `safe_fetch` and a hybrid retrieval store that is ready for `pgvector` but needs no extension (PR 39). No dependency file changes from `d227982d`, and the chart passes no new argument. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`, the grants kept): `events_kind_check` is dropped and added again to accept `reclaim_freed`, and `CREATE TABLE IF NOT EXISTS` adds `loop.usage_ledger`, `loop.rag_documents`, `loop.rag_chunks` and `loop.rag_retrievals`, the ledger and the retrieval log append-only by trigger; embeddings are JSON text, so there is no `CREATE EXTENSION`. `facts_reader` reads the four new tables and `facts_loader` may only select from and insert into them. Existing rows are kept, and `test_facts_db_charts.sh`'s schema digest is the new file's.
- 2026-12-04: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `ccd072fa` (its PR 40, that repository's spec 0034), which changes only the web app: the `H1` rolling-hill mark and favicon, a collapsible 232px or 64px workbench menu grouped into Operate, Build and Account with a collapsed Lab Map and a top breadcrumb bar, and augmented slate tokens with dotted graph canvases. No dependency file, schema, `loop-engine` or `hub-mcp` changes from `005e0ad8`, so `files/loop-schema.sql` stays as it is.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `361df383` (its PRs 41 and 42, that repository's specs 0035 and 0036): `loop-engine`'s `/workbench/*` API for agents, model providers and models, with an SSRF-safe provider probe, the web app's admin-gated `/api/v1/workbench/*` proxy, and the real `A1` Agents Studio at `/agents` and `C1` Connect and Guardrails at `/connect`. No dependency file changes from `ccd072fa`, and the chart passes no new argument. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`): `CREATE TABLE IF NOT EXISTS` adds the mutable configuration tables `loop.workbench_agents`, `loop.workbench_providers` and `loop.workbench_models`, with no append-only trigger, and `workbench_providers_no_key` (dropped and added again by the same name) refuses a raw key in a provider's `secret_ref` or `key_hint`, which hold only a reference and a masked hint. `facts_reader` reads the three new tables and `facts_loader` may select, insert, update and delete in them, and in them only; its grants on every other table are unchanged. Existing rows are kept, and `test_facts_db_charts.sh`'s schema digest is the new file's.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `ef7239b7` (its PR 43, that repository's spec 0037): the upgraded `/` Command Center with live workbench KPI tiles (agents, asks waiting on the owner, providers and models, verified facts, and spend today) and collapsed Lab Map, interactive node cards and click-to-inspect Node Inspector on `/runs` and `/runs/[runId]`, and color-coded entity-kind rings, inline trust-grade filter pills, and bi-temporal as-of timeline scrubber on `/facts`. Web app only; no dependency, schema, or chart argument changes.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `66d3cfdf` (its PR 44, that repository's spec 0038): `loop-engine`'s secret-reference resolver and policy-gated live workbench chat, and the web app's `/chat` workspace. No dependency file changes from `ef7239b7`. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`, the grants kept): `ADD COLUMN IF NOT EXISTS` adds the nullable `input_cost_per_mtok` and `output_cost_per_mtok` to `loop.workbench_models`, each checked as `NULL` or not negative. Existing rows are kept, and `test_facts_db_charts.sh`'s schema digest is the new file's. The `loop-engine` chart gains `providerSecrets`, `enabled: false` by default: when the owner turns it on with entries, an `ExternalSecret` `loop-engine-providers` reads each entry's one property into a key named by the reference's path with each `/` as `__`, mounted read-only at `0400` in the server container only, which `LOOP_ENGINE_PROVIDER_SECRETS_DIR` names. Off, it renders nothing new and needs no new OpenBao key; on with no entries, the chart refuses to render.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `be7a2c5d` (its PR 45, that repository's spec 0039): the shared task board, with `loop-engine`'s `/workbench/tasks/*`, `hub-mcp`'s `work_*` tools and the live `/work` board. No dependency file changes from `66d3cfdf`. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`): `CREATE TABLE IF NOT EXISTS` adds `loop.work_tasks` and `loop.work_events`, whose events a trigger keeps append-only. Its grants stay the file's own: `facts_reader` reads both, and `facts_loader` reads, adds and updates tasks (no `DELETE`) and only adds events. `test_facts_db_charts.sh` checks the new schema digest and runs the file three times on PostgreSQL 16.16.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `9373d9a8` (its PR 46, that repository's spec 0040), with no dependency file change from `be7a2c5d`. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged (its `BEGIN` and `COMMIT` left to the `Job`'s `--single-transaction`): `runs.dry_run`, the `steps_run_step_uniq` index, `work_tasks.depends_on` and the append-only `loop.workbench_changes` table. Its grants stay the file's own, and the owner's rule is unchanged: `facts_reader` reads the new table and `facts_loader` only adds to it, with `USAGE` and `SELECT` on its sequence. `test_facts_db_charts.sh` checks the new schema digest, 14 tables, 18 triggers and those grants, and runs the file three times on PostgreSQL 16.16.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `ee462bf3` (that repository's spec 0041). `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged and adds the append-only `loop.runtime_facts` table, kept in schema `loop` so the notebook refresh never wipes it. The grants stay the file's own, and the owner's rule is unchanged: `facts_reader` reads the table and `facts_loader` only reads and adds to it. `test_facts_db_charts.sh` checks the new schema digest, 15 tables, 20 triggers and those grants, and runs the file three times on PostgreSQL 16.16.
- 2026-12-05: `hub-mcp`, `central-hub-app` and `loop-engine` all pin `central-hub-app` commit `1755f1df` (its PR 48, that repository's spec 0042), with no dependency file change from `ee462bf3`. `files/loop-schema.sql` takes that commit's `loop_schema.sql` statements unchanged: `CREATE TABLE IF NOT EXISTS` adds `loop.workbench_connectors` and `loop.workbench_plugins`, configuration changed in place, and `workbench_connectors_no_key` keeps a key out of a connector as `workbench_providers_no_key` does for a provider. `loop.workbench_changes`' `entity_kind` CHECK is dropped if it exists and added again with `connector` and `plugin`, so a database made by the earlier file takes it and keeps its rows. The grants stay the file's own: `facts_reader` reads both tables and `facts_loader` reads, adds, edits and deletes them. `test_facts_db_charts.sh` checks the new schema digest, 17 tables, 20 triggers and those grants, and runs the file three times on PostgreSQL 16.16.
- 2026-12-05: two opt-in switches, both off, so merging changes no live object (with both off, `helm template` of each chart is byte for byte the render of main before this change). `loop-engine`'s `liveWorkbench.enabled` adds `--allow-live-workbench` to `serve` (that repository's spec 0040) and nothing else, and only with `providerSecrets.enabled`; the pod's existing public-HTTPS egress already reaches a provider. `facts-db`'s `loopApp.enabled` (with `loopSchema.enabled`) has the loop-schema `Job` run `files/loop-app.sql` after `files/loop-schema.sql` in the same transaction: it makes `loop_app`, loop-engine's own role (LOGIN, NOINHERIT, member of no role, password from property `loop-app-password` of `c1/facts-db`), with CONNECT, USAGE on `loop` and exactly `facts_loader`'s grants on `loop`'s tables and sequences, read from the catalog, and nothing on `public`, both checked before the commit; `pg_hba.conf` lets `loop_app` in over TLS. `loop-engine` then switches with `factsDb.user: loop_app` and `factsDb.property: loop-app-password`, and refuses either role with the other's property. The tests run the two files together on PostgreSQL 16.16: `loop_app` writes `loop` behind the same triggers and is refused on `public`. Turning either on is in [Run loop-engine on c1](../runbooks/run-loop-engine-on-c1.md); the store writes are the owner's (rule 1).
