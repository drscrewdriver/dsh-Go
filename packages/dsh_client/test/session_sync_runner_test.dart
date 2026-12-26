import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

Map<String, Object?> _message(int seq, String text) => {
  'id': 'msg:$seq',
  'kind': 'message',
  'seq': seq,
  'revisionSeq': seq,
  'role': 'assistant',
  'text': text,
};

MobileMessagesResponse _response(List<Map<String, Object?>> items, int lastSeq, {bool hasMore = false}) =>
    MobileMessagesResponse.fromJson({
      'items': items,
      'toolResults': const [],
      'lastSeq': lastSeq,
      'hasMore': hasMore,
      'resyncRequired': false,
    });

final class _ScriptedTransport implements MobileSyncTransport {
  final List<MobileMessagesResponse> responses = [];
  final List<Map<String, Object?>> calls = [];
  final List<String?> openCalls = [];
  final StreamController<Map<String, Object?>> frames = StreamController.broadcast();
  Completer<void>? gate;
  Object? failWith;

  @override
  Future<MobileMessagesResponse> fetchMessages(
    SessionSyncEpoch epoch, {
    int? afterSeq,
    int? beforeSeq,
    int? limit,
    bool thin = false,
  }) async {
    calls.add({'afterSeq': afterSeq, 'beforeSeq': beforeSeq, 'limit': limit, 'thin': thin});
    if (gate != null) await gate!.future;
    final error = failWith;
    if (error != null) throw error;
    if (responses.isEmpty) throw StateError('unexpected messages request');
    return responses.removeAt(0);
  }

  @override
  Stream<Map<String, Object?>> openStream(SessionSyncEpoch epoch, {String? lastEventId}) {
    openCalls.add(lastEventId);
    return frames.stream;
  }

  Future<void> push(Map<String, Object?> frame) async {
    frames.add(frame);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  const epoch = SessionSyncEpoch(hostId: 'h', sessionId: 's', instanceId: 'i');
  late SyncTranscriptStore store;
  late _ScriptedTransport transport;
  late List<String> events;

  setUp(() {
    store = SyncTranscriptStore(sqlite3.openInMemory());
    transport = _ScriptedTransport();
    events = [];
  });

  tearDown(() {
    store.close();
    transport.frames.close();
  });

  RemoteChatSync runner() => RemoteChatSync(
    transport: transport,
    epoch: epoch,
    store: store,
    onState: (state, {required stale}) =>
        events.add('${state.cursor}|${stale ? 'stale' : 'fresh'}|${state.items.map((item) => item.id).join(',')}'),
  );

  test('cold start snapshots, follows increments, ignores duplicate frames and resyncs', () async {
    transport.responses.addAll([
      _response([_message(1, 'one')], 1),
      _response([_message(3, 'three')], 3),
    ]);
    final sync = runner();
    await sync.start();
    expect(events, ['1|fresh|msg:1']);
    expect(transport.calls.first['afterSeq'], isNull);
    expect(transport.calls.first['limit'], 12, reason: 'cold start fetches only the first phone screen');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(transport.openCalls.single, 's:1');
    await transport.push({
      'type': 'mobile/messages',
      'response': _response([_message(2, 'two')], 2),
    });
    expect(events.last, '2|fresh|msg:1,msg:2');
    final afterIncrement = events.length;
    await transport.push({
      'type': 'mobile/messages',
      'response': _response([_message(2, 'two')], 2),
    });
    expect(events.length, afterIncrement, reason: 'duplicate frame must not repaint');
    await transport.push({'type': 'session/resync-required'});
    expect(events.last, '3|fresh|msg:3');
    sync.dispose();
  });

  test('warm cache paints stale first, then applies only the increment after its cursor', () async {
    store.saveState(
      SessionSyncState(epoch: epoch, cursor: 1, items: [SyncDisplayItem(_message(1, 'cached'))], stale: true),
    );
    transport.responses.add(_response([_message(2, 'fresh')], 2));
    final sync = runner();
    await sync.start();
    expect(events, ['1|stale|msg:1', '2|fresh|msg:1,msg:2']);
    expect(transport.calls.single['afterSeq'], 1);
    expect(transport.calls.single['limit'], 50);
    sync.dispose();
  });

  test('connected heartbeat repaints fresh state after a drop even without new rows', () async {
    transport.responses.add(_response([_message(1, 'one')], 1));
    final sync = runner();
    await sync.start();
    expect(events, ['1|fresh|msg:1']);
    await transport.push({'type': 'mobile/connected'});
    expect(events, ['1|fresh|msg:1', '1|fresh|msg:1']);
    sync.dispose();
  });

  test('dispose stops the live stream subscription so a closed chat cannot keep polling', () async {
    transport.responses.add(_response([_message(1, 'one')], 1));
    final sync = runner();
    await sync.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.frames.hasListener, isTrue);
    sync.dispose();
    await transport.push({'type': 'mobile/connected'});
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(transport.frames.hasListener, isFalse);
  });

  test('a dropped remote stream is retried with backoff and repaints on reconnect', () async {
    transport.responses.add(_response([_message(1, 'one')], 1));
    final sync = runner();
    await sync.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.openCalls, hasLength(1));
    transport.frames.addError(const DshClosedException('relay dropped'));
    await Future<void>.delayed(const Duration(milliseconds: 620));
    expect(transport.openCalls, hasLength(2), reason: 'stream error triggers a fresh connect after backoff');
    await transport.push({'type': 'mobile/connected'});
    expect(events, ['1|fresh|msg:1', '1|fresh|msg:1']);
    sync.dispose();
  });

  test('warm cache emits stale first and bounds a silent weak-network refresh', () async {
    store.saveState(
      SessionSyncState(epoch: epoch, cursor: 1, items: [SyncDisplayItem(_message(1, 'cached'))], stale: true),
    );
    transport.gate = Completer<void>();
    final sync = RemoteChatSync(
      transport: transport,
      epoch: epoch,
      store: store,
      initialTimeout: const Duration(milliseconds: 30),
      onState: (state, {required stale}) =>
          events.add('${state.cursor}|${stale ? 'stale' : 'fresh'}|${state.items.map((item) => item.id).join(',')}'),
    );
    await expectLater(sync.start(), throwsA(isA<TimeoutException>()));
    expect(events, ['1|stale|msg:1']);
    expect(transport.openCalls, isEmpty);
    expect(store.load(epoch.hostId, epoch.sessionId)?.cursor, 1);
    sync.dispose();
  });

  test('failed initial probe throws without opening the stream so the caller can fall back', () async {
    transport.failWith = const DshRemoteException('METHOD_NOT_ALLOWED', 'no adapter');
    await expectLater(runner().start(), throwsA(isA<DshRemoteException>()));
    expect(transport.openCalls, isEmpty);
    expect(events, isEmpty);
  });

  test('history paging prepends older rows and keeps the newer cursor', () async {
    transport.responses.addAll([
      _response([_message(5, 'newest')], 5, hasMore: true),
      _response([_message(3, 'older')], 4, hasMore: false),
    ]);
    final sync = runner();
    await sync.start();
    expect(await sync.loadOlder(), isTrue);
    expect(transport.calls.last['beforeSeq'], 5);
    expect(transport.calls.last['limit'], 50);
    expect(events.last, '5|fresh|msg:3,msg:5');
    sync.dispose();
  });

  test('cold snapshot keeps only the first-screen rows and pages the rest beforeSeq', () async {
    transport.responses.addAll([
      _response([_message(1, 'old'), _message(2, 'middle'), _message(3, 'newest')], 3, hasMore: true),
      _response([_message(1, 'old'), _message(2, 'middle')], 2, hasMore: false),
    ]);
    final sync = RemoteChatSync(
      transport: transport,
      epoch: epoch,
      store: store,
      firstScreenLimit: 1,
      onState: (state, {required stale}) =>
          events.add('${state.cursor}|${stale ? 'stale' : 'fresh'}|${state.items.map((item) => item.id).join(',')}'),
    );
    await sync.start();
    expect(events, ['3|fresh|msg:3']);
    expect(store.loadState(epoch)!.oldestSeq, 3);
    expect(await sync.loadOlder(), isTrue);
    expect(transport.calls.last['beforeSeq'], 3);
    expect(events.last, '3|fresh|msg:1,msg:2,msg:3');
    sync.dispose();
  });
}
