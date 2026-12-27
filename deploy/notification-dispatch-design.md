# Notification dispatch table

Use `notification_dispatch` as the PostgreSQL queue for standard engine delivery. Each row represents one occurrence of a persisted `NotificationJob`. A recurring job gets a separate row for each occurrence. The queue stores identifiers, timing, and processing state. The worker loads the job payload and resolves current preferences and channel configuration at send time.

## Schema

[Migration 021](migrations/021_notification_dispatch.sql) defines the deployed schema.

```sql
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
```

Use the existing occurrence ID format `<scheduleId>:<revision>:<nominalFireEpochMillis>` for scheduled jobs and `direct:<jobId>` for direct jobs. Use revision `0` for legacy unversioned schedules. Keep `occurrence_at` fixed and change `available_at` for retries or quiet hours. Map priority from low to critical as `0` through `3`. The claim orders by availability first so an older eligible job keeps its place under sustained load. Priority breaks ties.

The queue can retain terminal records after existing job cleanup. Look up the job using both tenant and job ID. Mark a missing job `CANCELLED` with `JOB_MISSING`. Keep terminal rows through the supported recovery and replay window so their unique keys still stop duplicate enqueue requests.

## Enqueue and recurring schedules

- **Direct API jobs.** Insert the job and dispatch row in the same transaction. Return `accepted` after commit. Set `occurrence_at` and `available_at` to the same submission timestamp.
- **New or revised schedules.** In `SchedulerManager.applyPlan`, persist the schedule, job revision, and first occurrence of that revision in the same transaction. Derive the nominal time with the same Quartz trigger rules used today, including the Quartz timezone and recurrence rules. Initialize `available_at` to that nominal time. Use `ON CONFLICT (tenant_id, job_id, occurrence_id) DO NOTHING` for enqueue retries.
- **Recurring schedules.** On the first claim of an occurrence, validate the schedule revision, compute and insert its successor, and set `schedule_advanced = true` in the claim transaction. Set the flag for one-shot schedules when establishing there is no successor. A failed transaction leaves the current row claimable. A retry or quiet-hours deferral never advances the cadence again. Once a job is on the dispatch table, switch its Quartz callback off the direct worker handoff to avoid a second send path.
- **Missed fires.** Process the pre-staged occurrence when capacity returns, subject to job expiry and current preferences. If several recurring intervals passed before the first claim, stage the first nominal fire after the claim time. This coalesces downtime or backlog into one delivery for that slot. Use the existing misfire/DLQ path for schedules still running through the legacy callback.
- **Revoke or reschedule.** Every claim and pre-send check compares the row's revision with the current job and schedule. Mark obsolete rows `CANCELLED`. Build the successor from the claimed revision within the claim transaction. The existing pre-send revision guard covers changes made after claim.

This pre-staging matters because `RedisJobStore.triggersFired` saves the advanced Quartz trigger before the listener calls `pushJob`. An insert confined to the listener would leave that crash window open.

## Claim and settle

Run the claim in a short transaction. Each available worker claims one occurrence with a fresh lease UUID. The active-job index serializes overlapping occurrences of the same reusable job. Apply required schedule advancement before committing, then perform connector I/O outside the transaction.

```sql
WITH due AS (
    SELECT candidate.id
    FROM notification_dispatch AS candidate
    WHERE candidate.state = 'READY'
      AND candidate.available_at <= statement_timestamp()
      AND NOT EXISTS (
          SELECT 1 FROM notification_dispatch AS active
          WHERE active.tenant_id = candidate.tenant_id AND active.job_id = candidate.job_id
            AND active.state IN ('LEASED', 'SENDING')
      )
    ORDER BY candidate.available_at, candidate.priority DESC, candidate.id
    LIMIT 1 FOR UPDATE SKIP LOCKED
)
UPDATE notification_dispatch AS d
SET state = 'LEASED',
    lease_token = :lease_token,
    lease_until = statement_timestamp() + interval '60 seconds',
    updated_at = statement_timestamp()
FROM due
WHERE d.id = due.id
RETURNING d.*;
```

| Transition | When |
| --- | --- |
| `LEASED` → `READY` | Current preferences defer the occurrence. Update `available_at` to the next allowed time and clear the lease. Preference reevaluation can move a deferred row forward using its reason code. |
| `LEASED` → `SUPPRESSED` or `CANCELLED` | Current preferences or expiry block delivery, or the job or schedule is obsolete. Record the reason code. |
| `LEASED` → `SENDING` | Commit immediately before each provider request. Increment `attempt_count` on the first request in that processing pass. |
| `SENDING` → `LEASED` | Commit provider acceptance and the recipient attempt together before moving to another recipient. |
| `LEASED` → `COMPLETE` | All recipient processing has settled. Provider delivery receipts continue to be tracked by reconciliation. |
| `SENDING` → `READY` or `DEAD` | Use backoff for definitive retryable failures within the retry budget. On permanent failure or exhausted retries, persist the DLQ record and `DEAD` transition together. |
| `SENDING` → `UNCERTAIN` | A timeout, crash, or other ambiguous result leaves provider acceptance unresolved. Reconcile provider acceptance before authorizing a resend. The worker leaves ambiguous sends parked. |

Guard every transition and heartbeat by row ID, expected state, lease token, and an unexpired lease. Clear `lease_token` and `lease_until` when leaving `LEASED` or `SENDING`. Lease expiry recovery returns `LEASED` rows to `READY` and moves `SENDING` rows to `UNCERTAIN`. A lease fences database writes. Provider idempotency or reconciliation handles calls that were already in flight when it expired.

Keep per-recipient outcomes in `notification_attempt_log`. For queue-backed sends, persist each successful recipient outcome synchronously before advancing to another recipient. Use the current tenant, job, occurrence, and recipient-key fields to skip recipients with a committed success on retry. Make manual DLQ replay transition the existing dispatch row after checks, preserving the same occurrence key and recipient history.

## Rollout

Start with standard delivery. ID-only schedules use `scheduled_capture_request` to request a fresh capture from the SDK. If the processor chooses immediate delivery, the resulting job uses the standard queue. Route new and revised standard schedules through the queue after the seed and claim paths are deployed. During a coordinated cutover, set `NOTIFICATION_DISPATCH_SEED=true` to stage the next future occurrence of existing standard schedules available in the persistent Quartz store. Historical misses stay with the existing DLQ and reconciliation workflow. Validate concurrent claims, process restarts before and after provider calls, reschedules, quiet hours, and partial recipient success before switching production workers.
