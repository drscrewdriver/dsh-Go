// LAN (byo) hosts: the app talks HTTP(S) to a DSH Web the person made
// reachable - an explicit address plus its launch token, no SSH.

import 'package:dsh_app/remote/byo/byo_host_config.dart';
import 'package:dsh_app/remote/byo/byo_link.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeByoConnector {
  final List<({Uri baseUri, String token, String? hostHeader})> calls = [];
  final List<Object> failNext = [];
  final List<DshClient> clients = [];

  Future<DshClient> call({required Uri baseUri, required String token, String? hostHeader}) async {
    calls.add((baseUri: baseUri, token: token, hostHeader: hostHeader));
    if (failNext.isNotEmpty) throw failNext.removeAt(0);
    final client = DshClient(DshConnection(Uri.parse('http://127.0.0.1:9')));
    clients.add(client);
    return client;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ByoHostConfig', () {
    test('normalizes a typed address to an origin', () {
      expect(normalizeByoBaseUrl('192.168.100.210:8080'), 'http://192.168.100.210:8080');
      expect(normalizeByoBaseUrl(' http://192.168.100.210:8080/ '), 'http://192.168.100.210:8080');
      expect(normalizeByoBaseUrl('https://dsh.example.com'), 'https://dsh.example.com');
      expect(normalizeByoBaseUrl(''), isNull);
      expect(normalizeByoBaseUrl('ftp://x'), isNull);
      expect(normalizeByoBaseUrl('http://x/api'), isNull);
      expect(normalizeByoBaseUrl('http://x/?token=1'), isNull);
      expect(normalizeByoBaseUrl('http://user@x'), isNull);
    });

    test('parses a pasted launch URL into address and token', () {
      final e = parseByoEntry('http://192.168.100.210:8080/?token=abc123');
      expect(e.baseUrl, 'http://192.168.100.210:8080');
      expect(e.token, 'abc123');
      expect(parseByoEntry('192.168.100.210:8080').token, isNull);
      expect(parseByoEntry('192.168.100.210:8080').baseUrl, 'http://192.168.100.210:8080');
    });

    test('round-trips through JSON without the token', () {
      const c = ByoHostConfig(id: 'byo-1', name: '家里的电脑', baseUrl: 'http://192.168.100.210:8080');
      final json = c.toJson();
      expect(json.containsKey('token'), isFalse);
      expect(ByoHostConfig.fromJson(json), c);
      expect(ByoHostConfig.fromJson({'id': 'x'}), isNull);
    });
  });

  group('ByoHostLink', () {
    late _FakeByoConnector connector;
    ByoHostLink link({String? token = 'tok', Backoff? backoff}) => ByoHostLink(
      config: const ByoHostConfig(id: 'byo-1', name: 'pc', baseUrl: 'http://192.168.100.210:8080'),
      loadToken: () async => token,
      connectClient: connector.call,
      backoff: backoff ?? Backoff(initial: const Duration(milliseconds: 1), maxAttempts: 3),
    );

    setUp(() => connector = _FakeByoConnector());

    test('connects over HTTP with the saved token and a loopback Host', () async {
      final l = link();
      addTearDown(l.close);
      final client = await l.open();
      expect(connector.calls, hasLength(1));
      final call = connector.calls.single;
      expect(call.baseUri.toString(), 'http://192.168.100.210:8080');
      expect(call.token, 'tok');
      expect(call.hostHeader, '127.0.0.1:8080', reason: 'the Host fence accepts loopback');
      expect(l.status.isConnected, isTrue);
      expect(l.currentClient, same(client));
      expect(l.webUri.toString(), 'http://192.168.100.210:8080/?token=tok');
    });

    test('a missing token fails closed without a connector call', () async {
      final l = link(token: null);
      addTearDown(l.close);
      await expectLater(l.open(), throwsA(isA<HostLinkError>()));
      expect(connector.calls, isEmpty);
      expect(l.status.phase, HostLinkPhase.failed);
      expect(l.status.error?.retryable, isFalse);
    });

    test('a rejected token is a terminal login failure', () async {
      connector.failNext.add(const DshHttpException(401, 'launch token rejected'));
      final l = link();
      addTearDown(l.close);
      await expectLater(l.open(), throwsA(isA<HostLinkError>()));
      expect(l.status.phase, HostLinkPhase.failed);
      expect(l.status.error?.kind, HostLinkErrorKind.loginFailed);
      expect(l.status.error?.retryable, isFalse);
    });

    test('an unreachable address is retried, then connects', () async {
      connector.failNext.add(const DshTransportException('connection refused'));
      final l = link();
      addTearDown(l.close);
      final client = await l.open();
      expect(connector.calls, hasLength(2));
      expect(l.status.isConnected, isTrue);
      expect(l.currentClient, same(client));
    });

    test('a rename keeps the key; a new address changes it', () {
      const c = ByoHostConfig(id: 'byo-1', name: 'pc', baseUrl: 'http://192.168.100.210:8080');
      expect(c.copyWith(name: 'm').connectionKey, c.connectionKey);
      expect(c.copyWith(baseUrl: 'http://192.168.100.211:8080').connectionKey, isNot(c.connectionKey));
    });
  });

  group('HostsController LAN hosts', () {
    test('saves config in prefs and token in the secret store, beside SSH hosts', () async {
      final secrets = MemorySecretStore();
      final container = ProviderContainer(overrides: [secretStoreProvider.overrideWithValue(secrets)]);
      addTearDown(container.dispose);
      await container.read(hostsProvider.notifier).ready;
      const c = ByoHostConfig(id: 'byo-1', name: 'pc', baseUrl: 'http://192.168.100.210:8080');
      expect(await container.read(hostsProvider.notifier).saveByo(c, token: 'tok'), isTrue);
      expect(container.read(hostsProvider).byo, [c]);
      expect(await container.read(hostsProvider.notifier).loadByoToken('byo-1'), 'tok');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('remote_byo_hosts'), contains('192.168.100.210'));
      expect(prefs.getString('remote_byo_hosts'), isNot(contains('tok')));
      expect(prefs.getString('remote_ssh_hosts'), isNotNull);

      // A fresh container loads the saved list back.
      final again = ProviderContainer(overrides: [secretStoreProvider.overrideWithValue(secrets)]);
      addTearDown(again.dispose);
      await again.read(hostsProvider.notifier).ready;
      expect(again.read(hostsProvider).byo, [c]);

      expect(await container.read(hostsProvider.notifier).removeByo('byo-1'), isTrue);
      expect(container.read(hostsProvider).byo, isEmpty);
      expect(await container.read(hostsProvider.notifier).loadByoToken('byo-1'), isNull);
    });
  });
}
