import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A small REST backend that behaves like a SyncLane-compatible server:
/// idempotency-key deduplication, If-Match version checks, server IDs and a
/// cursor-based changes feed. Failure modes can be switched on per test.
class Backend {
  late HttpServer _server;
  String get url => 'http://127.0.0.1:${_server.port}';

  final customers = <String, Map<String, Object?>>{};
  final orders = <String, Map<String, Object?>>{};
  final changes = <Map<String, Object?>>[];
  final _idempotent = <String, (int, Object?, String?)>{};

  /// Business effects (writes that changed state), in order.
  final effects = <String>[];

  /// Every request: method, path, idempotency key, If-Match, Authorization.
  final log = <String>[];

  bool down = false;
  bool failNextPatch = false;
  int dropResponses = 0;
  Completer<void>? hangNextWrite;
  String validToken = 'valid';
  int expiredBelow = 0;
  int _nextId = 1;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close(force: true);

  void serverEdit(String id, String name) {
    final c = customers[id]!;
    c['name'] = name;
    c['version'] = (c['version'] as int) + 1;
    _change(id, 'update', c);
  }

  String serverCreate(String name) {
    final id = 'srv-${_nextId++}';
    customers[id] = {'id': id, 'name': name, 'version': 1};
    _change(id, 'create', customers[id]!);
    return id;
  }

  void _change(String id, String type, Map<String, Object?>? c) => changes.add({
        'entityId': id,
        'type': type,
        if (c != null) 'version': '${c['version']}',
        if (c != null) 'data': {'name': c['name']},
      });

  Future<void> _handle(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    final body = raw.isEmpty ? null : jsonDecode(raw) as Map<String, Object?>;
    final key = request.headers.value('idempotency-key');
    final ifMatch = request.headers.value('if-match');
    final auth = request.headers.value('authorization');
    log.add(
        '${request.method} ${request.uri} key=${key == null ? '-' : key.substring(0, 8)} '
        'if-match=${ifMatch ?? '-'} auth=${auth ?? '-'} body=${raw.isEmpty ? '-' : raw}');

    if (down) return _send(request, 503, {'error': 'down'});
    if (auth != 'Bearer $validToken') {
      return _send(request, 401, {'error': 'unauthorized'});
    }
    if (request.method == 'PATCH' && failNextPatch) {
      failNextPatch = false;
      return _send(request, 503, {'error': 'try again'});
    }
    final isWrite = request.method != 'GET';
    if (isWrite && hangNextWrite != null) {
      final hang = hangNextWrite!;
      hangNextWrite = null;
      await hang.future;
    }

    (int, Object?, String?) result;
    final cached = key == null ? null : _idempotent[key];
    if (cached != null) {
      result = cached;
    } else {
      result = _route(request.method, request.uri, body, ifMatch);
      if (key != null && result.$1 < 300) _idempotent[key] = result;
    }

    if (isWrite && dropResponses > 0) {
      dropResponses--;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.destroy();
      return;
    }
    return _send(request, result.$1, result.$2, etag: result.$3);
  }

  (int, Object?, String?) _route(
    String method,
    Uri uri,
    Map<String, Object?>? body,
    String? ifMatch,
  ) {
    final segments = uri.pathSegments;
    switch ((method, segments)) {
      case ('POST', ['customers']):
        final name = body?['name'];
        if (name is! String || name == 'INVALID') {
          return (422, {'error': 'invalid name'}, null);
        }
        final id = serverCreate(name);
        effects.add('create customer $id');
        return (201, customers[id], '1');
      case ('PATCH', ['customers', final id]):
        final c = customers[id];
        if (c == null) return (404, {'error': 'no customer $id'}, null);
        if (ifMatch != null && ifMatch != '${c['version']}') {
          return (
            412,
            {'current': c, 'version': '${c['version']}'},
            '${c['version']}'
          );
        }
        serverEdit(id, body!['name'] as String);
        effects.add('update customer $id');
        return (200, c, '${c['version']}');
      case ('DELETE', ['customers', final id]):
        if (customers.remove(id) == null) return (404, null, null);
        _change(id, 'delete', null);
        effects.add('delete customer $id');
        return (204, null, null);
      case ('POST', ['orders']):
        final customerId = body?['customerId'];
        if (!customers.containsKey(customerId)) {
          return (422, {'error': 'unknown customer $customerId'}, null);
        }
        final id = 'ord-${_nextId++}';
        orders[id] = {'id': id, ...body!};
        effects.add('create order $id for $customerId');
        return (201, orders[id], '1');
      case ('GET', ['customers', 'changes']):
        final cursor = int.parse(uri.queryParameters['cursor'] ?? '0');
        final limit = int.parse(uri.queryParameters['limit'] ?? '100');
        if (cursor > 0 && cursor < expiredBelow) {
          return (410, {'error': 'cursor expired'}, null);
        }
        final page = changes.skip(cursor).take(limit).toList();
        final next = cursor + page.length;
        return (
          200,
          {
            'changes': page,
            'nextCursor': '$next',
            'hasMore': next < changes.length,
          },
          null,
        );
    }
    return (404, {'error': 'no route'}, null);
  }

  Future<void> _send(HttpRequest request, int status, Object? body,
      {String? etag}) async {
    request.response.statusCode = status;
    if (etag != null) request.response.headers.set('etag', etag);
    if (body != null) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
    }
    await request.response.close();
  }
}
