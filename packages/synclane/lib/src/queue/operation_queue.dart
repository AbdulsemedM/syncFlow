import 'dart:async';

import '../adapters/sync_storage.dart';
import '../models/exceptions.dart';
import '../models/sync_error.dart';
import '../utils/clock.dart';
import '../utils/id_generator.dart';
import 'entity_chain.dart';
import 'operation.dart';
import 'operation_status.dart';
import 'sync_mutation.dart';

/// Records mutations as durable operations and exposes queue queries.
///
/// The queue does not deliver anything; execution is the engine's job. It
/// guarantees that every enqueued operation is valid, persisted, and carries a
/// stable ID and idempotency key.
final class OperationQueue {
  /// Creates a queue over [storage].
  ///
  /// When [serializeEntityOperations] is `true` (the default), each new
  /// operation automatically depends on the previous unfinished operation for
  /// the same entity, so an update can never overtake the create before it.
  OperationQueue({
    required SyncStorage storage,
    Clock clock = const SystemClock(),
    IdGenerator idGenerator = const UuidV4Generator(),
    this.serializeEntityOperations = true,
  })  : _storage = storage,
        _clock = clock,
        _ids = idGenerator;

  final SyncStorage _storage;
  final Clock _clock;
  final IdGenerator _ids;
  final StreamController<SyncOperation> _changes = StreamController.broadcast();

  /// Operations this queue enqueued, re-queued or cancelled, after each call
  /// completes. Use it to refresh a pending-changes count.
  ///
  /// When the call ran inside your own transaction, the event can arrive
  /// before that transaction commits (or rolls back); read the queue again
  /// rather than trusting the event's operation.
  Stream<SyncOperation> get changes => _changes.stream;

  /// Whether operations on the same entity are delivered strictly in order.
  final bool serializeEntityOperations;

  /// Durably records [mutation] for [accountId] and returns the new operation.
  ///
  /// Every dependency must already exist and belong to the same account, so
  /// the dependency graph is acyclic by construction. Throws an
  /// [InvalidDependencyException] otherwise.
  ///
  /// The lookup of the entity's previous operation and the insertion run in
  /// one storage transaction, so concurrent mutations of one entity always
  /// form a chain.
  ///
  /// **Transactional outbox:** call this inside your database transaction (for
  /// Drift, `database.transaction`) when the storage shares that database. The
  /// local write and the operation are then committed together or not at all.
  /// With a separate storage, a crash between the two writes can lose or
  /// orphan one of them.
  Future<SyncOperation> enqueue(
    SyncMutation mutation, {
    required String accountId,
  }) =>
      _storage
          .runInTransaction(() => _enqueue(mutation, accountId))
          .then(_notify);

  SyncOperation _notify(SyncOperation operation) {
    _changes.add(operation);
    return operation;
  }

  Future<SyncOperation> _enqueue(
      SyncMutation mutation, String accountId) async {
    final dependencies = [...mutation.dependencies];
    if (serializeEntityOperations) {
      // Under its local or server ID: the application may have re-keyed its
      // row when the create was acknowledged.
      final previous = await findLatestActiveForEntity(
        _storage,
        accountId: accountId,
        entityName: mutation.entity,
        entityId: mutation.id,
      );
      if (previous != null && !dependencies.contains(previous.id)) {
        dependencies.add(previous.id);
      }
    }

    for (final dependencyId in mutation.dependencies) {
      final dependency = await _storage.getOperation(dependencyId);
      if (dependency == null) {
        throw InvalidDependencyException(
          dependencyId: dependencyId,
          reason: 'no such operation',
        );
      }
      if (dependency.accountId != accountId) {
        throw InvalidDependencyException(
          dependencyId: dependencyId,
          reason: 'belongs to a different account',
        );
      }
    }

    final operation = SyncOperation(
      id: _ids.next(),
      accountId: accountId,
      entityName: mutation.entity,
      entityId: mutation.id,
      operationType: mutation.type,
      payload: mutation.data,
      idempotencyKey: mutation.idempotencyKey ?? _ids.next(),
      baseVersion: mutation.baseVersion,
      dependencies: dependencies,
      schemaVersion: mutation.schemaVersion,
      createdAt: _clock.now(),
    );
    await _storage.insertOperation(operation);
    return operation;
  }

  /// Returns the operation with [operationId], or `null`.
  Future<SyncOperation?> get(String operationId) =>
      _storage.getOperation(operationId);

  /// Returns up to [limit] operations of [accountId] that are claimable now,
  /// in creation order.
  Future<List<SyncOperation>> eligible({
    required String accountId,
    int limit = 50,
  }) {
    if (limit < 1) {
      throw ArgumentError.value(limit, 'limit', 'must be positive');
    }
    return _storage.getEligibleOperations(
      accountId: accountId,
      now: _clock.now(),
      limit: limit,
    );
  }

  /// Returns a rejected operation to the queue, typically after the
  /// application corrected the data or the server-side cause.
  ///
  /// The attempt counter, error and retry time are reset; the ID and
  /// idempotency key are kept. With [includeDependents] (the default), every
  /// operation that was rejected because this one was rejected is re-queued
  /// too, recursively. Everything happens in one storage transaction.
  ///
  /// Returns the re-queued operations, starting with [operationId]. Throws an
  /// [OperationNotFoundException], or an [InvalidStateTransitionException] if
  /// the operation is not rejected.
  Future<List<SyncOperation>> retry(
    String operationId, {
    bool includeDependents = true,
  }) =>
      _storage.runInTransaction(() async {
        final operation = await _storage.getOperation(operationId);
        if (operation == null) throw OperationNotFoundException(operationId);
        if (operation.status != SyncOperationStatus.rejected) {
          throw InvalidStateTransitionException(
            operationId: operationId,
            from: operation.status,
            to: SyncOperationStatus.pending,
          );
        }

        final now = _clock.now();
        final requeued = <SyncOperation>[];
        final pendingVisit = [operation];
        final seen = {operation.id};
        while (pendingVisit.isNotEmpty) {
          final current = pendingVisit.removeAt(0);
          requeued.add(
            await _storage.updateOperation(
              current
                  .transitionTo(SyncOperationStatus.pending, at: now)
                  .copyWith(
                    attempts: 0,
                    clearLastError: true,
                    clearNextAttemptAt: true,
                  ),
            ),
          );
          if (!includeDependents) break;
          for (final dependent
              in await _storage.findDependentOperations(current.id)) {
            final rejectedForDependency = dependent.status ==
                    SyncOperationStatus.rejected &&
                dependent.lastError?.category == SyncErrorCategory.dependency;
            if (rejectedForDependency && seen.add(dependent.id)) {
              pendingVisit.add(dependent);
            }
          }
        }
        return requeued;
      }).then((requeued) {
        requeued.forEach(_notify);
        return requeued;
      });

  /// Cancels the operation with [operationId] and returns the stored result.
  ///
  /// Only operations that are not in flight or terminal can be cancelled.
  /// Throws an [OperationNotFoundException], an
  /// [InvalidStateTransitionException], or a [StaleOperationException] if a
  /// worker changed the operation concurrently.
  Future<SyncOperation> cancel(String operationId) async {
    final operation = await _storage.getOperation(operationId);
    if (operation == null) throw OperationNotFoundException(operationId);
    return _notify(
      await _storage.updateOperation(
        operation.transitionTo(SyncOperationStatus.cancelled, at: _clock.now()),
      ),
    );
  }
}
