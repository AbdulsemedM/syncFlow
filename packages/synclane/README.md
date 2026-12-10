# synclane

Pure Dart core of SyncLane, an offline-first synchronization engine. Keep your
database. Keep your backend. Sync reliably.

Local changes are recorded as durable operations and delivered to your REST
backend with leases, retries, dependency ordering and explicit conflict
handling. Remote changes are pulled through a cursor-based feed.

This package has no dependency on Flutter, Drift, Dio or any database. Pair it
with adapters:

| Package | Purpose |
| --- | --- |
| [`synclane_drift`](https://pub.dev/packages/synclane_drift) | Drift (SQLite) storage with a transactional outbox |
| [`synclane_dio`](https://pub.dev/packages/synclane_dio) | Dio REST transport |
| [`synclane_flutter`](https://pub.dev/packages/synclane_flutter) | Lifecycle and connectivity triggers, listenable status |
| [`synclane_inspector`](https://pub.dev/packages/synclane_inspector) | Developer diagnostics UI |
| [`synclane_test`](https://pub.dev/packages/synclane_test) | In-memory storage, fakes and the storage contract suite |

## Setup

```dart
final entities = SyncEntityRegistry([
  SyncEntity(
    name: 'customers',
    endpoint: const RestEndpoint.crud('/customers'),
    pull: const PullEndpoint('/customers/changes'),
    adapter: CustomersAdapter(database), // your local table, see below
    conflictResolver: ConflictStrategy.serverWins.resolver(),
  ),
  SyncEntity(
    name: 'orders',
    endpoint: const RestEndpoint.crud('/orders'),
    references: {'customerId': 'customers'},
  ),
]);

final queue = OperationQueue(storage: storage);
final engine = SyncEngine(
  storage: storage, // DriftSyncStorage(database)
  transport: transport, // DioSyncTransport(dio: dio)
  entities: entities,
  requestBuilder: RestRequestBuilder(entities: entities, storage: storage).build,
  activeAccount: () => auth.currentAccountId,
);
await engine.initialize();
```

## Writing

Record each local write and its operation in one transaction:

```dart
await database.transaction(() async {
  await database.into(database.customers).insert(customer);
  await queue.enqueue(
    SyncMutation.create(entity: 'customers', id: 'tmp-c1', data: customer.toJson()),
    accountId: accountId,
  );
});

// Later edits pass the row's version, so the server can detect conflicts.
await queue.enqueue(
  SyncMutation.update(
    entity: 'customers',
    id: row.id,
    data: {'name': 'Ada Lovelace'},
    baseVersion: row.version,
  ),
  accountId: accountId,
);

await engine.syncNow(); // push, then pull
```

- **Order.** Operations on one entity are delivered in order. An operation
  also waits for the create of every entity its `references` point to, so an
  order is never sent with a customer ID the server hasn't seen. If that create
  is rejected, the order is rejected too, and `queue.retry` re-queues both.
- **Temporary IDs.** Create offline under a local ID. When the server assigns
  its own, requests are rewritten to it, both in paths and in `references`
  fields.
- **Consecutive edits.** When the server acknowledges an edit, edits queued
  after it for the same entity move to the version it produced. Edits made
  offline in a row don't conflict with each other.

## The entity adapter

The adapter connects an entity to your local table. Each method runs in the
same transaction as SyncLane's own state:

```dart
class CustomersAdapter extends SyncEntityAdapter {
  CustomersAdapter(this.db);
  final AppDatabase db;

  @override
  Future<void> applyRemoteChanges(List<RemoteChange> changes) async {
    // Upsert or delete rows of change.accountId. Skip changes with
    // hasPendingLocalChanges: your own edit will be pushed.
  }

  @override
  Future<void> applyAcknowledgement(SyncAcknowledgement ack) async {
    // For a create with ack.serverId: re-key the row from ack.localId (and
    // replace any row a pull already stored under ack.serverId).
    // Store ack.serverVersion on the row, to send as the next baseVersion.
  }

  @override
  Future<void> prepareFullResyncFor(String accountId) async {
    // Mark the account's rows stale.
  }

  @override
  Future<void> completeFullResyncFor(String accountId) async {
    // Delete the account's rows still stale.
  }
}
```

After re-keying, keep enqueuing under either ID: SyncLane treats the local and
server IDs of one entity as the same entity.

Every call says which account it is for: `RemoteChange.accountId`,
`SyncAcknowledgement.accountId` and the resync hooks' `accountId`. When one
device holds several accounts (say, several businesses), key your rows by it,
and don't read the active account instead: it can change during a run. For
example:

```dart
@override
Future<void> applyRemoteChanges(List<RemoteChange> changes) async {
  for (final change in changes) {
    final row = db.products.businessId.equals(change.accountId!) &
        db.products.id.equals(change.entityId);
    if (change.type == RemoteChangeType.delete) {
      await (db.delete(db.products)..where((_) => row)).go();
    } else if (!change.hasPendingLocalChanges) {
      await db.into(db.products).insertOnConflictUpdate(
            Product.fromJson({...change.data!, 'businessId': change.accountId}),
          );
    }
  }
}
```

Adapters written for one account can keep overriding `prepareFullResync()` and
`completeFullResync()`: the account-aware hooks call them by default.

## Delivery guarantees

Delivery is **at-least-once**. A request can be processed by the server even if
the response is lost, so the operation is retried with the **same idempotency
key**. Your backend must deduplicate on that key to prevent duplicate business
effects.

Conflicts (`409` or `412`) are stored durably and resolved by the entity's
`conflictResolver`, or manually with `engine.resolveConflict`.
**Last-write-wins is not a safe default**: write a resolver that applies your
business rules for anything that matters.

## Housekeeping

Finished operations (acknowledged or cancelled) are deleted after 7 days, at
the end of each sync, so the queue doesn't grow forever. Rejected and
conflicted operations are kept until you deal with them.

```dart
SyncEngine(
  // ...
  config: const SyncEngineConfig(
    finishedOperationRetention: Duration(days: 30), // or null to keep all
  ),
);
```

## Removing an account's data

`engine.purgeAccount(accountId)` deletes everything SyncLane stores for one
account: its operations in every state, **unsent ones included**, its
conflicts, its ID mappings and its pull checkpoints. Use it when the account's
local data must go, for example when a device is removed from a business.
Afterwards the account syncs as if for the first time: its next pull starts
without a cursor.

With a storage that shares your database (Drift), wipe your own rows in the
same transaction, so either both go or neither does:

```dart
await database.transaction(() async {
  await (database.delete(database.products)
        ..where((p) => p.businessId.equals(businessId)))
      .go();
  await engine.purgeAccount(businessId);
});
```

The account may be active or not, and a sync may be running: the purge never
waits for it. A request already sent is not recalled, but its response is
discarded and writes nothing, and the run stops early. Purging needs a storage
implementing `SyncStorageAccountPurge` (Drift and in-memory storage do).

## More

- [Example](example/synclane_example.dart): a complete engine with in-memory
  storage and a fake backend.
- [Architecture documentation](https://github.com/AbdulsemedM/synclane/tree/main/docs/architecture):
  operation lifecycle, execution engine, entities and dependencies, conflicts
  and pull.
