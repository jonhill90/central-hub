-- loop-engine's checkpoint schema `loop` (central-hub-app services/loop-engine/sql/loop_schema.sql at 005e0ad8, specs
-- 0019, 0028, 0031, 0032 and 0033): its statements as they are there, without its BEGIN and COMMIT, then the grants below.
-- The loop-schema Job runs it as the database owner with psql --single-transaction -v ON_ERROR_STOP=1, so it applies whole
-- or not at all, and runs it again on every Argo CD sync. Applying it again is safe: every statement creates only what is
-- missing (IF NOT EXISTS, ADD COLUMN IF NOT EXISTS) or puts back a function, trigger or CHECK constraint with the same
-- text (OR REPLACE, or DROP CONSTRAINT IF EXISTS then ADD), so no row is dropped, and nothing in schema public changes.
-- The owner owns schema `loop` and its tables, so neither role below can alter, truncate or drop them.
-- Steps, events, the usage ledger and the retrieval log are append-only: a trigger refuses UPDATE, DELETE and TRUNCATE,
-- whoever asks. A run row changes only its status, final node, receipt and observed fields, and never leaves DELIVERED or
-- ABORTED. A steer message is consumed once. UNKNOWN (spec 0028) is a run whose end was not observed: it is not final.
-- No table needs an extension: embeddings are JSON text. A cost is NULL when it was not reported.

-- 0x6c6f6f70 is 'loop' in ASCII: the key every migration of this file waits on.
SELECT pg_advisory_xact_lock(1819242352);

CREATE SCHEMA IF NOT EXISTS loop;

CREATE TABLE IF NOT EXISTS loop.runs (
  run_id         TEXT PRIMARY KEY CHECK (run_id ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'),
  graph_id       TEXT NOT NULL CHECK (length(graph_id) BETWEEN 1 AND 128),
  graph_sha256   TEXT NOT NULL CHECK (graph_sha256 ~ '^[0-9a-f]{64}$'),
  inputs         JSONB NOT NULL,
  status         TEXT NOT NULL CHECK (status IN ('RUNNING', 'PAUSED_ASK', 'DELIVERED', 'ABORTED', 'FAILED', 'UNKNOWN')),
  final_node     TEXT,
  receipt        JSONB,
  receipt_sha256 TEXT CHECK (receipt_sha256 IS NULL OR receipt_sha256 ~ '^[0-9a-f]{64}$'),
  created_at     TIMESTAMPTZ NOT NULL,
  updated_at     TIMESTAMPTZ NOT NULL
);
-- Spec 0028: the run's changed files (the collision check's input), and what the engine observed of it.
ALTER TABLE loop.runs
  ADD COLUMN IF NOT EXISTS changed_files_json TEXT NOT NULL DEFAULT '[]',
  ADD COLUMN IF NOT EXISTS harness            TEXT CHECK (harness IS NULL OR harness ~ '^[a-z][a-z0-9-]{0,31}$'),
  ADD COLUMN IF NOT EXISTS session_id         TEXT CHECK (session_id IS NULL OR length(session_id) BETWEEN 1 AND 256),
  ADD COLUMN IF NOT EXISTS base_sha           TEXT CHECK (base_sha IS NULL OR base_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  ADD COLUMN IF NOT EXISTS head_sha           TEXT CHECK (head_sha IS NULL OR head_sha ~ '^[0-9a-f]{40}([0-9a-f]{24})?$'),
  ADD COLUMN IF NOT EXISTS cost_usd           NUMERIC(10,6) CHECK (cost_usd IS NULL OR cost_usd >= 0);
-- A table made by an older file has the old status list; this one replaces it with the same text each time.
ALTER TABLE loop.runs DROP CONSTRAINT IF EXISTS runs_status_check;
ALTER TABLE loop.runs ADD CONSTRAINT runs_status_check
  CHECK (status IN ('RUNNING', 'PAUSED_ASK', 'DELIVERED', 'ABORTED', 'FAILED', 'UNKNOWN'));

CREATE TABLE IF NOT EXISTS loop.steps (
  seq                  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id               TEXT NOT NULL REFERENCES loop.runs (run_id),
  step_index           INTEGER NOT NULL CHECK (step_index >= 0),
  node_id              TEXT NOT NULL,
  round_num            INTEGER NOT NULL CHECK (round_num >= 1),
  status               TEXT NOT NULL CHECK (status IN ('ok', 'crash', 'timeout', 'malformed')),
  verdict              TEXT CHECK (verdict IN ('PASS', 'FAIL', 'BLOCKED', 'ESCALATE', 'YES', 'NO')),
  output               JSONB NOT NULL,
  reviewed_diff_sha256 TEXT CHECK (reviewed_diff_sha256 IS NULL OR reviewed_diff_sha256 ~ '^[0-9a-f]{64}$'),
  receipt_sha256       TEXT NOT NULL CHECK (receipt_sha256 ~ '^[0-9a-f]{64}$'),
  tokens_in            BIGINT NOT NULL DEFAULT 0 CHECK (tokens_in >= 0),
  tokens_out           BIGINT NOT NULL DEFAULT 0 CHECK (tokens_out >= 0),
  next_node            TEXT,
  created_at           TIMESTAMPTZ NOT NULL
);
ALTER TABLE loop.steps
  ADD COLUMN IF NOT EXISTS cost_usd      NUMERIC(10,6) CHECK (cost_usd IS NULL OR cost_usd >= 0),
  ADD COLUMN IF NOT EXISTS by_model_json TEXT;
CREATE INDEX IF NOT EXISTS steps_run_index ON loop.steps (run_id, step_index);

CREATE TABLE IF NOT EXISTS loop.events (
  event_id   BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id     TEXT NOT NULL REFERENCES loop.runs (run_id),
  kind       TEXT NOT NULL CHECK (kind IN ('created', 'resumed', 'ask', 'answer', 'steer', 'finished',
                                         'collision_override', 'reclaim_freed')),
  node_id    TEXT,
  step_index INTEGER CHECK (step_index IS NULL OR step_index >= 0),
  body       JSONB NOT NULL,
  created_at TIMESTAMPTZ NOT NULL
);
-- A table made by an older file has the old kind list; this one replaces it with the same text each time
-- (collision_override, spec 0028; reclaim_freed, spec 0031).
ALTER TABLE loop.events DROP CONSTRAINT IF EXISTS events_kind_check;
ALTER TABLE loop.events ADD CONSTRAINT events_kind_check
  CHECK (kind IN ('created', 'resumed', 'ask', 'answer', 'steer', 'finished', 'collision_override',
                  'reclaim_freed'));
CREATE INDEX IF NOT EXISTS events_run ON loop.events (run_id, event_id);

CREATE TABLE IF NOT EXISTS loop.steer_inbox (
  steer_id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id              TEXT NOT NULL REFERENCES loop.runs (run_id),
  message             TEXT NOT NULL CHECK (length(message) BETWEEN 1 AND 4000),
  created_at          TIMESTAMPTZ NOT NULL,
  consumed_step_index INTEGER CHECK (consumed_step_index IS NULL OR consumed_step_index >= 0),
  consumed_at         TIMESTAMPTZ,
  CHECK ((consumed_step_index IS NULL) = (consumed_at IS NULL))
);
CREATE INDEX IF NOT EXISTS steer_inbox_run ON loop.steer_inbox (run_id, steer_id);

-- Spec 0032: the policy gate's usage ledger, one row per model call, append-only. The same columns as
-- SqliteUsageLedger in src/loop_engine/policy_gate.py. run_id is NULL for a call outside a run; it is not a foreign
-- key, so a run kept in a SQLite file can still be billed here. A cost is NULL when it was not reported, never 0.
CREATE TABLE IF NOT EXISTS loop.usage_ledger (
  usage_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  principal   TEXT NOT NULL CHECK (length(principal) BETWEEN 1 AND 128),
  run_id      TEXT CHECK (run_id IS NULL OR run_id ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'),
  model       TEXT NOT NULL CHECK (length(model) BETWEEN 1 AND 256),
  tokens_in   INTEGER NOT NULL CHECK (tokens_in >= 0),
  tokens_out  INTEGER NOT NULL CHECK (tokens_out >= 0),
  cost_usd    NUMERIC(10,6) CHECK (cost_usd IS NULL OR cost_usd >= 0),
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS usage_ledger_principal_time ON loop.usage_ledger (principal, recorded_at);

-- Spec 0033: documents for retrieval, their chunks, and the log of every search (the citation trail). The same columns
-- as SqliteRagStore in src/loop_engine/rag_store.py. A document is stored once per content_sha256, the key facts-db's
-- evidence.content_sha256 holds. An embedding is a JSON array, or NULL; a search without one says so in the log.
CREATE TABLE IF NOT EXISTS loop.rag_documents (
  doc_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  source_ref     TEXT NOT NULL CHECK (length(source_ref) BETWEEN 1 AND 2048),
  content_sha256 TEXT NOT NULL UNIQUE CHECK (content_sha256 ~ '^[0-9a-f]{64}$'),
  title          TEXT CHECK (title IS NULL OR length(title) BETWEEN 1 AND 512),
  recorded_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS loop.rag_chunks (
  chunk_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  doc_id         BIGINT NOT NULL REFERENCES loop.rag_documents (doc_id),
  chunk_index    INTEGER NOT NULL CHECK (chunk_index >= 0),
  content        TEXT NOT NULL,
  token_count    INTEGER NOT NULL CHECK (token_count >= 0),
  chunk_sha256   TEXT NOT NULL CHECK (chunk_sha256 ~ '^[0-9a-f]{64}$'),
  embedding_json TEXT CHECK (embedding_json IS NULL OR jsonb_typeof(embedding_json::jsonb) = 'array'),
  UNIQUE (doc_id, chunk_index)
);
CREATE INDEX IF NOT EXISTS rag_chunks_fts ON loop.rag_chunks USING GIN (to_tsvector('english', content));

CREATE TABLE IF NOT EXISTS loop.rag_retrievals (
  retrieval_id     BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  run_id           TEXT CHECK (run_id IS NULL OR run_id ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'),
  query_text       TEXT NOT NULL CHECK (length(query_text) BETWEEN 1 AND 4000),
  chunk_ids_json   TEXT NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(chunk_ids_json::jsonb) = 'array'),
  vector_search_ok BOOLEAN NOT NULL,
  fallback_reason  TEXT,
  recorded_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK ((vector_search_ok AND fallback_reason IS NULL)
         OR (NOT vector_search_ok AND fallback_reason IS NOT NULL
             AND fallback_reason IN ('no_query_embedding', 'no_chunk_embeddings', 'dimension_mismatch',
                                     'vector_probe_error')))
);
CREATE INDEX IF NOT EXISTS rag_retrievals_run ON loop.rag_retrievals (run_id, retrieval_id);

CREATE OR REPLACE FUNCTION loop.refuse_change() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'loop.% is append-only', TG_TABLE_NAME;
END
$$;

CREATE OR REPLACE TRIGGER steps_append_only BEFORE UPDATE OR DELETE ON loop.steps
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER steps_no_truncate BEFORE TRUNCATE ON loop.steps
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER events_append_only BEFORE UPDATE OR DELETE ON loop.events
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER events_no_truncate BEFORE TRUNCATE ON loop.events
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER steer_inbox_no_delete BEFORE DELETE ON loop.steer_inbox
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER steer_inbox_no_truncate BEFORE TRUNCATE ON loop.steer_inbox
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER runs_no_delete BEFORE DELETE ON loop.runs
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER runs_no_truncate BEFORE TRUNCATE ON loop.runs
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER usage_ledger_append_only BEFORE UPDATE OR DELETE ON loop.usage_ledger
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER usage_ledger_no_truncate BEFORE TRUNCATE ON loop.usage_ledger
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER rag_retrievals_append_only BEFORE UPDATE OR DELETE ON loop.rag_retrievals
  FOR EACH ROW EXECUTE FUNCTION loop.refuse_change();
CREATE OR REPLACE TRIGGER rag_retrievals_no_truncate BEFORE TRUNCATE ON loop.rag_retrievals
  FOR EACH STATEMENT EXECUTE FUNCTION loop.refuse_change();

CREATE OR REPLACE FUNCTION loop.steer_consumed_once() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.consumed_at IS NOT NULL
     OR NEW.steer_id <> OLD.steer_id OR NEW.run_id <> OLD.run_id
     OR NEW.message <> OLD.message OR NEW.created_at <> OLD.created_at THEN
    RAISE EXCEPTION 'loop.steer_inbox: a message is consumed once and never changed';
  END IF;
  RETURN NEW;
END
$$;
CREATE OR REPLACE TRIGGER steer_inbox_consumed_once BEFORE UPDATE ON loop.steer_inbox
  FOR EACH ROW EXECUTE FUNCTION loop.steer_consumed_once();

CREATE OR REPLACE FUNCTION loop.run_identity_fixed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.run_id <> OLD.run_id OR NEW.graph_id <> OLD.graph_id OR NEW.graph_sha256 <> OLD.graph_sha256
     OR NEW.inputs <> OLD.inputs OR NEW.created_at <> OLD.created_at
     OR NEW.changed_files_json <> OLD.changed_files_json THEN
    RAISE EXCEPTION 'loop.runs: a run''s identity, graph, inputs and changed files never change';
  END IF;
  IF OLD.status IN ('DELIVERED', 'ABORTED') THEN
    RAISE EXCEPTION 'loop.runs: a % run is final', OLD.status;
  END IF;
  RETURN NEW;
END
$$;
CREATE OR REPLACE TRIGGER runs_identity_fixed BEFORE UPDATE ON loop.runs
  FOR EACH ROW EXECUTE FUNCTION loop.run_identity_fixed();

-- Who may do what, set again from nothing on each run so a stray grant does not survive it: every role but the owner, and
-- PUBLIC, loses everything on the schema, its tables (and so their columns), sequences and functions. Then nobody gets
-- the schema by default; facts_reader (hub-mcp and central-hub-app, with the password they already have) reads every
-- table; facts_loader (until loop-engine has a role of its own) writes runs and the steer inbox, and only adds steps,
-- events, usage ledger rows, retrieval documents and chunks, and retrieval log rows. No role here gets DELETE or
-- TRUNCATE, or UPDATE on anything but runs and the steer inbox.
DO $$
DECLARE
  who TEXT;
BEGIN
  FOR who IN SELECT rolname FROM pg_roles WHERE rolname <> current_user LOOP
    EXECUTE format('REVOKE ALL ON SCHEMA loop FROM %I', who);
    EXECUTE format('REVOKE ALL ON ALL TABLES IN SCHEMA loop FROM %I', who);
    EXECUTE format('REVOKE ALL ON ALL SEQUENCES IN SCHEMA loop FROM %I', who);
    EXECUTE format('REVOKE ALL ON ALL FUNCTIONS IN SCHEMA loop FROM %I', who);
  END LOOP;
END
$$;
REVOKE ALL ON SCHEMA loop FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA loop FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA loop FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA loop FROM PUBLIC;
GRANT USAGE ON SCHEMA loop TO facts_reader, facts_loader;
GRANT SELECT ON ALL TABLES IN SCHEMA loop TO facts_reader;
GRANT SELECT, INSERT, UPDATE ON loop.runs, loop.steer_inbox TO facts_loader;
GRANT SELECT, INSERT ON loop.steps, loop.events TO facts_loader;
GRANT SELECT, INSERT ON loop.usage_ledger, loop.rag_documents, loop.rag_chunks, loop.rag_retrievals TO facts_loader;
