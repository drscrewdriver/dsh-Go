import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late TranscriptLogStore store;

  setUp(() {
    db = sqlite3.openInMemory();
    store = TranscriptLogStore(db);
  });

  tearDown(() {
    db.dispose();
  });

  CachedTranscriptLog record({
    String host = 'host:a',
    String session = 's1',
    String epoch = 'e1',
    int cursor = 4,
    int updatedAt = 100,
  }) => CachedTranscriptLog(
    hostKey: host,
    sessionId: session,
    epoch: epoch,
    cursor: cursor,
    hasMore: true,
    headerJson: '{"id":"$session"}',
    projectionsJson: '{"asOfSeq":1,"values":{}}',
    eventsJson: '[{"seq":4,"type":"assistant/message"}]',
    updatedAt: updatedAt,
  );

  test('round-trips raw durable events and cursor', () {
    store.save(record());
    final loaded = store.load('host:a', 's1', epoch: 'e1')!;
    expect(loaded.cursor, 4);
    expect(loaded.hasMore, isTrue);
    expect(loaded.headerJson, contains('"s1"'));
    expect(loaded.eventsJson, contains('assistant/message'));
  });

  test('rejects an epoch change and removes the stale row', () {
    store.save(record());
    expect(store.load('host:a', 's1', epoch: 'e2'), isNull);
    expect(store.load('host:a', 's1'), isNull);
  });

  test('isolates host/session keys and invalidates by host or session', () {
    store.save(record(host: 'host:a', session: 's1'));
    store.save(record(host: 'host:b', session: 's1'));
    store.save(record(host: 'host:a', session: 's2'));
    expect(store.load('host:a', 's1'), isNotNull);
    expect(store.deleteHost('host:a'), 2);
    expect(store.load('host:a', 's1'), isNull);
    expect(store.load('host:b', 's1'), isNotNull);
    expect(store.deleteSession('s1'), 1);
    expect(store.load('host:b', 's1'), isNull);
  });

  test('prunes LRU rows most recently updated first', () {
    store.save(record(session: 'old', updatedAt: 1));
    store.save(record(session: 'mid', updatedAt: 2));
    store.save(record(session: 'new', updatedAt: 3));
    expect(store.prune(2), 1);
    expect(store.load('host:a', 'old'), isNull);
    expect(store.load('host:a', 'mid'), isNotNull);
    expect(store.load('host:a', 'new'), isNotNull);
  });

  test('schema bump clearing removes every cached transcript', () {
    store.save(record());
    expect(store.clear(), 1);
    expect(store.load('host:a', 's1'), isNull);
  });

  test('wire round-trip restores ChatTranscript without network', () {
    final wire = [
      {
        'type': 'user/message',
        'seq': 0,
        'time': 1,
        'data': {
          'role': 'user',
          'source': {'kind': 'user'},
          'content': [
            {'type': 'text', 'text': 'hello'},
          ],
        },
      },
      {
        'type': 'assistant/message',
        'seq': 1,
        'time': 2,
        'data': {
          'turn': 0,
          'step': 0,
          'message': {
            'role': 'assistant',
            'content': [
              {'type': 'text', 'text': 'world'},
            ],
          },
        },
      },
    ];
    final events = [for (final raw in wire) SessionLogEvent.fromJson(raw)];
    final reencoded = [for (final event in events) event.toWireJson()];
    expect(jsonDecode(jsonEncode(reencoded)), wire);
    final restored = [for (final raw in reencoded) SessionLogEvent.fromJson(raw)];
    final transcript = ChatTranscript();
    transcript.restoreCached(
      header: SessionHeader(
        id: 's1',
        version: 4,
        createdAt: overriddenTime,
        isSeeded: false,
      ),
      projections: SessionProjections.empty,
      cursor: 1,
      hasMore: true,
      events: restored,
    );
    expect(transcript.cursor, 1);
    expect(transcript.hasMoreHistory, isTrue);
    expect(transcript.items.whereType<UserChatItem>().single.text, 'hello');
    expect(transcript.items.whereType<AssistantChatItem>().single.text, 'world');
  });
}

final overriddenTime = DateTime.fromMillisecondsSinceEpoch(0);
