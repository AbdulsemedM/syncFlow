import 'package:synclane/synclane.dart';
import 'package:synclane_test/synclane_test.dart';
import 'package:test/test.dart';

/// A scripted REST backend: assigns server IDs, checks If-Match against the
/// current version and serves a changes feed.
final class _Server {
  final requests = <SyncRequest>[];
  final versions = <String, int>{};
  final changes = <Map<String, Object?>>[];
  final rejectNames = <String>{};
  var expireCursors = false;
  var failNextWrite = false;
  var _nextId = 1;

  Future<SyncResponse> handle(SyncRequest request) async {
    requests.add(request);
    if (failNextWrite && request.method != SyncHttpMethod.get) {
      failNextWrite = false;
      return SyncResponse(statusCode: 503);
    }
    final body = request.body;
    final segments = Uri.parse(request.path).pathSegments;
    switch ((request.method, segments)) {
      case (SyncHttpMethod.post, ['customers']):
        final name = (body! as Map)['name'];
        if (rejectNames.contains(name)) {
          return SyncResponse(statusCode: 422);
        }
        final id = 'srv-${_nextId++}';
        versions[id] = 1;
        return SyncResponse(
          statusCode: 201,
          body: {'id': id, 'name': name},
          serverVersion: '1',
        );
      case (SyncHttpMethod.patch, ['customers', final id]):
        final current = versions[id];
        if (current == null) return SyncResponse(statusCode: 404);
        final ifMatch = request.headers['If-Match'];
        if (ifMatch != null && ifMatch != '$current') {
          return SyncResponse(
            statusCode: 412,
            body: {'current': <String, Object?>{}, 'version': '$current'},
          );
        }
        versions[id] = current + 1;
        return SyncResponse(statusCode: 200, serverVersion: '${current + 1}');
      case (SyncHttpMethod.post, ['orders']):
        final customerId = (body! as Map)['customerId'];
        if (!versions.containsKey(customerId)) {
          return SyncResponse(statusCode: 422);
        }
        return SyncResponse(
          statusCode: 201,
          body: {'id': 'ord-${_nextId++}'},
        );
      case (SyncHttpMethod.get, ['customers', 'changes']):
        final cursor = request.queryParameters['cursor'] as String?;
        if (cursor != null && expireCursors) {
          expireCursors = false;
          return SyncResponse(statusCode: 410);
        }
        final start = int.parse(cursor ?? '0');
        final page = changes.skip(start).take(2).toList();
        final next = start + page.length;
        return SyncResponse(
          statusCode: 200,
          body: {
            'changes': page,
            'nextCursor': '$next',
            'hasMore': next < changes.length,
          },
        );
    }
    return SyncResponse(statusCode: 404);
  }

  /// Requests other than pulls.
  List<SyncRequest> get writeRequests => [
        for (final request in requests)
          if (request.method != SyncHttpMethod.get) request,
      ];

  List<String> get writes => [
        for (final request in writeRequests)
          '${request.method.name.toUpperCase()} ${request.path}',
      ];

  List<String?> get ifMatch =>
      [for (final request in writeRequests) request.headers['If-Match']];
}

void main() {
  late InMemorySyncStorage storage;
  late _Server server;
  late InMemoryEntityAdapter adapter;
  late OperationQueue queue;
  late SyncEngine engine;
  late FakeClock clock;

  setUp(() async {
    clock = FakeClock();
    storage = InMemorySyncStorage();
    await storage.initialize();
    server = _Server();
    adapter = InMemoryEntityAdapter();
    final entities = SyncEntityRegistry([
      SyncEntity(
        name: 'customers',
        endpoint: const RestEndpoint.crud('/customers'),
        pull: const PullEndpoint('/customers/changes'),
        adapter: adapter,
      ),
      SyncEntity(
        name: 'orders',
        endpoint: const RestEndpoint.crud('/orders'),
        references: {'customerId': 'customers'},
      ),
    ]);
    queue = OperationQueue(storage: storage, clock: clock);
    engine = SyncEngine(
      storage: storage,
      transport: FakeSyncTransport(handler: server.handle),
      entities: entities,
      requestBuilder:
          RestRequestBuilder(entities: entities, storage: storage).build,
      activeAccount: () => 'account-a',
      clock: clock,
      retryPolicy: ExponentialBackoffRetryPolicy(jitter: 0),
    );
    await engine.initialize();
  });

  tearDown(() async {
    await engine.close();
    await storage.close();
  });

  Future<SyncOperation> createCustomer(String id, String name) => queue.enqueue(
        SyncMutation.create(entity: 'customers', id: id, data: {'name': name}),
        accountId: 'account-a',
      );

  Future<SyncOperation> rename(String id, String name, {String? base}) =>
      queue.enqueue(
        SyncMutation.update(
          entity: 'customers',
          id: id,
          data: {'name': name},
          baseVersion: base,
        ),
        accountId: 'account-a',
      );

  Future<SyncOperation> createOrder(String id, String customerId) =>
      queue.enqueue(
        SyncMutation.create(
          entity: 'orders',
          id: id,
          data: {'customerId': customerId},
        ),
        accountId: 'account-a',
      );

  Future<SyncOperation> stored(SyncOperation operation) async =>
      (await storage.getOperation(operation.id))!;

  group('references', () {
    test('wait for the referenced create, then use its server ID', () async {
      await createCustomer('tmp-c1', 'Ada');
      final order = await createOrder('tmp-o1', 'tmp-c1');

      final result = await engine.syncNow();

      expect(result.acknowledged, 2);
      expect(server.writes, ['POST /customers', 'POST /orders']);
      expect(server.writeRequests.last.body, {'customerId': 'srv-1'});
      expect((await stored(order)).status, SyncOperationStatus.acknowledged);
    });

    test('fail with a rejected create, and retry with it', () async {
      server.rejectNames.add('Invalid');
      final customer = await createCustomer('tmp-c1', 'Invalid');
      final order = await createOrder('tmp-o1', 'tmp-c1');

      await engine.syncNow();

      final rejected = await stored(order);
      expect(rejected.status, SyncOperationStatus.rejected);
      expect(rejected.lastError?.category, SyncErrorCategory.dependency);
      expect(rejected.dependencies, contains(customer.id));
      expect(server.writes, ['POST /customers']);

      final requeued = await queue.retry(customer.id);
      expect(requeued.map((o) => o.id), [customer.id, order.id]);
    });

    test('do not wait for entities that already exist on the server', () async {
      server.versions['srv-9'] = 1;
      await rename('srv-9', 'Pending rename', base: '1');
      await createOrder('tmp-o1', 'srv-9');

      final result = await engine.syncNow();

      expect(result.acknowledged, 2);
      expect(result.blocked, 0);
    });
  });

  group('acknowledgements', () {
    test('reach the adapter with the server ID, version and data', () async {
      final create = await createCustomer('tmp-c1', 'Ada');
      await engine.syncNow();

      final ack = adapter.acknowledgements.single;
      expect(ack.operation.id, create.id);
      expect(ack.localId, 'tmp-c1');
      expect(ack.serverId, 'srv-1');
      expect(ack.entityId, 'srv-1');
      expect(ack.serverVersion, '1');
      expect(ack.data, {'id': 'srv-1', 'name': 'Ada'});
    });

    test('are delivered again when the adapter throws', () async {
      final create = await createCustomer('tmp-c1', 'Ada');
      adapter.failAcknowledgementWith = Exception('disk full');

      final first = await engine.syncNow();
      expect(first.retryScheduled, 1);
      final retrying = await stored(create);
      expect(retrying.status, SyncOperationStatus.retryScheduled);
      expect(retrying.lastError?.category, SyncErrorCategory.storage);
      expect(
        await storage.resolveServerId(
          accountId: 'account-a',
          entityName: 'customers',
          localId: 'tmp-c1',
        ),
        isNull,
        reason: 'the ID mapping is rolled back with the acknowledgement',
      );

      adapter.failAcknowledgementWith = null;
      clock.advance(const Duration(minutes: 1));
      await engine.syncNow();
      expect((await stored(create)).status, SyncOperationStatus.acknowledged);
      expect(adapter.acknowledgements, hasLength(1));
      expect(
        server.writeRequests.map((r) => r.idempotencyKey).toSet(),
        hasLength(1),
      );
    });
  });

  group('queued edits of one entity', () {
    test('move to the version their predecessor produced', () async {
      server.versions['srv-1'] = 1;
      final edits = [
        await rename('srv-1', 'Ada 2', base: '1'),
        await rename('srv-1', 'Ada 3', base: '1'),
        await rename('srv-1', 'Ada 4', base: '1'),
      ];

      final result = await engine.syncNow();

      expect(result.acknowledged, 3);
      expect(result.conflicts, 0);
      expect(server.ifMatch, ['1', '2', '3']);
      expect(server.versions['srv-1'], 4);
      for (final edit in edits) {
        expect((await stored(edit)).status, SyncOperationStatus.acknowledged);
      }
    });

    test('after an unconditional write, move conditional followers too',
        () async {
      server.versions['srv-1'] = 1;
      await rename('srv-1', 'Ada 2'); // queued before the version was known
      await rename('srv-1', 'Ada 3', base: '1');
      final result = await engine.syncNow();
      expect(result.conflicts, 0);
      expect(server.ifMatch, [null, '2']);
    });

    test('keep unconditional writes unconditional', () async {
      server.versions['srv-1'] = 1;
      await rename('srv-1', 'Ada 2');
      await rename('srv-1', 'Ada 3');
      await engine.syncNow();
      expect(server.ifMatch, [null, null]);
    });

    test('a re-keyed entity forms one chain under both IDs', () async {
      await createCustomer('tmp-c1', 'Ada');
      await engine.syncNow();
      server.requests.clear();

      // Queued under the local ID, then under the server ID after re-keying.
      final first = await rename('tmp-c1', 'Ada 2', base: '1');
      final second = await rename('srv-1', 'Ada 3', base: '1');
      expect(second.dependencies, contains(first.id));

      await engine.syncNow();
      expect(
          server.writes, ['PATCH /customers/srv-1', 'PATCH /customers/srv-1']);
      expect(server.ifMatch, ['1', '2']);
    });
  });

  group('pull', () {
    test('sees local edits queued under the local ID', () async {
      await createCustomer('tmp-c1', 'Ada');
      await engine.syncNow();
      await rename('tmp-c1', 'Ada (offline)', base: '1');
      server.failNextWrite = true; // the rename is still queued at pull time
      server.changes.add({
        'entityId': 'srv-1',
        'type': 'update',
        'version': '2',
        'data': {'name': 'Ada (web)'},
      });

      await engine.syncNow();

      final change = adapter.applied.last;
      expect(change.entityId, 'srv-1');
      expect(change.hasPendingLocalChanges, isTrue);
    });

    test('completes a full resync once every page is applied', () async {
      for (var i = 0; i < 3; i++) {
        server.changes.add({
          'entityId': 'srv-$i',
          'type': 'upsert',
          'data': {'name': 'Customer $i'},
        });
      }
      await engine.syncNow();
      expect(adapter.completedFullResyncs, 0);

      server.expireCursors = true;
      await engine.syncNow();
      expect(adapter.fullResyncs, 1);
      expect(adapter.completedFullResyncs, 1);
      expect(adapter.rows, hasLength(3));
    });
  });

  test('the queue reports enqueued, retried and cancelled operations',
      () async {
    final seen = <String>[];
    queue.changes.listen((o) => seen.add('${o.entityId}:${o.status.name}'));

    final pending = await createCustomer('tmp-c1', 'Ada');
    await queue.cancel(pending.id);
    server.rejectNames.add('Invalid');
    final rejected = await createCustomer('tmp-c2', 'Invalid');
    await engine.syncNow();
    await queue.retry(rejected.id);
    await Future<void>.delayed(Duration.zero);

    expect(seen, [
      'tmp-c1:pending',
      'tmp-c1:cancelled',
      'tmp-c2:pending',
      'tmp-c2:pending',
    ]);
  });
}
