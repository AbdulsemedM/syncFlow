import 'dart:async';

// Deprecated in Flutter 3.47 for package:material_ui, which Flutter 3.27 lacks.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:synclane/synclane.dart';
import 'package:synclane_flutter/synclane_flutter.dart';
import 'package:synclane_test/synclane_test.dart';

/// A small app that queues notes and syncs them on startup, on resume, when
/// connectivity returns and on demand.
///
/// The in-memory storage and fake transport keep it self-contained. In an
/// app, use synclane_drift and synclane_dio, and feed connectivity from a
/// plugin such as connectivity_plus.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final storage = InMemorySyncStorage();
  await storage.initialize();
  final engine = SyncEngine(
    storage: storage,
    transport: FakeSyncTransport(
      handler: (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return SyncResponse(statusCode: 201);
      },
    ),
    activeAccount: () => 'account-a',
    requestBuilder: (operation) => SyncRequest(
      method: SyncHttpMethod.post,
      path: '/${operation.entityName}',
      accountId: operation.accountId,
      body: operation.payload,
    ),
  );
  await engine.initialize();

  // Lives as long as the app, so it is never closed.
  // ignore: close_sinks
  final online = StreamController<bool>.broadcast();
  final queue = OperationQueue(storage: storage);
  final sync = SyncLaneFlutter(
    engine: engine,
    queue: queue, // keeps the pending count live
    connectivity: StreamConnectivitySource(online.stream),
  )..start();

  runApp(
    NotesApp(
      queue: queue,
      sync: sync,
      setOnline: online.add,
    ),
  );
}

class NotesApp extends StatefulWidget {
  const NotesApp({
    super.key,
    required this.queue,
    required this.sync,
    required this.setOnline,
  });

  final OperationQueue queue;
  final SyncLaneFlutter sync;
  final void Function(bool online) setOnline;

  @override
  State<NotesApp> createState() => _NotesAppState();
}

class _NotesAppState extends State<NotesApp> {
  var _online = true;
  var _count = 0;

  Future<void> _addNote() async {
    _count++;
    await widget.queue.enqueue(
      SyncMutation.create(
        entity: 'notes',
        id: 'note-$_count',
        data: {'text': 'Note $_count'},
      ),
      accountId: 'account-a',
    );
    // Writes don't trigger a sync on their own; sync now if online.
    if (_online) await widget.sync.syncNow();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SyncLane Flutter example',
      home: Scaffold(
        appBar: AppBar(title: const Text('SyncLane notes')),
        body: ValueListenableBuilder<SyncStatus>(
          valueListenable: widget.sync.status,
          builder: (context, status, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (status.isSyncing) const LinearProgressIndicator(),
              SwitchListTile(
                title: const Text('Online'),
                value: _online,
                onChanged: (value) {
                  setState(() => _online = value);
                  widget.setOnline(value);
                },
              ),
              ListTile(
                title: Text('${status.pendingOperations} changes waiting'),
                subtitle: Text(
                  status.lastCompletedAt == null
                      ? 'Not synced yet'
                      : 'Last sync: ${status.lastCompletedAt!.toLocal()} '
                          '(${status.lastTrigger?.name})',
                ),
              ),
              FilledButton(
                onPressed: widget.sync.syncNow,
                child: const Text('Sync now'),
              ),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: _addNote,
          tooltip: 'Add note',
          child: const Icon(Icons.add),
        ),
      ),
    );
  }
}
