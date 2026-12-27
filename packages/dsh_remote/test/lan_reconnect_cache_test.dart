// Cache-first LAN-only reconnect: reuse the already pinned Host descriptor,
// skip gateway discovery, hard-reject an identity change, and expose the
// failing stage for diagnostics.
import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

import 'support/fake_remote.dart';
import 'support/fake_rtc.dart';

const fastMux = MuxOptions(readyTimeout: Duration(seconds: 3), retryCaps: [Duration(milliseconds: 30)]);

void main() {
  late FakeRemoteServer server;
  late FakeRemoteHost host;
  late FakeRtcNetwork network;
  late RemoteAccount account;

  setUp(() async {
    server = await FakeRemoteServer.start();
    server.webrtc = true;
    network = FakeRtcNetwork();
    host = await FakeRemoteHost.start(server)
      ..webrtc = true
      ..rtcNetwork = network;
    await host.goOffline();
    await host.goOnline();
    host.handlers['session/list'] = (_) => {
      'ok': true,
      'value': {'items': <Object?>[]},
    };
    account = RemoteAccount(
      secrets: MemorySecretStore(),
      serverUrl: server.url,
      peerConnector: network.connector,
      directTimeout: const Duration(milliseconds: 300),
    );
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
  });

  tearDown(() async {
    await account.close();
    await host.close();
    await server.close();
  });

  test('lanOnly reconnect reuses the pinned descriptor without api.device, gateway discovery or TURN', () async {
    final first = await account.listHosts();
    final client = await account.connectHost(
      first.single,
      muxOptions: fastMux,
      constraint: RemoteTransportConstraint.lanOnly,
    );
    expect(client.remoteCarrier!.session!.networkDiagnostics!.transportMode, RemoteTransportMode.lan);
    await client.close();
    await Future<void>.delayed(const Duration(milliseconds: 100));

    final pinned = await account.listHosts();
    expect(pinned.single.trust, RemoteHostTrust.pinned);

    final before = server.requests.length;
    final reconnected = await account.connectHost(
      pinned.single,
      muxOptions: fastMux,
      constraint: RemoteTransportConstraint.lanOnly,
    );
    final during = server.requests.sublist(before);
    final hostDescriptor = '/api/v1/devices/${host.deviceId}';
    expect(during.where((r) => r.endsWith(hostDescriptor)), isEmpty, reason: 'no api.device round trip');
    expect(during.where((r) => r == 'GET /api/v1/devices'), isEmpty, reason: 'no listHosts round trip');
    expect(during.where((r) => r.contains('/api/v1/routing/hosts/')), isEmpty, reason: 'no gateway discovery');
    expect(during.where((r) => r.contains('/api/v1/turn/credentials')), isEmpty, reason: 'LAN only');
    expect(reconnected.remoteCarrier!.session!.networkDiagnostics!.transportMode, RemoteTransportMode.lan);
  });

  test('a cached identity that differs from the pinned key fails closed before any request', () async {
    final first = await account.listHosts();
    await account.connectHost(first.single, muxOptions: fastMux, constraint: RemoteTransportConstraint.lanOnly);
    final pinned = (await account.listHosts()).single;
    final key = pinned.identityKey!;
    final altered = (key.startsWith('A') ? 'B' : 'A') + key.substring(1);
    final changed = RemoteHost(
      id: pinned.id,
      name: pinned.name,
      platform: pinned.platform,
      online: true,
      trust: RemoteHostTrust.pinned,
      identityKey: altered,
      harnessVersion: pinned.harnessVersion,
      pluginVersion: pinned.pluginVersion,
      membershipId: pinned.membershipId,
    );
    final before = server.requests.length;
    await expectLater(
      account.connectHost(changed, muxOptions: fastMux, constraint: RemoteTransportConstraint.lanOnly),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.code, 'code', 'PEER_IDENTITY_MISMATCH')
            .having((e) => e.failure.stage, 'stage', 'trust')
            .having((e) => e.failure.retryable, 'retryable', isFalse),
      ),
    );
    expect(server.requests.length, before, reason: 'the cached descriptor is rejected locally');
  });

  test('a failed LAN ICE step reports the ice stage', () async {
    network.outcome = FakeRtcOutcome.fail;
    final listed = await account.listHosts();
    await expectLater(
      account.connectHost(
        listed.single,
        muxOptions: fastMux,
        constraint: RemoteTransportConstraint.lanOnly,
        timeout: const Duration(seconds: 2),
      ),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.code, 'code', 'LAN_UNREACHABLE')
            .having((e) => e.failure.stage, 'stage', 'ice'),
      ),
    );
  });

  test('a failed Host descriptor lookup reports the device stage', () async {
    const missing = RemoteHost(
      id: 'missing-host-id',
      name: 'missing',
      platform: 'linux',
      online: true,
      trust: RemoteHostTrust.unpinned,
    );
    await expectLater(
      account.connectHost(missing, muxOptions: fastMux, timeout: const Duration(seconds: 2)),
      throwsA(isA<RemoteConnectException>().having((e) => e.failure.stage, 'stage', 'device')),
    );
  });
}
