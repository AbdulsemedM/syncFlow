import 'package:synclane/synclane.dart';
import 'package:synclane_test/synclane_test.dart';
import 'package:test/test.dart';

/// A storage with only the base contract: no [SyncStorageCompaction].
final class _BasicStorage implements SyncStorage {
  _BasicStorage(this._inner);

  final InMemorySyncStorage _inner;
  final deleted = <String>[];

  @override
  Future<void> initialize() => _inner.initialize();
  @override
  Future<T> runInTransaction<T>(Future<T> Function() action) =>
      _inner.runInTransaction(action);
  @override
  Future<void> insertOperation(SyncOperation operation) =>
      _inner.insertOperation(operation);
  @override
  Future<void> insertOperations(List<SyncOperation> operations) =>
      _inner.insertOperations(operations);
  @override
  Future<SyncOperation?> getOperation(String operationId) =>
      _inner.getOperation(operationId);
  @override
  Future<List<SyncOperation>> getEligibleOperations({
    required String accountId,
    required DateTime now,
    required int limit,
  }) =>
      _inner.getEligibleOperations(
          accountId: accountId, now: now, limit: limit);
  @override
  Future<SyncOperation?> findLatestActiveOperation({
    required String accountId,
    required String entityName,
    required String entityId,
  }) =>
      _inner.findLatestActiveOperation(
          accountId: accountId, entityName: entityName, entityId: entityId);
  @override
  Future<Map<SyncOperationStatus, int>> countOperations({
    required String accountId,
  }) =>
      _inner.countOperations(accountId: accountId);
  @override
  Future<List<SyncOperation>> listOperations({
    required String accountId,
    required int limit,
    int offset = 0,
    Set<SyncOperationStatus>? statuses,
  }) =>
      _inner.listOperations(
          accountId: accountId,
          limit: limit,
          offset: offset,
          statuses: statuses);
  @override
  Future<List<SyncOperation>> findDependentOperations(String operationId) =>
      _inner.findDependentOperations(operationId);
  @override
  Future<void> saveIdMapping(SyncIdMapping mapping) =>
      _inner.saveIdMapping(mapping);
  @override
  Future<String?> resolveServerId({
    required String accountId,
    required String entityName,
    required String localId,
  }) =>
      _inner.resolveServerId(
          accountId: accountId, entityName: entityName, localId: localId);
  @override
  Future<String?> resolveLocalId({
    required String accountId,
    required String entityName,
    required String serverId,
  }) =>
      _inner.resolveLocalId(
          accountId: accountId, entityName: entityName, serverId: serverId);
  @override
  Future<void> saveConflict(SyncConflict conflict) =>
      _inner.saveConflict(conflict);
  @override
  Future<SyncConflict?> getConflict(String operationId) =>
      _inner.getConflict(operationId);
  @override
  Future<List<SyncConflict>> listConflicts({required String accountId}) =>
      _inner.listConflicts(accountId: accountId);
  @override
  Future<void> deleteConflict(String operationId) =>
      _inner.deleteConflict(operationId);
  @override
  Future<SyncOperation> updateOperation(SyncOperation operation) =>
      _inner.updateOperation(operation);
  @override
  Future<void> deleteOperation(String operationId) {
    deleted.add(operationId);
    return _inner.deleteOperation(operationId);
  }

  @override
  Future<SyncOperation?> acquireLease({
    required String operationId,
    required String workerId,
    required DateTime now,
    required DateTime expiresAt,
  }) =>
      _inner.acquireLease(
          operationId: operationId,
          workerId: workerId,
          now: now,
          expiresAt: expiresAt);
  @override
  Future<bool> releaseLease({
    required String operationId,
    required String workerId,
    required DateTime now,
  }) =>
      _inner.releaseLease(
          operationId: operationId, workerId: workerId, now: now);
  @override
  Future<int> recoverExpiredLeases(DateTime now) =>
      _inner.recoverExpiredLeases(now);
  @override
  Future<void> saveCheckpoint(SyncCheckpoint checkpoint) =>
      _inner.saveCheckpoint(checkpoint);
  @override
  Future<SyncCheckpoint?> getCheckpoint({
    required String accountId,
    required String entityName,
  }) =>
      _inner.getCheckpoint(accountId: accountId, entityName: entityName);
  @override
  Future<void> close() => _inner.close();
}

void main() {
  final now = DateTime.utc(2026, 12, 1, 9);
  late FakeClock clock;
  late FakeSyncTransport transport;

  setUp(() {
    clock = FakeClock(now);
    transport = FakeSyncTransport();
  });

  Future<SyncEngine> start(
    SyncStorage storage, {
    SyncEngineConfig config = const SyncEngineConfig(),
  }) async {
    await storage.initialize();
    final engine = SyncEngine(
      storage: storage,
      transport: transport,
      activeAccount: () => 'account-a',
      requestBuilder: (op) => SyncRequest(
        method: SyncHttpMethod.post,
        path: '/${op.entityName}',
        accountId: op.accountId,
        body: op.payload,
      ),
      clock: clock,
      config: config,
    );
    await engine.initialize();
    addTearDown(() async {
      await engine.close();
      await storage.close();
    });
    return engine;
  }

  Future<void> seed(
    SyncStorage storage,
    String id,
    SyncOperationStatus status, {
    required Duration age,
    List<String> dependencies = const [],
  }) =>
      storage.insertOperation(
        buildTestOperation(
          id: id,
          status: status,
          createdAt: now.subtract(age),
          dependencies: dependencies,
        ),
      );

  test('a run deletes finished operations past the retention period', () async {
    final storage = InMemorySyncStorage();
    final engine = await start(storage);
    await seed(storage, 'ack-old', SyncOperationStatus.acknowledged,
        age: const Duration(days: 8));
    await seed(storage, 'cancelled-old', SyncOperationStatus.cancelled,
        age: const Duration(days: 30));
    await seed(storage, 'ack-recent', SyncOperationStatus.acknowledged,
        age: const Duration(days: 6));
    await seed(storage, 'rejected-old', SyncOperationStatus.rejected,
        age: const Duration(days: 30));
    await seed(storage, 'conflict-old', SyncOperationStatus.conflict,
        age: const Duration(days: 30));

    final result = await engine.syncNow();

    expect(result.compactedOperations, 2);
    expect(result.toString(), contains('compactedOperations: 2'));
    expect(await storage.getOperation('ack-old'), isNull);
    expect(await storage.getOperation('cancelled-old'), isNull);
    for (final id in ['ack-recent', 'rejected-old', 'conflict-old']) {
      expect(await storage.getOperation(id), isNotNull, reason: id);
    }
  });

  test('operations delivered in the run are kept for the retention period',
      () async {
    final storage = InMemorySyncStorage();
    final engine = await start(storage);
    final queue = OperationQueue(storage: storage, clock: clock);
    final created = await queue.enqueue(
      SyncMutation.create(entity: 'customers', id: 'c-1', data: const {}),
      accountId: 'account-a',
    );

    final first = await engine.syncNow();
    expect(first.acknowledged, 1);
    expect(first.compactedOperations, 0);
    expect(await storage.getOperation(created.id), isNotNull);

    clock.advance(const Duration(days: 7, seconds: 1));
    expect((await engine.syncNow()).compactedOperations, 1);
    expect(await storage.getOperation(created.id), isNull);
  });

  test('a deleted prerequisite counts as satisfied', () async {
    final storage = InMemorySyncStorage();
    final engine = await start(storage);
    await seed(storage, 'ack-old', SyncOperationStatus.acknowledged,
        age: const Duration(days: 8));
    await seed(storage, 'follow-up', SyncOperationStatus.pending,
        age: const Duration(days: 1), dependencies: ['ack-old']);

    expect(await engine.compactFinishedOperations(), 1);
    final result = await engine.syncNow();

    expect(result.acknowledged, 1);
    expect(result.blocked, 0);
  });

  test('null retention keeps every operation', () async {
    final storage = InMemorySyncStorage();
    final engine = await start(
      storage,
      config: const SyncEngineConfig(finishedOperationRetention: null),
    );
    await seed(storage, 'ack-old', SyncOperationStatus.acknowledged,
        age: const Duration(days: 365));

    expect((await engine.syncNow()).compactedOperations, 0);
    expect(await engine.compactFinishedOperations(), 0);
    expect(await storage.getOperation('ack-old'), isNotNull);
  });

  test('each run deletes at most compactionBatchSize operations', () async {
    final storage = InMemorySyncStorage();
    final engine = await start(
      storage,
      config: const SyncEngineConfig(compactionBatchSize: 2),
    );
    for (var i = 0; i < 5; i++) {
      await seed(storage, 'ack-$i', SyncOperationStatus.acknowledged,
          age: Duration(days: 10 + i));
    }

    expect((await engine.syncNow()).compactedOperations, 2);
    expect(await storage.getOperation('ack-4'), isNull, reason: 'oldest');
    expect((await engine.syncNow()).compactedOperations, 2);
    expect((await engine.syncNow()).compactedOperations, 1);
    expect((await engine.syncNow()).compactedOperations, 0);
  });

  test('storages without SyncStorageCompaction are cleaned up too', () async {
    final storage = _BasicStorage(InMemorySyncStorage());
    expect(storage, isNot(isA<SyncStorageCompaction>()));
    final engine = await start(
      storage,
      config: const SyncEngineConfig(compactionBatchSize: 2),
    );
    for (var i = 0; i < 3; i++) {
      await seed(storage, 'ack-$i', SyncOperationStatus.acknowledged,
          age: Duration(days: 10 + i));
    }
    await seed(storage, 'ack-recent', SyncOperationStatus.acknowledged,
        age: const Duration(hours: 1));

    expect((await engine.syncNow()).compactedOperations, 2);
    expect(storage.deleted, ['ack-2', 'ack-1'], reason: 'oldest first');
    expect(await engine.compactFinishedOperations(), 1);
    expect(await storage.getOperation('ack-recent'), isNotNull);
  });

  test('rejects invalid compaction settings', () {
    expect(
      () => SyncEngine(
        storage: InMemorySyncStorage(),
        transport: transport,
        activeAccount: () => 'account-a',
        requestBuilder: (op) => throw UnimplementedError(),
        config: const SyncEngineConfig(
          finishedOperationRetention: Duration(days: -1),
        ),
      ),
      throwsArgumentError,
    );
    expect(
      () => SyncEngine(
        storage: InMemorySyncStorage(),
        transport: transport,
        activeAccount: () => 'account-a',
        requestBuilder: (op) => throw UnimplementedError(),
        config: const SyncEngineConfig(compactionBatchSize: 0),
      ),
      throwsArgumentError,
    );
  });
}
