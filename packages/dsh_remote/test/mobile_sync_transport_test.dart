import 'dart:async';

import 'package:dsh_remote/dsh_remote.dart';
import 'package:test/test.dart';

const _epoch = SessionSyncEpoch(hostId: 'host', sessionId: 'ses', instanceId: 'inst');

RemoteTunnelCarrier _carrier(_Rpc host) {
  final carrier = RemoteTunnelCarrier(
    hostId: 'host',
    open: (_) async => RemoteHostSession(rpc: host, capabilities: const ['plugin.route.v1'], harnessVersion: '0.6.12'),
  );
  addTearDown(carrier.close);
  return carrier;
}

Map<String, Object?> _page(int lastSeq, List<Map<String, Object?>> items) => {
  'items': items,
  'lastSeq': lastSeq,
  'hasMore': false,
  'toolResults': <Map<String, Object?>>[],
};

Map<String, Object?> _msg(int seq, String text) => {
  'id': 'msg:$seq',
  'kind': 'message',
  'seq': seq,
  'revisionSeq': seq,
  'role': 'assistant',
  'text': text,
};

void main() {
  test('fetchMessages uses the allowlisted plugin route with paging query', () async {
    final host = _Rpc()
      ..responses.add({
        'items': [_msg(644, 'hello')],
        'lastSeq': 651,
        'oldestSeq': 644,
        'hasMore': true,
        'toolResults': [
          {
            'callId': 'c1',
            'itemId': 'tool:c1',
            'state': 'succeeded',
            'resultSeq': 648,
            'revisionSeq': 648,
            'output': 'done',
          },
        ],
      });
    final transport = RemoteMobileSyncTransport(_carrier(host));
    final page = await transport.fetchMessages(_epoch, afterSeq: 643, limit: 50, thin: true);
    expect(host.calls.single.$1, 'plugin.route.call');
    expect(host.calls.single.$2, {
      'route': 'api/dsh-go-mobile-sync/v1/session/messages',
      'body': {'sessionId': 'ses', 'afterSeq': 643, 'limit': 50, 'thin': '1'},
    });
    expect(page.items.single.id, 'msg:644');
    expect(page.items.single.raw['text'], 'hello');
    expect(page.toolResults.single.callId, 'c1');
    expect(page.toolResults.single.output, 'done');
    expect(page.lastSeq, 651);
    expect(page.hasMore, isTrue);
    expect(page.resyncRequired, isFalse);
  });

  test('history paging sends beforeSeq and omits optional fields by default', () async {
    final host = _Rpc()..responses.add(_page(649, [_msg(649, 'older')]));
    final transport = RemoteMobileSyncTransport(_carrier(host));
    await transport.fetchMessages(_epoch, beforeSeq: 650, limit: 20);
    expect(host.calls.single.$2['body'], {'sessionId': 'ses', 'beforeSeq': 650, 'limit': 20});
  });

  test('openStream resumes from Last-Event-ID and polls with afterSeq=cursor', () async {
    final host = _Rpc()
      ..responses.add(_page(11, [_msg(11, 'eleven')]))
      ..responses.add(_page(12, [_msg(12, 'twelve')]));
    final transport = RemoteMobileSyncTransport(_carrier(host), pollInterval: Duration.zero);
    final frames = await transport.openStream(_epoch, lastEventId: 'ses:10').take(2).toList();
    expect(host.calls, hasLength(2));
    expect(host.calls[0].$2['body'], {'sessionId': 'ses', 'afterSeq': 10, 'limit': 50});
    expect(host.calls[1].$2['body'], {'sessionId': 'ses', 'afterSeq': 11, 'limit': 50});
    expect(frames.map((frame) => frame['type']), ['mobile/messages', 'mobile/messages']);
    final first = frames[0]['response'] as MobileMessagesResponse;
    final second = frames[1]['response'] as MobileMessagesResponse;
    expect(first.lastSeq, 11);
    expect(first.items.single.raw['text'], 'eleven');
    expect(second.lastSeq, 12);
    expect(second.items.single.raw['text'], 'twelve');
  });

  test('idle successful poll yields a connected heartbeat without new rows', () async {
    final host = _Rpc()
      ..responses.add(_page(11, [_msg(11, 'eleven')]))
      ..responses.add(_page(11, <Map<String, Object?>>[]));
    final transport = RemoteMobileSyncTransport(_carrier(host), pollInterval: Duration.zero);
    final frames = await transport.openStream(_epoch, lastEventId: 'ses:10').take(2).toList();
    expect(host.calls, hasLength(2));
    expect(host.calls[1].$2['body'], {'sessionId': 'ses', 'afterSeq': 11, 'limit': 50});
    expect(frames[0]['type'], 'mobile/messages');
    expect(frames[1], {'type': 'mobile/connected'});
  });

  test('openStream surfaces resyncRequired and restarts from an authoritative snapshot', () async {
    final host = _Rpc()
      ..responses.add({'items': <Object?>[], 'lastSeq': 9999, 'hasMore': false, 'resyncRequired': true})
      ..responses.add(_page(20, [_msg(20, 'twenty')]));
    final transport = RemoteMobileSyncTransport(_carrier(host), pollInterval: Duration.zero);
    final frames = await transport.openStream(_epoch, lastEventId: 'ses:10').take(2).toList();
    expect(host.calls, hasLength(2));
    expect(host.calls[0].$2['body'], {'sessionId': 'ses', 'afterSeq': 10, 'limit': 50});
    expect(host.calls[1].$2['body'], {'sessionId': 'ses', 'limit': 50});
    expect(frames[0], {'type': 'session/resync-required'});
    expect(frames[1]['type'], 'mobile/messages');
    expect((frames[1]['response'] as MobileMessagesResponse).lastSeq, 20);
  });

  test('missing sessionId on Last-Event-ID is rejected before polling', () async {
    final host = _Rpc();
    final transport = RemoteMobileSyncTransport(_carrier(host));
    await expectLater(
      transport.openStream(_epoch, lastEventId: 'other:10').first,
      throwsA(isA<DshProtocolException>()),
    );
    expect(host.calls, isEmpty);
  });

  test('plugin route HTTP errors keep the adapter code and message', () async {
    final host = _Rpc()
      ..responses.add({
        'error': {'code': 'bad-request', 'message': 'sessionId is required'},
      })
      ..statuses.add(400);
    final transport = RemoteMobileSyncTransport(_carrier(host));
    await expectLater(
      transport.fetchMessages(_epoch),
      throwsA(
        isA<DshRemoteException>()
            .having((error) => error.code, 'code', 'bad-request')
            .having((error) => error.message, 'message', 'sessionId is required'),
      ),
    );
  });
}

class _Rpc implements RemoteRpcClient {
  final calls = <(String, Map<String, Object?>)>[];
  final responses = <Map<String, Object?>>[];
  final statuses = <int>[];
  final _done = Completer<SecureChannelClosed>();
  final _events = StreamController<RemoteEvent>.broadcast();

  @override
  Future<SecureChannelClosed> get done => _done.future;
  @override
  Stream<RemoteEvent> get events => _events.stream;
  @override
  bool get isClosed => _done.isCompleted;

  @override
  Future<Object?> call(String method, Object? params, {Duration? timeout}) async {
    final request = params! as Map<String, Object?>;
    calls.add((method, request));
    if (method != 'plugin.route.call') throw StateError('unexpected RPC $method');
    if (responses.isEmpty) {
      throw StateError('unexpected plugin route call');
    }
    final json = responses.removeAt(0);
    final status = statuses.isEmpty ? 200 : statuses.removeAt(0);
    return <String, Object?>{'status': status, 'json': json};
  }

  @override
  Future<void> close() async {
    if (isClosed) return;
    _done.complete(const SecureChannelClosed('CLIENT_CLOSED', 'test finished', retryable: false));
    await _events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
