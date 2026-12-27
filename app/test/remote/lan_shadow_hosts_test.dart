// LAN shadow hosts (HostKind.relayLan): derived naming, persistence and the
// LAN-only RelayHostLink path. Package-level LAN-only transport behavior is
// covered by packages/dsh_remote/test/lan_only_transport_test.dart.
import 'dart:convert';

import 'package:dsh_app/remote/relay/relay_backend.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_relay.dart';

void main() {
  group('lanShadowName', () {
    test('sanitizes control characters and whitespace runs', () {
      final host = RelayHost(id: 'h1', name: '  Living\tRoom\nMac  ', online: true);
      expect(lanShadowName(host, [host]), 'lan-Living-Room-Mac');
    });

    test('falls back to the id prefix for empty names', () {
      final host = RelayHost(id: 'abcd1234ef56', name: '   ', online: true);
      expect(lanShadowName(host, [host]), 'lan-abcd1234');
    });

    test('appends a short id suffix on display-name clashes', () {
      final a = RelayHost(id: 'aaaa1111', name: 'Office Mac', online: true);
      final b = RelayHost(id: 'bbbb2222', name: 'Office  Mac', online: true);
      expect(lanShadowName(a, [a, b]), 'lan-Office-Mac-aaaa');
      expect(lanShadowName(b, [a, b]), 'lan-Office-Mac-bbbb');
      // Alone, the same name needs no suffix.
      expect(lanShadowName(a, [a]), 'lan-Office-Mac');
    });

    test('caps the sanitized length', () {
      final host = RelayHost(id: 'h1', name: 'x' * 40, online: true);
      expect(lanShadowName(host, [host]), 'lan-${'x' * 24}');
    });
  });

  group('lanShadowHosts', () {
    test('derives one shadow per host in listing order', () {
      final refs = lanShadowHosts(sampleRelayHosts);
      expect(refs.map((r) => r.kind), everyElement(HostKind.relayLan));
      expect(refs.map((r) => r.id), ['mac', 'nas']);
    });
  });

  group('HostRef.relayLan persistence', () {
    test('encodes and decodes with the name', () {
      final ref = HostRef.relayLan('mac', name: 'lan-Home-Mac');
      final decoded = HostRef.decode(ref.encode());
      expect(decoded, ref);
      expect(decoded.name, 'lan-Home-Mac');
      expect(decoded.kind, HostKind.relayLan);
    });

    test('old data still decodes and unknown kinds fall back', () {
      expect(HostRef.decode(jsonEncode({'kind': 'relay', 'id': 'mac'})).kind, HostKind.relay);
      expect(HostRef.decode(jsonEncode({'kind': 'bogus', 'id': 'x'})).kind, HostKind.local);
      expect(HostRef.decode(null).kind, HostKind.local);
    });
  });

  group('RelayHostLink lanOnly', () {
    test('uses connectHostLan and never the normal connectHost', () async {
      final backend = _LanFakeRelay();
      final link = RelayHostLink(
        backend: backend,
        hostId: 'mac',
        lanOnly: true,
        resolveHost: () async => sampleRelayHosts.first,
      );
      addTearDown(link.close);
      final client = await link.open();
      expect(client, isNotNull);
      expect(backend.lanConnected, ['mac']);
      expect(backend.connected, isEmpty, reason: 'the normal relay path stays untouched');
    });

    test('a normal link still uses connectHost', () async {
      final backend = FakeRelayBackend();
      final link = RelayHostLink(
        backend: backend,
        hostId: 'mac',
        resolveHost: () async => sampleRelayHosts.first,
      );
      addTearDown(link.close);
      await link.open();
      expect(backend.connected, ['mac']);
    });

    test('fails clearly when the backend has no LAN capability', () async {
      final link = RelayHostLink(
        backend: FakeRelayBackend(),
        hostId: 'mac',
        lanOnly: true,
        resolveHost: () async => sampleRelayHosts.first,
      );
      addTearDown(link.close);
      await expectLater(
        link.open(),
        throwsA(
          isA<HostLinkError>()
              .having((e) => e.kind, 'kind', HostLinkErrorKind.unavailable)
              .having((e) => e.retryable, 'retryable', isFalse),
        ),
      );
    });
  });
}

class _LanFakeRelay extends FakeRelayBackend implements RelayLanBackend {
  final List<String> lanConnected = [];

  @override
  Future<DshClient> connectHostLan(RelayHost host, {RelayStateCallback? onState}) async {
    onState?.call(RelayConnectionState.connecting, null);
    onState?.call(RelayConnectionState.connected, null);
    lanConnected.add(host.id);
    return DshClient(DshConnection(Uri.parse('http://127.0.0.1:9')));
  }
}
