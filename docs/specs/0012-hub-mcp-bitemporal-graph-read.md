---
id: SPEC-0012
kind: spec
title: Let hub-mcp read the bi-temporal fact graph through two read-only tools, graph_query and graph_stats
status: proposed
created: 2026-12-01
updated: 2026-12-07
supersedes: []
superseded-by:
---

# Let hub-mcp read the bi-temporal fact graph through two read-only tools, graph_query and graph_stats

## What and why

The agents keep a fact graph outside this repository: each fact about a run, a task or a check names the evidence it came from (a receipt file and its sha256), carries a trust grade, and has two time ranges, when it held in the world and when the store believed it. Nothing in the platform can read it today except a command line on the machine that holds the file, so a front end, or an agent on another machine, has to be given the file. This spec proposes two read-only tools for `hub-mcp` (`hosts/hub-mcp`), `graph_query` and `graph_stats`, to be added by the change that implements it, so any client of `hub-mcp`, local over stdio or signed in over streamable HTTP, can ask what was true at a time, as known at a time, with each answer's evidence, and never write. Goal served: the current state and the next step are always visible (goal 7, REQ-0006), through a read path that changes nothing ([PRD](../PRD.md)).

The graph's three goals, and what enforces each (the schema, the loader outside this repository, or the tools):

- **G3, bi-temporal provenance.** `valid_from` and `valid_to` are world time (when the fact held); `recorded_at` and `superseded_at` are system time (when the store believed it). The schema holds the four columns and `superseded_by`, but no constraint makes a writer use them: closing a replaced fact in both ranges, never deleting it, and naming its replacement in `superseded_by` is the loader's rule, not the schema's. The tools will only read these columns, and return what the file holds.
- **G4, evidence-required memory.** `facts.evidence_id` is `NOT NULL`, which SQLite always enforces, and references `evidence`, which SQLite enforces only on a connection that sets `PRAGMA foreign_keys = ON` (its default is off; PostgreSQL always enforces it). So a writer that skips that pragma could store a fact whose evidence row is missing. `graph_query` will join each fact to its evidence with an inner join, so it will never return such a fact; `graph_stats` will count every fact row.
- **G5, trust grades.** A `CHECK` constraint, which SQLite and PostgreSQL always enforce, keeps `facts.trust_grade` one of `measured_live`, `sourced`, `inferred` and `not_tested`, ranked in that order.

On 2026-12-01 the agents compared Graphiti, and the graph databases it can use, with plain PostgreSQL tables under STD-0006, and chose PostgreSQL 16 tables. Graphiti's README says it "defaults to OpenAI for LLM inference and embedding", so every ingest calls a language model (<https://github.com/getzep/graphiti>); Neo4j's README says its Enterprise Edition "requires a commercial license", which fails STD-0006 rule 2 (<https://github.com/neo4j/neo4j>); PostgreSQL already has a `pass` row in `docs/standards/components.yaml`. The schema below is plain SQL that runs on PostgreSQL 16 and in SQLite, so the implementing change will read a SQLite file through Python's standard library, and a later change can put the same tables in PostgreSQL behind the same two tools (see Out of scope). That evaluation proposed the HTTP contract in `central-hub-app` first and the `hub-mcp` tool second; this spec puts the `hub-mcp` read first, because it needs no new database, image or route, and leaves the HTTP contract for later.

## The graph the tools will read

The loader that writes the graph lives outside this repository, as the PRD's non-goals keep agent working knowledge out of it. Once the implementing change is merged, `hub-mcp` will read the file whose path is in `HUB_MCP_GRAPH_DB` and never write it. The tools will need these three tables and columns, and will ignore extra tables, columns and indexes.

```sql
CREATE TABLE IF NOT EXISTS entities (
    entity_id  TEXT PRIMARY KEY,
    kind       TEXT NOT NULL,
    label      TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS evidence (
    evidence_id    TEXT PRIMARY KEY,
    source_kind    TEXT NOT NULL,
    source_ref     TEXT NOT NULL,
    content_sha256 TEXT,
    observed_at    TEXT NOT NULL,
    notes          TEXT
);
CREATE TABLE IF NOT EXISTS facts (
    fact_id       TEXT PRIMARY KEY,
    subject_id    TEXT NOT NULL REFERENCES entities(entity_id),
    predicate     TEXT NOT NULL,
    object_value  TEXT NOT NULL,
    trust_grade   TEXT NOT NULL CHECK (trust_grade IN ('measured_live', 'sourced', 'inferred', 'not_tested')),
    evidence_id   TEXT NOT NULL REFERENCES evidence(evidence_id),
    valid_from    TEXT NOT NULL,
    valid_to      TEXT,
    recorded_at   TEXT NOT NULL,
    superseded_at TEXT,
    superseded_by TEXT REFERENCES facts(fact_id)
);
```

Times are stored as ISO 8601 UTC text, `YYYY-MM-DDTHH:MM:SSZ`, so text order is time order. On 2026-12-01 the agents' graph held 144 entities, 82 evidence rows and 429 facts, all `measured_live` and none superseded `[measured locally]`.

## Tool contracts

Nothing in this section exists yet: it is the contract the implementing change must meet, and each "returns" or "refuses" below says what the tools will do. Both tools will be registered on the same server object as `notebook_search`, `notebook_read`, `c1_read` and `github_read`, with the same decorator, type hints and docstring style, and will live in a new module, `hosts/hub-mcp/src/hub_mcp/graph.py`.

### Where the graph is, and when it is absent

- `HUB_MCP_GRAPH_DB` names the file. It has no default, as `HUB_MCP_NOTEBOOK_DIR` has none.
- When it is unset or empty, both tools return `{"available": false, "reason": "..."}` and raise nothing. When it names a path where nothing exists, they return the same shape with a different reason. So a deployment without a graph, including c1's chart as it is, keeps working unchanged, and its clients see why the graph is absent.
- When the path exists but is not a regular file (a directory, a device, a pipe), the tool refuses with an error. A symbolic link counts by what it points to.
- When the file is not a SQLite database, or lacks a table or column named above, the tool refuses with an error that names the missing table or column.
- No reason or error repeats the configured path, so a client never learns the server's file layout.

### `graph_query`

```text
graph_query(subject: str | None = None, predicate: str | None = None, valid_at: str | None = None,
            recorded_at: str | None = None, min_trust: str | None = None, limit: int = 50) -> dict
```

| Parameter | Accepts | Effect |
|---|---|---|
| `subject` | a string of 1 to 256 characters with no NUL, or none | keeps facts whose `subject_id` equals it exactly |
| `predicate` | a string of 1 to 256 characters with no NUL, or none | keeps facts whose `predicate` equals it exactly |
| `valid_at` | an ISO 8601 date and time with whole seconds and `Z` or a `+HH:MM`/`-HH:MM` offset, or none | world time: keeps facts with `valid_from <= valid_at AND (valid_to IS NULL OR valid_to > valid_at)` |
| `recorded_at` | the same form as `valid_at`, or none | system time: keeps facts with `recorded_at <= recorded_at AND (superseded_at IS NULL OR superseded_at > recorded_at)` |
| `min_trust` | one of `measured_live`, `sourced`, `inferred`, `not_tested`, or none | keeps facts whose grade ranks at or above it (`measured_live > sourced > inferred > not_tested`) |
| `limit` | an integer from 1 to 200 (a boolean is not an integer here) | returns at most this many facts |

- Each time is turned into UTC `YYYY-MM-DDTHH:MM:SSZ` before it is compared. Any value outside the column "Accepts" is refused with an error naming the parameter; nothing is clamped or guessed.
- When neither `valid_at` nor `recorded_at` is given, `recorded_at` defaults to the current UTC time, so the default answer is what the store holds as current. Each filter given applies; the filters combine with AND.
- Facts are ordered by trust grade, highest first, then `subject_id`, `predicate`, `valid_from`, `recorded_at` and `fact_id`, and the limit applies after that order.
- The answer is `{"available": true, "filters": {...}, "limit": n, "count": n, "truncated": bool, "facts": [...]}`. `filters` holds the five filters as applied (the normalised times, and the defaulted `recorded_at`); `count` is the number of facts returned; `truncated` is true when more facts matched than `limit`.
- Each fact holds `fact_id`, `subject_id`, `predicate`, `object_value`, `trust_grade`, `evidence_id`, `valid_from`, `valid_to`, `recorded_at`, `superseded_at`, `superseded_by`, and `evidence`, the joined evidence row: `evidence_id`, `source_kind`, `source_ref`, `content_sha256`, `observed_at` and `notes`.

### `graph_stats`

```text
graph_stats() -> dict
```

It takes no parameter and returns `{"available": true, "entities": n, "evidence": n, "facts": n, "active_facts": n, "superseded_facts": n, "by_trust": {"measured_live": n, "sourced": n, "inferred": n, "not_tested": n}}`, where an active fact has no `superseded_at`, a superseded one has one, and every grade is present, with 0 when no fact has it. When the graph is absent it returns `{"available": false, "reason": "..."}` as above.

## Security invariants

- **Read-only, as [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) rule 21 keeps `hub-mcp`.** Each call will open a new connection with the URI `file:<path, percent-encoded>?mode=ro`, so SQLite itself refuses to write the file, then set `PRAGMA query_only = ON`, so even a temporary table is refused, and `PRAGMA trusted_schema = OFF`, so views, triggers and defaults stored in the file may call only the SQL functions SQLite marks innocuous. The connection will be closed when the call ends.
- **No caller-written SQL.** The tools will take values, never SQL. Every value will reach SQLite as a bound parameter (`?`); the only text joined into a statement is the code's own column lists and the fixed number of `?` marks for the trust grades. A value such as `x' OR '1'='1` or `x'; DROP TABLE facts; --` is compared as data and matches nothing.
- **Bounded answers.** `limit` is at most 200, and each string filter at most 256 characters.
- **No new dependency.** `graph.py` will use Python's standard library only (`sqlite3`, `os`, `stat`, `datetime`, `re` and `urllib.parse`), so `pyproject.toml`, `uv.lock`, `requirements.txt` and the `hub-mcp Python packages` row of `docs/standards/components.yaml` will stay as they are.
- **No change to c1.** The chart's `hubMcpEnabled: false` and `auth.confirmed: false` will stay false, its `source.commit` empty, and it sets no `HUB_MCP_GRAPH_DB`; if the server is turned on later, the two tools will answer `available: false` there until a later change gives the pod a graph.
- **Nothing private in this repository.** No path, host name or address of the graph's file is written here; the deployer sets `HUB_MCP_GRAPH_DB`.

## Components (STD-0006)

No new component. SQLite reaches the server inside CPython's own `sqlite3` module (SQLite is public domain), the same standard library the server already runs on, so the register needs no row.

## Out of scope

- **Phase 6.3b, PostgreSQL.** A read-only PostgreSQL adapter behind the same two tool contracts, under a database role with only `SELECT` on the three tables, needs a driver (a new dependency and register row), its own database on c1 (not `hill90-app`'s), and room on c1's worker disk. A later spec covers it.
- **The HTTP contract.** A read-only `GET /api/v1/facts` in `central-hub-app`'s OpenAPI file, with the same filters and answer shape, belongs to that repository and a later change.
- **Writing the graph.** No tool will add, supersede or delete a fact; the loader stays outside this repository.
- **Turning anything on.** No change to the c1 chart, its values, its root, or any host; no apply of any kind.
- **A CI job for `hub-mcp`'s tests.** Not part of this spec's change. A separate change added it after: job `hub-mcp` in workflow `hosts` runs `pytest` for `hosts/hub-mcp` (`.github/hosts-check/run.sh hub-mcp`). On 2026-12-01 the server and that job moved to `services/mcp` and workflow `ci` of `jonhill90/central-hub-app`.

## Acceptance criteria

### Automated

- [ ] `uv run pytest` in `hosts/hub-mcp`: every existing test passes, with the two tests that list the server's tools now expecting `graph_query` and `graph_stats` as well.
- [ ] A new test file, `hosts/hub-mcp/tests/test_graph_read.py`, built on temporary SQLite files with the schema above, shows:
  - `HUB_MCP_GRAPH_DB` unset, empty, or naming no file: both tools return `available: false` and raise nothing;
  - a directory, a file that is not SQLite, and a database missing a table or a column: an error, naming the table or column where one is missing, and never the path;
  - the connection refuses a write (`INSERT`, `UPDATE`, `DELETE`, `DROP`, `CREATE TEMP TABLE`) with `sqlite3.OperationalError`, and the file's bytes are the same after every test;
  - G3: a fact superseded at time T is returned for a `valid_at` or `recorded_at` before T and its replacement after T, and with no time given only the current fact;
  - G4: each fact carries its joined evidence row, all six fields, and a fact whose evidence row is missing (written with foreign keys off) is never returned;
  - G5: `min_trust` keeps only grades at or above it, the order is by grade first, and an unknown grade is refused;
  - `limit` 0, 201, `-1`, `True`, `"5"` and `1.5` are refused; 1 and 200 are accepted; `truncated` is right on both sides of the limit;
  - a bad time (no offset, a fraction of a second, a date only, not a time) is refused, and a `+02:00` time is normalised to UTC;
  - SQL-injection strings as `subject` or `predicate` match nothing and change nothing;
  - `graph_stats` counts entities, evidence, facts, active and superseded facts, and every grade;
  - the server object registers `graph_query` and `graph_stats`.
- [ ] `git diff` of the change touches no file under `hosts/kubernetes/`, and none of `pyproject.toml`, `uv.lock`, `requirements.txt` or `docs/standards/components.yaml`.

### Manual (what the owner checks)

- [ ] Point a local `hub-mcp` (stdio) at a copy of the agents' graph with `HUB_MCP_GRAPH_DB`, call `graph_stats`, and see the counts the graph's own command line prints; call `graph_query` with a subject and see each fact's evidence.
- [ ] Start `hub-mcp` without `HUB_MCP_GRAPH_DB` and see `graph_stats` answer `available: false`, with the other four tools as before.

## Not tested

- `[not tested]` The tools do not exist until the implementing change; once they do, they will have run on no c1 pod, since the chart sets no `HUB_MCP_GRAPH_DB` and stays off.
- `[not tested]` No PostgreSQL server has run the schema; that is Phase 6.3b's.
- `[not tested]` Reading while the loader writes: a reader sees the last committed state, or, while a writer commits, waits up to its busy timeout and then fails with an error; no test runs both at once.
- `[not tested]` Very large graphs: the tests use small files; the agents' graph has three indexes on `facts` that the SQL above leaves out, and no timing is measured here.

## Points to (read when)

- [`services/mcp/README.md`](https://github.com/jonhill90/central-hub-app/blob/main/services/mcp/README.md) in `jonhill90/central-hub-app`, where the server moved from `hosts/hub-mcp` on 2026-12-01: read for the server's tools and settings.
- [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) rule 21: read for why `hub-mcp` stays read-only.
- [STD-0006](../standards/0006-free-and-open-source-components.md): read before adding a database driver in Phase 6.3b.
- SQLite's URI file names, <https://www.sqlite.org/uri.html>, and `PRAGMA query_only`, <https://www.sqlite.org/pragma.html#pragma_query_only>: read for the read-only open.

## Decision log

- 2026-12-01: SQLite through the standard library first, PostgreSQL later behind the same contract. The schema is plain SQL for both, so the tool contract does not change when the store does, and the implementing change adds no dependency, image or database.
- 2026-12-01: an absent graph answers `available: false` rather than an error, so turning the server on somewhere without a graph breaks no client; a graph that is present but wrong is an error, so a broken file is never mistaken for an empty one.
- 2026-12-01: `limit` and the times are refused when out of range, not clamped, so a caller always gets what it asked for or an error.
