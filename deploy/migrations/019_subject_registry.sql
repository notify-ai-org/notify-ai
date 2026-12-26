BEGIN;

CREATE TABLE IF NOT EXISTS subject_registry_cursor (
    tenant_id varchar(255) PRIMARY KEY,
    position bigint NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS subject_registry_change (
    tenant_id varchar(255) NOT NULL REFERENCES subject_registry_cursor(tenant_id),
    position bigint NOT NULL,
    client_id varchar(255) NOT NULL,
    subject_id uuid NOT NULL,
    operation_id uuid NOT NULL,
    action varchar(16) NOT NULL CHECK (action IN ('CREATE', 'DISABLE', 'ENABLE', 'DELETE')),
    expected_revision bigint NOT NULL,
    revision bigint NOT NULL CHECK (revision >= 0),
    status varchar(16) NOT NULL CHECK (status IN ('ACTIVE', 'DISABLED', 'DELETED')),
    PRIMARY KEY (tenant_id, position),
    UNIQUE (tenant_id, client_id, operation_id),
    UNIQUE (tenant_id, subject_id, revision)
);

CREATE INDEX IF NOT EXISTS subject_registry_client_feed
    ON subject_registry_change (tenant_id, client_id, position);

COMMIT;
