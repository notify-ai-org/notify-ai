BEGIN;
ALTER TABLE IF EXISTS event_schedule ADD COLUMN IF NOT EXISTS schedule_tree jsonb;
ALTER TABLE IF EXISTS event_schedule ALTER COLUMN schedule_tree SET NOT NULL;
ALTER TABLE IF EXISTS eventschedule ADD COLUMN IF NOT EXISTS schedule_tree jsonb;
ALTER TABLE IF EXISTS eventschedule ALTER COLUMN schedule_tree SET NOT NULL;
COMMIT;
