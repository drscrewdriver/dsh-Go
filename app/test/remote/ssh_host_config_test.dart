// The byo flag is what tells the UI to render a user-managed-network host as
// its own kind (HostKind.byo) instead of a plain SSH host. It must survive
// persistence and copying, and stay absent from JSON for plain SSH hosts so
// existing saved configs keep their exact shape.

import 'package:dsh_app/remote/ssh/ssh_host_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SshHostConfig byo flag', () {
    test('defaults to a plain SSH host', () {
      const c = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u');
      expect(c.byo, isFalse);
    });

    test('omits byo from JSON when false (plain SSH stays byte-compatible)', () {
      const c = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u');
      expect(c.toJson().containsKey('byo'), isFalse);
    });

    test('survives a JSON round trip', () {
      const c = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u', byo: true);
      final restored = SshHostConfig.fromJson(c.toJson());
      expect(restored, isNotNull);
      expect(restored!.byo, isTrue);
      expect(restored, c, reason: 'equality includes the byo flag');
    });

    test('copyWith preserves and overrides byo', () {
      const c = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u', byo: true);
      expect(c.copyWith(name: 'm').byo, isTrue);
      expect(c.copyWith(byo: false).byo, isFalse);
    });

    test('a byo host is not equal to the same plain SSH host', () {
      const plain = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u');
      const byo = SshHostConfig(id: 'ssh-1', name: 'n', host: 'h', user: 'u', byo: true);
      expect(plain, isNot(byo));
      expect(plain.hashCode, isNot(byo.hashCode));
    });
  });
}
