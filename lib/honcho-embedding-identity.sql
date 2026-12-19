-- Run as postgres in the Honcho database. The marker and app data travel in
-- the same logical backup, but Honcho's application role cannot edit it.
BEGIN;
SET LOCAL search_path TO pg_catalog;
SET LOCAL lock_timeout TO '10s';
SELECT pg_advisory_xact_lock(449406931312925670);
SELECT set_config('honcho_pilot.model', :'model', true),
       set_config('honcho_pilot.digest', :'digest', true),
       set_config('honcho_pilot.dimensions', :'dimensions', true),
       set_config('honcho_pilot.record', :'record', true);

CREATE SCHEMA IF NOT EXISTS honcho_pilot AUTHORIZATION postgres;
DO $ownership$
BEGIN
    IF (SELECT nspowner FROM pg_namespace WHERE nspname = 'honcho_pilot')
        IS DISTINCT FROM 'postgres'::regrole::oid THEN
        RAISE EXCEPTION 'Honcho: unexpected owner of embedding identity schema';
    END IF;
END
$ownership$;
REVOKE ALL ON SCHEMA honcho_pilot FROM PUBLIC, honcho;
CREATE TABLE IF NOT EXISTS honcho_pilot.embedding_identity (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    model text NOT NULL,
    digest text NOT NULL,
    dimensions integer NOT NULL
);
DO $ownership$
BEGIN
    IF (SELECT relowner FROM pg_class WHERE oid = 'honcho_pilot.embedding_identity'::regclass)
        IS DISTINCT FROM 'postgres'::regrole::oid THEN
        RAISE EXCEPTION 'Honcho: unexpected owner of embedding identity table';
    END IF;
END
$ownership$;
REVOKE ALL ON TABLE honcho_pilot.embedding_identity FROM PUBLIC, honcho;

DO $guard$
DECLARE
    identity honcho_pilot.embedding_identity%ROWTYPE;
    relation record;
    populated boolean;
    wanted_model text := current_setting('honcho_pilot.model');
    wanted_digest text := current_setting('honcho_pilot.digest');
    wanted_dimensions integer := current_setting('honcho_pilot.dimensions')::integer;
BEGIN
    SELECT * INTO identity FROM honcho_pilot.embedding_identity;
    IF FOUND THEN
        IF (identity.model, identity.digest, identity.dimensions)
            IS DISTINCT FROM (wanted_model, wanted_digest, wanted_dimensions) THEN
            RAISE EXCEPTION 'Honcho: stored embedding identity differs; refusing to start';
        END IF;
        RETURN;
    END IF;

    -- Inspect all app tables, not just vector columns. Only migration
    -- bookkeeping and the v3.8.0 migration's single default tenant seed are
    -- allowed on retries. Any data in an unmarked pilot needs operator review.
    FOR relation IN
        SELECT n.nspname, c.relname FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'honcho_pilot')
          AND n.nspname !~ '^pg_(toast|temp)'
          AND c.relkind IN ('r', 'p', 'f', 'm')
          AND NOT (n.nspname = 'public' AND c.relname = 'alembic_version')
        ORDER BY n.nspname, c.relname
    LOOP
        EXECUTE format('LOCK TABLE %I.%I IN SHARE MODE', relation.nspname, relation.relname);
        IF (relation.nspname, relation.relname) = ('public', 'tenants') THEN
            SELECT EXISTS (
                SELECT FROM public.tenants AS tenant
                WHERE (to_jsonb(tenant) - 'created_at' - 'derivation_paused' - 'tier' - 'purge_requested_at')
                    IS DISTINCT FROM '{"tenant_id":"default","vector_correlation_id":null}'::jsonb
                   OR COALESCE(to_jsonb(tenant)->'purge_requested_at', 'null'::jsonb) != 'null'::jsonb
                   OR COALESCE(to_jsonb(tenant)->'derivation_paused', 'false'::jsonb) != 'false'::jsonb
                   OR COALESCE(to_jsonb(tenant)->'tier', '"dedicated"'::jsonb) != '"dedicated"'::jsonb
            ) INTO populated;
        ELSE
            EXECUTE format('SELECT EXISTS (SELECT FROM %I.%I)', relation.nspname, relation.relname)
                INTO populated;
        END IF;
        IF populated THEN
            RAISE EXCEPTION 'Honcho: unmarked database is populated; refusing to adopt it';
        END IF;
    END LOOP;

    -- The first check (before migrations) never blesses a database. Recheck
    -- after both upstream scripts succeed and before the API can serve writes.
    IF current_setting('honcho_pilot.record')::boolean THEN
        INSERT INTO honcho_pilot.embedding_identity (model, digest, dimensions)
        VALUES (wanted_model, wanted_digest, wanted_dimensions);
    END IF;
END
$guard$;
COMMIT;
