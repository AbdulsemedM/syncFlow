## 1.3.0

- `SyncEngine.syncNow(retryNow: true)`: operations waiting for a retry
  because no response arrived (a network or timeout failure) are due at once,
  instead of when their backoff ends. Before, a sync the user asked for, or
  one started when the connection returned, sent nothing that was waiting for
  its backoff, which grows to 5 minutes by default. Retries the server asked
  to delay (an HTTP status such as 429 or 503, or `Retry-After`) keep their
  time. Callers sharing a scheduled run share the request.

## 1.2.0

- `SyncEngine.purgeAccount(accountId)` deletes everything SyncLane stores for
  one account: its operations in every status, unsent and in-flight ones
  included, its conflicts, its ID mappings and its pull checkpoints. The next
  pull of the account starts without a cursor. Use it when an account's local
  data must go, for example when a device is removed from a business.
- The purge is safe during a run and never waits for one. A delivery in flight
  is not recalled, but its late response writes nothing (it is reported as
  `OperationLeaseLost`); a pull in flight applies nothing more and saves no
  checkpoint; the run ends with `SyncRunStopReason.accountChanged`.
- Called inside a storage transaction, the purge joins it, so a storage that
  shares the application's database (Drift) wipes the application's rows and
  SyncLane's state together or not at all.
- `SyncStorageAccountPurge`: the optional storage capability the purge needs.
  Storages without it cannot purge (`UnsupportedError`): the base interface
  cannot delete ID mappings or checkpoints, and a purge that kept the
  checkpoints would never pull the wiped rows again.
- `SyncEngine.purgedAccounts` reports each purge, to refresh pending counts.
- An automatic conflict resolution no longer fails the run when its operation
  is deleted meanwhile.
- Entity adapters learn which account they are writing for, so one device can
  hold several accounts:
  - `RemoteChange.accountId`, set by the engine on every change it passes to an
    adapter (pulled pages and `UseRemote` resolutions), after parsing: custom
    `PullPageParser`s need no change. `RemoteChange.copyWith`.
  - `SyncEntityAdapter.prepareFullResyncFor(accountId)` and
    `completeFullResyncFor(accountId)`, which the engine now calls. By default
    they call `prepareFullResync()` and `completeFullResync()`, so existing
    adapters keep working.
  - `SyncAcknowledgement.accountId`, the acknowledged operation's account.

## 1.1.0

- Finished operations (acknowledged or cancelled) are deleted after
  `SyncEngineConfig.finishedOperationRetention` (default 7 days) at the end of
  each run, at most `compactionBatchSize` (default 500) per run, oldest first.
  Before, they were kept forever and the queue grew without bound. Set the
  retention to `null` to keep them. Rejected and conflicted operations are
  never deleted automatically.
- `SyncEngine.compactFinishedOperations()` runs the cleanup on demand.
- `SyncRunResult.compactedOperations`.
- `SyncStorageCompaction`: an optional storage capability for deleting
  finished operations in one query. Storages without it are cleaned up through
  `listOperations` and `deleteOperation`; no change is required.

## 1.0.0

- **Stable release.**
- **Breaking:** `SyncEntityAdapter` is now an `abstract class`; extend it.
  Only `applyRemoteChanges` is required.
- **Breaking:** `SyncStorage.resolveLocalId` added (server ID to local ID).
- `SyncEntityAdapter.applyAcknowledgement` receives a `SyncAcknowledgement`
  (server ID, version, response data) in the same transaction as the
  acknowledgement. Use it to re-key rows and store versions. If it throws, the
  operation is delivered again later.
- `SyncEntityAdapter.completeFullResync` runs once a full resync has applied
  every page.
- Fixed: an operation now waits for the unfinished create of every entity its
  `references` point to. It used to be sent with the temporary ID and rejected.
- Fixed: after an edit is acknowledged, edits queued after it for the same
  entity move to the new version. Consecutive offline edits used to conflict
  with each other, and server-wins resolution discarded all but the first.
- Fixed: the local and server IDs of one entity are treated as one entity when
  ordering operations and when flagging pulled changes with pending local
  edits.
- `OperationQueue.changes` reports enqueued, re-queued and cancelled
  operations.
- README rewritten for the current feature set.

## 0.7.0-dev.2

- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- `SyncEngine.activeAccountId`.
- **Breaking:** `SyncStorage.listOperations` added (newest first, optional
  status filter, `limit` and `offset`).

## 0.6.0-dev.1

- `SyncEngine.operationCounts()` and `SyncEngine.isClosed`.
- **Breaking:** `SyncStorage.countOperations` added.

## 0.5.0-dev.1

- Conflict resolution: `SyncConflict` records stored atomically with the
  `conflict` state; `UseLocal`, `UseRemote`, `MergeResolution` and
  `RequireManualResolution`; `ConflictStrategy` (server wins, client wins,
  last write wins, manual); per-entity `conflictResolver`;
  `SyncEngine.resolveConflict`; `ConflictDetected` and `ConflictResolved` events.
- Pull synchronization: `PullEndpoint`, `SyncEntityAdapter`, `RemoteChange`
  with tombstones, `parsePullPage`; each page applied atomically with its
  checkpoint; expired-cursor full resync; `hasPendingLocalChanges` flag;
  `RemoteChangesApplied`, `FullResyncStarted` and `PullFailed` events.
- `syncNow()` pushes, then pulls. `SyncEngineConfig.pullEnabled` and
  `maxPullPagesPerEntity`. `SyncRunResult` reports `conflictsResolved`,
  `pulledChanges` and `pullFailures`.
- **Breaking:** `SyncStorage.saveConflict`, `getConflict`, `listConflicts`
  and `deleteConflict` added.

## 0.4.0-dev.1

- `SyncEntity`, `RestEndpoint` and `SyncEntityRegistry` for entity registration.
- `RestRequestBuilder`: REST mapping per operation type, `{id}` path templates,
  `If-Match` from the base version, per-entity request builder override.
- Temporary-ID rewriting: acknowledged creates store a `SyncIdMapping` in the
  same transaction as the acknowledgement; paths and declared references are
  resolved at send time. New `EntityIdAssigned` event.
- Dependency failure propagation: dependents of a rejected operation are
  rejected (category `dependency`), transitively. Cancelled dependencies no
  longer block. New transitions `pending/retryScheduled → rejected`.
- `OperationQueue.retry` re-queues a rejected operation and the dependents
  rejected because of it.
- **Breaking:** `SyncStorage.findDependentOperations`, `saveIdMapping` and
  `resolveServerId` added; `SyncEngine` accepts `entities`.
- `UnknownEntityException`, `UnsupportedOperationTypeException`.

## 0.3.0-dev.1

- **Breaking:** `SyncStorage.runInTransaction` added (atomic, nestable,
  joins the caller's database transaction where supported).
- `OperationQueue.enqueue` runs in a storage transaction, enabling the
  transactional outbox; the in-process enqueue lock was removed.
- `SyncStorageException` for backend failures.

## 0.2.0-dev.1

- `SyncEngine`: lease-based delivery with bounded concurrency, dependency
  gating, account isolation, authentication pause, manual pause, crash
  recovery and coalesced `syncNow()` runs.
- `RetryPolicy` and `ExponentialBackoffRetryPolicy` (jitter, `Retry-After`,
  optional attempt limit).
- `SyncResponseClassifier` and `HttpResponseClassifier`, producing
  `DeliveryOutcome`s.
- `SyncEvent` stream (`OperationAcknowledged`, `OperationRetryScheduled`,
  `OperationRejected`, `OperationConflicted`, `OperationLeaseLost`,
  `AuthenticationRequired`, run and recovery events).
- `parseRetryAfter` and `parseHttpDate`.
- `OperationQueue` orders mutations of the same entity automatically
  (`serializeEntityOperations`).
- **Breaking:** `SyncStorage.findLatestActiveOperation` added.
- `SyncRequest.copyWith`.

## 0.1.0-dev.1

- Initial operation model (`SyncOperation`, `SyncOperationType`,
  `SyncOperationStatus`) with validated state transitions.
- `SyncMutation` and `OperationQueue` (enqueue, eligibility, cancel).
- `SyncStorage` and `SyncTransport` contracts.
- `SyncRequest`, `SyncResponse`, `SyncError`, `SyncCheckpoint` models.
- Typed exceptions, `Clock` and `IdGenerator` abstractions.
