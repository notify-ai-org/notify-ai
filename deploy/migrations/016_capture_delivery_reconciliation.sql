-- Apply before deploying capture delivery reconciliation. New columns use explicit
-- snake_case mappings under both supported Hibernate naming strategies.
BEGIN;
ALTER TABLE event_capture ADD COLUMN IF NOT EXISTS processing_result_json text;
ALTER TABLE event_capture ADD COLUMN IF NOT EXISTS included_in_capture_id varchar(255);

DO $$
DECLARE job_table text;
BEGIN
    FOREACH job_table IN ARRAY ARRAY['notification_job', 'notificationjob'] LOOP
        IF to_regclass('public.' || job_table) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS capture_id varchar(255)', job_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS planning_only boolean NOT NULL DEFAULT false', job_table);
            EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON %I (tenant_id, capture_id, planning_only)', job_table || '_capture_link', job_table);
        END IF;
    END LOOP;
    IF to_regclass('public.acknowledgement_log') IS NOT NULL THEN
        CREATE INDEX IF NOT EXISTS acknowledgement_job ON acknowledgement_log (tenant_id, notification_job_id);
    END IF;
END $$;

-- Reuse the existing buffered notification attempt log for reconciliation evidence.
DO $$
DECLARE attempt_table text;
BEGIN
    FOREACH attempt_table IN ARRAY ARRAY['notification_attempt_log', 'notificationattemptlog'] LOOP
        IF to_regclass('public.' || attempt_table) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS occurrence_id varchar(512)', attempt_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS occurrence_at timestamptz', attempt_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS schedule_revision bigint', attempt_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS recipient_key varchar(2048)', attempt_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS provider varchar(255)', attempt_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS provider_message_id varchar(512)', attempt_table);
        END IF;
    END LOOP;
END $$;

CREATE TABLE IF NOT EXISTS capture_reconciliation (
    id varchar(128) PRIMARY KEY,
    tenant_id varchar(255) NOT NULL,
    correlation_id varchar(255),
    created_at timestamptz NOT NULL,
    updated_at timestamptz NOT NULL,
    validated boolean NOT NULL DEFAULT false,
    validated_at timestamptz,
    validated_by varchar(255),
    capture_id varchar(255) NOT NULL,
    next_check_at timestamptz,
    lease_owner varchar(255),
    lease_until timestamptz,
    version bigint NOT NULL DEFAULT 0,
    report jsonb,
    CONSTRAINT capture_reconciliation_owner UNIQUE (tenant_id, capture_id)
);
CREATE INDEX IF NOT EXISTS capture_reconciliation_due ON capture_reconciliation (next_check_at, lease_until);
-- Old captures deliberately retain NULL processing output. Do not invent expected delivery
-- confirmations by joining on correlationId, which may span multiple captures.
COMMIT;
