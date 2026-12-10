## 1.2.0

- `syncNow()` and the connectivity-restored trigger send operations that
  were waiting for a retry after a failed connection, rather than leaving
  them until their backoff ends (`SyncEngine.syncNow(retryNow: true)`).
  Requires `synclane` 1.3.0.

## 1.1.0

- Status counts are refreshed as soon as `SyncEngine.purgeAccount` deletes an
  account's operations, with or without `queue`. Requires `synclane` 1.2.0.

## 1.0.0

- **Stable release**, aligned with `synclane` 1.0.0.
- `SyncLaneFlutter(queue: ...)`: status counts update as soon as operations
  are enqueued, retried or cancelled. Without it they only updated after a sync
  run, so a pending-changes count read 0 while offline.
- README documents `queue` and `refreshStatus`; the example passes its queue.

## 0.7.0-dev.2

- Added an example app with connectivity, status and a sync button.
- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- Version aligned with `synclane` 0.7.0-dev.1.

## 0.6.0-dev.1

- Initial `SyncLaneFlutter` controller: sync on startup, resume (via
  `AppLifecycleListener`), connectivity restored, due retries and an optional
  periodic interval; debounced automatic triggers; offline skipping; optional
  engine pause while backgrounded.
- `SyncStatus` exposed as a `ValueListenable`, with operation counts.
- `ConnectivitySource` and `StreamConnectivitySource` (no plugin dependency).
