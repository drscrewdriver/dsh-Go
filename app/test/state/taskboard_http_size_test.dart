// Taskboard over a LAN (BYO) HTTP host: the board state is larger than the
// default 512 KiB extension bound, while other extension reads keep it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/state/extension_dock_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

Future<HttpServer> _serve(Future<void> Function(HttpRequest request) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    try {
      await handle(request);
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  });
  return server;
}

DshClient _clientFor(HttpServer server) => DshClient(
  DshConnection(
    Uri.parse('http://127.0.0.1:${server.port}'),
    cookie: DshCookie(name: 'dsh-auth-test', value: 'test-cookie', authority: '127.0.0.1:${server.port}'),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('BYO HTTP reads and parses a 315-card taskboard state above 512 KiB', () async {
    final tasks = List.generate(315, (i) {
      return <String, Object?>{
        'id': 'task-$i',
        'title': 'Card $i',
        'stage': const ['requirements', 'plan', 'execution', 'parked', 'done'][i % 5],
        'objective': 'objective $i ${'x' * 3800}',
      };
    });
    final payload = utf8.encode(jsonEncode({'ok': true, 'cursor': 997, 'tasks': tasks}));
    expect(payload.length, greaterThan(512 * 1024));
    expect(payload.length, lessThan(8 * 1024 * 1024));
    String? seenCookie;
    String? seenLimit;
    var hits = 0;
    final server = await _serve((request) async {
      expect(request.method, 'GET');
      expect(request.uri.path, '/api/dsh-go-mobile-sync/v1/extensions/taskboard/state');
      hits++;
      seenCookie = request.headers.value(HttpHeaders.cookieHeader);
      seenLimit = request.uri.queryParameters['limit'];
      request.response.headers.contentType = ContentType.json;
      request.response.add(payload);
      await request.response.close();
    });
    final client = _clientFor(server);
    addTearDown(() async {
      await client.close();
      await server.close(force: true);
    });

    final reader = taskboardReaderFor(client);
    final cards = await reader.read();
    expect(hits, 1);
    expect(seenCookie, 'dsh-auth-test=test-cookie');
    expect(seenLimit, '50');
    expect(reader.failed, isFalse);
    expect(reader.routeAbsent, isFalse);
    expect(reader.cursor, 997);
    expect(cards, isNotNull);
    expect(cards!.length, 315);
    expect(cards.first.title, 'Card 0');
    expect(cards.last.title, 'Card 314');
    expect(cards.first.stage, 'requirements');
  });

  test('progress snapshots keep the default 512 KiB bound', () async {
    final payload = utf8.encode(
      jsonEncode({
        'ok': true,
        'summary': {'done': 1, 'total': 2, 'percent': 50},
        'items': [
          {'title': 'Big item', 'status': 'doing'},
        ],
        'padding': 'x' * (600 * 1024),
      }),
    );
    expect(payload.length, greaterThan(512 * 1024));
    String? seenSession;
    final server = await _serve((request) async {
      expect(request.uri.path, '/api/dsh-go-mobile-sync/v1/extensions/progress/snapshot');
      seenSession = request.uri.queryParameters['sessionId'];
      request.response.headers.contentType = ContentType.json;
      request.response.add(payload);
      await request.response.close();
    });
    final client = _clientFor(server);
    addTearDown(() async {
      await client.close();
      await server.close(force: true);
    });

    final reader = extensionDockReaderFor(client);
    expect(await reader.read('s1'), isNull, reason: 'the oversized progress reply must be refused, not parsed');
    expect(seenSession, 's1');
  });

  test('taskboard over HTTP keeps route-absent, failed and timeout semantics', () async {
    var status = 200;
    var body = jsonEncode({'ok': true, 'tasks': []});
    var delay = Duration.zero;
    final server = await _serve((request) async {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(body);
      await request.response.close();
    });
    final client = _clientFor(server);
    addTearDown(() async {
      await client.close();
      await server.close(force: true);
    });

    for (final absent in [404, 405, 501]) {
      status = absent;
      body = jsonEncode({'error': 'no route'});
      final reader = taskboardReaderFor(client);
      expect(await reader.read(), isNull, reason: '$absent');
      expect(reader.routeAbsent, isTrue, reason: '$absent');
      expect(reader.failed, isFalse, reason: '$absent');
    }

    status = 500;
    body = jsonEncode({'error': 'boom'});
    var reader = taskboardReaderFor(client);
    expect(await reader.read(), isNull);
    expect(reader.failed, isTrue);
    expect(reader.routeAbsent, isFalse);

    status = 200;
    body = jsonEncode({'ok': false, 'error': 'boom'});
    reader = taskboardReaderFor(client);
    expect(await reader.read(), isNull);
    expect(reader.failed, isTrue);
    expect(reader.routeAbsent, isFalse);

    status = 200;
    body = jsonEncode({
      'ok': true,
      'tasks': [
        {'title': 'Late', 'stage': 'doing'},
      ],
    });
    delay = const Duration(seconds: 6);
    reader = taskboardReaderFor(client);
    expect(await reader.read(), isNull);
    expect(reader.failed, isTrue);
    expect(reader.routeAbsent, isFalse);
  }, timeout: const Timeout(Duration(seconds: 20)));
}
