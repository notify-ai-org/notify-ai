BEGIN;

ALTER TABLE event_capture ADD COLUMN IF NOT EXISTS delivery_client_id varchar(255);
ALTER TABLE notification_job ADD COLUMN IF NOT EXISTS delivery_client_id varchar(255);

CREATE TABLE IF NOT EXISTS private_delivery_request (
    id uuid PRIMARY KEY,
    tenant_id varchar(255) NOT NULL,
    client_id varchar(255) NOT NULL,
    job_id varchar(128) NOT NULL,
    occurrence_id varchar(512) NOT NULL,
    occurrence_at timestamptz NOT NULL,
    schedule_revision bigint,
    expires_at timestamptz NOT NULL,
    publish_after timestamptz NOT NULL,
    state varchar(16) NOT NULL CHECK (state IN ('WAITING','CLAIMED','SENDING','STOPPED')),
    UNIQUE (tenant_id, job_id, occurrence_id)
);
CREATE INDEX IF NOT EXISTS private_delivery_pending ON private_delivery_request (publish_after)
    WHERE state IN ('WAITING','CLAIMED');
COMMIT;
