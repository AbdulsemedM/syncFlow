# Execution engine

Step 2 adds delivery: `SyncEngine` claims eligible operations, sends them
through a `SyncTransport`, classifies the result and stores the next state.

## Delivering one operation

```text
acquireLease ─► build request ─► mark sending (attempts+1) ─► transport.send
                     │                    │                         │
            builder throws         stale write                classify
                     ▼                    ▼                         ▼
                 rejected           lease lost        persist next state ─► emit event
```

| Outcome | Next state | Notes |
| --- | --- | --- |
| succeeded (2xx) | `acknowledged` | `lastError` cleared |
| retryable (5xx, 408, 429, network, timeout) | `retryScheduled` | `nextAttemptAt` from `RetryPolicy`; `rejected` when the policy gives up |
| unauthenticated (401) | `pending` | Account paused until `resumeAuthentication` |
| rejected (400, 403, 422, other 4xx) | `rejected` | Needs application attention |
| conflicted (409, 412) | `conflict` | Resolution comes in step 6 |

Guarantees:

- **The idempotency key cannot be overridden.** The engine always replaces
  the request's account, idempotency key and operation ID with the
  operation's own values, whatever the `SyncRequestBuilder` returns.
- **Events follow storage.** An event is emitted only after the new state is
  stored.
- **Stale results are dropped.** If a lease expires mid-request and another
  worker recovers the operation, the late result fails the revision check and
  is discarded (`OperationLeaseLost`). The operation is delivered again with
  the same idempotency key, and the server deduplicates.
- **Exceptions are classified; `Error`s propagate.** Exceptions from the
  builder or transport become outcomes. Programming errors surface to the
  `syncNow` caller, and the operation is recovered when its lease expires.

## A run

1. Stop early if the engine is closed or paused, no account is active, or the
   account needs re-authentication.
2. Recover expired leases.
3. Repeat until nothing is ready:
   - Fetch the active account's eligible operations.
   - Check each operation's dependencies (see
     [entities and dependencies](entities-and-dependencies.md)): ready,
     waiting (`blocked`), or failed. A failed operation is rejected without
     being sent, which can cascade to its own dependents.
   - Deliver the rest with at most `maxConcurrentOperations` in flight.
   - Before each operation, re-check the account, pause and close state, and
     whether the account was purged.
4. Pull remote changes, if the push phase wasn't interrupted (see
   [conflicts and pull](conflicts-and-pull.md)).
5. Delete finished operations past their retention period (see
   [housekeeping](#housekeeping)).
6. Emit `SyncRunCompleted` with a `SyncRunResult`.

An operation is attempted **at most once per run**, so a run always terminates,
even with zero-delay retries. Overlapping `syncNow()` calls are merged: callers
that arrive during a run share a single follow-up run.

## Ordering within an entity

`OperationQueue` (with `serializeEntityOperations: true`, the default) makes
each new operation depend on the previous unfinished operation for the same
entity. Together with dependency gating, this means an update is never sent
before the create it follows. Each enqueue runs in one storage transaction,
so concurrent mutations of one entity form a chain.

## Crash recovery

`initialize()` and the start of every run call `recoverExpiredLeases`. Only
**expired** leases are recovered, because an unexpired lease may belong to
another live worker such as a background isolate. Recovered operations keep
their ID, idempotency key and attempt count.

`leaseDuration` (default 2 minutes) must comfortably exceed the transport
timeout.

## Retry policy

`ExponentialBackoffRetryPolicy`: `min(maxDelay, baseDelay · 2^(n−1))`, shortened
by a random jitter of up to `jitter` (default 50%). A `Retry-After` header
replaces the computed delay (no jitter), capped at `maxRetryAfter`.
`maxAttempts` defaults to unlimited, because offline-first devices may be
offline for days.

`syncNow(retryNow: true)` makes the active account's retries that failed
without a response (`network` or `timeout`, no HTTP status) due at once: they
were only waiting for the network, so a sync the user asked for, or one started
when the connection returns, sends them without waiting out the backoff.
Retries the server asked to delay (a 429 or 5xx status, `Retry-After`) keep
their time.

## Housekeeping

Finished operations (`acknowledged` or `cancelled`) are deleted once their last
change is older than `SyncEngineConfig.finishedOperationRetention` (7 days by
default), at the end of every run, at most `compactionBatchSize` (500) per run,
oldest first. `engine.compactFinishedOperations()` does the same on demand, for
example from a background task.

- **Never deleted automatically:** `rejected` and `conflict` operations, which
  can still be retried or resolved, and anything unfinished.
- **Safe for what remains:** a deleted prerequisite counts as satisfied, and ID
  mappings are kept, so later operations still go to the server's ID.
- **Storage support:** storages implementing `SyncStorageCompaction` (the
  Drift and in-memory storages) delete in one query, across all accounts.
  Others are cleaned up through `listOperations` and `deleteOperation`, for the
  active account.
- **Opting out:** `finishedOperationRetention: null` keeps everything.

## Purging an account

`engine.purgeAccount(accountId)` deletes everything SyncLane stores for one
account, in one storage transaction: its operations in every status (unsent,
in flight, rejected and conflicted ones included), its conflicts, its ID
mappings and its pull checkpoints. Other accounts are untouched. Afterwards the
account is as if it had never synchronized: its next pull has no cursor.

- **Atomic with the application's wipe.** Called inside a storage transaction,
  the purge joins it. With Drift in shared mode, the application deletes its
  own rows and calls `purgeAccount` inside one `database.transaction`.
- **Never waits for a run,** so calling it inside a transaction cannot
  deadlock with a run that needs the database. Instead, the engine counts
  purges per account, and a run checks the count:
  - A delivery in flight is not recalled (the server may apply it), but its
    late result finds no operation: `updateOperation` throws
    `OperationNotFoundException`, the result is dropped as `OperationLeaseLost`
    and nothing else is written. The acknowledgement's ID mapping, follow-up
    rebasing and adapter call share the operation's transaction, so they roll
    back with it.
  - A pull checks the count inside each page's transaction, before applying
    anything. Storage transactions do not interleave, so a page is either
    committed before the purge (and deleted by it) or not applied at all. The
    pull stops quietly; it is not a failure.
  - The run starts no new delivery or pull and ends with
    `SyncRunStopReason.accountChanged`.
- **Storage support:** purging needs `SyncStorageAccountPurge` (the Drift and
  in-memory storages implement it) and throws an `UnsupportedError` without
  it. There is deliberately no fallback through the base interface: it can
  delete operations and conflicts but not ID mappings or checkpoints, and a
  purge that kept the checkpoints would resume pulling where it stopped, so
  the rows the application wiped would never come back.
- **One engine.** Only the calling engine's runs are guarded; stop any other
  engine on the same storage (such as one in a background isolate) first.
- `engine.purgedAccounts` reports each purge, so pending counts can be
  refreshed (`SyncLaneFlutter` does).

## Known limitations

- Acknowledgement metadata (server ID, version, response data) reaches the
  entity adapter's `applyAcknowledgement`, but is not stored on the operation.
- A `conflict` dependency keeps its dependents waiting until the conflict is
  resolved (see [conflicts and pull](conflicts-and-pull.md)).
