BEGIN;

CREATE TABLE IF NOT EXISTS notification_dispatch (
    id                       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id                varchar(255) NOT NULL,
    job_id                   varchar(128) NOT NULL,
    occurrence_id            varchar(512) NOT NULL,
    occurrence_at            timestamptz NOT NULL,
    schedule_id              varchar(128),
    schedule_revision        bigint,
    schedule_advanced        boolean NOT NULL DEFAULT false,
    available_at             timestamptz NOT NULL,
    priority                 smallint NOT NULL DEFAULT 1 CHECK (priority BETWEEN 0 AND 3),
    state                    varchar(16) NOT NULL DEFAULT 'READY',
    attempt_count            integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    lease_token              uuid,
    lease_until              timestamptz,
    result_code              varchar(64),
    created_at               timestamptz NOT NULL DEFAULT statement_timestamp(),
    updated_at               timestamptz NOT NULL DEFAULT statement_timestamp(),

    UNIQUE (tenant_id, job_id, occurrence_id),
    CHECK (available_at >= occurrence_at),
    CHECK ((schedule_id IS NULL) = (schedule_revision IS NULL)),
    CHECK (schedule_revision IS NULL OR schedule_revision >= 0),
    CHECK (state IN ('READY', 'LEASED', 'SENDING', 'COMPLETE', 'SUPPRESSED',
                     'CANCELLED', 'DEAD', 'UNCERTAIN')),
    CHECK ((state IN ('LEASED', 'SENDING') AND lease_token IS NOT NULL AND lease_until IS NOT NULL)
        OR (state NOT IN ('LEASED', 'SENDING') AND lease_token IS NULL AND lease_until IS NULL))
);

CREATE INDEX IF NOT EXISTS notification_dispatch_ready
    ON notification_dispatch (available_at, priority DESC, id)
    WHERE state = 'READY';

CREATE UNIQUE INDEX IF NOT EXISTS notification_dispatch_active_job
    ON notification_dispatch (tenant_id, job_id) WHERE state IN ('LEASED', 'SENDING');

CREATE INDEX IF NOT EXISTS notification_dispatch_lease_expiry
    ON notification_dispatch (lease_until, id)
    WHERE state IN ('LEASED', 'SENDING');

CREATE INDEX IF NOT EXISTS notification_dispatch_schedule
    ON notification_dispatch (tenant_id, job_id, schedule_id, schedule_revision)
    WHERE schedule_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS notification_dispatch_deferred
    ON notification_dispatch (id) WHERE state = 'READY' AND result_code = 'PREFERENCE_DEFERRED';

COMMIT;
