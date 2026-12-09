import 'package:synclane/synclane.dart';
import 'package:synclane_test/synclane_test.dart';

/// A storage with only the base contract: none of the optional capabilities
/// ([SyncStorageCompaction], [SyncStorageAccountPurge]).
final class BasicStorage implements SyncStorage {
  BasicStorage(this._inner);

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
