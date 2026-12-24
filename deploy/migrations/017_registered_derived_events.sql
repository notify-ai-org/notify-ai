-- Apply before deploying registered-event derivation.
BEGIN;
ALTER TABLE event ADD COLUMN IF NOT EXISTS sdk_registered boolean NOT NULL DEFAULT false;
ALTER TABLE event_capture ADD COLUMN IF NOT EXISTS sdk_registration boolean NOT NULL DEFAULT false;
ALTER TABLE event_capture ADD COLUMN IF NOT EXISTS derived_event_associations_json text;
COMMIT;
-- Restart SDK applications to re-register their annotated events. Older captures
-- cannot reliably prove registration because eventType was shared mutable metadata.
-- Existing definitions intentionally remain ineligible for derivation until registered.
