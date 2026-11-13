import 'package:drift/native.dart';
import 'package:synclane_drift/synclane_drift.dart';
import 'package:synclane_test/synclane_test.dart';
import 'package:test/test.dart';

void main() {
  group('separate in-memory database', () {
    runSyncStorageContractTests(
      () => DriftSyncStorage.separate(NativeDatabase.memory()),
    );
  });

  group('shared application database', () {
    runSyncStorageContractTests(
      () => DriftSyncStorage(
        SyncLaneDatabase(NativeDatabase.memory()),
        closeDatabase: true,
      ),
    );
  });
}
