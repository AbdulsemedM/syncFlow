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
