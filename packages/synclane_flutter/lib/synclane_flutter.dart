/// Flutter integration for SyncLane.
///
/// ```dart
/// final sync = SyncLaneFlutter(engine: engine, connectivity: connectivity)
///   ..start();
///
/// ValueListenableBuilder<SyncStatus>(
///   valueListenable: sync.status,
///   builder: (context, status, _) =>
///       Text('${status.pendingOperations} changes waiting to sync'),
/// );
/// ```
library;

export 'src/connectivity_source.dart';
export 'src/sync_lane_flutter.dart';
export 'src/sync_status.dart';
