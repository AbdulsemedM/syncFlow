// ignore_for_file: avoid_print

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:synclane/synclane.dart';
import 'package:synclane_dio/synclane_dio.dart';
import 'package:synclane_test/synclane_test.dart';

/// Delivers a queued operation to a local HTTP server through Dio.
///
/// The server rejects the first, stale access token with a 401. The transport
/// refreshes the token and retries with the same idempotency key.
Future<void> main() async {
  final server = await _startServer();
  final baseUrl = 'http://${server.address.host}:${server.port}';

  var token = 'expired-token';
  final transport = DioSyncTransport(
    dio: Dio(BaseOptions(baseUrl: baseUrl)),
    authentication: SyncAuthentication(
      accessToken: (accountId) => token,
      refresh: (accountId) {
        token = 'fresh-token';
        return true;
      },
    ),
    defaultTimeout: const Duration(seconds: 10),
    closeDio: true,
  );

  // Use synclane_drift (or your own adapter) in an app.
  final storage = InMemorySyncStorage();
  await storage.initialize();
  final queue = OperationQueue(storage: storage);
  final engine = SyncEngine(
    storage: storage,
    transport: transport,
    activeAccount: () => 'account-a',
    requestBuilder: (operation) => SyncRequest(
      method: switch (operation.operationType) {
        SyncOperationType.create => SyncHttpMethod.post,
        SyncOperationType.update => SyncHttpMethod.patch,
        SyncOperationType.delete => SyncHttpMethod.delete,
      },
      path: operation.operationType == SyncOperationType.create
          ? '/${operation.entityName}'
          : '/${operation.entityName}/${operation.entityId}',
      accountId: operation.accountId,
      body: operation.operationType == SyncOperationType.delete
          ? null
          : operation.payload,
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
  print(await engine.syncNow());

  await engine.close();
  await transport.close();
  await storage.close();
  await server.close();
}

/// A minimal backend that accepts only `fresh-token`.
Future<HttpServer> _startServer() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final authorization = request.headers.value('authorization');
    final key = request.headers.value('idempotency-key');
    final accepted = authorization == 'Bearer fresh-token';
    print('server: ${request.method} ${request.uri} with '
        '${accepted ? 'a fresh' : 'a stale'} token, idempotency key $key '
        '-> ${accepted ? 201 : 401}');
    await request.drain<void>();
    request.response.statusCode =
        accepted ? HttpStatus.created : HttpStatus.unauthorized;
    await request.response.close();
  });
  return server;
}
