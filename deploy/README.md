<p align="center">
  <img src="../assets/notify-ai-logo.svg" alt="Notify.ai" width="96" />
</p>

<h1 align="center">Notify.ai Deployment</h1>

This deployment runs the application, nginx, PostgreSQL, and Redis as one
Compose stack.

## First-time setup

```bash
cd /opt/vocab-agent
cp deploy/ec2.env.example deploy/ec2.env
nano deploy/ec2.env
```

Set strong values for `DB_PASSWORD`, `REDIS_PASSWORD`, and `OPENAI_API_KEY`.
Set `GROQ_API_KEY` for agents configured with `groq/*` models.
Keep `deploy/ec2.env` on the server only; it is ignored by git.

If nginx is already installed on the EC2 host, stop it before starting the
Compose nginx container:

```bash
sudo systemctl disable --now nginx
```

The nginx container expects Let's Encrypt certificates at:

```text
/etc/letsencrypt/live/app.notify-ai.dev/fullchain.pem
/etc/letsencrypt/live/app.notify-ai.dev/privkey.pem
```

### Certificate renewal

Renewal uses the webroot method: certbot writes HTTP-01 challenges to
`/var/www/certbot` on the host, which the nginx container serves on port 80.
The standalone method cannot renew while the container holds port 80. Switch the
renewal method once, and reload nginx after every renewal so it serves the new
certificate:

```bash
sudo mkdir -p /var/www/certbot
docker compose --env-file deploy/ec2.env up -d nginx   # picks up the /var/www/certbot mount
sudo certbot certonly --webroot -w /var/www/certbot -d app.notify-ai.dev \
  --force-renewal --deploy-hook "docker exec notify-nginx nginx -s reload"
sudo certbot renew --dry-run
```

`certonly --webroot` stores the webroot and deploy hook in
`/etc/letsencrypt/renewal/app.notify-ai.dev.conf`, so the certbot timer
(`systemctl list-timers | grep certbot`) renews and reloads unattended. Check the
expiry with:

```bash
echo | openssl s_client -connect app.notify-ai.dev:443 -servername app.notify-ai.dev 2>/dev/null \
  | openssl x509 -noout -enddate
```

## Start or redeploy

```bash
docker compose --env-file deploy/ec2.env up -d --build
```

## Apply database migrations

Run the bundled SQL migration after schema changes or when an existing EC2
database reports missing columns/wrong column types:

```bash
docker compose --env-file deploy/ec2.env exec -T postgres psql -U notification_user -d notify_db -f - < deploy/migrations/001_notify_postgresql.sql
```

For tenant-managed connectors, apply migrations `002_channel_secrets.sql`,
`003_unified_channel_config.sql`, `004_secret_metadata_version_id.sql`, and
`005_unique_tenant_channel_type.sql` in order.
Apply 004 before starting the updated application; it preserves credential version
IDs while renaming their column and removing the stored secret ARN. Migration
005 enforces one channel per tenant/type, including disabled channels; existing
duplicates must be reviewed and resolved before it can succeed. See [tenant channel configuration](channel-configuration.md)
for the settings and credential migration from environment properties.

For tenant prompt versions, apply `006_tenant_prompt_store.sql` before deploying
the updated application. It creates the version catalog and active selections;
prompt content uses the existing artifact engine/S3 configuration. See
[tenant prompts](tenant-prompts.md) for the API and activation workflow.

For structured facts, apply `007_fact_references.sql` before deploying the updated
application. It adds `event`, `entityRef`, and `subject` storage, copies legacy
`fact_user` values into the subject field, and normalizes known fact types to
`event`, `notification`, `subject`, or `entity`. Missing/unknown legacy types must
be classified before the migration can succeed; the transaction rolls back on
those rows. Entity references remain null when no explicit reference exists.
Existing tenant overrides of the log-to-facts prompt should adopt the updated
bundled output contract; known legacy outcome types and `user` remain accepted
for compatibility.

## Check status

```bash
docker compose ps
docker compose logs -f vocab-agent
docker compose logs -f nginx
curl -I https://app.notify-ai.dev/actuator/health
```

## Restart after EC2 reboot

Docker containers use `restart: unless-stopped`, so they should come back after
Docker starts. If needed, run:

```bash
cd /opt/vocab-agent
docker compose --env-file deploy/ec2.env up -d
```

Adaptive event scheduling: apply `migrations/008_adaptive_event_scheduling.sql` before deploying the new processor/scheduler contracts. It adds subject history snapshots, schedule event/subject references, revisions, revocation and pending-mutation state. Existing shared schedules retain revision zero and continue running. Update tenant prompt overrides and restart agents; deferred events replace standby (see migration 015). See `acp-server/README.md` for the output contracts and recovery behavior.

Apply `migrations/010_recipient_preferences.sql` for the original recipient fields and `recipient_id` on jobs. Jobs without that ID cannot use subject overrides. Follow the hierarchical preference rollout below before serving the current preferences portal.

Multi-language templates: apply `migrations/011_template_languages.sql`. It adds a `language` (BCP 47 tag) to recipient preferences and to `message_templates`. When a recipient has a language, the template agent writes that event's copy in it and the template is stored as a separate per-language variant; existing templates remain the default copy. Tenant prompt overrides keep working because the language instruction is also sent in the request. Domain content values (brand copy such as `${PRIMARY_CTA_LABEL}`) are not translated.

DLQ replay thread and agent stop: apply `migrations/012_dlq_replay_and_agent_stop.sql`. Replays are claimed (`REPLAYING`) and dispatched on the engine's `dlq-replay` thread after `dlq.replay-delay-ms` (default 2000); a failed dispatch returns the record to `PENDING` with `replay_error`, and claims older than 5 minutes are released. The migration drops the Hibernate enum check constraint that would reject `REPLAYING`. Stopping an agent task from the agents portal works on the instance running it; with `REDIS_ENABLED=true` the request is broadcast on `notify:agent-task-stop` so any replica can receive it.

Compact-named schedule tables: apply `migrations/013_event_schedule_compact_names.sql` on databases whose schedule table is `eventschedule` rather than `event_schedule`. Migration 008 only covers the snake_case names, and Hibernate's `ddl-auto` cannot add the NOT NULL `mutationpending`, `revoked`, `revision` and `version` columns to a populated table, so schedule reads and updates fail at runtime. The migration adds them with 008's defaults and the matching `(tenant_id, subject, revoked)` index. It is idempotent and does nothing on snake_case databases.

Redis-backed scheduler: with `REDIS_ENABLED=true` the engine's Quartz scheduler stores jobs and triggers in Redis (`engine/.../quartz/RedisJobStore`, keys under `notify:quartz:`), so schedules survive restarts and each trigger fires on exactly one replica. With Redis disabled Quartz keeps its in-memory store and schedules are lost on restart, as before. Optional settings: `scheduler.job-store.key-prefix` (default `notify:quartz:`) and `scheduler.job-store.misfire-threshold-ms` (default 60000). The old `notify:scheduler:events` sorted set is no longer written or read; remove it once with `redis-cli DEL notify:scheduler:events`. Schedules that exist only in a running instance's memory at the time of this deploy are not migrated; they are lost when that instance stops, as with any restart before this change.

Postgres image with pgvector: `docker-compose.yml` runs `pgvector/pgvector:pg16` instead of `postgres:16-alpine`, because artifact search needs the `vector` extension library (without it every search fails with `could not access file "$libdir/vector"`). Same major version, so the existing `postgres-data` volume is reused. The old image is Alpine (musl) and the new one is Debian (glibc), which sort text differently, so rebuild indexes once after the first start on an existing volume:

```bash
docker compose --env-file deploy/ec2.env pull postgres
docker compose --env-file deploy/ec2.env up -d postgres
docker compose --env-file deploy/ec2.env exec postgres psql -U notification_user -d notify_db \
  -c 'CREATE EXTENSION IF NOT EXISTS vector;' -c 'REINDEX DATABASE notify_db;'
```

Take a `pg_dump` before switching. On a fresh volume no extra step is needed.

Standby removal: apply `migrations/015_remove_standby.sql` **before** deploying the release that removes standby; until it runs, the `event_capture` status check rejects `DEFERRED` and every deferred event fails. Standby is replaced by the `deferred` processor result: existing `STANDBY` captures become `DEFERRED`, and the `standby_event` table and `standby_until` column are dropped. Migration 014 is kept for history.

## Hierarchical recipient preferences

Apply [migration 018](migrations/018_hierarchical_recipient_preferences.sql) after 017 and before starting the updated services. Existing channel configurations become tenant defaults. A tenant can configure multiple providers for a channel and choose the default in `/portals/preferences` with the `secret:update` scope. The portal lists SDK registrations. Restart SDK clients to register their annotated events if needed.

Send one stable subject ID per capture. Use separate captures for independent recipients. A derived event uses its own registration and overrides. Subject opt-outs apply to every event. Legacy global channel opt-outs still apply to newly registered events. The v2 editor converts legacy quiet hours into exclusions when saving a subject. **All priorities, including critical notifications, respect these delivery windows.**

Use `GET /api/admin/v2/recipient-preferences/{subjectId}` to read the document and ETag. Send that ETag in `If-Match` for edits and deletes, or `-1` to create. Missing revisions return 428 and stale revisions return 412. Recipient preferences fall back to UTC and the default template copy. Configure a subject time zone or a subject, event, or channel language override when needed. To preview, post a registered event ID, channel and UTC instant to `/api/admin/v2/recipient-preferences/{subjectId}/preview`. Include a full document as `draft` to evaluate unsaved changes.

The worker checks current consent, time, language and provider before dispatch. `DEFERRED` indicates a pending occurrence and `SUPPRESSED` indicates a blocked or expired send. Quartz preserves occurrence identity for retries. Every `engine.preferences.sweep-ms` (default 60000), the engine rechecks up to `engine.preferences.batch-size` waiting retries (default 200) for earlier openings. Language changes require a template renderer and the original capture. The ACP server provides the renderer. A standalone engine without one holds jobs requiring new copy.


## Durable notification dispatch

1. Apply [migration 021](migrations/021_notification_dispatch.sql).
2. Deploy the queue-capable release to every engine replica before enabling the queue. Stop legacy engine replicas and let their in-flight sends finish before the cutover.
3. Set `NOTIFICATION_DISPATCH_ENABLED=true` on every engine replica. New direct API submissions and new or revised standard schedules use the PostgreSQL queue. ID-only scheduled jobs request a fresh event capture from the SDK.
4. To adopt existing standard schedules stored in Redis Quartz, set `NOTIFICATION_DISPATCH_SEED=true` during cutover. Startup stages each eligible schedule's next future occurrence. Remove the seed setting after cutover. Existing schedules without a live Quartz trigger can adopt the queue when revised.

Keep dispatch enabled while queue-owned schedules are active. Their Quartz callbacks coexist with the queue for schedule visibility. An engine running with dispatch disabled would run the legacy callbacks.

Inspect `UNCERTAIN` rows by tenant, job, occurrence, and result code and compare them with provider records before authorizing any resend. These rows stay parked while the provider outcome is unresolved. Standard DLQ replay reopens the existing queue row and skips recipients with committed successes. Keep a schedule revision's ownership rows while that revision is active. See the [dispatch design](notification-dispatch-design.md).


## SDK scheduled captures

Apply migrations 019 through 023 and deploy the SDK and server together. The engine publishes due capture requests on `notify-v1-scheduled-events.<clientId>` with the expected subject ID and channel. The provisioned SDK client needs access to its topic. Initial captures send canonical subject UUIDs and channels. A scheduled supplier or the client subject store resolves the destination for the follow-up capture, which the SDK posts to `/api/event`. The processor can dispatch, reschedule, or repress it. Migrate or cancel outstanding work from the old delivery flow before rolling back to an older SDK. The Java SDK stores destination bindings in memory by default. Rebuild those bindings after an SDK restart. Access receives subject IDs and revisions for mutations and deletions.

## Delivery providers and channel fallback

Apply [migration 024](migrations/024_provider_catalog_and_channel_fallback.sql) before deploying the engine. It registers providers used by existing connectors. The database enforces one connector per tenant, channel, and provider, and prevents deletion of a provider registration while a connector uses it.

`GET /api/dispatcher/connectors` lists installed provider implementations and supported channels. Implement `NotificationProvider` and register it as an engine bean to add a delivery integration. `GET` and `POST /api/dispatcher/providers` list and create tenant registrations. `GET`, `PUT`, and `DELETE /api/dispatcher/providers/{provider}` read, rename, and remove them. Create accepts `provider` and `displayName`. Update accepts `displayName`. Reads require `dispatcher:read` and writes require `dispatcher:admin` and an idempotency key. Creating a connector implicitly registers its provider for existing channel clients.

Enable durable dispatch to use channel fallback on `POST /api/dispatcher/jobs` or `/api/dispatcher/jobs/batch`. A job with `fallbacks` must identify a single recipient. Each ordered entry supplies an enabled tenant-owned `channelId`, channel-specific `template`, optional email `subject`, and matching `destination` object. Channels must be distinct. Fallback destinations use the existing direct-job recipient handling.

Each alternative runs through the normal worker and current recipient preferences. The queue advances after a definitive provider rejection, exhausted throttling retries, or an unavailable channel. It preserves preference deferrals and stops on suppression, success, or an uncertain outcome. The predecessor records `CHANNEL_FALLBACK` and the activated alternative receives its own job ID for provider callbacks.

## Schedule trees

Start with empty notification schedule tables and a fresh Quartz job store. Apply [migration 025](migrations/025_schedule_tree.sql) and deploy the tree trigger to every Quartz replica.

Schedule mutations use `scheduleTree` for timing. An immediate add uses `scheduleTree: null`, and the engine stores a one-occurrence tree for the next second. Delayed adds and updates supply a tree object with `zone`, optional ISO-8601 `cadenceAnchor`, and `years`.

Ranges use `[start, end)`. Siblings must be disjoint. A node with a nonzero delay or a frequency sets timing for its descendants until another node sets timing. Descendant windows restrict that cadence. An untimed leaf fires at the start of each matching window. Frequencies use elapsed seconds. When set, the shared cadence anchor applies to recurring nodes. Nonexistent local times are skipped, and repeated local times use the earlier offset.

Quartz stores the custom trigger with its schedule snapshot. Where durable dispatch owns a schedule, the PostgreSQL queue seeds and advances occurrences using the same evaluator. Quartz skips missed recurring firings and resumes at the next occurrence. A missed one-time firing remains due.
