# synclane_drift

Drift (SQLite) storage for [SyncLane](../synclane).

- Works with **your existing Drift database**. SyncLane adds its own
  `synclane_*` tables and versions them independently. Your schema, your
  migrations and your `schemaVersion` stay untouched, and no code generation is
  needed.
- **Transactional outbox.** A local write and its queued operation commit
  together or not at all.
- **Atomic leases.** Every write is a compare-and-set on the operation's
  revision, so concurrent workers cannot both claim an operation, and a stalled
  worker cannot overwrite recovered state.
- **Durable.** Pending operations survive restarts. Corrupt rows are reported,
  never skipped silently.
- Passes the full `synclane_test` storage contract suite.

## Usage

```dart
final database = AppDatabase(NativeDatabase.createInBackground(file));

final storage = DriftSyncStorage(database); // shared mode
await storage.initialize();

final queue = OperationQueue(storage: storage);

// The customer row and its sync operation commit atomically.
await database.transaction(() async {
  await database.into(database.customers).insert(customer);
  await queue.enqueue(
    SyncMutation.create(
      entity: 'customers',
      id: customer.id,
      data: customer.toJson(),
    ),
    accountId: currentAccountId,
  );
});
```

### Separate database

```dart
final storage = DriftSyncStorage.separate(
  NativeDatabase.createInBackground(syncFile),
);
```

This is simpler to wire up, but it **cannot be atomic** with your application
data: a crash between your write and `enqueue` can lose one of them. Prefer
the shared mode.

### Removing an account

`SyncEngine.purgeAccount` deletes an account's operations (unsent ones
included), conflicts, ID mappings and checkpoints. In shared mode, delete your
own rows in the same transaction:

```dart
await database.transaction(() async {
  await (database.delete(database.products)
        ..where((p) => p.businessId.equals(businessId)))
      .go();
  await engine.purgeAccount(businessId);
});
```

## Schema

| Table | Purpose |
| --- | --- |
| `synclane_operations` | Durable operations, leases and lifecycle state |
| `synclane_checkpoints` | Pull cursors per account and entity |
| `synclane_metadata` | SyncLane schema version |

Leases are stored on the operation row rather than in a separate locks table,
so claiming an operation is a single atomic `UPDATE`.

A database written by a newer SyncLane version is refused with a
`SyncStorageException`; its data is left intact.
