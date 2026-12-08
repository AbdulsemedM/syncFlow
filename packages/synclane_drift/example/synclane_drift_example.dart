// ignore_for_file: avoid_print

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:synclane/synclane.dart';
import 'package:synclane_drift/synclane_drift.dart';

/// Shows the transactional outbox: an application write and its queued sync
/// operation commit together or not at all.
///
/// In an app, pass your own Drift database to `DriftSyncStorage`. This
/// example uses `SyncLaneDatabase` as the application database so that it
/// runs without code generation; your tables are untouched either way.
Future<void> main() async {
  final database = SyncLaneDatabase(NativeDatabase.memory());
  final storage = DriftSyncStorage(database, closeDatabase: true);
  await storage.initialize();
  final queue = OperationQueue(storage: storage);

  await database.customStatement(
    'CREATE TABLE customers (id TEXT PRIMARY KEY, name TEXT NOT NULL)',
  );

  Future<void> saveCustomer(String id, String name, {bool fail = false}) =>
      database.transaction(() async {
        await database.customInsert(
          'INSERT INTO customers (id, name) VALUES (?, ?)',
          variables: [Variable.withString(id), Variable.withString(name)],
        );
        await queue.enqueue(
          SyncMutation.create(
            entity: 'customers',
            id: id,
            data: {'name': name},
          ),
          accountId: 'account-a',
        );
        if (fail) throw StateError('Simulated crash before commit');
      });

  await saveCustomer('customer-1', 'Committed Customer');
  try {
    await saveCustomer('customer-2', 'Rolled Back Customer', fail: true);
  } on StateError catch (error) {
    print('Second save failed: ${error.message}');
  }

  final customers = await database
      .customSelect('SELECT id FROM customers ORDER BY id')
      .map((row) => row.read<String>('id'))
      .get();
  print('Customers in the database: $customers');

  for (final id in ['customer-1', 'customer-2']) {
    final operation = await storage.findLatestActiveOperation(
      accountId: 'account-a',
      entityName: 'customers',
      entityId: id,
    );
    print('Queued operation for $id: ${operation?.status.name ?? 'none'}');
  }

  await storage.close();
}
