-- migrate:up
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'notification_service') THEN
        CREATE ROLE notification_service LOGIN;
    END IF;
END
$$;

ALTER ROLE notification_service
    LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE
    NOREPLICATION NOBYPASSRLS;

CREATE SCHEMA IF NOT EXISTS notification;
REVOKE ALL ON SCHEMA notification FROM PUBLIC;

CREATE TABLE notification.notifications (
    id           text        PRIMARY KEY,
    channel      text        NOT NULL,
    target       text,
    subject      text        NOT NULL,
    body         text        NOT NULL,
    format       text        NOT NULL,
    owner        text        NOT NULL,
    source       text        NOT NULL,
    correlation  jsonb       NOT NULL DEFAULT '{}'::jsonb,
    status       text        NOT NULL,
    attempts     integer     NOT NULL DEFAULT 0,
    last_error   text,
    reference    text,
    worker       text,
    lease_until  timestamptz,
    requested_at timestamptz NOT NULL,
    started_at   timestamptz,
    updated_at   timestamptz NOT NULL,
    sent_at      timestamptz,
    CONSTRAINT notifications_id_length_check CHECK (length(id) BETWEEN 1 AND 200),
    CONSTRAINT notifications_channel_length_check CHECK (length(channel) BETWEEN 1 AND 100),
    CONSTRAINT notifications_target_length_check CHECK (length(target) <= 200),
    CONSTRAINT notifications_format_check CHECK (format IN ('markdown', 'text')),
    CONSTRAINT notifications_status_check CHECK (status IN ('PENDING', 'SENDING', 'SENT', 'FAILED')),
    CONSTRAINT notifications_correlation_object_check CHECK (jsonb_typeof(correlation) = 'object'),
    CONSTRAINT notifications_subject_length_check CHECK (length(subject) BETWEEN 1 AND 300),
    CONSTRAINT notifications_body_length_check CHECK (length(body) <= 200000),
    CONSTRAINT notifications_last_error_length_check CHECK (length(last_error) <= 2000)
);

CREATE INDEX notifications_owner_requested_at_idx
    ON notification.notifications (owner, requested_at DESC, id);
CREATE INDEX notifications_requested_at_idx ON notification.notifications (requested_at DESC, id);
CREATE INDEX notifications_pending_idx ON notification.notifications (requested_at, id)
    WHERE status = 'PENDING';
CREATE INDEX notifications_lease_idx ON notification.notifications (lease_until)
    WHERE status = 'SENDING';

GRANT USAGE ON SCHEMA notification TO notification_service;
GRANT SELECT, INSERT, UPDATE, DELETE ON notification.notifications TO notification_service;
ALTER DEFAULT PRIVILEGES IN SCHEMA notification
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO notification_service;

-- migrate:down
ALTER DEFAULT PRIVILEGES IN SCHEMA notification
    REVOKE SELECT, INSERT, UPDATE, DELETE ON TABLES FROM notification_service;
DROP TABLE IF EXISTS notification.notifications;
DROP SCHEMA IF EXISTS notification;
