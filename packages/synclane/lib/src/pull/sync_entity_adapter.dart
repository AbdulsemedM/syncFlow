import '../models/sync_response.dart';
import '../queue/operation.dart';
import 'remote_change.dart';

/// Connects an entity to the application's local database. The application
/// owns the mapping and the business rules.
///
/// Every method runs inside a storage transaction. With a storage that shares
/// the application's database (such as Drift in shared mode), the local writes
/// commit together with SyncLane's own state: a crash can never skip or
/// re-skip a page, or acknowledge an operation without your row reflecting it.
///
/// Extend this class and override what you need; only [applyRemoteChanges]
/// is required.
///
/// ## Several accounts
///
/// When one device holds several accounts, every call says which one it is
/// for: [RemoteChange.accountId] on each change,
/// [SyncAcknowledgement.accountId], and the account passed to
/// [prepareFullResyncFor] and [completeFullResyncFor]. Use those rather than
/// the currently active account, which can change while a run is in progress.
abstract class SyncEntityAdapter {
  /// Constant constructor for subclasses.
  const SyncEntityAdapter();

  /// Applies one page of remote [changes] in order. Every change of a page
  /// belongs to the same account, its [RemoteChange.accountId].
  ///
  /// For a change with `hasPendingLocalChanges`, decide explicitly whether to
  /// overwrite, merge or skip: the local edit has not reached the server yet.
  /// Throwing aborts the page; it is retried on the next pull.
  Future<void> applyRemoteChanges(List<RemoteChange> changes);

  /// Records that the server accepted a local operation.
  ///
  /// Runs in the same transaction that marks the operation acknowledged. Use
  /// it to store the server's version of the row, so the next mutation can
  /// send it as `baseVersion`, and, for a create, to re-key the row from its
  /// local ID to [SyncAcknowledgement.serverId]. Later mutations may use
  /// either ID: SyncLane treats both as the same entity.
  ///
  /// When re-keying, replace any row already stored under the server ID. If
  /// the create's response was lost, a pull can deliver the server's copy of
  /// the entity before this acknowledgement arrives.
  ///
  /// Throwing rolls the acknowledgement back. The operation is delivered
  /// again later with the same idempotency key, and this method runs again.
  Future<void> applyAcknowledgement(
      SyncAcknowledgement acknowledgement) async {}

  /// Called when the server reports that the pull cursor of [accountId]
  /// expired, before the entity is pulled again from the beginning. For
  /// example, mark that account's local rows as stale; rows present in the
  /// full download clear the mark.
  ///
  /// The engine calls this method. By default it calls [prepareFullResync],
  /// so adapters written before accounts were passed keep working; override
  /// this one instead when rows are kept per account.
  Future<void> prepareFullResyncFor(String accountId) => prepareFullResync();

  /// Called once a full resync of [accountId] has downloaded every page, in
  /// the transaction of the last page. For example, delete that account's
  /// rows still marked stale: the server no longer has them.
  ///
  /// Not called if the resync stops early (a failure, or the page limit of
  /// one run). Stale rows are then kept, never deleted by mistake, and the
  /// next pull continues from the saved cursor.
  ///
  /// The engine calls this method. By default it calls [completeFullResync];
  /// override this one instead when rows are kept per account.
  Future<void> completeFullResyncFor(String accountId) => completeFullResync();

  /// [prepareFullResyncFor] without the account, for adapters of a single
  /// account. Only called through the default [prepareFullResyncFor].
  Future<void> prepareFullResync() async {}

  /// [completeFullResyncFor] without the account, for adapters of a single
  /// account. Only called through the default [completeFullResyncFor].
  Future<void> completeFullResync() async {}
}

/// The server's acceptance of a local operation, passed to
/// [SyncEntityAdapter.applyAcknowledgement].
final class SyncAcknowledgement {
  /// Creates an acknowledgement.
  const SyncAcknowledgement({
    required this.operation,
    required this.response,
    this.serverId,
    this.serverVersion,
    this.data,
  });

  /// The acknowledged operation. Its `accountId` (also [accountId]) says
  /// which account the row belongs to.
  final SyncOperation operation;

  /// The account of the acknowledged operation.
  String get accountId => operation.accountId;

  /// The server's response.
  final SyncResponse response;

  /// The server-assigned ID, when the operation was queued under a local ID
  /// that the server replaced: for the create itself, and for any later
  /// operation queued under the same local ID.
  final String? serverId;

  /// The entity's version after this operation, from the response (`ETag`,
  /// or `version` in the body), if the server sent one.
  final String? serverVersion;

  /// The entity's state in the response body, if it is a JSON object.
  final Map<String, Object?>? data;

  /// The ID the operation was queued under.
  String get localId => operation.entityId;

  /// The ID the server knows the entity by.
  String get entityId => serverId ?? operation.entityId;
}
