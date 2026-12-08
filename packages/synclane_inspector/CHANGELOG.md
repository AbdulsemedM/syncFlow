## 1.0.1

- README: the "Completed" list shows recent history only, since the engine now
  deletes finished operations after a retention period (synclane 1.1.0).

## 1.0.0

- **Stable release**, aligned with `synclane` 1.0.0.

## 0.7.0-dev.2

- Added an example app that opens the inspector from a debug button.
- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- Initial `SyncInspector`: queue snapshot, operation list and details,
  bounded event timeline, developer actions (retry, cancel, conflict
  resolution, pause, resume, sync now) scoped to the active account.
- `SyncRedactor` for payloads and conflict states; masked idempotency keys.
- `exportReport()` diagnostic JSON with redaction and account placeholder.
- `SyncInspectorPage`, `OperationDetailPage` and `showSyncInspector`.
- Disabled in release builds unless `enabled: true`.
