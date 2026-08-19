# webhook-ingest

A Go service that accepts call-completion webhooks, stores the event and call,
and maintains per-account call statistics. Recording processing is performed
asynchronously after the webhook is acknowledged.

## Project structure

```
cmd/server/           service entrypoint and lifecycle
internal/config/      environment configuration
internal/store/       PostgreSQL repository and transactions
internal/stats/       in-memory stats view
internal/ingest/      webhook ingestion and recording processing
internal/httpapi/     HTTP handlers and routes
internal/redisclient/ Redis connection
internal/testutil/    shared integration-test setup
migrations/           PostgreSQL schema migrations
```

## API

- `POST /webhooks/calls` accepts a call-completion event.
- `GET /accounts/{id}/stats` returns the account's cached call count and total duration.
- `GET /healthz` returns `ok` when the HTTP process is running.

Example webhook body:

```json
{
  "event_id": "evt_01H8XK2M9P",
  "call_id": "call_9f2ab31c",
  "account_id": "acc_123",
  "status": "completed",
  "duration_sec": 143,
  "recording_url": "https://recordings.example.com/9f2ab31c.wav",
  "occurred_at": "2026-08-13T09:12:00Z"
}
```

## Configuration and setup

The service reads `HTTP_ADDR`, `DATABASE_URL`, `REDIS_ADDR`, and
`DB_MAX_CONNS`. Defaults target the local PostgreSQL and Redis instances in
the Compose file.

The intended local workflow is:

```bash
docker compose up -d --build
go test ./...
```

PostgreSQL and Redis must be available before starting the service or running
the integration tests. Migrations are plain SQL files mounted into the
PostgreSQL container and are applied when an empty database volume is
initialized. `002_unique_event_id.sql` adds the database-enforced unique
constraint required for webhook idempotency. To apply a newly added migration
to a disposable Compose database, use `make reset`.

## Reliability behavior

`event_id` is unique in PostgreSQL, and ingestion uses
`INSERT ... ON CONFLICT DO NOTHING` inside a transaction that also upserts the
call and increments durable account statistics. Concurrent redeliveries
therefore result in one committed event and one statistics increment. The
in-memory stats cache is updated only after that transaction commits.

Recording work uses a background context and is tracked by the service
`WaitGroup`. The server first stops accepting requests, then waits for the
tracked recording work before closing dependencies. Recording update failures
are returned by the store and logged with event, call, and account identifiers.