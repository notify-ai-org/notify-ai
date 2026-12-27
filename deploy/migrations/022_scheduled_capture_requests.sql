BEGIN;

-- Carry outstanding occurrence identities forward and fence replies to old delivery requests.
ALTER TABLE private_delivery_request RENAME TO scheduled_capture_request;
UPDATE scheduled_capture_request SET state = 'STOPPED' WHERE state IN ('CLAIMED', 'SENDING');

COMMIT;
