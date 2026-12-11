-- migrate:up
DROP POLICY IF EXISTS workflows_owner_only ON tasker.workflows;
ALTER TABLE tasker.workflows NO FORCE ROW LEVEL SECURITY;
ALTER TABLE tasker.workflows DISABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS block_favorites_owner_only ON tasker.block_favorites;
ALTER TABLE tasker.block_favorites NO FORCE ROW LEVEL SECURITY;
ALTER TABLE tasker.block_favorites DISABLE ROW LEVEL SECURITY;

ALTER TABLE tasker.workflows ALTER COLUMN owner DROP DEFAULT;
ALTER TABLE tasker.block_favorites ALTER COLUMN owner DROP DEFAULT;

ALTER DEFAULT PRIVILEGES IN SCHEMA tasker
    REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM tasker_web;
REVOKE ALL ON ALL TABLES IN SCHEMA tasker FROM tasker_web;
REVOKE USAGE ON SCHEMA tasker FROM tasker_web;

DROP FUNCTION IF EXISTS tasker.check_request();
DROP FUNCTION IF EXISTS tasker.current_username();

REVOKE tasker_web FROM postgrest;
DROP ROLE IF EXISTS tasker_web;

-- migrate:down
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'tasker_web') THEN
        CREATE ROLE tasker_web NOLOGIN;
    END IF;
END
$$;

GRANT tasker_web TO postgrest;

CREATE FUNCTION tasker.current_username() RETURNS text
    LANGUAGE sql STABLE
AS $$
    SELECT nullif(current_setting('request.headers', true)::json ->> 'remote-user', '')
$$;

CREATE FUNCTION tasker.check_request() RETURNS void
    LANGUAGE plpgsql STABLE
AS $$
DECLARE
    expected text := nullif(current_setting('app.settings.gateway_secret', true), '');
    headers  json := coalesce(nullif(current_setting('request.headers', true), '')::json, '{}'::json);
BEGIN
    IF expected IS NULL OR (headers ->> 'x-gateway-secret') IS DISTINCT FROM expected THEN
        RAISE SQLSTATE 'PT403' USING MESSAGE = 'Requests must come through the homelab gateway';
    END IF;

    IF tasker.current_username() IS NULL THEN
        RAISE SQLSTATE 'PT401' USING MESSAGE = 'Sign in to use Tasker';
    END IF;
END
$$;

GRANT USAGE ON SCHEMA tasker TO tasker_web;
GRANT SELECT, INSERT, UPDATE, DELETE ON tasker.workflows, tasker.block_favorites TO tasker_web;
ALTER DEFAULT PRIVILEGES IN SCHEMA tasker
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO tasker_web;
REVOKE ALL ON FUNCTION tasker.current_username(), tasker.check_request() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tasker.current_username(), tasker.check_request() TO tasker_web;

ALTER TABLE tasker.workflows ALTER COLUMN owner SET DEFAULT tasker.current_username();
ALTER TABLE tasker.block_favorites ALTER COLUMN owner SET DEFAULT tasker.current_username();

ALTER TABLE tasker.workflows ENABLE ROW LEVEL SECURITY;
ALTER TABLE tasker.workflows FORCE ROW LEVEL SECURITY;
CREATE POLICY workflows_owner_only ON tasker.workflows
    FOR ALL
    TO tasker_web
    USING (owner = tasker.current_username())
    WITH CHECK (owner = tasker.current_username());

ALTER TABLE tasker.block_favorites ENABLE ROW LEVEL SECURITY;
ALTER TABLE tasker.block_favorites FORCE ROW LEVEL SECURITY;
CREATE POLICY block_favorites_owner_only ON tasker.block_favorites
    FOR ALL
    TO tasker_web
    USING (owner = tasker.current_username())
    WITH CHECK (owner = tasker.current_username());
