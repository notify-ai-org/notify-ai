BEGIN;

ALTER TABLE subject_registry_change
    DROP CONSTRAINT IF EXISTS subject_registry_change_action_check;

ALTER TABLE subject_registry_change
    ADD CONSTRAINT subject_registry_change_action_check
    CHECK (action IN ('CREATE', 'MUTATE', 'DISABLE', 'ENABLE', 'DELETE'));

COMMIT;
