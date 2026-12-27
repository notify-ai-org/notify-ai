BEGIN;

CREATE TABLE IF NOT EXISTS tenant_notification_provider (
    tenant_id uuid NOT NULL,
    provider text NOT NULL,
    display_name varchar(120) NOT NULL,
    PRIMARY KEY (tenant_id, provider)
);

INSERT INTO tenant_notification_provider (tenant_id, provider, display_name)
SELECT DISTINCT tenant_id, provider, provider FROM tenant_channel_config
ON CONFLICT (tenant_id, provider) DO NOTHING;

DO $$
DECLARE job_table text;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conrelid = 'tenant_channel_config'::regclass AND conname = 'fk_channel_tenant_provider'
    ) THEN
        ALTER TABLE tenant_channel_config
            ADD CONSTRAINT fk_channel_tenant_provider FOREIGN KEY (tenant_id, provider)
            REFERENCES tenant_notification_provider (tenant_id, provider);
    END IF;

    FOREACH job_table IN ARRAY ARRAY['notification_job', 'notificationjob'] LOOP
        IF to_regclass(job_table) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS fallback_job_id varchar(128)', job_table);
        END IF;
    END LOOP;
END $$;

COMMIT;
