import '../adapters/sync_storage.dart';
import 'operation.dart';
import 'operation_status.dart';
import 'operation_type.dart';

/// Every ID under which one entity may have queued operations: [entityId]
/// itself, plus the server ID it was mapped to or the local ID it was mapped
/// from.
///
/// An application may re-key its row when a create is acknowledged, so later
/// mutations can use either ID. Treating both as one entity keeps them in a
/// single, ordered chain.
Future<Set<String>> entityAliases(
  SyncStorage storage, {
  required String accountId,
  required String entityName,
  required String entityId,
}) async {
  final serverId = await storage.resolveServerId(
    accountId: accountId,
    entityName: entityName,
    localId: entityId,
  );
  final localId = await storage.resolveLocalId(
    accountId: accountId,
    entityName: entityName,
    serverId: entityId,
  );
  return {
    entityId,
    if (serverId != null) serverId,
    if (localId != null) localId,
  };
}

/// The most recently created unfinished operation for any of [ids], or
/// `null`.
Future<SyncOperation?> findLatestActiveForIds(
  SyncStorage storage, {
  required String accountId,
  required String entityName,
  required Set<String> ids,
}) async {
  SyncOperation? latest;
  for (final id in ids) {
    final candidate = await storage.findLatestActiveOperation(
      accountId: accountId,
      entityName: entityName,
      entityId: id,
    );
    if (candidate != null &&
        (latest == null || candidate.createdAt.isAfter(latest.createdAt))) {
      latest = candidate;
    }
  }
  return latest;
}

/// The most recently created unfinished operation for the entity, under its
/// local or server ID.
Future<SyncOperation?> findLatestActiveForEntity(
  SyncStorage storage, {
  required String accountId,
  required String entityName,
  required String entityId,
}) async =>
    findLatestActiveForIds(
      storage,
      accountId: accountId,
      entityName: entityName,
      ids: await entityAliases(
        storage,
        accountId: accountId,
        entityName: entityName,
        entityId: entityId,
      ),
    );

/// The unfinished create of the entity, if it has not been acknowledged yet.
///
/// Walks the entity's operation chain backwards from its latest unfinished
/// operation. Returns `null` when the chain reaches a finished operation
/// first, or has no create: the entity already exists on the server.
Future<SyncOperation?> findUnfinishedCreate(
  SyncStorage storage, {
  required String accountId,
  required String entityName,
  required String entityId,
}) async {
  final ids = await entityAliases(
    storage,
    accountId: accountId,
    entityName: entityName,
    entityId: entityId,
  );
  var current = await findLatestActiveForIds(
    storage,
    accountId: accountId,
    entityName: entityName,
    ids: ids,
  );
  final seen = <String>{};
  while (current != null && seen.add(current.id)) {
    if (current.status == SyncOperationStatus.acknowledged ||
        current.status == SyncOperationStatus.cancelled) {
      return null;
    }
    if (current.operationType == SyncOperationType.create) return current;
    SyncOperation? previous;
    for (final dependencyId in current.dependencies) {
      final dependency = await storage.getOperation(dependencyId);
      if (dependency != null &&
          dependency.entityName == entityName &&
          ids.contains(dependency.entityId)) {
        previous = dependency;
        break;
      }
    }
    current = previous;
  }
  return null;
}
