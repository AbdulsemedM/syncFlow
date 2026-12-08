// Run with: dart test example/synclane_test_example.dart
import 'package:synclane/synclane.dart';
import 'package:synclane_test/synclane_test.dart';
import 'package:test/test.dart';

void main() {
  // Every SyncStorage adapter should pass the shared contract suite. The
  // factory must return a fresh, empty, uninitialized storage.
  runSyncStorageContractTests(InMemorySyncStorage.new);

  test('a retried delivery reaches the server exactly once', () async {
    final clock = FakeClock();
    final storage = InMemorySyncStorage();
    await storage.initialize();

    // The server deduplicates by idempotency key. The first attempt gets a
    // 503, so the engine retries the same operation later.
    final server =
        FakeIdempotentServer(respond: (_) => SyncResponse(statusCode: 201));
    final transport = FakeSyncTransport(handler: server.handle)
      ..enqueueStatus(503);

    final queue = OperationQueue(
      storage: storage,
      clock: clock,
      idGenerator: SequentialIdGenerator(),
    );
    final engine = SyncEngine(
      storage: storage,
      transport: transport,
      clock: clock,
      activeAccount: () => 'account-a',
      requestBuilder: (operation) => SyncRequest(
        method: SyncHttpMethod.post,
        path: '/${operation.entityName}',
        accountId: operation.accountId,
        body: operation.payload,
      ),
    );
    await engine.initialize();

    await queue.enqueue(
      SyncMutation.create(
        entity: 'customers',
        id: 'customer-1',
        data: {'name': 'Example Customer'},
      ),
      accountId: 'account-a',
    );

    await engine.syncNow(); // 503: a retry is scheduled
    expect(server.effects, isEmpty);

    clock.advance(const Duration(minutes: 5)); // the retry is now due
    await engine.syncNow();

    expect(transport.requests, hasLength(2));
    expect(server.effects, hasLength(1));
    expect(
      transport.requests.map((request) => request.idempotencyKey).toSet(),
      hasLength(1),
      reason: 'both attempts carry the same idempotency key',
    );

    await engine.close();
    await transport.close();
    await storage.close();
  });
}
