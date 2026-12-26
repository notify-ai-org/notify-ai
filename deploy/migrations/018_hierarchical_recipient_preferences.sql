-- Apply after 017, before starting the new engine/access application.
BEGIN;
ALTER TABLE recipient_preference ADD COLUMN IF NOT EXISTS revision bigint NOT NULL DEFAULT 0;
ALTER TABLE recipient_preference ADD COLUMN IF NOT EXISTS schedule_pref jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS recipient_preference_tenant_identity ON recipient_preference(tenant_id, id);
CREATE UNIQUE INDEX IF NOT EXISTS event_tenant_identity ON event(tenant_id, id);

CREATE TABLE IF NOT EXISTS recipient_event_preference (
    id varchar(255) PRIMARY KEY,
    tenant_id varchar(255) NOT NULL,
    recipient_preference_id varchar(128) NOT NULL,
    event_id varchar(128) NOT NULL,
    opted_out boolean,
    language_pref varchar(255),
    schedule_pref jsonb,
    UNIQUE (recipient_preference_id, event_id),
    UNIQUE (tenant_id, id),
    FOREIGN KEY (tenant_id, recipient_preference_id) REFERENCES recipient_preference(tenant_id, id) ON DELETE CASCADE,
    FOREIGN KEY (tenant_id, event_id) REFERENCES event(tenant_id, id)
);
CREATE TABLE IF NOT EXISTS recipient_channel_preference (
    id varchar(255) PRIMARY KEY,
    tenant_id varchar(255) NOT NULL,
    event_preference_id varchar(255) NOT NULL,
    channel_type varchar(255) NOT NULL,
    opted_out boolean,
    language_pref varchar(255),
    schedule_pref jsonb,
    provider_pref jsonb,
    UNIQUE (event_preference_id, channel_type),
    FOREIGN KEY (tenant_id, event_preference_id) REFERENCES recipient_event_preference(tenant_id, id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS tenant_preference_defaults (
    tenant_id varchar(255) PRIMARY KEY,
    time_zone varchar(255),
    language varchar(255),
    revision bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS recipient_preference_audit (
    id varchar(128) PRIMARY KEY,
    tenant_id varchar(255) NOT NULL,
    subject_id varchar(255),
    revision bigint NOT NULL,
    action varchar(255),
    actor varchar(255),
    document_json text,
    created_at timestamptz NOT NULL,
    updated_at timestamptz NOT NULL,
    validated boolean NOT NULL DEFAULT false,
    validated_at timestamptz,
    validated_by varchar(255),
    correlation_id varchar(255)
);
CREATE INDEX IF NOT EXISTS recipient_preference_audit_subject ON recipient_preference_audit(tenant_id, subject_id, created_at);

-- Retain old quiet-hour and global channel opt-out fields. The live resolver applies
-- them as additional restrictions; a v2 root replacement explicitly converts quiet
-- hours to calendar exclusions. No old consent records are discarded.
DO $$
DECLARE job_table text;
BEGIN
    FOREACH job_table IN ARRAY ARRAY['notification_job', 'notificationjob'] LOOP
        IF to_regclass(job_table) IS NOT NULL THEN
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS event_definition_id varchar(255)', job_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS preference_revision bigint', job_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS template_language varchar(255)', job_table);
            EXECUTE format('ALTER TABLE %I ADD COLUMN IF NOT EXISTS expires_at timestamptz', job_table);
        END IF;
    END LOOP;
END $$;

-- Existing channel configurations become their type's default. New configurations
-- may use another provider; each tenant/type/provider combination remains unique.
ALTER TABLE tenant_channel_config ADD COLUMN IF NOT EXISTS default_provider boolean NOT NULL DEFAULT false;
UPDATE tenant_channel_config c SET default_provider = true
WHERE NOT EXISTS (SELECT 1 FROM tenant_channel_config other WHERE other.tenant_id=c.tenant_id AND other.type=c.type AND other.id<>c.id);
ALTER TABLE tenant_channel_config DROP CONSTRAINT IF EXISTS uk_tenant_channel_type;
DROP INDEX IF EXISTS uk_tenant_channel_type;
CREATE UNIQUE INDEX IF NOT EXISTS uk_tenant_channel_provider ON tenant_channel_config(tenant_id, type, provider);
CREATE UNIQUE INDEX IF NOT EXISTS uk_tenant_channel_default ON tenant_channel_config(tenant_id, type) WHERE default_provider;
COMMIT;
