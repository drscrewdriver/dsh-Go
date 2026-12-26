import 'package:dsh_client/dsh_client.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

SessionSyncEpoch epoch({String host = 'h', String session = 's', String instance = 'i'}) =>
    SessionSyncEpoch(hostId: host, sessionId: session, instanceId: instance);

MobileMessagesResponse messages({
  List<Map<String, Object?>> items = const [],
  List<Map<String, Object?>> toolResults = const [],
  int lastSeq = -1,
  int? oldestSeq,
  bool hasMore = false,
  bool resyncRequired = false,
}) => MobileMessagesResponse.fromJson({
  'items': items,
  'toolResults': toolResults,
  'lastSeq': lastSeq,
  'oldestSeq': ?oldestSeq,
  'hasMore': hasMore,
  'resyncRequired': resyncRequired,
});

Map<String, Object?> msg(int seq, String text, {String role = 'assistant'}) => {
  'id': 'msg:$seq',
  'kind': 'message',
  'seq': seq,
  'revisionSeq': seq,
  'role': role,
  'text': text,
};

Map<String, Object?> toolRow(String callId, {int seq = 2, String state = 'running'}) => {
  'id': 'tool:$callId',
  'kind': 'tool',
  'seq': seq,
  'revisionSeq': seq,
  'tool': {'callId': callId, 'name': 'read', 'state': state},
};

Map<String, Object?> patch(
  String callId, {
  String state = 'succeeded',
  int resultSeq = 3,
  String? output,
  String? itemId,
}) => {
  'callId': callId,
  'itemId': itemId ?? 'tool:$callId',
  'state': state,
  'resultSeq': resultSeq,
  'revisionSeq': resultSeq,
  'output': ?output,
};

final class _FakeMobileTransport implements MobileSyncTransport {
  final calls = <Map<String, Object?>>[];
  final streamCalls = <Map<String, Object?>>[];
  final frames = <Map<String, Object?>>[];
  final responses = <MobileMessagesResponse>[];

  @override
  Future<MobileMessagesResponse> fetchMessages(
    SessionSyncEpoch epoch, {
    int? afterSeq,
    int? beforeSeq,
    int? limit,
    bool thin = false,
  }) async {
    calls.add({
      'afterSeq': afterSeq,
      'beforeSeq': beforeSeq,
      'limit': limit,
      'thin': thin,
    });
    if (responses.isEmpty) throw StateError('unexpected messages request');
    return responses.removeAt(0);
  }

  @override
  Stream<Map<String, Object?>> openStream(
    SessionSyncEpoch epoch, {
    String? lastEventId,
  }) async* {
    streamCalls.add({
      'sessionId': epoch.sessionId,
      'lastEventId': lastEventId,
    });
    for (final frame in frames) {
      yield frame;
    }
  }
}

void main() {
  group('SessionSyncEngine', () {
    test('snapshot replaces rows, advances cursor and carries tool bodies', () {
      final engine = SessionSyncEngine(epoch());
      final state = engine.applySnapshot(
        epoch(),
        messages(
          items: [msg(1, 'hi'), toolRow('c1')],
          toolResults: [patch('c1', output: 'file body')],
          lastSeq: 3,
          oldestSeq: 0,
          hasMore: true,
        ),
      );
      expect(state.cursor, 3);
      expect(state.items.map((i) => i.id), ['msg:1', 'tool:c1']);
      expect(state.items.last.raw['tool'], {
        'callId': 'c1',
        'name': 'read',
        'state': 'succeeded',
        'output': 'file body',
      });
      expect(state.stale, isFalse);
      expect(state.needsResync, isFalse);
    });

    test('increment applies contiguous new rows structurally by id and ignores duplicates', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(
        epoch(),
        messages(items: [msg(1, 'a'), toolRow('c1', seq: 2)], lastSeq: 2),
      );
      final structural = {
        'id': 'compaction:c1',
        'kind': 'compaction',
        'seq': 0,
        'revisionSeq': 4,
        'structural': true,
        'compaction': {'compactionId': 'c1', 'state': 'running'},
      };
      final applied = engine.applyIncrement(
        messages(
          items: [msg(3, 'b'), structural],
          toolResults: [patch('c1', state: 'succeeded', resultSeq: 4)],
          lastSeq: 4,
        ),
      );
      expect(applied.effect, SyncEffect.applied);
      expect(applied.state.cursor, 4);
      // Structural rows keep their original seq and sort where that seq sits.
      expect(applied.state.items.map((i) => i.id), [
        'compaction:c1',
        'msg:1',
        'tool:c1',
        'msg:3',
      ]);
      final tool = applied.state.items.singleWhere((i) => i.id == 'tool:c1');
      expect((tool.raw['tool']! as Map)['state'], 'succeeded');
      expect((tool.raw['tool']! as Map).containsKey('output'), isFalse);

      final duplicate = engine.applyIncrement(
        messages(items: [msg(4, 'stale')], lastSeq: 4),
      );
      expect(duplicate.effect, SyncEffect.ignored);
      expect(duplicate.state.cursor, 4);
      expect(duplicate.state.items.any((i) => i.id == 'msg:4'), isFalse);
    });

    test('increment reports a gap before cursor+1 without moving cursor or items', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1));
      final result = engine.applyIncrement(
        messages(items: [msg(5, 'late')], lastSeq: 5),
      );
      expect(result.effect, SyncEffect.backfillRequired);
      expect(result.state.cursor, 1);
      expect(result.state.gapAtSeq, 2);
      expect(result.state.needsBackfill, isTrue);
      expect(result.state.stale, isTrue);
      expect(result.state.items.map((i) => i.id), ['msg:1']);
    });

    test('resyncRequired keeps cursor and rows and blocks later increments', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1));
      final resync = engine.applyIncrement(
        messages(items: [msg(9, 'partial')], lastSeq: 1, resyncRequired: true),
      );
      expect(resync.effect, SyncEffect.resyncRequired);
      expect(resync.state.cursor, 1);
      expect(resync.state.items.map((i) => i.id), ['msg:1']);
      expect(resync.state.needsResync, isTrue);
      expect(resync.state.stale, isTrue);

      final blocked = engine.applyIncrement(messages(items: [msg(2, 'b')], lastSeq: 2));
      expect(blocked.effect, SyncEffect.resyncRequired);
      expect(blocked.state.cursor, 1);

      final snapshot = engine.applySnapshot(
        epoch(),
        messages(items: [msg(1, 'a'), msg(2, 'b'), msg(3, 'c')], lastSeq: 3),
      );
      expect(snapshot.needsResync, isFalse);
      expect(snapshot.cursor, 3);
    });

    test('durable events drop old seq, apply cursor+1 and hold a hole for backfill', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1));
      expect(engine.applyDurableEvent(1).effect, SyncEffect.ignored);
      final applied = engine.applyDurableEvent(2);
      expect(applied.effect, SyncEffect.applied);
      expect(applied.state.cursor, 2);

      final hole = engine.applyDurableEvent(4);
      expect(hole.effect, SyncEffect.backfillRequired);
      expect(hole.state.cursor, 2);
      expect(hole.state.gapAtSeq, 3);
      expect(hole.state.needsBackfill, isTrue);

      final filled = engine.applyDurableEvent(3);
      expect(filled.effect, SyncEffect.applied);
      expect(filled.state.cursor, 3);
      expect(filled.state.needsBackfill, isFalse);
    });

    test('draft chunks never move the cursor and dropped drafts never resync', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1));
      engine.applyDraftText('hel');
      final afterDrop = engine.noteDroppedDraft();
      expect(afterDrop.cursor, 1);
      expect(afterDrop.draft, 'hel');
      expect(afterDrop.needsResync, isFalse);
      expect(afterDrop.droppedDrafts, 1);
      expect(sessionLastEventId(afterDrop), 's:1');
      engine.applyDraftText('lo');
      expect(engine.state.draft, 'hello');
      expect(engine.state.cursor, 1);
    });

    test('terminal assistant/message replaces the draft and advances cursor', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1));
      engine.applyDraftText('partial draft');
      final result = engine.applyDurableEvent(
        2,
        event: {
          'type': 'assistant/message',
          'seq': 2,
          'data': {
            'turn': 1,
            'step': 2,
            'message': {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': 'complete answer'},
              ],
            },
          },
        },
      );
      expect(result.effect, SyncEffect.applied);
      expect(result.state.cursor, 2);
      expect(result.state.draft, isEmpty);
      expect(result.state.items.last.id, 'msg:2');
      expect(result.state.items.last.raw['text'], 'complete answer');
    });

    test('same-epoch snapshot preserves draft; changing epoch resets client identity state', () {
      final engine = SessionSyncEngine(epoch());
      engine.applySnapshot(epoch(), messages(lastSeq: 1));
      engine.applyDraftText('draft');
      engine.noteDroppedDraft();
      final same = engine.applySnapshot(epoch(), messages(lastSeq: 2));
      expect(same.draft, 'draft');
      expect(same.droppedDrafts, 1);
      final other = engine.applySnapshot(epoch(instance: 'j'), messages(lastSeq: 3));
      expect(other.draft, isEmpty);
      expect(other.droppedDrafts, 0);
      expect(other.cursor, 3);
    });

    test('Last-Event-ID is derived from durable cursor and snapshot clears resync', () {
      final engine = SessionSyncEngine(epoch());
      expect(sessionLastEventId(engine.state), isNull);
      engine.applySnapshot(epoch(), messages(lastSeq: 7));
      expect(sessionLastEventId(engine.state), 's:7');
      final resync = engine.applyIncrement(messages(lastSeq: 7, resyncRequired: true));
      expect(resync.effect, SyncEffect.resyncRequired);
      expect(sessionLastEventId(engine.state), 's:7');
      engine.applySnapshot(epoch(), messages(lastSeq: 11));
      expect(sessionLastEventId(engine.state), 's:11');
      expect(engine.state.needsResync, isFalse);
    });
  });

  group('SyncTranscriptStore', () {
    late SyncTranscriptStore store;
    setUp(() => store = SyncTranscriptStore(sqlite3.openInMemory()));
    tearDown(() => store.close());

    test('round-trips cursor and rows and loads as stale first-screen state', () {
      final engine = SessionSyncEngine(epoch());
      final state = engine.applySnapshot(
        epoch(),
        messages(items: [msg(1, 'hello'), toolRow('c1')], lastSeq: 2, hasMore: true),
      );
      store.saveState(state, nowMs: 100);
      final record = store.load('h', 's')!;
      expect(record.cursor, 2);
      expect(record.epoch, epoch().key);
      expect(record.itemsJson, contains('msg:1'));
      expect(record.updatedAt, 100);

      final warm = store.loadState(epoch())!;
      expect(warm.stale, isTrue);
      expect(warm.cursor, 2);
      expect(warm.items.map((i) => i.id), ['msg:1', 'tool:c1']);
      expect(sessionLastEventId(warm), 's:2');
    });

    test('epoch mismatch invalidates cached row and returns null', () {
      final state = SessionSyncEngine(epoch()).applySnapshot(epoch(), messages(lastSeq: 2));
      store.saveState(state, nowMs: 1);
      expect(store.loadState(epoch(instance: 'other')), isNull);
      expect(store.load('h', 's'), isNull);
    });

    test('corrupt JSON invalidates the row instead of throwing', () {
      store.save(
        const TranscriptRecord(
          hostId: 'h',
          sessionId: 's',
          epoch: 'not-checked-here',
          cursor: 1,
          itemsJson: '{',
          updatedAt: 1,
        ),
      );
      final state = store.loadState(
        const SessionSyncEpoch(hostId: 'h', sessionId: 's', instanceId: 'i'),
      );
      expect(state, isNull);
      expect(store.load('h', 's'), isNull);
    });

    test('rejects cursors below -1', () {
      expect(
        () => store.save(
          const TranscriptRecord(
            hostId: 'h',
            sessionId: 's',
            epoch: 'e',
            cursor: -2,
            itemsJson: '[]',
            updatedAt: 1,
          ),
        ),
        throwsRangeError,
      );
    });

    test('invalidates by host, session and schema as well as LRU pruning', () {
      void put(String host, String session, int updatedAt) => store.save(
        TranscriptRecord(
          hostId: host,
          sessionId: session,
          epoch: 'e',
          cursor: 1,
          itemsJson: '[]',
          updatedAt: updatedAt,
        ),
      );

      put('h1', 's1', 10);
      put('h2', 's1', 20);
      put('h2', 's2', 30);
      expect(store.prune(2), 1);
      expect(store.load('h1', 's1'), isNull);
      expect(store.load('h2', 's1'), isNotNull);
      expect(store.load('h2', 's2'), isNotNull);

      expect(store.deleteHost('h2'), 2);
      put('h1', 's1', 40);
      put('h1', 's2', 50);
      expect(store.deleteSession('s1'), 1);
      expect(store.load('h1', 's2'), isNotNull);
      expect(store.clear(), 1);
      expect(store.prune(0), 0);
    });
  });

  group('SessionSyncSession', () {
    late SyncTranscriptStore store;
    late _FakeMobileTransport transport;
    setUp(() {
      store = SyncTranscriptStore(sqlite3.openInMemory());
      transport = _FakeMobileTransport();
    });
    tearDown(() => store.close());

    test('warm cache paints immediately, then refresh sends afterSeq=cursor', () async {
      final engine = SessionSyncEngine(epoch());
      final cached = engine.applySnapshot(
        epoch(),
        messages(items: [msg(1, 'a'), msg(2, 'b')], lastSeq: 2, hasMore: true),
      );
      store.saveState(cached, nowMs: 10);
      final session = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      expect(session.hasFirstScreen, isTrue);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:2']);
      expect(session.state.stale, isTrue);
      expect(session.lastEventId, 's:2');
      expect(transport.calls, isEmpty);

      transport.responses.add(
        messages(items: [msg(3, 'c'), msg(4, 'd')], lastSeq: 4),
      );
      final result = await session.refresh();
      expect(result.effect, SyncEffect.applied);
      expect(transport.calls.single['afterSeq'], 2);
      expect(session.state.stale, isFalse);
      expect(session.state.cursor, 4);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:2', 'msg:3', 'msg:4']);
      expect(store.loadState(epoch())!.cursor, 4);
    });

    test('cold first screen loads latest N and scroll loads beforeSeq=oldestSeq', () async {
      final session = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      expect(session.hasFirstScreen, isFalse);
      expect(session.lastEventId, isNull);
      transport.responses.add(
        messages(items: [msg(10, 'ten'), msg(11, 'eleven')], lastSeq: 11, hasMore: true),
      );
      await session.refresh(limit: 2);
      expect(transport.calls.single['afterSeq'], isNull);
      expect(transport.calls.single['limit'], 2);
      expect(session.state.hasMore, isTrue);
      expect(session.state.oldestSeq, 10);

      transport.responses.add(
        messages(items: [msg(8, 'eight'), msg(9, 'nine')], lastSeq: 9, hasMore: false),
      );
      final older = await session.loadOlder(limit: 2);
      expect(older.effect, SyncEffect.applied);
      expect(transport.calls.last['beforeSeq'], 10);
      expect(session.state.cursor, 11);
      expect(session.state.items.map((i) => i.id), ['msg:8', 'msg:9', 'msg:10', 'msg:11']);
      expect(session.state.hasMore, isFalse);
      final none = await session.loadOlder();
      expect(none.effect, SyncEffect.ignored);
    });

    test('resyncRequired keeps old cursor for header then snapshot replaces it', () async {
      final engine = SessionSyncEngine(epoch());
      store.saveState(
        engine.applySnapshot(epoch(), messages(items: [msg(1, 'a')], lastSeq: 1)),
      );
      final session = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      transport.responses.add(messages(lastSeq: 1, resyncRequired: true));
      transport.responses.add(
        messages(items: [msg(1, 'a'), msg(2, 'b')], lastSeq: 2),
      );
      final result = await session.refresh();
      expect(result.effect, SyncEffect.applied);
      expect(transport.calls, hasLength(2));
      expect(transport.calls[0]['afterSeq'], 1);
      expect(transport.calls[1]['afterSeq'], isNull);
      expect(session.state.cursor, 2);
      expect(session.state.needsResync, isFalse);
      expect(session.state.stale, isFalse);
    });

    test('reconnect passes Last-Event-ID, dropped drafts stay local and hole backfills', () async {
      final engine = SessionSyncEngine(epoch());
      store.saveState(
        engine.applySnapshot(epoch(), messages(items: [msg(1, 'a'), msg(2, 'b')], lastSeq: 2)),
      );
      final session = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      transport.frames.addAll([
        {'type': 'draft', 'text': 'partial'},
        {'type': 'draft', 'drop': true},
        {
          'type': 'event',
          'event': {
            'type': 'assistant/message',
            'seq': 4,
            'time': 1,
            'data': {
              'turn': 1,
              'step': 1,
              'message': {
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': 'final body'},
                ],
              },
            },
          },
        },
      ]);
      transport.responses.add(
        messages(
          items: [msg(3, 'c'), msg(4, 'final body')],
          lastSeq: 4,
        ),
      );
      final seen = await session.connect().toList();
      expect(seen, hasLength(3));
      expect(transport.streamCalls.single['lastEventId'], 's:2');
      expect(session.state.cursor, 4);
      expect(session.state.droppedDrafts, 1);
      expect(session.state.draft, isEmpty);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:2', 'msg:3', 'msg:4']);
      expect(transport.calls.single['afterSeq'], 2);
    });

    test('mobile/messages frames apply snapshot, increment and resyncRequired fallback', () async {
      final session = SessionSyncSession.open(epoch: epoch(), transport: transport, store: store);
      await session.handleStreamFrame({
        'type': 'mobile/messages',
        'response': messages(items: [msg(1, 'a'), msg(2, 'b')], lastSeq: 2),
      });
      expect(session.state.cursor, 2);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:2']);
      expect(session.state.stale, isFalse);
      expect(store.loadState(epoch())!.cursor, 2);
      expect(transport.calls, isEmpty);

      await session.handleStreamFrame({
        'type': 'mobile/messages',
        'response': messages(items: [msg(2, 'b'), msg(3, 'c')], lastSeq: 3),
      });
      expect(session.state.cursor, 3);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:2', 'msg:3']);
      expect(transport.calls, isEmpty);

      transport.responses.add(messages(items: [msg(1, 'a'), msg(5, 'e')], lastSeq: 5, hasMore: false));
      await session.handleStreamFrame({
        'type': 'mobile/messages',
        'response': messages(lastSeq: 3, resyncRequired: true),
      });
      expect(transport.calls, hasLength(1));
      expect(transport.calls.single['afterSeq'], isNull);
      expect(session.state.cursor, 5);
      expect(session.state.needsResync, isFalse);
      expect(session.state.items.map((i) => i.id), ['msg:1', 'msg:5']);
    });

    test('host switch, deletion, schema change and epoch change start empty', () async {
      final engine = SessionSyncEngine(epoch());
      final state = engine.applySnapshot(
        epoch(),
        messages(items: [msg(1, 'a')], lastSeq: 1),
      );
      store.saveState(state);

      final switched = SessionSyncSession.open(
        epoch: epoch(host: 'other-host'),
        transport: transport,
        store: store,
      );
      expect(switched.hasFirstScreen, isFalse);

      store.delete('h', 's');
      final deleted = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      expect(deleted.hasFirstScreen, isFalse);

      store.saveState(state);
      expect(store.clear(), 1);
      final schemaBumped = SessionSyncSession.open(
        epoch: epoch(),
        transport: transport,
        store: store,
      );
      expect(schemaBumped.hasFirstScreen, isFalse);
    });
  });
}
