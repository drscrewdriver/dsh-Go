// Permanent session deletion over a LAN (BYO) HTTP host: the native route is
// probed first, then the manage-session extension is reached with the same
// authenticated cookie as every other HTTP call (never a bridge header).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/state/session_deletion_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _nativeCapabilitiesPath = '/dsh-go/v1/sessions/deletion';
const _nativeDeletePath = '/dsh-go/v1/sessions/delete';
const _capsPath = '/api/dsh-go-mobile-sync/v1/extensions/manage-session/capabilities';
const _deletePath = '/api/dsh-go-mobile-sync/v1/extensions/manage-session/delete';
const _cookieHeader = 'dsh-auth-test=test-cookie';

class _Request {
  _Request(this.method, this.path, this.cookie, this.contentType, this.syncHeader, this.body);
  final String method;
  final String path;
  final String? cookie;
  final String? contentType;
  final String? syncHeader;
  final String body;
}

class _Harness {
  _Harness._(this.server);

  final HttpServer server;
  late final DshClient client;
  final requests = <_Request>[];

  int nativeStatus = 404;
  String nativeBody = jsonEncode({'error': 'no native route'});
  int capsStatus = 200;
  String capsBody = jsonEncode({
    'available': true,
    'operations': ['delete'],
  });
  String capsContentType = 'application/json';
  int deleteStatus = 200;
  String deleteBody = jsonEncode({'ok': true, 'purged': 1});
  String deleteContentType = 'application/json';
  String? deleteLocation;

  static Future<_Harness> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final harness = _Harness._(server);
    server.listen((request) async {
      try {
        await harness._handle(request);
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    });
    harness.client = DshClient(
      DshConnection(
        Uri.parse('http://127.0.0.1:${server.port}'),
        cookie: DshCookie(name: 'dsh-auth-test', value: 'test-cookie', authority: '127.0.0.1:${server.port}'),
      ),
    );
    return harness;
  }

  Future<void> close() async {
    await client.close();
    await server.close(force: true);
  }

  Future<void> _send(HttpResponse response, int status, String body, String contentType, {String? location}) async {
    response.statusCode = status;
    response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    if (location != null) response.headers.set(HttpHeaders.locationHeader, location);
    response.write(body);
    await response.close();
  }

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    requests.add(
      _Request(
        request.method,
        request.uri.path,
        request.headers.value(HttpHeaders.cookieHeader),
        request.headers.value(HttpHeaders.contentTypeHeader),
        request.headers.value('x-dsh-go-mobile-sync'),
        body,
      ),
    );
    switch (request.uri.path) {
      case _nativeCapabilitiesPath:
        await _send(request.response, nativeStatus, nativeBody, 'application/json');
      case _nativeDeletePath:
        final decoded = jsonDecode(body) as Map<String, Object?>;
        await _send(
          request.response,
          200,
          jsonEncode({'deleted': true, 'sessionId': decoded['sessionId']}),
          'application/json',
        );
      case _capsPath:
        await _send(request.response, capsStatus, capsBody, capsContentType);
      case _deletePath:
        await _send(request.response, deleteStatus, deleteBody, deleteContentType, location: deleteLocation);
      case '/redirected':
        await _send(request.response, 200, jsonEncode({'ok': true, 'purged': 1}), 'application/json');
      default:
        await _send(request.response, 404, jsonEncode({'error': 'not found'}), 'application/json');
    }
  }
}

SessionDeletionCapabilityBackend _backend() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  final backend = container.read(sessionDeletionBackendProvider);
  expect(backend, isA<SessionDeletionCapabilityBackend>());
  return backend as SessionDeletionCapabilityBackend;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  test('native 404 falls through to manage-session over authenticated HTTP', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    final backend = _backend();

    expect(await backend.supported(h.client), isTrue);
    h.requests.clear();
    expect(await backend.route(h.client), SessionDeletionRoute.manageSession);
    expect(h.requests.map((r) => r.path), [_nativeCapabilitiesPath, _capsPath]);
    final caps = h.requests.last;
    expect(caps.method, 'GET');
    expect(caps.cookie, _cookieHeader);
    expect(caps.syncHeader, isNull);
    expect(caps.body, isEmpty);

    h.requests.clear();
    await backend.delete(h.client, 's-1');
    expect(h.requests.map((r) => r.path), [_nativeCapabilitiesPath, _capsPath, _deletePath]);
    for (final request in h.requests) {
      expect(request.cookie, _cookieHeader, reason: '${request.method} ${request.path}');
      expect(request.syncHeader, isNull, reason: 'never use the bridge header on BYO');
    }
    final delete = h.requests.last;
    expect(delete.method, 'POST');
    expect(delete.contentType, startsWith('application/json'));
    expect(jsonDecode(delete.body), {'sessionId': 's-1', 'confirm': true});
  });

  test('native capability still wins and uses the native delete route', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    h.nativeStatus = 200;
    h.nativeBody = jsonEncode({'version': 1, 'supported': true});
    final backend = _backend();

    expect(await backend.route(h.client), SessionDeletionRoute.native);
    h.requests.clear();
    await backend.delete(h.client, 's-2');
    expect(h.requests.map((r) => r.path), [_nativeCapabilitiesPath, _nativeDeletePath]);
    final delete = h.requests.last;
    expect(delete.method, 'POST');
    expect(delete.cookie, _cookieHeader);
    expect(delete.syncHeader, isNull);
    expect(jsonDecode(delete.body), {'sessionId': 's-2'});
  });

  test('missing route or unavailable capability is unsupported, not a failure', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    final backend = _backend();

    for (final absent in [404, 405, 501]) {
      h.capsStatus = absent;
      h.capsBody = jsonEncode({'error': 'no route'});
      expect(await backend.route(h.client), SessionDeletionRoute.unsupported, reason: '$absent');
      await expectLater(
        backend.delete(h.client, 's-1'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'unavailable')),
      );
    }
    for (final body in [
      {'available': false},
      {
        'available': true,
        'operations': ['archive'],
      },
      {'available': true},
      {
        'available': true,
        'operations': ['delete '],
      },
    ]) {
      h.capsStatus = 200;
      h.capsBody = jsonEncode(body);
      expect(await backend.route(h.client), SessionDeletionRoute.unsupported, reason: '$body');
    }
  });

  test('failed capability probe is unavailable; non-JSON is not trusted', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    final backend = _backend();

    h.capsStatus = 403;
    h.capsBody = jsonEncode({'error': 'forbidden'});
    await expectLater(
      backend.route(h.client),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'unavailable')),
    );

    h.capsStatus = 200;
    h.capsBody = jsonEncode({
      'available': true,
      'operations': ['delete'],
    });
    h.capsContentType = 'text/plain';
    expect(await backend.route(h.client), SessionDeletionRoute.unsupported);

    h.capsContentType = 'application/json';
    h.capsBody = '{not json';
    expect(await backend.route(h.client), SessionDeletionRoute.unsupported);
  });

  test('delete 4xx keeps the host error code and message', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    h.deleteStatus = 409;
    h.deleteBody = jsonEncode({
      'ok': false,
      'error': {'code': 'session-active', 'message': 'session is running'},
    });
    final backend = _backend();

    await expectLater(
      backend.delete(h.client, 's-1'),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'session-active')
            .having((e) => e.message, 'message', 'session is running'),
      ),
    );
    expect(h.requests.where((r) => r.path == _deletePath), hasLength(1));
  });

  test('delete without ok and purged==1 is not reported as success', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    final backend = _backend();

    h.deleteStatus = 200;
    h.deleteBody = jsonEncode({'ok': true, 'purged': 0});
    await expectLater(
      backend.delete(h.client, 's-1'),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'unavailable')
            .having((e) => e.message, 'message', 'manage-session refused deletion'),
      ),
    );

    h.deleteStatus = 200;
    h.deleteBody = jsonEncode({
      'ok': false,
      'error': {'code': 'not-found', 'message': 'gone'},
    });
    await expectLater(
      backend.delete(h.client, 's-1'),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'unavailable')),
    );

    h.deleteStatus = 500;
    h.deleteBody = jsonEncode({'error': 'boom'});
    await expectLater(
      backend.delete(h.client, 's-1'),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'unavailable')),
    );
  });

  test('delete does not follow a redirect into a false success', () async {
    final h = await _Harness.start();
    addTearDown(h.close);
    final backend = _backend();
    h.deleteStatus = 302;
    h.deleteBody = '';
    h.deleteLocation = '/redirected';

    await expectLater(
      backend.delete(h.client, 's-1'),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'unavailable')),
    );
    expect(h.requests.where((r) => r.path == '/redirected'), isEmpty);
  });
}
