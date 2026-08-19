# Solution

## Defects Found

- **Ingestion and persistence:** the event insert, call upsert, and account
  statistics update were separate database operations. If a later operation
  failed after the event insert committed, a retry saw the event as a duplicate
  and skipped the missing work. The fix is `Store.ProcessEvent`, which commits
  all three operations together or rolls them back together.
- **Duplicate delivery:** the existing unique `events.event_id` constraint and
  atomic insert prevent duplicate event rows, but the downstream mutations
  were not part of the same transaction. The service now uses that atomic
  insert as its decision point and commits the call and statistics changes with
  it, preventing duplicate downstream mutations as well.
- **Recording failures:** an `UPDATE` affecting zero rows was previously
  reported as success, and the worker's log message did not identify the
  account or event. The store now returns an error when the call is missing,
  and the worker logs the event, call, account, and error.
- **In-flight work:** recording work is asynchronous, so HTTP server shutdown
  alone is not enough. The current lifecycle tracks each worker with a
  `WaitGroup`, shuts down HTTP first, then calls `Service.Wait()` before the
  store and Redis clients are closed.

## Idempotency Strategy

`002_unique_event_id.sql` adds a unique constraint on `events.event_id`.
`ProcessEvent` executes `INSERT ... ON CONFLICT (event_id) DO NOTHING` in a
PostgreSQL transaction. Concurrent requests with the same ID are serialized by
the unique index: one transaction inserts and commits, while the other sees no
inserted row and returns without changing the call or statistics. This also
means a failed downstream operation rolls back the event, allowing a later
delivery to retry it safely.

PostgreSQL is the source of truth already used for events, calls, and durable
aggregates, so a Redis lock or deduplication set would add failure and expiry
modes without improving correctness. A check-then-insert query was rejected
because it has a race between the two statements.

## Graceful Shutdown / In-flight Work

Recording processing runs after the HTTP response, so it is not covered by
`http.Server.Shutdown`'s request tracking. The service increments a
`WaitGroup` before starting each recording worker and decrements it on every
exit path. The server stops new HTTP work, waits for the workers, and only then
closes dependencies. This preserves accepted recording work during a normal
deployment shutdown.

## Recording Processing

The worker uses a background context because the request context ends when the
webhook response is returned. Processing errors are no longer silently treated
as success when the target call does not exist, and structured error logs make
the failed event actionable.

## 10,000 Webhooks/Second

At that rate, I would keep the unique PostgreSQL constraint as the final
correctness boundary but decouple HTTP acknowledgement from database work with
a durable queue or stream. Consumers could batch event and aggregate writes,
use tuned connection pools, and apply backpressure. Hot accounts might need
partitioned aggregate updates or an append-only statistics stream to avoid
row-level contention. Horizontal consumers, careful partitioning or sharding,
and metrics for queue depth, duplicate rate, database latency, recording
failures, and retries would complete the design.

## Tests Added

The duplicate-delivery tests now assert both the single event row and the
single durable statistics increment, including concurrent deliveries. A store
regression test verifies that recording processing reports an error when no
call is updated. The recording test explicitly waits on the service lifecycle
before asserting completion. Existing tests for webhook validation, call
persistence, and cache behavior were retained.

The project was not run and the tests were not executed.