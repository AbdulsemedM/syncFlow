import 'dart:async';

import 'package:synclane/synclane.dart';
import 'package:test/test.dart';

import 'operation_builder.dart';

/// Registers the [SyncStorage] contract test suite.
///
/// Every storage adapter should call this from its own tests, passing a
/// factory that returns a fresh, empty, uninitialized storage:
///
/// ```dart
/// void main() {
///   runSyncStorageContractTests(() => MyStorage.inMemory());
/// }
/// ```
void runSyncStorageContractTests(
  FutureOr<SyncStorage> Function() createStorage,
) {
  group('SyncStorage contract', () {
    late SyncStorage storage;
    final t0 = DateTime.utc(2026, 1, 1, 12);

    setUp(() async {
      storage = await createStorage();
      await storage.initialize();
    });

    tearDown(() => storage.close());

    group('insert and read', () {
      test('round-trips every field', () async {
        final operation = buildTestOperation(
          id: 'op-1',
          operationType: SyncOperationType.update,
          payload: {
            'name': 'Ada',
            'tags': ['a', 'b'],
            'address': {'city': 'Addis Ababa', 'zip': null},
            'score': 4.5,
          },
          status: SyncOperationStatus.retryScheduled,
          baseVersion: '7',
          attempts: 2,
          createdAt: t0,
          nextAttemptAt: t0.add(const Duration(seconds: 30)),
          lastError: SyncError(
            category: SyncErrorCategory.server,
            message: 'Service unavailable',
            isRetryable: true,
            httpStatus: 503,
            occurredAt: t0,
            operationId: 'op-1',
          ),
        );
        await storage.insertOperation(buildTestOperation(id: 'dep-1'));
        await storage.insertOperation(
          operation.copyWith(dependencies: ['dep-1']),
        );

        final read = await storage.getOperation('op-1');

        expect(read, isNotNull);
        expect(read!.toJson(), {
          ...operation.toJson(),
          'dependencies': ['dep-1'],
        });
      });

      test('returns null for an unknown id', () async {
        expect(await storage.getOperation('missing'), isNull);
      });

      test('rejects a duplicate id', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        await expectLater(
          storage.insertOperation(buildTestOperation(id: 'op-1')),
          throwsA(isA<DuplicateOperationException>()),
        );
      });

      test('batch insert stores all operations', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'op-1'),
          buildTestOperation(id: 'op-2'),
        ]);
        expect(await storage.getOperation('op-1'), isNotNull);
        expect(await storage.getOperation('op-2'), isNotNull);
      });

      test('batch insert is atomic when an id already exists', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-2'));
        await expectLater(
          storage.insertOperations([
            buildTestOperation(id: 'op-1'),
            buildTestOperation(id: 'op-2'),
          ]),
          throwsA(isA<DuplicateOperationException>()),
        );
        expect(await storage.getOperation('op-1'), isNull);
      });

      test('batch insert rejects duplicates within the batch', () async {
        await expectLater(
          storage.insertOperations([
            buildTestOperation(id: 'op-1'),
            buildTestOperation(id: 'op-1'),
          ]),
          throwsA(isA<DuplicateOperationException>()),
        );
        expect(await storage.getOperation('op-1'), isNull);
      });
    });

    group('update', () {
      test('stores changes and increments the revision', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        final read = (await storage.getOperation('op-1'))!;

        final updated = await storage.updateOperation(
          read.copyWith(attempts: 3, updatedAt: t0),
        );

        expect(updated.revision, read.revision + 1);
        expect(updated.attempts, 3);
        final reread = (await storage.getOperation('op-1'))!;
        expect(reread.revision, updated.revision);
        expect(reread.attempts, 3);
      });

      test('rejects an update based on a stale revision', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        final read = (await storage.getOperation('op-1'))!;
        await storage.updateOperation(read.copyWith(attempts: 1));

        await expectLater(
          storage.updateOperation(read.copyWith(attempts: 2)),
          throwsA(isA<StaleOperationException>()),
        );
        expect((await storage.getOperation('op-1'))!.attempts, 1);
      });

      test('rejects an update of an unknown operation', () async {
        await expectLater(
          storage.updateOperation(buildTestOperation(id: 'missing')),
          throwsA(isA<OperationNotFoundException>()),
        );
      });

      test('delete removes the operation and ignores unknown ids', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        await storage.deleteOperation('op-1');
        await storage.deleteOperation('missing');
        expect(await storage.getOperation('op-1'), isNull);
      });
    });

    group('eligibility', () {
      Future<List<String>> eligibleIds({
        String accountId = 'account-a',
        DateTime? now,
        int limit = 100,
      }) async {
        final operations = await storage.getEligibleOperations(
          accountId: accountId,
          now: now ?? t0,
          limit: limit,
        );
        return [for (final operation in operations) operation.id];
      }

      test('includes only due pending and retry-scheduled operations',
          () async {
        await storage.insertOperations([
          for (final status in SyncOperationStatus.values)
            buildTestOperation(id: status.name, status: status, createdAt: t0),
          buildTestOperation(
            id: 'retry-later',
            status: SyncOperationStatus.retryScheduled,
            createdAt: t0,
            nextAttemptAt: t0.add(const Duration(seconds: 1)),
          ),
          buildTestOperation(
            id: 'pending-later',
            createdAt: t0,
            nextAttemptAt: t0.add(const Duration(seconds: 1)),
          ),
        ]);

        expect(await eligibleIds(), ['pending', 'retryScheduled']);
        expect(
          await eligibleIds(now: t0.add(const Duration(seconds: 1))),
          ['pending', 'retryScheduled', 'retry-later', 'pending-later'],
        );
      });

      test('orders by creation time, then insertion order', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'c', createdAt: t0.add(Duration(seconds: 2))),
          buildTestOperation(id: 'b', createdAt: t0),
          buildTestOperation(id: 'a', createdAt: t0),
          buildTestOperation(id: 'd', createdAt: t0.add(Duration(seconds: 1))),
        ]);

        expect(
          await eligibleIds(now: t0.add(const Duration(minutes: 1))),
          ['b', 'a', 'd', 'c'],
        );
      });

      test('keeps insertion order after updates', () async {
        await storage.insertOperation(buildTestOperation(id: 'first'));
        await storage.insertOperation(buildTestOperation(id: 'second'));
        final first = (await storage.getOperation('first'))!;
        await storage.updateOperation(first.copyWith(attempts: 1));

        expect(await eligibleIds(), ['first', 'second']);
      });

      test('is isolated by account', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'a-1', accountId: 'account-a'),
          buildTestOperation(id: 'b-1', accountId: 'account-b'),
        ]);

        expect(await eligibleIds(accountId: 'account-a'), ['a-1']);
        expect(await eligibleIds(accountId: 'account-b'), ['b-1']);
        expect(await eligibleIds(accountId: 'account-c'), isEmpty);
      });

      test('respects the limit', () async {
        await storage.insertOperations([
          for (var i = 0; i < 5; i++)
            buildTestOperation(
              id: 'op-$i',
              createdAt: t0.add(Duration(seconds: i)),
            ),
        ]);

        expect(
          await eligibleIds(now: t0.add(const Duration(minutes: 1)), limit: 2),
          ['op-0', 'op-1'],
        );
      });
    });

    group('findLatestActiveOperation', () {
      Future<String?> latest({
        String accountId = 'account-a',
        String entityId = 'c-1',
      }) async =>
          (await storage.findLatestActiveOperation(
            accountId: accountId,
            entityName: 'customers',
            entityId: entityId,
          ))
              ?.id;

      test('returns the newest non-terminal operation of the entity', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'old', entityId: 'c-1', createdAt: t0),
          buildTestOperation(
            id: 'newer-same-time-b',
            entityId: 'c-1',
            status: SyncOperationStatus.rejected,
            createdAt: t0.add(const Duration(seconds: 1)),
          ),
          buildTestOperation(
            id: 'newer-same-time-a',
            entityId: 'c-1',
            status: SyncOperationStatus.retryScheduled,
            createdAt: t0.add(const Duration(seconds: 1)),
          ),
          buildTestOperation(
            id: 'acked',
            entityId: 'c-1',
            status: SyncOperationStatus.acknowledged,
            createdAt: t0.add(const Duration(seconds: 5)),
          ),
          buildTestOperation(
            id: 'cancelled',
            entityId: 'c-1',
            status: SyncOperationStatus.cancelled,
            createdAt: t0.add(const Duration(seconds: 6)),
          ),
          buildTestOperation(
            id: 'other-entity',
            entityId: 'c-2',
            createdAt: t0.add(const Duration(seconds: 9)),
          ),
          buildTestOperation(
            id: 'other-account',
            accountId: 'account-b',
            entityId: 'c-1',
            createdAt: t0.add(const Duration(seconds: 9)),
          ),
        ]);

        expect(await latest(), 'newer-same-time-a');
        expect(await latest(entityId: 'c-2'), 'other-entity');
        expect(await latest(accountId: 'account-b'), 'other-account');
        expect(await latest(entityId: 'c-3'), isNull);
      });

      test('ignores entities whose operations are all terminal', () async {
        await storage.insertOperations([
          buildTestOperation(
            id: 'acked',
            entityId: 'c-1',
            status: SyncOperationStatus.acknowledged,
          ),
        ]);
        expect(await latest(), isNull);
      });
    });

    group('leases', () {
      final expiry = t0.add(const Duration(minutes: 5));

      test('acquiring moves a pending operation to leased', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));

        final leased = await storage.acquireLease(
          operationId: 'op-1',
          workerId: 'worker-a',
          now: t0,
          expiresAt: expiry,
        );

        expect(leased, isNotNull);
        expect(leased!.status, SyncOperationStatus.leased);
        expect(leased.leaseOwner, 'worker-a');
        expect(leased.leaseExpiresAt, expiry);
        expect(leased.revision, 1);
        expect(leased.idempotencyKey, 'idem-op-1');
        expect((await storage.getOperation('op-1'))!.leaseOwner, 'worker-a');
      });

      test('only one worker can hold a lease', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));

        final results = await Future.wait([
          for (final worker in ['worker-a', 'worker-b', 'worker-c'])
            storage.acquireLease(
              operationId: 'op-1',
              workerId: worker,
              now: t0,
              expiresAt: expiry,
            ),
        ]);

        expect(results.whereType<SyncOperation>(), hasLength(1));
      });

      test('a due retry can be claimed; a future retry cannot', () async {
        await storage.insertOperations([
          buildTestOperation(
            id: 'due',
            status: SyncOperationStatus.retryScheduled,
            nextAttemptAt: t0,
          ),
          buildTestOperation(
            id: 'later',
            status: SyncOperationStatus.retryScheduled,
            nextAttemptAt: t0.add(const Duration(seconds: 1)),
          ),
        ]);

        Future<SyncOperation?> claim(String id) => storage.acquireLease(
              operationId: id,
              workerId: 'worker-a',
              now: t0,
              expiresAt: expiry,
            );

        expect(await claim('due'), isNotNull);
        expect(await claim('later'), isNull);
      });

      test('cannot claim unknown, terminal or blocked operations', () async {
        await storage.insertOperations([
          for (final status in [
            SyncOperationStatus.sending,
            SyncOperationStatus.conflict,
            SyncOperationStatus.rejected,
            SyncOperationStatus.acknowledged,
            SyncOperationStatus.cancelled,
          ])
            buildTestOperation(id: status.name, status: status),
        ]);

        for (final id in [
          'missing',
          'sending',
          'conflict',
          'rejected',
          'acknowledged',
          'cancelled',
        ]) {
          final result = await storage.acquireLease(
            operationId: id,
            workerId: 'worker-a',
            now: t0,
            expiresAt: expiry,
          );
          expect(result, isNull, reason: id);
        }
      });

      test('release by the owner returns the operation to pending', () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        await storage.acquireLease(
          operationId: 'op-1',
          workerId: 'worker-a',
          now: t0,
          expiresAt: expiry,
        );

        expect(
          await storage.releaseLease(
            operationId: 'op-1',
            workerId: 'worker-b',
            now: t0,
          ),
          isFalse,
        );
        expect(
          await storage.releaseLease(
            operationId: 'op-1',
            workerId: 'worker-a',
            now: t0,
          ),
          isTrue,
        );

        final released = (await storage.getOperation('op-1'))!;
        expect(released.status, SyncOperationStatus.pending);
        expect(released.leaseOwner, isNull);
        expect(released.leaseExpiresAt, isNull);
      });

      test('release does not apply once the operation is sending', () async {
        await storage.insertOperation(
          buildTestOperation(
            id: 'op-1',
            status: SyncOperationStatus.sending,
            leaseOwner: 'worker-a',
            leaseExpiresAt: expiry,
          ),
        );

        expect(
          await storage.releaseLease(
            operationId: 'op-1',
            workerId: 'worker-a',
            now: t0,
          ),
          isFalse,
        );
        expect(
          (await storage.getOperation('op-1'))!.status,
          SyncOperationStatus.sending,
        );
      });

      test('recovers expired leases and preserves identity', () async {
        await storage.insertOperations([
          buildTestOperation(
            id: 'leased-expired',
            status: SyncOperationStatus.leased,
            leaseExpiresAt: t0,
          ),
          buildTestOperation(
            id: 'sending-expired',
            status: SyncOperationStatus.sending,
            attempts: 1,
            leaseExpiresAt: t0.subtract(const Duration(seconds: 1)),
          ),
          buildTestOperation(
            id: 'leased-active',
            status: SyncOperationStatus.leased,
            leaseExpiresAt: t0.add(const Duration(seconds: 1)),
          ),
        ]);

        expect(await storage.recoverExpiredLeases(t0), 2);

        final leasedExpired = (await storage.getOperation('leased-expired'))!;
        final sendingExpired = (await storage.getOperation('sending-expired'))!;
        final active = (await storage.getOperation('leased-active'))!;

        expect(leasedExpired.status, SyncOperationStatus.pending);
        expect(leasedExpired.leaseOwner, isNull);
        expect(sendingExpired.status, SyncOperationStatus.pending);
        expect(sendingExpired.idempotencyKey, 'idem-sending-expired');
        expect(sendingExpired.attempts, 1);
        expect(active.status, SyncOperationStatus.leased);
        expect(await storage.recoverExpiredLeases(t0), 0);
      });

      test('a worker with an expired lease cannot overwrite recovered state',
          () async {
        await storage.insertOperation(buildTestOperation(id: 'op-1'));
        final leased = (await storage.acquireLease(
          operationId: 'op-1',
          workerId: 'worker-a',
          now: t0,
          expiresAt: expiry,
        ))!;
        await storage.recoverExpiredLeases(expiry);

        final stale = leased.transitionTo(SyncOperationStatus.sending, at: t0);
        await expectLater(
          storage.updateOperation(stale),
          throwsA(isA<StaleOperationException>()),
        );
        expect(
          (await storage.getOperation('op-1'))!.status,
          SyncOperationStatus.pending,
        );
      });
    });

    group('transactions', () {
      SyncCheckpoint cursorAt(String cursor) => SyncCheckpoint(
            accountId: 'account-a',
            entityName: 'customers',
            cursor: cursor,
            updatedAt: t0,
          );

      test('commits every write and returns the result', () async {
        final result = await storage.runInTransaction(() async {
          await storage.insertOperation(buildTestOperation(id: 'op-1'));
          await storage.insertOperation(buildTestOperation(id: 'op-2'));
          return 42;
        });

        expect(result, 42);
        expect(await storage.getOperation('op-1'), isNotNull);
        expect(await storage.getOperation('op-2'), isNotNull);
      });

      test('rolls back every write when the action throws', () async {
        await storage.insertOperation(buildTestOperation(id: 'existing'));
        await storage.saveCheckpoint(cursorAt('1'));
        final existing = (await storage.getOperation('existing'))!;

        await expectLater(
          storage.runInTransaction<void>(() async {
            await storage.insertOperation(buildTestOperation(id: 'op-1'));
            await storage.updateOperation(existing.copyWith(attempts: 9));
            await storage.saveCheckpoint(cursorAt('2'));
            throw StateError('abort');
          }),
          throwsStateError,
        );

        expect(await storage.getOperation('op-1'), isNull);
        expect((await storage.getOperation('existing'))!.attempts, 0);
        expect(
          (await storage.getCheckpoint(
            accountId: 'account-a',
            entityName: 'customers',
          ))!
              .cursor,
          '1',
        );
      });

      test('a failing nested transaction rolls back only itself', () async {
        await storage.runInTransaction(() async {
          await storage.insertOperation(buildTestOperation(id: 'outer'));
          try {
            await storage.runInTransaction<void>(() async {
              await storage.insertOperation(buildTestOperation(id: 'inner'));
              throw StateError('inner failed');
            });
          } on StateError {
            // Handled by the outer transaction.
          }
        });

        expect(await storage.getOperation('outer'), isNotNull);
        expect(await storage.getOperation('inner'), isNull);
      });

      test('outside readers never observe uncommitted writes', () async {
        final gate = Completer<void>();
        final transaction = storage.runInTransaction<void>(() async {
          await storage.insertOperation(buildTestOperation(id: 'op-1'));
          await gate.future;
          throw StateError('abort');
        });
        await pumpEventQueue();

        final outside = storage.getOperation('op-1');
        gate.complete();

        await expectLater(transaction, throwsStateError);
        expect(await outside, isNull);
      });
    });

    group('countOperations', () {
      test('counts per status, scoped by account', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'p1'),
          buildTestOperation(id: 'p2'),
          buildTestOperation(
            id: 'r1',
            status: SyncOperationStatus.rejected,
          ),
          buildTestOperation(
            id: 'other',
            accountId: 'account-b',
          ),
        ]);

        expect(await storage.countOperations(accountId: 'account-a'), {
          SyncOperationStatus.pending: 2,
          SyncOperationStatus.rejected: 1,
        });
        expect(
          await storage.countOperations(accountId: 'account-c'),
          isEmpty,
        );
      });
    });

    group('listOperations', () {
      Future<void> insertMixed() => storage.insertOperations([
            buildTestOperation(
              id: 'late',
              createdAt: t0.add(const Duration(seconds: 2)),
            ),
            buildTestOperation(id: 'tie-first'),
            buildTestOperation(
              id: 'rejected',
              status: SyncOperationStatus.rejected,
              createdAt: t0.add(const Duration(seconds: 1)),
            ),
            buildTestOperation(id: 'tie-second'),
            buildTestOperation(id: 'other-account', accountId: 'account-b'),
          ]);

      List<String> ids(List<SyncOperation> operations) =>
          [for (final operation in operations) operation.id];

      test('returns newest first, ties in reverse insertion order', () async {
        await insertMixed();

        expect(
          ids(await storage.listOperations(accountId: 'account-a', limit: 10)),
          ['late', 'rejected', 'tie-second', 'tie-first'],
        );
      });

      test('filters by status', () async {
        await insertMixed();

        expect(
          ids(await storage.listOperations(
            accountId: 'account-a',
            limit: 10,
            statuses: {SyncOperationStatus.rejected},
          )),
          ['rejected'],
        );
        expect(
          await storage.listOperations(
            accountId: 'account-a',
            limit: 10,
            statuses: const {},
          ),
          isEmpty,
        );
      });

      test('pages with limit and offset', () async {
        await insertMixed();

        expect(
          ids(await storage.listOperations(
            accountId: 'account-a',
            limit: 2,
            offset: 1,
          )),
          ['rejected', 'tie-second'],
        );
        expect(
          await storage.listOperations(
            accountId: 'account-a',
            limit: 2,
            offset: 4,
          ),
          isEmpty,
        );
      });

      test('rejects invalid paging arguments', () async {
        await expectLater(
          storage.listOperations(accountId: 'account-a', limit: 0),
          throwsArgumentError,
        );
        await expectLater(
          storage.listOperations(accountId: 'account-a', limit: 1, offset: -1),
          throwsArgumentError,
        );
      });
    });

    group('findDependentOperations', () {
      test('returns operations listing the id, in queue order', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'parent'),
          buildTestOperation(id: 'other'),
          buildTestOperation(
            id: 'child-late',
            dependencies: ['parent'],
            createdAt: t0.add(const Duration(seconds: 2)),
          ),
          buildTestOperation(
            id: 'child-early',
            dependencies: ['other', 'parent'],
            createdAt: t0.add(const Duration(seconds: 1)),
          ),
          buildTestOperation(id: 'unrelated', dependencies: ['other']),
        ]);

        final dependents = await storage.findDependentOperations('parent');

        expect([for (final op in dependents) op.id],
            ['child-early', 'child-late']);
        expect(await storage.findDependentOperations('missing'), isEmpty);
      });

      test('does not match ids that merely contain the id', () async {
        await storage.insertOperations([
          buildTestOperation(id: 'op-1'),
          buildTestOperation(id: 'op-10'),
          buildTestOperation(id: 'child', dependencies: ['op-10']),
        ]);

        expect(await storage.findDependentOperations('op-1'), isEmpty);
      });
    });

    group('finished operation compaction', () {
      // Only for storages implementing the optional capability.
      SyncStorageCompaction compaction() => storage as SyncStorageCompaction;

      Future<void> insert(
        String id,
        SyncOperationStatus status,
        Duration age, {
        String accountId = 'account-a',
      }) =>
          storage.insertOperation(
            buildTestOperation(
              id: id,
              status: status,
              accountId: accountId,
              createdAt: t0.subtract(age),
            ),
          );

      test('deletes only old acknowledged and cancelled operations', () async {
        if (storage is! SyncStorageCompaction) return;
        const old = Duration(days: 10);
        const recent = Duration(hours: 1);
        await insert('ack-old', SyncOperationStatus.acknowledged, old);
        await insert('cancel-old', SyncOperationStatus.cancelled, old);
        await insert('ack-recent', SyncOperationStatus.acknowledged, recent);
        await insert('rejected-old', SyncOperationStatus.rejected, old);
        await insert('conflict-old', SyncOperationStatus.conflict, old);
        await insert('pending-old', SyncOperationStatus.pending, old);
        await insert(
          'ack-old-b',
          SyncOperationStatus.acknowledged,
          old,
          accountId: 'account-b',
        );

        final deleted = await compaction().deleteFinishedOperations(
          finishedBefore: t0.subtract(const Duration(days: 7)),
          limit: 100,
        );

        expect(deleted, 3);
        for (final id in ['ack-old', 'cancel-old', 'ack-old-b']) {
          expect(await storage.getOperation(id), isNull, reason: id);
        }
        for (final id in [
          'ack-recent',
          'rejected-old',
          'conflict-old',
          'pending-old',
        ]) {
          expect(await storage.getOperation(id), isNotNull, reason: id);
        }
      });

      test('deletes the oldest first, up to the limit', () async {
        if (storage is! SyncStorageCompaction) return;
        for (var days = 10; days <= 14; days++) {
          await insert(
            'ack-$days',
            SyncOperationStatus.acknowledged,
            Duration(days: days),
          );
        }
        final cutoff = t0.subtract(const Duration(days: 7));

        expect(
          await compaction()
              .deleteFinishedOperations(finishedBefore: cutoff, limit: 2),
          2,
        );
        expect(await storage.getOperation('ack-14'), isNull);
        expect(await storage.getOperation('ack-13'), isNull);
        expect(await storage.getOperation('ack-12'), isNotNull);

        expect(
          await compaction()
              .deleteFinishedOperations(finishedBefore: cutoff, limit: 10),
          3,
        );
        expect(
          await compaction()
              .deleteFinishedOperations(finishedBefore: cutoff, limit: 10),
          0,
        );
        expect(
          () => compaction()
              .deleteFinishedOperations(finishedBefore: cutoff, limit: 0),
          throwsArgumentError,
        );
      });
    });

    group('account purge', () {
      // Only for storages implementing the optional capability.
      SyncStorageAccountPurge purge() => storage as SyncStorageAccountPurge;

      // One operation per status, a conflict, an ID mapping and a checkpoint
      // for [accountId].
      Future<void> seedAccount(String accountId) async {
        for (final status in SyncOperationStatus.values) {
          await storage.insertOperation(
            buildTestOperation(
              id: '$accountId-${status.name}',
              accountId: accountId,
              status: status,
              createdAt: t0,
            ),
          );
        }
        await storage.saveConflict(
          SyncConflict(
            operationId: '$accountId-conflict',
            accountId: accountId,
            entityName: 'customers',
            entityId: 'c-1',
            detectedAt: t0,
          ),
        );
        await storage.saveIdMapping(
          SyncIdMapping(
            accountId: accountId,
            entityName: 'customers',
            localId: 'tmp-1',
            serverId: 'srv-1',
            createdAt: t0,
          ),
        );
        await storage.saveCheckpoint(
          SyncCheckpoint(
            accountId: accountId,
            entityName: 'customers',
            cursor: 'cursor-1',
            updatedAt: t0,
          ),
        );
      }

      Future<bool> hasState(String accountId) async {
        final counts = await storage.countOperations(accountId: accountId);
        final conflicts = await storage.listConflicts(accountId: accountId);
        final serverId = await storage.resolveServerId(
          accountId: accountId,
          entityName: 'customers',
          localId: 'tmp-1',
        );
        final localId = await storage.resolveLocalId(
          accountId: accountId,
          entityName: 'customers',
          serverId: 'srv-1',
        );
        final checkpoint = await storage.getCheckpoint(
          accountId: accountId,
          entityName: 'customers',
        );
        final parts = [
          counts.isNotEmpty,
          conflicts.isNotEmpty,
          serverId != null,
          localId != null,
          checkpoint != null,
        ];
        if (parts.every((part) => part)) return true;
        if (parts.every((part) => !part)) return false;
        fail('Partially purged $accountId: $parts');
      }

      test('deletes everything of one account and nothing else', () async {
        if (storage is! SyncStorageAccountPurge) return;
        await seedAccount('account-a');
        await seedAccount('account-b');

        expect(
          await purge().purgeAccount('account-a'),
          SyncOperationStatus.values.length,
        );

        expect(await hasState('account-a'), isFalse);
        for (final status in SyncOperationStatus.values) {
          expect(
            await storage.getOperation('account-a-${status.name}'),
            isNull,
            reason: status.name,
          );
        }
        expect(
          await storage.getEligibleOperations(
            accountId: 'account-a',
            now: t0.add(const Duration(days: 1)),
            limit: 10,
          ),
          isEmpty,
        );
        expect(await hasState('account-b'), isTrue);
        expect(
          await storage.countOperations(accountId: 'account-b'),
          {for (final status in SyncOperationStatus.values) status: 1},
        );
        expect(await purge().purgeAccount('account-a'), 0);
      });

      test('a purged in-flight operation cannot be written back', () async {
        if (storage is! SyncStorageAccountPurge) return;
        await storage.insertOperation(
          buildTestOperation(id: 'op-1', createdAt: t0),
        );
        final leased = (await storage.acquireLease(
          operationId: 'op-1',
          workerId: 'worker-1',
          now: t0,
          expiresAt: t0.add(const Duration(minutes: 1)),
        ))!;

        await purge().purgeAccount('account-a');

        await expectLater(
          storage.updateOperation(
            leased.transitionTo(SyncOperationStatus.sending, at: t0),
          ),
          throwsA(isA<OperationNotFoundException>()),
        );
        expect(await storage.getOperation('op-1'), isNull);
        expect(
            await storage.recoverExpiredLeases(t0.add(const Duration(days: 1))),
            0);
      });

      test('joins an enclosing transaction and rolls back with it', () async {
        if (storage is! SyncStorageAccountPurge) return;
        await seedAccount('account-a');

        await expectLater(
          storage.runInTransaction<void>(() async {
            expect(await purge().purgeAccount('account-a'), isPositive);
            expect(await hasState('account-a'), isFalse);
            throw StateError('abort');
          }),
          throwsStateError,
        );
        expect(await hasState('account-a'), isTrue);

        await storage.runInTransaction(
          () => purge().purgeAccount('account-a'),
        );
        expect(await hasState('account-a'), isFalse);
      });

      test('rejects an empty account', () async {
        if (storage is! SyncStorageAccountPurge) return;
        expect(() => purge().purgeAccount(''), throwsArgumentError);
      });
    });

    group('id mappings', () {
      SyncIdMapping mapping(
        String localId,
        String serverId, {
        String accountId = 'account-a',
        String entityName = 'customers',
      }) =>
          SyncIdMapping(
            accountId: accountId,
            entityName: entityName,
            localId: localId,
            serverId: serverId,
            createdAt: t0,
          );

      Future<String?> resolve(
        String localId, {
        String accountId = 'account-a',
        String entityName = 'customers',
      }) =>
          storage.resolveServerId(
            accountId: accountId,
            entityName: entityName,
            localId: localId,
          );

      test('saves, replaces and scopes by account and entity', () async {
        expect(await resolve('tmp-1'), isNull);

        await storage.saveIdMapping(mapping('tmp-1', 'srv-1'));
        await storage.saveIdMapping(mapping('tmp-1', 'srv-2'));
        await storage.saveIdMapping(
          mapping('tmp-1', 'srv-b', accountId: 'account-b'),
        );
        await storage.saveIdMapping(
          mapping('tmp-1', 'srv-o', entityName: 'orders'),
        );

        expect(await resolve('tmp-1'), 'srv-2');
        expect(await resolve('tmp-1', accountId: 'account-b'), 'srv-b');
        expect(await resolve('tmp-1', entityName: 'orders'), 'srv-o');
        expect(await resolve('tmp-2'), isNull);
      });

      test('resolve a server ID back to its local ID', () async {
        Future<String?> local(
          String serverId, {
          String accountId = 'account-a',
          String entityName = 'customers',
        }) =>
            storage.resolveLocalId(
              accountId: accountId,
              entityName: entityName,
              serverId: serverId,
            );

        expect(await local('srv-1'), isNull);
        await storage.saveIdMapping(mapping('tmp-1', 'srv-1'));
        await storage.saveIdMapping(
          mapping('tmp-b', 'srv-1', accountId: 'account-b'),
        );
        await storage.saveIdMapping(
          mapping('tmp-o', 'srv-1', entityName: 'orders'),
        );

        expect(await local('srv-1'), 'tmp-1');
        expect(await local('srv-1', accountId: 'account-b'), 'tmp-b');
        expect(await local('srv-1', entityName: 'orders'), 'tmp-o');
        expect(await local('srv-2'), isNull);
      });

      test('are rolled back with a failed transaction', () async {
        await expectLater(
          storage.runInTransaction<void>(() async {
            await storage.saveIdMapping(mapping('tmp-1', 'srv-1'));
            throw StateError('abort');
          }),
          throwsStateError,
        );

        expect(await resolve('tmp-1'), isNull);
      });
    });

    group('conflicts', () {
      SyncConflict conflict(
        String operationId, {
        String accountId = 'account-a',
        Map<String, Object?>? remoteData = const {'name': 'Remote'},
        String? remoteVersion = '"v9"',
        Duration offset = Duration.zero,
      }) =>
          SyncConflict(
            operationId: operationId,
            accountId: accountId,
            entityName: 'customers',
            entityId: 'c-$operationId',
            remoteData: remoteData,
            remoteVersion: remoteVersion,
            detectedAt: t0.add(offset),
          );

      test('round-trips every field and replaces by operation', () async {
        await storage.saveConflict(
          conflict(
            'op-1',
            remoteData: {
              'name': 'Remote',
              'tags': ['a'],
              'nested': {'n': 1},
            },
          ),
        );

        final read = (await storage.getConflict('op-1'))!;
        expect(read.accountId, 'account-a');
        expect(read.entityName, 'customers');
        expect(read.entityId, 'c-op-1');
        expect(read.remoteData, {
          'name': 'Remote',
          'tags': ['a'],
          'nested': {'n': 1},
        });
        expect(read.remoteVersion, '"v9"');
        expect(read.detectedAt, t0);

        await storage.saveConflict(
          conflict('op-1', remoteData: null, remoteVersion: null),
        );
        final replaced = (await storage.getConflict('op-1'))!;
        expect(replaced.remoteData, isNull);
        expect(replaced.remoteVersion, isNull);
      });

      test('lists by account, oldest first, and deletes', () async {
        await storage.saveConflict(
          conflict('late', offset: const Duration(minutes: 2)),
        );
        await storage.saveConflict(conflict('early'));
        await storage.saveConflict(conflict('other', accountId: 'account-b'));

        expect(
          [
            for (final c in await storage.listConflicts(accountId: 'account-a'))
              c.operationId,
          ],
          ['early', 'late'],
        );

        await storage.deleteConflict('early');
        await storage.deleteConflict('missing');
        expect(await storage.getConflict('early'), isNull);
        expect(
            await storage.listConflicts(accountId: 'account-a'), hasLength(1));
      });

      test('are rolled back with a failed transaction', () async {
        await expectLater(
          storage.runInTransaction<void>(() async {
            await storage.saveConflict(conflict('op-1'));
            throw StateError('abort');
          }),
          throwsStateError,
        );
        expect(await storage.getConflict('op-1'), isNull);
      });
    });

    group('checkpoints', () {
      SyncCheckpoint checkpoint(String account, String entity, String cursor) =>
          SyncCheckpoint(
            accountId: account,
            entityName: entity,
            cursor: cursor,
            updatedAt: t0,
          );

      test('saves, replaces and scopes by account and entity', () async {
        expect(
          await storage.getCheckpoint(
            accountId: 'account-a',
            entityName: 'customers',
          ),
          isNull,
        );

        await storage.saveCheckpoint(checkpoint('account-a', 'customers', '1'));
        await storage.saveCheckpoint(checkpoint('account-a', 'customers', '2'));
        await storage.saveCheckpoint(checkpoint('account-b', 'customers', '9'));
        await storage.saveCheckpoint(checkpoint('account-a', 'orders', '5'));

        Future<String?> cursor(String account, String entity) async =>
            (await storage.getCheckpoint(
              accountId: account,
              entityName: entity,
            ))
                ?.cursor;

        expect(await cursor('account-a', 'customers'), '2');
        expect(await cursor('account-b', 'customers'), '9');
        expect(await cursor('account-a', 'orders'), '5');
      });
    });
  });
}
