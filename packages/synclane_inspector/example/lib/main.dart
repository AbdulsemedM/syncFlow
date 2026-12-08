// Deprecated in Flutter 3.47 for package:material_ui, which Flutter 3.27 lacks.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:synclane/synclane.dart';
import 'package:synclane_inspector/synclane_inspector.dart';
import 'package:synclane_test/synclane_test.dart';

/// Seeds a queue with a delivered, a rejected and a pending operation, then
/// opens the inspector from a debug button.
///
/// The in-memory storage and fake transport keep it self-contained. In an
/// app, use synclane_drift and synclane_dio.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storage = InMemorySyncStorage();
  await storage.initialize();
  // The first delivery succeeds; the second is rejected as invalid.
  final transport = FakeSyncTransport()
    ..enqueueStatus(201)
    ..enqueueStatus(422);
  final engine = SyncEngine(
    storage: storage,
    transport: transport,
    activeAccount: () => 'account-a',
    requestBuilder: (operation) => SyncRequest(
      method: SyncHttpMethod.post,
      path: '/${operation.entityName}',
      accountId: operation.accountId,
      body: operation.payload,
    ),
  );

  // Start the inspector right after creating the engine to capture every event.
  final inspector = SyncInspector(
    engine: engine,
    storage: storage,
    // Payload values under these keys are masked in the UI and in exports.
    redactor: const SyncRedactor().withKeys(['email', 'phone']),
  )..start();
  await engine.initialize();

  final queue = OperationQueue(storage: storage);
  Future<void> addCustomer(String id, String name) => queue.enqueue(
        SyncMutation.create(
          entity: 'customers',
          id: id,
          data: {'name': name, 'email': '$id@example.com'},
        ),
        accountId: 'account-a',
      );

  await addCustomer('customer-1', 'Delivered Customer');
  await addCustomer('customer-2', 'Rejected Customer');
  await engine.syncNow();
  await addCustomer('customer-3', 'Pending Customer');

  runApp(InspectorExampleApp(inspector: inspector));
}

class InspectorExampleApp extends StatelessWidget {
  const InspectorExampleApp({super.key, required this.inspector});

  final SyncInspector inspector;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SyncLane inspector example',
      home: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(
            title: const Text('My app'),
            actions: [
              // Safe to leave in place: the inspector is disabled in release
              // builds, so this button does nothing there.
              IconButton(
                icon: const Icon(Icons.bug_report),
                tooltip: 'Sync inspector',
                onPressed: () => showSyncInspector(context, inspector),
              ),
            ],
          ),
          body: const Center(
            child: Text('Tap the bug icon to open the sync inspector.'),
          ),
        ),
      ),
    );
  }
}
