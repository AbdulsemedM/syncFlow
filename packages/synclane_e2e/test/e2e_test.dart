import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:synclane/synclane.dart';
import 'package:synclane_dio/synclane_dio.dart';
import 'package:synclane_drift/synclane_drift.dart';
import 'package:test/test.dart';

import 'backend.dart';

const account = 'acct-1';

/// The application's side: its own tables in the same SQLite database as
/// SyncLane's, written through the entity adapter.
class CustomersAdapter extends SyncEntityAdapter {
  CustomersAdapter(this.db);

  final GeneratedDatabase db;
  int fullResyncs = 0;

  @override
  Future<void> applyRemoteChanges(List<RemoteChange> changes) async {
    for (final change in changes) {
      if (change.hasPendingLocalChanges) continue; // ours will be pushed
      if (change.type == RemoteChangeType.delete) {
        await db.customUpdate(
          'DELETE FROM customers WHERE id = ?',
          variables: [Variable(change.entityId)],
        );
      } else {
        await db.customStatement(
          'INSERT INTO customers (id, name, version, stale) VALUES (?, ?, ?, 0) '
          'ON CONFLICT (id) DO UPDATE SET name = excluded.name, '
          'version = excluded.version, stale = 0',
          [change.entityId, change.data!['name'], change.version],
        );
      }
    }
  }

  @override
  Future<void> applyAcknowledgement(SyncAcknowledgement ack) async {
    final serverId = ack.serverId;
    if (serverId != null &&
        ack.operation.operationType == SyncOperationType.create) {
      // If the create's response was lost, a pull may already have stored
      // the server's copy: the local row replaces it.
      await db.customUpdate(
        'DELETE FROM customers WHERE id = ?',
        variables: [Variable(serverId)],
      );
      await db.customUpdate(
        'UPDATE customers SET id = ? WHERE id = ?',
        variables: [Variable(serverId), Variable(ack.localId)],
      );
      await db.customUpdate(
        'UPDATE orders SET customer_id = ? WHERE customer_id = ?',
        variables: [Variable(serverId), Variable(ack.localId)],
      );
    }
    if (ack.serverVersion case final version?) {
      await db.customUpdate(
        'UPDATE customers SET version = ? WHERE id = ?',
        variables: [Variable(version), Variable(ack.entityId)],
      );
    }
  }

  @override
  Future<void> prepareFullResync() async {
    fullResyncs++;
    await db.customStatement('UPDATE customers SET stale = 1');
  }

  @override
  Future<void> completeFullResync() =>
      db.customStatement('DELETE FROM customers WHERE stale = 1');
}

class App {
  App._(this.db, this.storage, this.queue, this.engine, this.transport,
      this.adapter);

  final GeneratedDatabase db;
  final DriftSyncStorage storage;
  final OperationQueue queue;
  final SyncEngine engine;
  final DioSyncTransport transport;
  final CustomersAdapter adapter;
  final events = <SyncEvent>[];

  static Future<App> open(
    String path,
    Backend backend, {
    Duration leaseDuration = const Duration(minutes: 2),
    Duration? retention = const Duration(days: 7),
    String Function()? token,
    bool Function()? refresh,
  }) async {
    final db = SyncLaneDatabase(NativeDatabase(File(path)));
    final storage = DriftSyncStorage(db, closeDatabase: true);
    await storage.initialize();
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS customers (id TEXT PRIMARY KEY, '
      'name TEXT NOT NULL, version TEXT, stale INTEGER NOT NULL DEFAULT 0)',
    );
    await db.customStatement(
      'CREATE TABLE IF NOT EXISTS orders (id TEXT PRIMARY KEY, '
      'customer_id TEXT NOT NULL, amount INTEGER NOT NULL)',
    );
    final adapter = CustomersAdapter(db);
    final entities = SyncEntityRegistry([
      SyncEntity(
        name: 'customers',
        endpoint: const RestEndpoint.crud('/customers'),
        conflictResolver: ConflictStrategy.serverWins.resolver(),
        pull: const PullEndpoint('/customers/changes', pageSize: 2),
        adapter: adapter,
      ),
      SyncEntity(
        name: 'orders',
        endpoint: const RestEndpoint.crud('/orders'),
        references: {'customerId': 'customers'},
      ),
    ]);
    final transport = DioSyncTransport(
      dio: Dio(BaseOptions(baseUrl: backend.url)),
      authentication: SyncAuthentication(
        accessToken: (_) => (token ?? () => 'valid')(),
        refresh: refresh == null ? null : (_) => refresh(),
      ),
      defaultTimeout: const Duration(seconds: 5),
      closeDio: true,
    );
    final engine = SyncEngine(
      storage: storage,
      transport: transport,
      entities: entities,
      requestBuilder:
          RestRequestBuilder(entities: entities, storage: storage).build,
      activeAccount: () => account,
      config: SyncEngineConfig(
        leaseDuration: leaseDuration,
        finishedOperationRetention: retention,
      ),
      retryPolicy: ExponentialBackoffRetryPolicy(
        baseDelay: const Duration(milliseconds: 100),
        maxDelay: const Duration(milliseconds: 200),
        jitter: 0,
      ),
    );
    final app = App._(db, storage, OperationQueue(storage: storage), engine,
        transport, adapter);
    engine.events.listen(app.events.add);
    await engine.initialize();
    return app;
  }

  Future<SyncOperation> createCustomer(String id, String name) =>
      db.transaction(() async {
        await db.customStatement(
          'INSERT INTO customers (id, name) VALUES (?, ?)',
          [id, name],
        );
        return queue.enqueue(
          SyncMutation.create(
              entity: 'customers', id: id, data: {'name': name}),
          accountId: account,
        );
      });

  /// Renames a customer by whatever ID its row has now.
  Future<SyncOperation> renameCustomer(String id, String name) =>
      db.transaction(() async {
        final row = await db.customSelect(
          'SELECT version FROM customers WHERE id = ?',
          variables: [Variable(id)],
        ).getSingle();
        await db.customUpdate(
          'UPDATE customers SET name = ? WHERE id = ?',
          variables: [Variable(name), Variable(id)],
        );
        return queue.enqueue(
          SyncMutation.update(
            entity: 'customers',
            id: id,
            data: {'name': name},
            baseVersion: row.readNullable<String>('version'),
          ),
          accountId: account,
        );
      });

  Future<SyncOperation> createOrder(String id, String customerId, int amount) =>
      db.transaction(() async {
        await db.customStatement(
          'INSERT INTO orders (id, customer_id, amount) VALUES (?, ?, ?)',
          [id, customerId, amount],
        );
        return queue.enqueue(
          SyncMutation.create(
            entity: 'orders',
            id: id,
            data: {'customerId': customerId, 'amount': amount},
          ),
          accountId: account,
        );
      });

  Future<Map<String, (String, String?)>> customers() async {
    final rows = await db
        .customSelect('SELECT id, name, version FROM customers ORDER BY id')
        .get();
    return {
      for (final row in rows)
        row.read<String>('id'): (
          row.read<String>('name'),
          row.readNullable<String>('version'),
        ),
    };
  }

  Future<void> close() async {
    await engine.close();
    await transport.close();
    await storage.close();
  }
}

Future<void> waitForRetry() =>
    Future<void>.delayed(const Duration(milliseconds: 300));

void main() {
  late Backend backend;
  late Directory dir;
  late String dbPath;
  final opened = <App>[];

  Future<App> open({
    Duration leaseDuration = const Duration(minutes: 2),
    Duration? retention = const Duration(days: 7),
    String Function()? token,
    bool Function()? refresh,
  }) async {
    final app = await App.open(dbPath, backend,
        leaseDuration: leaseDuration,
        retention: retention,
        token: token,
        refresh: refresh);
    opened.add(app);
    return app;
  }

  setUp(() async {
    backend = Backend();
    await backend.start();
    dir = await Directory.systemTemp.createTemp('synclane_e2e');
    dbPath = '${dir.path}/app.sqlite';
  });

  tearDown(() async {
    for (final app in opened) {
      if (!app.engine.isClosed) await app.close();
    }
    opened.clear();
    await backend.close();
    await dir.delete(recursive: true);
  });

  test('offline writes survive a restart and sync with server IDs', () async {
    backend.down = true;
    var app = await open();
    await app.createCustomer('tmp-c1', 'Ada');
    await app.createOrder('tmp-o1', 'tmp-c1', 42); // references only

    await app.engine.syncNow();
    expect(backend.effects, isEmpty);

    await app.close();
    app = await open();
    expect(await app.engine.operationCounts(), {
      SyncOperationStatus.retryScheduled: 1,
      SyncOperationStatus.pending: 1,
    });

    backend.down = false;
    await waitForRetry();
    final online = await app.engine.syncNow();
    expect(online.acknowledged, 2);
    expect(backend.effects,
        ['create customer srv-1', 'create order ord-2 for srv-1']);

    // The row was re-keyed and versioned in the acknowledgement transaction,
    // and the pull did not duplicate it.
    expect(await app.customers(), {'srv-1': ('Ada', '1')});

    await app.renameCustomer('srv-1', 'Ada Lovelace');
    await app.engine.syncNow();
    expect(backend.log.where((l) => l.startsWith('PATCH')).single,
        contains('if-match=1'));
    expect(backend.customers['srv-1']!['name'], 'Ada Lovelace');
    expect(await app.customers(), {'srv-1': ('Ada Lovelace', '2')});
  });

  test('a lost response is retried without a duplicate', () async {
    final app = await open();
    await app.createCustomer('tmp-c1', 'Ada');
    backend.dropResponses = 1;
    final first = await app.engine.syncNow();
    expect(first.retryScheduled, 1);
    await waitForRetry();
    await app.engine.syncNow();
    expect(backend.effects, ['create customer srv-1']);
    expect(await app.customers(), {'srv-1': ('Ada', '1')});
  });

  test("a crashed worker's lease is recovered by a new process", () async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(
        () => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false);
    final hang = Completer<void>();
    backend.hangNextWrite = hang;
    final crashed = await open(leaseDuration: const Duration(seconds: 1));
    await crashed.createCustomer('tmp-c1', 'Ada');
    final abandoned = crashed.engine.syncNow();
    await Future<void>.delayed(const Duration(milliseconds: 1500));

    final restarted = await open(leaseDuration: const Duration(seconds: 1));
    final result = await restarted.engine.syncNow();
    expect(result.acknowledged, 1);
    expect(restarted.events.whereType<LeasesRecovered>(), hasLength(1));

    hang.complete();
    expect((await abandoned).leaseLost, 1);
    expect(backend.effects, ['create customer srv-1']);
  });

  test('a stale edit conflicts and the server wins', () async {
    final app = await open();
    await app.createCustomer('tmp-c1', 'Ada');
    await app.engine.syncNow();

    backend.serverEdit('srv-1', 'Ada (web)');
    final edit = await app.renameCustomer('srv-1', 'Ada (offline)');
    final result = await app.engine.syncNow();

    expect(result.conflicts, 1);
    expect(result.conflictsResolved, 1);
    expect(
        (await app.queue.get(edit.id))!.status, SyncOperationStatus.cancelled);
    expect(backend.customers['srv-1']!['name'], 'Ada (web)');
    expect(await app.customers(), {'srv-1': ('Ada (web)', '2')});
  });

  test('consecutive offline edits all reach the server', () async {
    final app = await open();
    await app.createCustomer('tmp-c1', 'Ada');
    await app.engine.syncNow();

    backend.down = true;
    await app.renameCustomer('srv-1', 'Ada 2');
    await app.renameCustomer('srv-1', 'Ada 3');
    await app.renameCustomer('srv-1', 'Ada 4');
    await app.engine.syncNow();
    backend.down = false;
    await waitForRetry();
    final result = await app.engine.syncNow();

    expect(result.acknowledged, 3);
    expect(result.conflicts, 0);
    expect(backend.customers['srv-1']!['name'], 'Ada 4');
    expect(await app.customers(), {'srv-1': ('Ada 4', '4')});
  });

  test('edits queued before and after re-keying stay in order', () async {
    final app = await open();
    backend.down = true;
    await app.createCustomer('tmp-c1', 'Ada');
    await app.renameCustomer('tmp-c1', 'Ada 2'); // before the create is acked
    await app.engine.syncNow();
    backend.down = false;
    backend.dropResponses = 0;

    await waitForRetry();
    // The create is acknowledged; make the queued rename fail once, so a new
    // edit is queued under the server ID while it waits.
    backend.failNextPatch = true;
    await app.engine.syncNow();
    await app.renameCustomer('srv-1', 'Ada 3');
    await waitForRetry();
    await app.engine.syncNow();

    final patches = backend.log.where((l) => l.startsWith('PATCH')).toList();
    expect(patches.last, contains('"name":"Ada 3"'));
    expect(backend.customers['srv-1']!['name'], 'Ada 3');
  });

  test('pull: incremental pages, restarts and a full resync', () async {
    backend.serverCreate('Grace');
    backend.serverCreate('Linus');
    backend.serverCreate('Margaret');
    var app = await open();
    await app.engine.syncNow();
    expect((await app.customers()).keys, ['srv-1', 'srv-2', 'srv-3']);

    backend.serverEdit('srv-2', 'Linus T.');
    await app.close();
    backend.log.clear();
    app = await open();
    await app.engine.syncNow();
    expect(backend.log.first, startsWith('GET /customers/changes?cursor=3'));
    expect((await app.customers())['srv-2']!.$1, 'Linus T.');

    // The server compacts its history: srv-3 is gone without a tombstone.
    backend.customers.remove('srv-3');
    backend.changes
      ..clear()
      ..addAll([
        for (final c in backend.customers.values)
          {
            'entityId': c['id'],
            'type': 'upsert',
            'version': '${c['version']}',
            'data': {'name': c['name']},
          },
      ]);
    backend.expiredBelow = 100; // every stored cursor is too old
    await app.engine.syncNow();
    expect(app.adapter.fullResyncs, 1);
    expect((await app.customers()).keys, ['srv-1', 'srv-2']);
  });

  test('a rejected token pauses the account until authentication is restored',
      () async {
    var token = 'stale';
    final app = await open(token: () => token, refresh: () => false);
    await app.createCustomer('tmp-c1', 'Ada');
    final paused = await app.engine.syncNow();
    expect(paused.stopReason, SyncRunStopReason.authenticationRequired);

    token = 'valid';
    app.engine.resumeAuthentication(account);
    final resumed = await app.engine.syncNow();
    expect(resumed.acknowledged, 1);
    expect(backend.effects, ['create customer srv-1']);
  });

  test('a validation failure rejects the referencing order too', () async {
    final app = await open();
    final customer = await app.createCustomer('tmp-c1', 'INVALID');
    final order = await app.createOrder('tmp-o1', 'tmp-c1', 42);
    final result = await app.engine.syncNow();

    expect(result.rejected, 2);
    final rejected = (await app.queue.get(order.id))!;
    expect(rejected.lastError?.category, SyncErrorCategory.dependency);
    expect(backend.effects, isEmpty);
    expect(backend.log.where((l) => l.startsWith('POST /orders')), isEmpty);

    // Retrying the customer re-queues the order with it.
    final requeued = await app.queue.retry(customer.id);
    expect(requeued.map((o) => o.id), [customer.id, order.id]);
  });

  test('history is compacted without breaking later edits or references',
      () async {
    final app = await open(retention: Duration.zero);
    await app.createCustomer('tmp-c1', 'Ada');
    final first = await app.engine.syncNow();
    expect(first.acknowledged, 1);
    expect(first.compactedOperations, 1);
    expect(await app.engine.operationCounts(), isEmpty);

    // The create is gone; its ID mapping is not.
    await app.renameCustomer('srv-1', 'Ada 2');
    await app.renameCustomer('srv-1', 'Ada 3');
    await app.createOrder('tmp-o1', 'tmp-c1', 7); // the old local ID
    final second = await app.engine.syncNow();

    expect(second.acknowledged, 3);
    expect(second.conflicts, 0);
    expect(second.compactedOperations, 3);
    expect(backend.customers['srv-1']!['name'], 'Ada 3');
    expect(backend.orders.values.single['customerId'], 'srv-1');
    final size = await app.db
        .customSelect('SELECT COUNT(*) AS n FROM synclane_operations')
        .getSingle();
    expect(size.read<int>('n'), 0);
  });

  test('a removed account is wiped with its unsent work, even mid-delivery',
      () async {
    backend.serverCreate('Grace');
    final app = await open();
    await app.engine.syncNow();
    final create = await app.createCustomer('tmp-c1', 'Ada');
    await app.renameCustomer('tmp-c1', 'Ada 2'); // waits for the create
    final hang = Completer<void>();
    backend.hangNextWrite = hang;
    final run = app.engine.syncNow();
    while (!backend.log.any((l) => l.startsWith('POST /customers'))) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    // The application's wipe and SyncLane's, in one transaction, while the
    // create is on its way to the server.
    final purged = await app.db.transaction(() async {
      await app.db.customStatement('DELETE FROM customers');
      return app.engine.purgeAccount(account);
    });
    expect(purged, 2);
    hang.complete();
    final interrupted = await run;

    // The server got the create, but its late response wrote nothing.
    expect(interrupted.leaseLost, 1);
    expect(interrupted.stopReason, SyncRunStopReason.accountChanged);
    expect(app.events.whereType<OperationLeaseLost>().single.operationId,
        create.id);
    expect(backend.effects, ['create customer srv-2']);
    expect(await app.customers(), isEmpty);
    for (final table in [
      'synclane_operations',
      'synclane_id_mappings',
      'synclane_checkpoints',
      'synclane_conflicts',
    ]) {
      final rows = await app.db
          .customSelect('SELECT COUNT(*) AS n FROM $table')
          .getSingle();
      expect(rows.read<int>('n'), 0, reason: table);
    }

    // A fresh start pulls everything again, from the beginning.
    backend.log.clear();
    final fresh = await app.engine.syncNow();
    expect(fresh.stopReason, SyncRunStopReason.completed);
    expect(backend.log.where((l) => l.startsWith('PATCH')), isEmpty);
    expect(backend.log.first, startsWith('GET /customers/changes'));
    expect(backend.log.first, isNot(contains('cursor=')));
    expect((await app.customers()).keys, ['srv-1', 'srv-2']);
  });
}
