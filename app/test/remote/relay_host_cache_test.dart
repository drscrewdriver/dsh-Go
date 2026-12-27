// Reconnect host cache: cached hosts survive an offline refresh for the TTL,
// expire afterwards, are cleared on sign-out, and failures name their stage.
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/relay/dsh_remote_backend.dart';
import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_remote/dsh_remote.dart' as remote;
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';

class _FakeAccount extends remote.RemoteAccount {
  _FakeAccount() : super(secrets: remote.MemorySecretStore(), serverUrl: 'https://example.test');

  int lists = 0;
  bool offline = false;
  bool loggedOut = false;
  List<remote.RemoteHost> hosts = const [
    remote.RemoteHost(
      id: 'home-mac',
      name: 'Home Mac',
      platform: 'darwin',
      online: true,
      trust: remote.RemoteHostTrust.pinned,
      identityKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    ),
  ];

  @override
  Future<List<remote.RemoteHost>> listHosts() async {
    lists++;
    if (offline) {
      throw const remote.RemoteConnectException(
        remote.RemoteFailure('CONNECTION_FAILED', 'The server request timed out.', retryable: true),
      );
    }
    return hosts;
  }

  @override
  Future<void> logout({bool revokeDevice = true}) async {
    loggedOut = true;
  }
}

void main() {
  test('cached host survives an offline refresh and is returned without another listHosts call', () async {
    var now = DateTime(2026, 12, 27, 12);
    final account = _FakeAccount();
    final backend = DshRemoteRelayBackend(
      secrets: MemorySecretStore(),
      account: account,
      now: () => now,
      hostCacheTtl: const Duration(minutes: 10),
    );
    await backend.listHosts();
    expect(account.lists, 1);
    final cached = backend.cachedHost('home-mac');
    expect(cached, isNotNull);
    expect(cached!.id, 'home-mac');

    account.offline = true;
    now = now.add(const Duration(minutes: 4));
    expect(backend.cachedHost('home-mac'), isNotNull, reason: 'offline reconnect inside the TTL still has the host');
    expect(await backend.listHosts(), hasLength(1), reason: 'a non-refresh read is served from the fresh cache');
    expect(account.lists, 1);
  });

  test('the cache expires after its TTL and the next read refreshes from the server', () async {
    var now = DateTime(2026, 12, 27, 12);
    final account = _FakeAccount();
    final backend = DshRemoteRelayBackend(
      secrets: MemorySecretStore(),
      account: account,
      now: () => now,
      hostCacheTtl: const Duration(minutes: 10),
    );
    await backend.listHosts();
    now = now.add(const Duration(minutes: 10));
    expect(backend.cachedHost('home-mac'), isNull);
    await backend.listHosts();
    expect(account.lists, 2);
    expect(backend.cachedHost('home-mac'), isNotNull);
  });

  test('sign-out clears the cached host list and approvals', () async {
    final account = _FakeAccount();
    final backend = DshRemoteRelayBackend(secrets: MemorySecretStore(), account: account);
    final hosts = await backend.listHosts();
    backend.approveHost(hosts.single);
    expect(backend.cachedHost('home-mac'), isNotNull);

    await backend.logout();
    expect(account.loggedOut, isTrue);
    expect(backend.cachedHost('home-mac'), isNull);
    expect(backend.approves('home-mac', hosts.single.fingerprint), isFalse);
  });

  test('failure diagnostics keep the failing stage in the detail', () {
    final e = DshRemoteRelayBackend.describe(
      const remote.RemoteFailure('PEER_IDENTITY_MISMATCH', 'changed', retryable: false, stage: 'trust'),
      'Home Mac',
    );
    expect(e.kind, HostLinkErrorKind.hostKeyMismatch);
    expect(e.retryable, isFalse);
    expect(e.detail, contains('[stage=trust]'));
  });

  test('a failed host lookup in RelayHostLink names resolveHost', () async {
    final backend = _FakeBackend();
    final link = RelayHostLink(
      backend: backend,
      hostId: 'home-mac',
      resolveHost: () async => throw HostLinkError(
        HostLinkErrorKind.unreachable,
        '主机暂时连不上',
        detail: 'CONNECTION_FAILED: timeout',
        retryable: false,
      ),
    );
    addTearDown(link.close);
    await expectLater(
      link.open(),
      throwsA(isA<HostLinkError>().having((e) => e.detail, 'detail', contains('[stage=resolveHost]'))),
    );
  });
}

class _FakeBackend extends FakeRelayBackend {
  _FakeBackend() : super(user: sampleRelayUser);
}
