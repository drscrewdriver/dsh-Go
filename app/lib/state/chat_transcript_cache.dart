import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

/// Transition-version transcript cache: raw durable events plus cursor.
///
/// Folding stays in [ChatTranscript] (the pre-existing contract). Only the
/// durable log, header, projections and cursor are persisted; live drafts,
/// approvals and questions are replayed by the next watch generation.
final class ChatTranscriptCache {
  ChatTranscriptCache(this._store);

  final TranscriptLogStore _store;

  static const String clientEpoch = 'dsh-go-transition-v1';

  /// Host identity participates so changing active host cannot read another
  /// host's cached conversation under the same session id.
  static String hostKeyFor(String encodedHost) => 'host:$encodedHost';

  static String epochFor(String encodedHost, String sessionId) =>
      jsonEncode([clientEpoch, hostKeyFor(encodedHost), sessionId]);

  CachedTranscriptLog? load(String encodedHost, String sessionId) {
    final hostKey = hostKeyFor(encodedHost);
    final raw = _store.load(hostKey, sessionId, epoch: epochFor(encodedHost, sessionId));
    if (raw == null) return null;
    try {
      final events = jsonDecode(raw.eventsJson);
      final header = jsonDecode(raw.headerJson);
      final projections = jsonDecode(raw.projectionsJson);
      if (events is! List || header is! Map || projections is! Map) {
        _store.delete(hostKey, sessionId);
        return null;
      }
    } on FormatException {
      // Corrupt cache is invalidated rather than painted half-way.
      _store.delete(hostKey, sessionId);
      return null;
    }
    return raw;
  }

  void save({
    required String encodedHost,
    required String sessionId,
    required SessionHeader header,
    required SessionProjections projections,
    required int cursor,
    required bool hasMore,
    required Iterable<SessionLogEvent> events,
    int? nowMs,
  }) {
    final hostKey = hostKeyFor(encodedHost);
    _store.save(
      CachedTranscriptLog(
        hostKey: hostKey,
        sessionId: sessionId,
        epoch: epochFor(encodedHost, sessionId),
        cursor: cursor,
        hasMore: hasMore,
        headerJson: jsonEncode(header.toJson()),
        projectionsJson: jsonEncode({
          'asOfSeq': projections.asOfSeq,
          'values': projections.values,
        }),
        eventsJson: jsonEncode([
          for (final event in events) event.toWireJson(),
        ]),
        updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
    // LRU bound: keep the 30 most recently touched conversations.
    _store.prune(30);
  }

  void deleteSession(String sessionId) => _store.deleteSession(sessionId);

  void deleteHost(String encodedHost) => _store.deleteHost(hostKeyFor(encodedHost));

  /// Schema changes bump [clientEpoch] (and/or [TranscriptLogStore.schemaVersion]),
  /// so every old row is rejected; clearing reclaims its disk immediately.
  void clear() => _store.clear();

  void close() => _store.close();
}

Future<ChatTranscriptCache> _openCache() async {
  final directory = await getApplicationSupportDirectory();
  final db = sqlite3.open('${directory.path}/chat-transcripts.sqlite');
  return ChatTranscriptCache(TranscriptLogStore(db));
}

/// One lazily-opened SQLite cache for the app process.
final chatTranscriptCacheProvider = FutureProvider<ChatTranscriptCache>((ref) async {
  final cache = await _openCache();
  ref.onDispose(cache.close);
  return cache;
});
