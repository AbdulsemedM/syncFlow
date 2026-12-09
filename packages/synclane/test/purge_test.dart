import 'dart:async';

import 'package:synclane/synclane.dart';
import 'package:synclane_test/synclane_test.dart';
import 'package:test/test.dart';

import 'support/basic_storage.dart';

/// A change feed served page by page, keyed by cursor (null = start).
final class _Feed {
  final Map<String?, Map<String, Object?>> pages = {};
  final List<String?> requestedCursors = [];

  /// When set, the next request waits for it before answering.
  Completer<void>? gate;

  Future<SyncResponse> handle(SyncRequest request) async {
    final cursor = request.queryParameters['cursor'] as String?;
    requestedCursors.add(cursor);
    if (gate case final gate?) {
      this.gate = null;
      await gate.future;
    }
    return SyncResponse(
      statusCode: 200,
      body: pages[cursor] ??
          {'changes': <Object?>[], 'nextCursor': cursor, 'hasMore': false},
    );
  }
}

Map<String, Object?> _upsert(String id, String name) => {
      'entityId': id,
      'type': 'update',
      'version': 1,
      'data': {'name': name},
    };

void main() {
  final t0 = DateTime.utc(2026, 12, 9, 9);
  late InMemorySyncStorage storage;
  late FakeClock clock;
  late FakeSyncTransport transport;
  late InMemoryEntityAdapter customers;
  late _Feed feed;
  late OperationQueue queue;
  late List<SyncEvent> events;
  late String? active;

  /// Answers writes; the feed answers pulls.
  late FakeRequestHandler writes;

  setUp(() async {
    storage = InMemorySyncStorage();
    await storage.initialize();
    clock = FakeClock(t0);
    customers = InMemoryEntityAdapter();
    feed = _Feed();
    writes = (_) => SyncResponse(statusCode: 200);
    transport = FakeSyncTransport(
      handler: (request) => request.path == '/customers/changes'
          ? feed.handle(request)
          : writes(request),
    );
    queue = OperationQueue(storage: storage, clock: clock);
    events = [];
    active = 'account-a';
  });

  Future<SyncEngine> start({SyncStorage? on, bool pull = true}) async {
    final entities = SyncEntityRegistry([
      SyncEntity(
        name: 'customers',
        endpoint: const RestEndpoint.crud('/customers'),
        pull: pull ? const PullEndpoint('/customers/changes') : null,
        adapter: customers,
      ),
    ]);
    final engine = SyncEngine(
      storage: on ?? storage,
      transport: transport,
      entities: entities,
      requestBuilder:
          RestRequestBuilder(entities: entities, storage: on ?? storage).build,
      activeAccount: () => active,
      retryPolicy: ExponentialBackoffRetryPolicy(jitter: 0),
      clock: clock,
    );
    engine.events.listen(events.add);
    await engine.initialize();
    addTearDown(engine.close);
    return engine;
  }

  Future<SyncOperation> create(String id, {String account = 'account-a'}) =>
      queue.enqueue(
        SyncMutation.create(entity: 'customers', id: id, data: {'name': id}),
        accountId: account,
      );

  Future<SyncOperation> rename(String id, {String account = 'account-a'}) =>
      queue.enqueue(
        SyncMutation.update(
          entity: 'customers',
          id: id,
          data: {'name': '$id renamed'},
        ),
        accountId: account,
      );

  // Seeds every kind of state for [account]: unsent, rejected and conflicted
  // operations, a conflict, an ID mapping and a checkpoint.
  Future<void> seed(String account) async {
    await create('$account-pending', account: account);
    for (final status in [
      SyncOperationStatus.rejected,
      SyncOperationStatus.conflict,
    ]) {
      await storage.insertOperation(
        buildTestOperation(
          id: '$account-${status.name}',
          accountId: account,
          status: status,
          createdAt: t0,
        ),
      );
    }
    await storage.saveConflict(
      SyncConflict(
        operationId: '$account-conflict',
        accountId: account,
        entityName: 'customers',
        entityId: 'entity-$account-conflict',
        detectedAt: t0,
      ),
    );
    await storage.saveIdMapping(
      SyncIdMapping(
        accountId: account,
        entityName: 'customers',
        localId: 'tmp-1',
        serverId: 'srv-1',
        createdAt: t0,
      ),
    );
    await storage.saveCheckpoint(
      SyncCheckpoint(
        accountId: account,
        entityName: 'customers',
        cursor: 'p9',
        updatedAt: t0,
      ),
    );
  }

  Future<Map<String, Object?>> stateOf(String account) async => {
        'operations': await storage.countOperations(accountId: account),
        'conflicts': (await storage.listConflicts(accountId: account)).length,
        'mapping': await storage.resolveServerId(
          accountId: account,
          entityName: 'customers',
          localId: 'tmp-1',
        ),
        'checkpoint': (await storage.getCheckpoint(
          accountId: account,
          entityName: 'customers',
        ))
            ?.cursor,
      };

  const purgedState = {
    'operations': <SyncOperationStatus, int>{},
    'conflicts': 0,
    'mapping': null,
    'checkpoint': null,
  };

  // Lets other asynchronous work run until [condition] holds.
  Future<void> until(bool Function() condition) async {
    for (var i = 0; i < 1000 && !condition(); i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(condition(), isTrue, reason: 'condition never held');
  }

  test('deletes everything of one account and nothing of the others', () async {
    final engine = await start();
    await seed('account-a');
    await seed('account-b');
    final before = await stateOf('account-b');
    final notified = engine.purgedAccounts.first;

    expect(await engine.purgeAccount('account-a'), 3);

    expect(await stateOf('account-a'), purgedState);
    expect(await stateOf('account-b'), before);
    expect(await notified, 'account-a');
    expect(await engine.operationCounts(), isEmpty);
  });

  test('works whether or not the account is active', () async {
    final engine = await start(pull: false);
    await create('a-1');
    await create('b-1', account: 'account-b');

    expect(await engine.purgeAccount('account-b'), 1);
    final result = await engine.syncNow();

    expect(result.acknowledged, 1);
    expect(result.stopReason, SyncRunStopReason.completed);

    await create('a-2');
    expect(await engine.purgeAccount('account-a'), 2);
    expect(await engine.syncNow(), isA<SyncRunResult>());
    expect(transport.requests, hasLength(1), reason: 'a-2 was never sent');

    active = null;
    await create('a-3');
    expect(await engine.purgeAccount('account-a'), 1);
  });

  test('the next pull of a purged account starts without a cursor', () async {
    feed.pages[null] = {
      'changes': [_upsert('c-1', 'Ada')],
      'nextCursor': 'p2',
      'hasMore': false,
    };
    final engine = await start();
    await engine.syncNow();
    await engine.syncNow();
    expect(feed.requestedCursors, [null, 'p2']);

    await engine.purgeAccount('account-a');
    customers.rows.clear(); // the application's own wipe
    await engine.syncNow();

    expect(feed.requestedCursors, [null, 'p2', null]);
    expect(customers.rows.keys, ['c-1']);
  });

  group('a delivery in flight when its account is purged', () {
    final responses = {
      'acknowledged with a server ID': SyncResponse(
        statusCode: 201,
        body: {'id': 'srv-1', 'version': '"v2"'},
      ),
      'conflicted': SyncResponse(
        statusCode: 409,
        body: {'name': 'Remote', 'version': '"v3"'},
      ),
      'failed transiently': SyncResponse(statusCode: 503),
      'rejected': SyncResponse(statusCode: 422),
    };

    for (final MapEntry(key: name, value: response) in responses.entries) {
      test('writes nothing when it is $name', () async {
        final engine = await start();
        final created = await create('tmp-1');
        await rename('tmp-1'); // waits for the create: never sent
        final answer = Completer<SyncResponse>();
        writes = (_) => answer.future;

        final run = engine.syncNow();
        await until(() => transport.requests.isNotEmpty);
        expect(await engine.purgeAccount('account-a'), 2);
        answer.complete(response);
        final result = await run;

        expect(result.leaseLost, 1);
        expect(result.acknowledged + result.conflicts + result.rejected, 0);
        expect(result.retryScheduled, 0);
        expect(result.stopReason, SyncRunStopReason.accountChanged);
        expect(
          events.whereType<OperationLeaseLost>().single.operationId,
          created.id,
        );
        expect(await stateOf('account-a'), purgedState);
        expect(await storage.getConflict(created.id), isNull);
        expect(customers.acknowledgements, isEmpty);
        expect(customers.rows, isEmpty);
        expect(transport.requests, hasLength(1));
        expect(events.whereType<EntityIdAssigned>(), isEmpty);
        expect(feed.requestedCursors, isEmpty, reason: 'the run stopped');
      });
    }
  });

  test('purging inside a transaction does not wait for a running sync',
      () async {
    final engine = await start(pull: false);
    await create('tmp-1');
    final answer = Completer<SyncResponse>();
    writes = (_) => answer.future;

    final run = engine.syncNow();
    await until(() => transport.requests.isNotEmpty);
    final purged = await storage.runInTransaction(() async {
      // The run resumes and blocks on this transaction; waiting for it here
      // would deadlock.
      answer.complete(SyncResponse(statusCode: 201, body: {'id': 'srv-1'}));
      await Future<void>.delayed(Duration.zero);
      return engine.purgeAccount('account-a');
    }).timeout(const Duration(seconds: 5));

    expect(purged, 1);
    expect((await run).leaseLost, 1);
    expect(await stateOf('account-a'), purgedState);
  });

  test('a page pulled while the account is purged is not applied', () async {
    feed.pages[null] = {
      'changes': [_upsert('c-1', 'Ada')],
      'nextCursor': 'p2',
      'hasMore': false,
    };
    final engine = await start();
    feed.gate = Completer<void>();
    final gate = feed.gate!;

    final run = engine.syncNow();
    await until(() => feed.requestedCursors.isNotEmpty);
    await engine.purgeAccount('account-a');
    gate.complete();
    final result = await run;

    expect(result.stopReason, SyncRunStopReason.accountChanged);
    expect(result.pulledChanges, 0);
    expect(result.pullFailures, 0);
    expect(customers.rows, isEmpty);
    expect(await stateOf('account-a'), purgedState);
    expect(events.whereType<RemoteChangesApplied>(), isEmpty);
    expect(events.whereType<PullFailed>(), isEmpty);

    await engine.syncNow();
    expect(feed.requestedCursors, [null, null]);
    expect(customers.rows.keys, ['c-1']);
  });

  test('is atomic with the caller\'s transaction', () async {
    final engine = await start();
    await seed('account-a');
    final before = await stateOf('account-a');

    await expectLater(
      storage.runInTransaction<void>(() async {
        await engine.purgeAccount('account-a');
        throw StateError('the application wipe failed');
      }),
      throwsStateError,
    );
    expect(await stateOf('account-a'), before);

    await storage.runInTransaction(() => engine.purgeAccount('account-a'));
    expect(await stateOf('account-a'), purgedState);
  });

  test('requires a storage with SyncStorageAccountPurge', () async {
    final basic = BasicStorage(storage);
    final engine = await start(on: basic);
    await create('a-1');

    await expectLater(
      engine.purgeAccount('account-a'),
      throwsA(isA<UnsupportedError>()),
    );
    expect(await engine.operationCounts(), {SyncOperationStatus.pending: 1});
    expect(basic.deleted, isEmpty);
  });

  test('rejects an empty account and a closed engine', () async {
    final engine = await start();
    await expectLater(engine.purgeAccount(''), throwsArgumentError);
    await engine.close();
    await expectLater(engine.purgeAccount('account-a'), throwsStateError);
  });
}
