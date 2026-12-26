import 'dart:convert';

import 'package:dsh_app/state/session_attention_state.dart';
import 'package:dsh_app/state/session_short_cache.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SessionSummary row(int i, {bool running = false, String? origin}) => SessionSummary(
  sessionId: 's$i',
  updatedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000 + i * 1000),
  running: running,
  blank: false,
  agentAvailable: true,
  origin: origin,
  projections: SessionProjections(1, {'title': 'Conversation $i'}),
  raw: const {'secret': 'must-not-persist'},
);

SessionSummary priorityRow(String id, {required int updatedMs, bool running = false, bool blank = false}) =>
    SessionSummary(
      sessionId: id,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
      running: running,
      blank: blank,
      agentAvailable: true,
      projections: SessionProjections(1, {'title': id}),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('persists only the first 24 display rows and round-trips display fields', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs, now: () => DateTime.fromMillisecondsSinceEpoch(42));
    final sessions = [for (var i = 0; i < 200; i++) row(i, running: i == 1, origin: i == 2 ? 'subagent' : null)];
    await store.write(hostKey: 'relay:h1', workspaceKey: 'all', sessions: sessions);
    final raw = prefs.getString(sessionShortCacheKey)!;
    expect(raw.contains('must-not-persist'), isFalse);
    expect(raw.contains('secret'), isFalse);
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final rows = ((decoded['hosts'] as Map)['relay:h1'] as Map)['all']['rows'] as List;
    expect(rows, hasLength(24));
    expect((rows.last as Map)['id'], 's23');
    final entry = store.read('relay:h1', 'all')!;
    expect(entry.savedAt.millisecondsSinceEpoch, 42);
    expect(entry.rows, hasLength(24));
    expect(entry.rows[1].running, isTrue);
    expect(entry.rows[2].origin, 'subagent');
    expect(entry.rows.first.title, 'Conversation 0');
    expect(entry.rows.first.agentAvailable, isTrue);
    expect(entry.rows.first.updatedAt.millisecondsSinceEpoch, 1700000000000);
    expect(entry.rows.first.raw, isEmpty);
  });

  test('isolates hosts and real workspace scopes and removes empty scopes', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'relay:a', workspaceKey: 'all', sessions: [row(1)]);
    await store.write(hostKey: 'relay:a', workspaceKey: 'workspace:ws1', sessions: [row(2)]);
    await store.write(hostKey: 'relay:b', workspaceKey: 'all', sessions: [row(3)]);
    await store.write(hostKey: 'relay:a', workspaceKey: 'workspace:ws1', sessions: [row(4)]);
    expect(store.read('relay:a', 'all')!.rows.single.sessionId, 's1');
    expect(store.read('relay:a', 'workspace:ws1')!.rows.single.sessionId, 's4');
    expect(store.read('relay:b', 'all')!.rows.single.sessionId, 's3');
    expect(store.read('relay:b', 'workspace:ws1'), isNull);
    await store.write(hostKey: 'relay:a', workspaceKey: 'workspace:ws1', sessions: const []);
    expect(store.read('relay:a', 'workspace:ws1'), isNull);
    expect(store.read('relay:a', 'all')!.rows.single.sessionId, 's1');
    expect(store.read('relay:b', 'all')!.rows.single.sessionId, 's3');
  });

  test('corrupt cache or malformed rows fall back to null and can be rewritten', () async {
    SharedPreferences.setMockInitialValues({sessionShortCacheKey: '{bad'});
    expect((await SharedPreferences.getInstance()).getString(sessionShortCacheKey), '{bad');
    expect(SessionShortCacheStore(await SharedPreferences.getInstance()).read('relay:a', 'all'), isNull);
    final bad = jsonEncode({
      'version': 1,
      'hosts': {
        'relay:a': {
          'all': {
            'savedAt': 1,
            'rows': [
              {
                'id': 's1',
                'title': 'ok',
                'updatedAt': 1,
                'running': true,
                'blank': false,
                'agentAvailable': true,
                'origin': null,
              },
              {'id': 's2', 'title': 'broken'},
            ],
          },
        },
      },
    });
    SharedPreferences.setMockInitialValues({sessionShortCacheKey: bad});
    final corrupt = SessionShortCacheStore(await SharedPreferences.getInstance());
    expect(corrupt.read('relay:a', 'all'), isNull);
    await corrupt.write(hostKey: 'relay:a', workspaceKey: 'all', sessions: [row(9)]);
    expect(corrupt.read('relay:a', 'all')!.rows.single.sessionId, 's9');
  });

  test('caps persisted scopes and keeps the newest writes', () async {
    final prefs = await SharedPreferences.getInstance();
    var clock = 0;
    final store = SessionShortCacheStore(prefs, now: () => DateTime.fromMillisecondsSinceEpoch(++clock));
    for (var i = 0; i < 40; i++) {
      await store.write(hostKey: 'relay:h', workspaceKey: 'workspace:w$i', sessions: [row(i)]);
    }
    expect(store.read('relay:h', 'workspace:w39')!.rows.single.sessionId, 's39');
    expect(store.read('relay:h', 'workspace:w0'), isNull);
    final decoded = jsonDecode(prefs.getString(sessionShortCacheKey)!) as Map<String, dynamic>;
    expect((((decoded['hosts'] as Map)['relay:h']) as Map).length, 32);
  });

  test('shadow priority selects older running/unread/new rows ahead of newer idle history', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    final writer = SessionShortCacheWriter(Future.value(store));
    const nowMs = 1000000000;
    final sessions = [
      for (var i = 0; i < 30; i++) priorityRow('idle$i', updatedMs: nowMs - i * 1000),
      priorityRow('run', updatedMs: nowMs - 900000, running: true),
      priorityRow('unread', updatedMs: nowMs - 800000),
      priorityRow('new', updatedMs: nowMs - 700000, blank: true),
    ];
    final seen = DrawerSeen(
      loaded: true,
      baseline: nowMs - 10000000,
      seen: {for (var i = 0; i < 30; i++) 'idle$i': nowMs, 'new': nowMs, 'run': nowMs},
    );
    await writer.remember(
      hostKey: 'relay:h',
      workspaceKey: 'all',
      sessions: sessions,
      seen: seen,
      currentSessionId: 'current',
    );
    final order = store.read('relay:h', 'all')!.rows.map((row) => row.sessionId).toList();
    expect(order, hasLength(sessionShortListLimit));
    expect(order.sublist(0, 3), ['run', 'unread', 'new']);
    expect(order.contains('idle29'), isFalse);
    final again = prioritizeShadowRows(sessions, limit: 4, seen: seen, currentSessionId: 'current');
    expect(again.map((row) => row.sessionId), ['run', 'unread', 'new', 'idle0']);
  });

  test('opening an unread conversation or the current session changes its rank safely', () async {
    const nowMs = 2000000000;
    final rows = [
      priorityRow('seenNewest', updatedMs: nowMs),
      priorityRow('unread', updatedMs: nowMs - 5000),
      priorityRow('blank', updatedMs: nowMs - 9000, blank: true),
    ];
    final seen = DrawerSeen(loaded: true, baseline: nowMs - 1000000, seen: {'seenNewest': nowMs, 'blank': nowMs});
    expect(prioritizeShadowRows(rows, limit: 3, seen: seen).map((r) => r.sessionId), ['unread', 'blank', 'seenNewest']);
    expect(prioritizeShadowRows(rows, limit: 3, seen: seen, currentSessionId: 'unread').map((r) => r.sessionId), [
      'blank',
      'seenNewest',
      'unread',
    ]);
    expect(prioritizeShadowRows(rows, limit: 0, seen: seen), isEmpty);
  });
}
