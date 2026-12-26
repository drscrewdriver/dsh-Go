import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart' show SessionProjections, SessionSummary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hosts_state.dart';
import 'session_attention_state.dart' show DrawerSeen;

/// Rows persisted for the drawer's syncing fallback. Only the first screen is
/// kept: enough to paint something readable while a 200+ session host answers.
const int sessionShortListLimit = 24;
const String sessionShortCacheKey = 'drawer_session_short_list_v1';
const int _maxScopes = 32;
const int _maxTitleChars = 512;

String sessionShortHostKey(HostRef host) => '${host.kind.name}:${host.id}';
String sessionShortWorkspaceKey(String? selectedWorkspaceId) =>
    selectedWorkspaceId == null ? 'all' : 'workspace:$selectedWorkspaceId';

/// Why a cached session belongs in the weak-network first screen. The screen
/// has room for only a few rows; active, completed-unread and brand-new
/// conversations must not disappear behind older read history.
enum ShadowPriority { running, unreadCompleted, newSession, recent }

ShadowPriority shadowPriorityOf(SessionSummary s, {required DrawerSeen seen, String? currentSessionId}) {
  if (s.running) return ShadowPriority.running;
  if (seen.loaded &&
      seen.baseline != null &&
      s.sessionId != currentSessionId &&
      s.updatedAt.millisecondsSinceEpoch > seen.seenOf(s.sessionId)) {
    return ShadowPriority.unreadCompleted;
  }
  if (s.blank) return ShadowPriority.newSession;
  return ShadowPriority.recent;
}

/// Stable priority order for the shadow first screen: running, completed
/// unread, new blank sessions, then newest activity. Returns at most [limit]
/// rows and never mutates [sessions].
List<SessionSummary> prioritizeShadowRows(
  Iterable<SessionSummary> sessions, {
  required int limit,
  DrawerSeen seen = const DrawerSeen(),
  String? currentSessionId,
}) {
  if (limit <= 0) return const [];
  final ranked = [
    for (final s in sessions) (row: s, rank: shadowPriorityOf(s, seen: seen, currentSessionId: currentSessionId)),
  ];
  ranked.sort((a, b) {
    final byRank = a.rank.index.compareTo(b.rank.index);
    if (byRank != 0) return byRank;
    final byTime = b.row.updatedAt.compareTo(a.row.updatedAt);
    if (byTime != 0) return byTime;
    return a.row.sessionId.compareTo(b.row.sessionId);
  });
  return List.unmodifiable([for (final entry in ranked.take(limit)) entry.row]);
}

String? _boundedTitle(String? title) {
  if (title == null || title.length <= _maxTitleChars) return title;
  return title.substring(0, _maxTitleChars);
}

Map<String, Object?> encodeShortSessionRow(SessionSummary s) => {
  'id': s.sessionId,
  'title': _boundedTitle(s.title),
  'updatedAt': s.updatedAt.millisecondsSinceEpoch,
  'running': s.running,
  'blank': s.blank,
  'agentAvailable': s.agentAvailable,
  'origin': s.origin,
};

/// Strict display-only decoding. Any malformed row rejects the whole short
/// list so a damaged cache falls back to the normal loading placeholder.
List<SessionSummary> decodeShortSessionRows(Object? raw) {
  if (raw is! List || raw.length > sessionShortListLimit) {
    throw const FormatException('invalid short session rows');
  }
  final rows = <SessionSummary>[];
  final ids = <String>{};
  for (final item in raw) {
    if (item is! Map) throw const FormatException('invalid short session row');
    final id = item['id'];
    final title = item['title'];
    final updatedAt = item['updatedAt'];
    final running = item['running'];
    final blank = item['blank'];
    final agentAvailable = item['agentAvailable'];
    final origin = item['origin'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 256 ||
        title is! String? ||
        (title != null && title.length > _maxTitleChars) ||
        updatedAt is! int ||
        updatedAt < 0 ||
        running is! bool ||
        blank is! bool ||
        agentAvailable is! bool ||
        origin is! String? ||
        (origin != null && origin.length > 128) ||
        !ids.add(id)) {
      throw const FormatException('invalid short session row');
    }
    rows.add(
      SessionSummary(
        sessionId: id,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAt),
        running: running,
        blank: blank,
        agentAvailable: agentAvailable,
        origin: origin,
        projections: SessionProjections(-1, title == null ? const {} : {'title': title}),
      ),
    );
  }
  return List.unmodifiable(rows);
}

class SessionShortCacheEntry {
  const SessionShortCacheEntry({required this.savedAt, required this.rows});
  final DateTime savedAt;
  final List<SessionSummary> rows;
}

/// A small JSON map in shared preferences, partitioned by stable host identity
/// and real workspace id. It never stores cwd, message text, or host raw data.
class SessionShortCacheStore {
  SessionShortCacheStore(this._prefs, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final SharedPreferences _prefs;
  final DateTime Function() _now;

  Map<String, Map<String, Map<String, Object?>>> _loadHosts() {
    final raw = _prefs.getString(sessionShortCacheKey);
    if (raw == null) return {};
    try {
      final root = jsonDecode(raw);
      if (root is! Map || root['version'] != 1 || root['hosts'] is! Map) return {};
      final hosts = <String, Map<String, Map<String, Object?>>>{};
      for (final host in (root['hosts'] as Map).entries) {
        if (host.key is! String || host.value is! Map) continue;
        final scopes = <String, Map<String, Object?>>{};
        for (final scope in (host.value as Map).entries) {
          if (scope.key is! String || scope.value is! Map) continue;
          final body = scope.value as Map;
          final savedAt = body['savedAt'];
          final rowsRaw = body['rows'];
          if (savedAt is! int || savedAt < 0) continue;
          try {
            final rows = decodeShortSessionRows(rowsRaw);
            if (rows.isEmpty) continue;
            scopes[scope.key as String] = {
              'savedAt': savedAt,
              'rows': [for (final row in rows) encodeShortSessionRow(row)],
            };
          } on FormatException {
            continue;
          }
        }
        if (scopes.isNotEmpty) hosts[host.key as String] = scopes;
      }
      return hosts;
    } on FormatException {
      return {};
    }
  }

  SessionShortCacheEntry? read(String hostKey, String workspaceKey) {
    final entry = _loadHosts()[hostKey]?[workspaceKey];
    if (entry == null) return null;
    try {
      final rows = decodeShortSessionRows(entry['rows']);
      if (rows.isEmpty) return null;
      return SessionShortCacheEntry(savedAt: DateTime.fromMillisecondsSinceEpoch(entry['savedAt']! as int), rows: rows);
    } on FormatException {
      return null;
    }
  }

  Future<void> write({
    required String hostKey,
    required String workspaceKey,
    required List<SessionSummary> sessions,
  }) async {
    final rows = sessions.take(sessionShortListLimit).toList(growable: false);
    final hosts = _loadHosts();
    final scopes = hosts.putIfAbsent(hostKey, () => <String, Map<String, Object?>>{});
    if (rows.isEmpty) {
      scopes.remove(workspaceKey);
      if (scopes.isEmpty) hosts.remove(hostKey);
    } else {
      scopes[workspaceKey] = {
        'savedAt': _now().millisecondsSinceEpoch,
        'rows': [for (final row in rows) encodeShortSessionRow(row)],
      };
    }
    final all = [
      for (final host in hosts.entries)
        for (final scope in host.value.entries)
          (hostKey: host.key, workspaceKey: scope.key, savedAt: scope.value['savedAt']! as int),
    ]..sort((a, b) => b.savedAt.compareTo(a.savedAt));
    for (final old in all.skip(_maxScopes)) {
      final scopesForHost = hosts[old.hostKey];
      scopesForHost?.remove(old.workspaceKey);
      if (scopesForHost != null && scopesForHost.isEmpty) hosts.remove(old.hostKey);
    }
    await _prefs.setString(sessionShortCacheKey, jsonEncode({'version': 1, 'hosts': hosts}));
  }

  Future<void> clear() async {
    await _prefs.remove(sessionShortCacheKey);
  }
}

/// Serializes writes and skips rebuilds that carry the same first screen.
class SessionShortCacheWriter {
  SessionShortCacheWriter(this._store);
  final Future<SessionShortCacheStore> _store;
  Future<void> _tail = Future.value();
  String? _last;

  Future<void> remember({
    required String hostKey,
    required String workspaceKey,
    required List<SessionSummary> sessions,
    DrawerSeen seen = const DrawerSeen(),
    String? currentSessionId,
  }) {
    final rows = prioritizeShadowRows(
      sessions,
      limit: sessionShortListLimit,
      seen: seen,
      currentSessionId: currentSessionId,
    );
    final signature = jsonEncode({
      'hostKey': hostKey,
      'workspaceKey': workspaceKey,
      'rows': [for (final row in rows) encodeShortSessionRow(row)],
    });
    if (_last == signature) return Future.value();
    _last = signature;
    return _tail = _tail.then((_) async {
      try {
        final store = await _store;
        await store.write(hostKey: hostKey, workspaceKey: workspaceKey, sessions: rows);
      } catch (_) {
        _last = null;
      }
    });
  }
}

final sessionShortCacheProvider = FutureProvider<SessionShortCacheStore>((ref) async {
  return SessionShortCacheStore(await SharedPreferences.getInstance());
});
final sessionShortCacheWriterProvider = Provider<SessionShortCacheWriter>((ref) {
  return SessionShortCacheWriter(ref.watch(sessionShortCacheProvider.future));
});
