-- loop-engine's own least-privilege role, loop_app (values.yaml loopApp.enabled). The loop-schema Job runs it as the
-- database owner right after loop-schema.sql, in the same psql --single-transaction -v ON_ERROR_STOP=1 run, so it applies
-- whole or not at all and runs again on every Argo CD sync. loop-schema.sql has just taken every privilege on schema loop
-- from every role but the owner, loop_app included, so this file gives loop_app exactly facts_loader's grants on loop's
-- tables and sequences again, read from the catalog: when loop-schema.sql changes facts_loader's grants, loop_app's follow.
-- loop_app gets nothing on schema public, where facts_loader owns the graph's tables. The password is read from the
-- mounted Secret with psql's backquote, so it is never in a command line, an environment variable or this file.
\set ON_ERROR_STOP on
\set loop_app_password `cat /var/run/facts-db/credentials/loop-app-password`

SELECT NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'loop_app') AS loop_app_missing \gset
\if :loop_app_missing
CREATE ROLE loop_app;
\endif
-- Set again on every run, so a changed password or attribute does not survive it.
ALTER ROLE loop_app WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS
  PASSWORD :'loop_app_password';

-- No member of any role, so it inherits nothing and can SET ROLE to nothing.
DO $$
DECLARE
  parent TEXT;
BEGIN
  FOR parent IN SELECT roleid::regrole::text FROM pg_auth_members WHERE member = 'loop_app'::regrole LOOP
    EXECUTE format('REVOKE %s FROM loop_app', parent);
  END LOOP;
END
$$;

-- The database: CONNECT only, never CREATE or TEMPORARY.
REVOKE ALL ON DATABASE :"DBNAME" FROM loop_app;
GRANT CONNECT ON DATABASE :"DBNAME" TO loop_app;

-- Schema public (the graph, owned by facts_loader): nothing at all.
REVOKE ALL ON SCHEMA public FROM loop_app;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM loop_app;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM loop_app;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM loop_app;

-- Schema loop: USAGE, and each of facts_loader's table and sequence privileges, one by one.
GRANT USAGE ON SCHEMA loop TO loop_app;
DO $$
DECLARE
  g RECORD;
BEGIN
  FOR g IN
    SELECT c.oid::regclass::text AS rel, c.relkind, a.privilege_type
      FROM pg_class c, aclexplode(c.relacl) a
     WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = 'facts_loader'::regrole
  LOOP
    IF g.relkind = 'S' THEN
      EXECUTE format('GRANT %s ON SEQUENCE %s TO loop_app', g.privilege_type, g.rel);
    ELSE
      EXECUTE format('GRANT %s ON TABLE %s TO loop_app', g.privilege_type, g.rel);
    END IF;
  END LOOP;
END
$$;

-- Checked before the commit: loop_app's grants on schema loop are facts_loader's, no more and no less, and it holds
-- nothing on schema public. Either check failing rolls the whole run back.
DO $$
BEGIN
  IF EXISTS (
    (SELECT c.oid, a.privilege_type FROM pg_class c, aclexplode(c.relacl) a
      WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = 'loop_app'::regrole
     EXCEPT
     SELECT c.oid, a.privilege_type FROM pg_class c, aclexplode(c.relacl) a
      WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = 'facts_loader'::regrole)
    UNION ALL
    (SELECT c.oid, a.privilege_type FROM pg_class c, aclexplode(c.relacl) a
      WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = 'facts_loader'::regrole
     EXCEPT
     SELECT c.oid, a.privilege_type FROM pg_class c, aclexplode(c.relacl) a
      WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = 'loop_app'::regrole)
  ) THEN
    RAISE EXCEPTION 'loop_app''s grants on schema loop are not facts_loader''s';
  END IF;
  IF has_schema_privilege('loop_app', 'public', 'USAGE') OR has_schema_privilege('loop_app', 'public', 'CREATE')
     OR EXISTS (SELECT 1 FROM pg_class c, aclexplode(c.relacl) a
                 WHERE c.relnamespace = 'public'::regnamespace AND a.grantee IN ('loop_app'::regrole::oid, 0::oid)) THEN
    RAISE EXCEPTION 'loop_app holds a privilege on schema public';
  END IF;
END
$$;
