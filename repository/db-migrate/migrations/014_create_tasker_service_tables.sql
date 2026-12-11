-- migrate:up
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'tasker_service') THEN
        CREATE ROLE tasker_service LOGIN;
    END IF;
END
$$;

ALTER ROLE tasker_service
    LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

CREATE FUNCTION tasker.cards_from_blocks(blocks jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
AS $$
DECLARE
    result jsonb := '[]'::jsonb;
    block  jsonb;
BEGIN
    FOR block IN SELECT value FROM jsonb_array_elements(coalesce(blocks, '[]'::jsonb)) LOOP
        IF jsonb_typeof(block -> 'config' -> 'blocks') = 'array' THEN
            block := jsonb_set(
                block,
                '{config}',
                ((block -> 'config') - 'blocks')
                    || jsonb_build_object('cards', tasker.cards_from_blocks(block -> 'config' -> 'blocks'))
            );
        END IF;
        result := result || jsonb_build_array(block);
    END LOOP;
    RETURN result;
END
$$;

ALTER TABLE tasker.workflows RENAME COLUMN blocks TO cards;
ALTER TABLE tasker.workflows RENAME CONSTRAINT workflows_blocks_array_check TO workflows_cards_array_check;
UPDATE tasker.workflows SET cards = tasker.cards_from_blocks(cards);
ALTER TABLE tasker.workflows
    ALTER COLUMN updated_at DROP DEFAULT,
    ADD COLUMN description text        NOT NULL DEFAULT '',
    ADD COLUMN state       text        NOT NULL DEFAULT 'ACTIVE',
    ADD COLUMN version     integer     NOT NULL DEFAULT 1,
    ADD COLUMN created_at  timestamptz,
    ADD CONSTRAINT workflows_description_length_check CHECK (length(description) <= 2000),
    ADD CONSTRAINT workflows_state_check CHECK (state IN ('ACTIVE', 'PAUSED', 'ARCHIVED')),
    ADD CONSTRAINT workflows_version_check CHECK (version >= 1);
UPDATE tasker.workflows SET created_at = updated_at;
ALTER TABLE tasker.workflows
    ALTER COLUMN created_at SET NOT NULL,
    ALTER COLUMN state DROP DEFAULT,
    ALTER COLUMN version DROP DEFAULT;

ALTER TABLE tasker.block_favorites RENAME TO favorite_cards;
ALTER TABLE tasker.favorite_cards RENAME CONSTRAINT block_favorites_pkey TO favorite_cards_pkey;
ALTER TABLE tasker.favorite_cards
    RENAME CONSTRAINT block_favorites_name_length_check TO favorite_cards_name_length_check;
ALTER TABLE tasker.favorite_cards
    RENAME CONSTRAINT block_favorites_config_object_check TO favorite_cards_config_object_check;
ALTER INDEX tasker.block_favorites_owner_created_at_idx RENAME TO favorite_cards_owner_created_at_idx;
ALTER TABLE tasker.favorite_cards ALTER COLUMN created_at DROP DEFAULT;
UPDATE tasker.favorite_cards
    SET config = (config - 'blocks') || jsonb_build_object('cards', tasker.cards_from_blocks(config -> 'blocks'))
    WHERE jsonb_typeof(config -> 'blocks') = 'array';

DROP FUNCTION tasker.cards_from_blocks(jsonb);

CREATE TABLE tasker.schedules (
    workflow_id uuid        PRIMARY KEY REFERENCES tasker.workflows (id) ON DELETE CASCADE,
    cron        text        NOT NULL,
    timezone    text        NOT NULL,
    next_run_at timestamptz,
    last_run_at timestamptz,
    CONSTRAINT schedules_cron_length_check CHECK (length(cron) BETWEEN 1 AND 120),
    CONSTRAINT schedules_timezone_length_check CHECK (length(timezone) BETWEEN 1 AND 64)
);

CREATE INDEX schedules_due_idx ON tasker.schedules (next_run_at) WHERE next_run_at IS NOT NULL;

CREATE TABLE tasker.runs (
    id                  uuid        PRIMARY KEY,
    workflow_id         uuid,
    workflow_version    integer,
    name                text        NOT NULL,
    owner               text        NOT NULL,
    trigger             text        NOT NULL,
    status              text        NOT NULL,
    snapshot            jsonb       NOT NULL,
    output              jsonb,
    error               text,
    worker              text,
    lease_until         timestamptz,
    cancel_requested_at timestamptz,
    requested_at        timestamptz NOT NULL,
    started_at          timestamptz,
    finished_at         timestamptz,
    CONSTRAINT runs_name_length_check CHECK (length(name) BETWEEN 1 AND 200),
    CONSTRAINT runs_trigger_check CHECK (trigger IN ('manual', 'schedule')),
    CONSTRAINT runs_status_check
        CHECK (status IN ('QUEUED', 'RUNNING', 'SUCCEEDED', 'FAILED', 'CANCELLED')),
    CONSTRAINT runs_snapshot_object_check CHECK (jsonb_typeof(snapshot) = 'object')
);

CREATE INDEX runs_owner_requested_at_idx ON tasker.runs (owner, requested_at DESC);
CREATE INDEX runs_workflow_requested_at_idx ON tasker.runs (workflow_id, requested_at DESC);
CREATE INDEX runs_queued_idx ON tasker.runs (requested_at, id) WHERE status = 'QUEUED';
CREATE INDEX runs_lease_idx ON tasker.runs (lease_until) WHERE status = 'RUNNING';
CREATE INDEX runs_finished_at_idx ON tasker.runs (finished_at);

CREATE TABLE tasker.run_steps (
    run_id      uuid        NOT NULL REFERENCES tasker.runs (id) ON DELETE CASCADE,
    card_path   text        NOT NULL,
    kind        text        NOT NULL,
    label       text        NOT NULL,
    status      text        NOT NULL,
    output      jsonb,
    error       text,
    started_at  timestamptz NOT NULL,
    finished_at timestamptz,
    PRIMARY KEY (run_id, card_path),
    CONSTRAINT run_steps_status_check
        CHECK (status IN ('RUNNING', 'SUCCEEDED', 'FAILED', 'SKIPPED', 'CANCELLED'))
);

CREATE TABLE tasker.outbox (
    id            text        PRIMARY KEY,
    topic         text        NOT NULL,
    key           text,
    event         jsonb       NOT NULL,
    status        text        NOT NULL DEFAULT 'PENDING',
    attempts      integer     NOT NULL DEFAULT 0,
    last_error    text,
    trace_context jsonb       NOT NULL DEFAULT '{}'::jsonb,
    created_at    timestamptz NOT NULL DEFAULT now(),
    published_at  timestamptz,
    CONSTRAINT outbox_status_check CHECK (status IN ('PENDING', 'PUBLISHED', 'FAILED'))
);

CREATE INDEX outbox_pending_idx ON tasker.outbox (created_at, id) WHERE status = 'PENDING';
CREATE INDEX outbox_published_at_idx ON tasker.outbox (published_at) WHERE status = 'PUBLISHED';

GRANT USAGE ON SCHEMA tasker TO tasker_service;
GRANT SELECT, INSERT, UPDATE, DELETE ON
    tasker.workflows, tasker.schedules, tasker.runs, tasker.run_steps,
    tasker.favorite_cards, tasker.outbox
    TO tasker_service;
ALTER DEFAULT PRIVILEGES IN SCHEMA tasker
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO tasker_service;

-- migrate:down
ALTER DEFAULT PRIVILEGES IN SCHEMA tasker
    REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM tasker_service;
REVOKE ALL ON ALL TABLES IN SCHEMA tasker FROM tasker_service;
REVOKE USAGE ON SCHEMA tasker FROM tasker_service;

DROP TABLE IF EXISTS tasker.outbox;
DROP TABLE IF EXISTS tasker.run_steps;
DROP TABLE IF EXISTS tasker.runs;
DROP TABLE IF EXISTS tasker.schedules;

CREATE FUNCTION tasker.blocks_from_cards(cards jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE
AS $$
DECLARE
    result jsonb := '[]'::jsonb;
    card   jsonb;
BEGIN
    FOR card IN SELECT value FROM jsonb_array_elements(coalesce(cards, '[]'::jsonb)) LOOP
        IF jsonb_typeof(card -> 'config' -> 'cards') = 'array' THEN
            card := jsonb_set(
                card,
                '{config}',
                ((card -> 'config') - 'cards')
                    || jsonb_build_object('blocks', tasker.blocks_from_cards(card -> 'config' -> 'cards'))
            );
        END IF;
        result := result || jsonb_build_array(card);
    END LOOP;
    RETURN result;
END
$$;

UPDATE tasker.favorite_cards
    SET config = (config - 'cards') || jsonb_build_object('blocks', tasker.blocks_from_cards(config -> 'cards'))
    WHERE jsonb_typeof(config -> 'cards') = 'array';
ALTER TABLE tasker.favorite_cards ALTER COLUMN created_at SET DEFAULT now();
ALTER INDEX tasker.favorite_cards_owner_created_at_idx RENAME TO block_favorites_owner_created_at_idx;
ALTER TABLE tasker.favorite_cards
    RENAME CONSTRAINT favorite_cards_config_object_check TO block_favorites_config_object_check;
ALTER TABLE tasker.favorite_cards
    RENAME CONSTRAINT favorite_cards_name_length_check TO block_favorites_name_length_check;
ALTER TABLE tasker.favorite_cards RENAME CONSTRAINT favorite_cards_pkey TO block_favorites_pkey;
ALTER TABLE tasker.favorite_cards RENAME TO block_favorites;

ALTER TABLE tasker.workflows
    DROP CONSTRAINT workflows_version_check,
    DROP CONSTRAINT workflows_state_check,
    DROP CONSTRAINT workflows_description_length_check,
    DROP COLUMN created_at,
    DROP COLUMN version,
    DROP COLUMN state,
    DROP COLUMN description,
    ALTER COLUMN updated_at SET DEFAULT now();
UPDATE tasker.workflows SET cards = tasker.blocks_from_cards(cards);
ALTER TABLE tasker.workflows RENAME CONSTRAINT workflows_cards_array_check TO workflows_blocks_array_check;
ALTER TABLE tasker.workflows RENAME COLUMN cards TO blocks;

DROP FUNCTION tasker.blocks_from_cards(jsonb);
