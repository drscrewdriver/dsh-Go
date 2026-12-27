// LAN-only data plane (RemoteTransportConstraint.lanOnly): only the LAN path
// is offered and negotiated, no STUN/TURN credentials are fetched, and every
// failure stays LAN-only — no Relay/P2P fallback and no disguised fallback
// notification. Ordinary connectHost behavior is covered by
// webrtc_transport_test.dart; the last test here contrasts it directly.
import 'dart:async';
import 'dart:convert';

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
  final fallbacks = <String>[];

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
    fallbacks.clear();
    account = RemoteAccount(
      secrets: MemorySecretStore(),
      serverUrl: server.url,
      peerConnector: network.connector,
      onDirectFallback: fallbacks.add,
      directTimeout: const Duration(milliseconds: 300),
    );
  });

  tearDown(() async {
    expect(server.protocolErrors, isEmpty, reason: 'the client never violated the Control protocol');
    await account.close();
    await host.close();
    await server.close();
  });

  Future<DshClient> connect({
    RemoteTransportConstraint? constraint,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    await account.loginWithPassword(FakeRemoteServer.account, FakeRemoteServer.password);
    return account.connectHost(
      (await account.listHosts()).single,
      muxOptions: fastMux,
      constraint: constraint,
      timeout: timeout,
    );
  }

  Future<String> clientId() async => (await account.currentUser())!.deviceId;

  List<Map<String, Object?>> clientFrames() => [
    for (final raw in server.clientControlFrames) (jsonDecode(raw) as Map).cast<String, Object?>(),
  ];

  List<String> types() => [for (final f in clientFrames()) f['type']! as String];

  test('lanOnly offers only transport.lan and connects over the LAN pair', () async {
    server.iceServers = [
      {
        'urls': ['stun:stun.example:3478', 'turn:turn.example:3478'],
        'username': 'u',
        'credential': 'c',
      },
    ];
    final client = await connect(constraint: RemoteTransportConstraint.lanOnly);
    expect(await client.listSessions(), isEmpty);

    final capabilities = server.peers[await clientId()]!.capabilities;
    expect(capabilities, contains('transport.lan'));
    expect(capabilities, isNot(contains('transport.p2p')));
    expect(capabilities, isNot(contains('transport.turn')));
    expect(capabilities, isNot(contains('transport.relay')));

    final request = clientFrames().firstWhere((f) => f['type'] == 'connect.request');
    expect((request['payload']! as Map)['preferredTransports'], ['lan']);

    // No STUN/TURN credentials are fetched and none reach the peer stack.
    expect(server.turnRequests, isEmpty);
    expect(network.iceServers.expand((s) => s), isEmpty, reason: 'no STUN/TURN server reaches the peer stack');
    expect(network.policies, [RemoteIceTransportPolicy.all]);

    final selected = clientFrames().singleWhere((f) => f['type'] == 'transport.selected')['payload']! as Map;
    expect(selected['transport'], 'lan');
    expect(client.remoteCarrier!.state!.transport, 'lan');
    expect(client.remoteCarrier!.session!.networkDiagnostics!.transportMode, RemoteTransportMode.lan);
    expect(fallbacks, isEmpty, reason: 'a successful LAN-only connection never reports fallback');
    expect(types(), isNot(contains('relay')));
  });

  test('lanOnly fails LAN_UNREACHABLE when ICE fails and never opens the Relay data plane', () async {
    network.outcome = FakeRtcOutcome.fail;
    await expectLater(
      connect(constraint: RemoteTransportConstraint.lanOnly, timeout: const Duration(seconds: 2)),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.code, 'code', 'LAN_UNREACHABLE')
            .having((e) => e.failure.retryable, 'retryable', isTrue),
      ),
    );
    expect(host.handshakes, isEmpty, reason: 'Noise never starts; no Relay fallback');
    expect(types(), isNot(contains('relay')));
    expect(types(), isNot(contains('transport.selected')));
    expect(fallbacks, isEmpty, reason: 'LAN-only failures are not disguised as ordinary fallbacks');
    expect(network.clients, isNotEmpty);
    expect(network.clients.every((c) => c.closed), isTrue);
  });

  test('lanOnly fails readably when the Host has no LAN capability', () async {
    server.webrtcTransports = {'transport.p2p'};
    await expectLater(
      connect(constraint: RemoteTransportConstraint.lanOnly, timeout: const Duration(seconds: 2)),
      throwsA(isA<RemoteConnectException>().having((e) => e.code, 'code', 'CAPABILITY_NOT_SUPPORTED')),
    );
    expect(host.handshakes, isEmpty);
    expect(network.clients, isEmpty);
    expect(fallbacks, isEmpty);
  });

  test('lanOnly without a peer connector fails LAN_UNREACHABLE without touching the Relay', () async {
    account.peerConnector = null;
    await expectLater(
      connect(constraint: RemoteTransportConstraint.lanOnly, timeout: const Duration(seconds: 2)),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.code, 'code', 'LAN_UNREACHABLE')
            .having((e) => e.failure.retryable, 'retryable', isTrue),
      ),
    );
    expect(network.clients, isEmpty);
    expect(host.handshakes, isEmpty);
    expect(types(), isNot(contains('relay')));
    expect(fallbacks, isEmpty);
  });

  test('lanOnly fails when the selected pair is not LAN', () async {
    network.stats = pairStats('srflx', '203.0.113.7', 'srflx', '198.51.100.9');
    await expectLater(
      connect(constraint: RemoteTransportConstraint.lanOnly, timeout: const Duration(seconds: 2)),
      throwsA(
        isA<RemoteConnectException>()
            .having((e) => e.code, 'code', 'LAN_UNREACHABLE')
            .having((e) => e.failure.retryable, 'retryable', isTrue),
      ),
    );
    expect(host.handshakes, isEmpty, reason: 'Noise never starts; no Relay fallback');
    expect(types(), isNot(contains('transport.selected')));
    expect(fallbacks, isEmpty);
  });

  test('lanOnly filters non-LAN local ICE candidates on both trickle and the wire', () async {
    network.extraLocalCandidates.addAll([
      {'candidate': 'candidate:3 1 udp 2122260223 10.8.0.2 50001 typ host', 'sdpMid': '0'},
      {'candidate': 'candidate:4 1 udp 2122260223 2001:db8::20 50002 typ host', 'sdpMid': '0'},
      {'candidate': 'candidate:5 1 udp 2122260223 100.64.1.2 50003 typ host', 'sdpMid': '0'},
      {
        'candidate': 'candidate:6 1 udp 1686052607 203.0.113.20 50004 typ srflx raddr 10.8.0.2 rport 50001',
        'sdpMid': '0',
      },
    ]);
    await connect(constraint: RemoteTransportConstraint.lanOnly);

    final sent = [
      for (final frame in clientFrames())
        if (frame['type'] == 'signal.ice')
          (((frame['payload']! as Map)['candidate']! as Map)['candidate'] ?? '').toString(),
    ];
    // Default host 192.168.1.20 and the VPN/LAN private address survive.
    expect(sent.any((line) => line.contains('192.168.1.20')), isTrue);
    expect(sent.any((line) => line.contains('10.8.0.2')), isTrue);
    // Public IPv6, CGNAT and srflx never leave the phone.
    expect(sent.any((line) => line.contains('2001:db8::20')), isFalse);
    expect(sent.any((line) => line.contains('100.64.1.2')), isFalse);
    expect(sent.any((line) => line.contains('203.0.113.20')), isFalse);
    expect(sent.any((line) => line.contains('typ srflx')), isFalse);
    expect(
      (clientFrames().firstWhere((f) => f['type'] == 'signal.offer')['payload']! as Map)['sdp'],
      'v=0 fake-offer-1',
    );
  });

  test('lanOnly drops the Host srflx/public host candidates the Host still advertises', () async {
    host.extraRtcCandidates.addAll([
      {
        'candidate': 'candidate:7 1 udp 1686052607 203.0.113.30 40001 typ srflx raddr 192.168.1.30 rport 40000',
        'sdpMid': '0',
      },
      {'candidate': 'candidate:8 1 udp 2122260223 198.51.100.31 40002 typ host', 'sdpMid': '0'},
      {'candidate': 'candidate:9 1 udp 2122260223 10.9.0.5 40003 typ host', 'sdpMid': '0'},
    ]);
    host.rtcAnswerSdp = [
      'v=0 fake-answer',
      'a=candidate:10 1 udp 2122260223 192.168.1.31 40010 typ host',
      'a=candidate:11 1 udp 1686052607 203.0.113.31 40011 typ srflx raddr 192.168.1.30 rport 40000',
    ].join('\r\n');
    await connect(constraint: RemoteTransportConstraint.lanOnly);

    final client = network.clients.single;
    // The answer SDP kept only its LAN host candidate line.
    expect(client.answer, contains('192.168.1.31'));
    expect(client.answer, isNot(contains('203.0.113.31')));
    expect(client.answer, isNot(contains('typ srflx')));
    // Remote trickle accepted default host + private host, dropped srflx and public host.
    final remote = [for (final candidate in client.remoteCandidates) '${candidate['candidate'] ?? ''}'];
    expect(remote.any((line) => line.contains('192.168.1.30')), isTrue);
    expect(remote.any((line) => line.contains('10.9.0.5')), isTrue);
    expect(remote.any((line) => line.contains('203.0.113.30')), isFalse);
    expect(remote.any((line) => line.contains('198.51.100.31')), isFalse);
    expect(remote.any((line) => line.contains('typ srflx')), isFalse);
  });

  test('ordinary connectHost without a constraint still falls back to the Relay', () async {
    server.webrtcTransports.remove('transport.turn');
    network.outcome = FakeRtcOutcome.fail;
    final client = await connect();
    expect(await client.listSessions(), isEmpty);
    expect(client.remoteCarrier!.state!.transport, 'relay');
    expect(fallbacks, ['directFailed']);
    expect(host.handshakes, hasLength(1));
  });
}
