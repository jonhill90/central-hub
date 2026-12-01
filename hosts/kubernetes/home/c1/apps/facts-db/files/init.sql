-- Runs once, on the first start of an empty volume, as the database owner in the database POSTGRES_DB names (the image's
-- /docker-entrypoint-initdb.d). The two passwords are read from the mounted Secret with psql's backquote, so they are never
-- in a command line, an environment variable or this file.
\set ON_ERROR_STOP on
\set loader_password `cat /var/run/facts-db/credentials/loader-password`
\set reader_password `cat /var/run/facts-db/credentials/reader-password`

-- No role gets anything by default: CONNECT and TEMPORARY off the database, USAGE off the schema.
REVOKE CONNECT, TEMPORARY ON DATABASE :"DBNAME" FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- facts_loader owns the three tables and writes them; facts_reader can only read them.
CREATE ROLE facts_loader LOGIN PASSWORD :'loader_password';
CREATE ROLE facts_reader LOGIN PASSWORD :'reader_password';
GRANT CONNECT ON DATABASE :"DBNAME" TO facts_loader, facts_reader;
GRANT USAGE ON SCHEMA public TO facts_loader, facts_reader;
ALTER ROLE facts_reader SET default_transaction_read_only = on;
ALTER ROLE facts_reader SET statement_timeout = '5s';

-- The graph read spec's three tables; PostgreSQL always enforces REFERENCES and CHECK.
CREATE TABLE public.entities (
    entity_id  TEXT PRIMARY KEY,
    kind       TEXT NOT NULL,
    label      TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE TABLE public.evidence (
    evidence_id    TEXT PRIMARY KEY,
    source_kind    TEXT NOT NULL,
    source_ref     TEXT NOT NULL,
    content_sha256 TEXT,
    observed_at    TEXT NOT NULL,
    notes          TEXT
);
CREATE TABLE public.facts (
    fact_id       TEXT PRIMARY KEY,
    subject_id    TEXT NOT NULL REFERENCES public.entities(entity_id),
    predicate     TEXT NOT NULL,
    object_value  TEXT NOT NULL,
    trust_grade   TEXT NOT NULL CHECK (trust_grade IN ('measured_live', 'sourced', 'inferred', 'not_tested')),
    evidence_id   TEXT NOT NULL REFERENCES public.evidence(evidence_id),
    valid_from    TEXT NOT NULL,
    valid_to      TEXT,
    recorded_at   TEXT NOT NULL,
    superseded_at TEXT,
    superseded_by TEXT REFERENCES public.facts(fact_id)
);
ALTER TABLE public.entities OWNER TO facts_loader;
ALTER TABLE public.evidence OWNER TO facts_loader;
ALTER TABLE public.facts OWNER TO facts_loader;
GRANT SELECT ON public.entities, public.evidence, public.facts TO facts_reader;
