/// Durable log cache used by the transition client (raw events + cursor).
///
/// This is deliberately separate from [SyncTranscriptStore]: the transition
/// version keeps [ChatTranscript]'s existing folding contract, so it persists
/// the raw durable events that reducer already consumes. The row is keyed by
/// host and session and carries the composite epoch string for validation.
library;

import 'package:sqlite3/sqlite3.dart';

final class CachedTranscriptLog {
  const CachedTranscriptLog({
    required this.hostKey,
    required this.sessionId,
    required this.epoch,
    required this.cursor,
    required this.hasMore,
    required this.headerJson,
    required this.projectionsJson,
    required this.eventsJson,
    required this.updatedAt,
  });

  final String hostKey;
  final String sessionId;
  final String epoch;
  final int cursor;
  final bool hasMore;
  final String headerJson;
  final String projectionsJson;
  final String eventsJson;
  final int updatedAt;
}

/// SQLite table `transcript_logs(hostKey, sessionId, epoch, cursor, hasMore,
/// headerJson, projectionsJson, eventsJson, updatedAt)`.
final class TranscriptLogStore {
  TranscriptLogStore(this._db) {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS transcript_logs (
        hostKey TEXT NOT NULL,
        sessionId TEXT NOT NULL,
        epoch TEXT NOT NULL,
        cursor INTEGER NOT NULL,
        hasMore INTEGER NOT NULL,
        headerJson TEXT NOT NULL,
        projectionsJson TEXT NOT NULL,
        eventsJson TEXT NOT NULL,
        updatedAt INTEGER NOT NULL,
        PRIMARY KEY (hostKey, sessionId)
      );
      CREATE INDEX IF NOT EXISTS transcript_logs_updated_at
        ON transcript_logs (updatedAt);
    ''');
  }

  /// Bump when the cached event wire shape changes; older rows are discarded.
  static const int schemaVersion = 1;
  final Database _db;

  CachedTranscriptLog? load(String hostKey, String sessionId, {String? epoch}) {
    final rows = _db.select(
      'SELECT hostKey, sessionId, epoch, cursor, hasMore, headerJson, '
      'projectionsJson, eventsJson, updatedAt FROM transcript_logs '
      'WHERE hostKey = ? AND sessionId = ?',
      [hostKey, sessionId],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final record = CachedTranscriptLog(
      hostKey: row['hostKey'] as String,
      sessionId: row['sessionId'] as String,
      epoch: row['epoch'] as String,
      cursor: row['cursor'] as int,
      hasMore: (row['hasMore'] as int) != 0,
      headerJson: row['headerJson'] as String,
      projectionsJson: row['projectionsJson'] as String,
      eventsJson: row['eventsJson'] as String,
      updatedAt: row['updatedAt'] as int,
    );
    if (epoch != null && record.epoch != epoch) {
      delete(hostKey, sessionId);
      return null;
    }
    return record;
  }

  void save(CachedTranscriptLog record) {
    if (record.cursor < -1) {
      throw RangeError('cached transcript cursor must be >= -1');
    }
    _db.execute(
      'INSERT INTO transcript_logs (hostKey, sessionId, epoch, cursor, hasMore, '
      'headerJson, projectionsJson, eventsJson, updatedAt) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(hostKey, sessionId) DO UPDATE SET '
      'epoch = excluded.epoch, cursor = excluded.cursor, '
      'hasMore = excluded.hasMore, headerJson = excluded.headerJson, '
      'projectionsJson = excluded.projectionsJson, '
      'eventsJson = excluded.eventsJson, updatedAt = excluded.updatedAt',
      [
        record.hostKey,
        record.sessionId,
        record.epoch,
        record.cursor,
        record.hasMore ? 1 : 0,
        record.headerJson,
        record.projectionsJson,
        record.eventsJson,
        record.updatedAt,
      ],
    );
  }

  void delete(String hostKey, String sessionId) {
    _db.execute(
      'DELETE FROM transcript_logs WHERE hostKey = ? AND sessionId = ?',
      [hostKey, sessionId],
    );
  }

  int deleteHost(String hostKey) {
    final before = _count();
    _db.execute('DELETE FROM transcript_logs WHERE hostKey = ?', [hostKey]);
    return before - _count();
  }

  int deleteSession(String sessionId) {
    final before = _count();
    _db.execute('DELETE FROM transcript_logs WHERE sessionId = ?', [sessionId]);
    return before - _count();
  }

  /// Called when the cached wire schema changes.
  int clear() {
    final before = _count();
    _db.execute('DELETE FROM transcript_logs');
    return before;
  }

  /// Keep the most recently updated [maxEntries] sessions.
  int prune(int maxEntries) {
    final keep = maxEntries < 0 ? 0 : maxEntries;
    final before = _count();
    if (keep == 0) {
      _db.execute('DELETE FROM transcript_logs');
      return before;
    }
    _db.execute(
      'DELETE FROM transcript_logs WHERE rowid IN ('
      'SELECT rowid FROM transcript_logs ORDER BY updatedAt DESC, rowid DESC '
      'LIMIT -1 OFFSET ?)',
      [keep],
    );
    return before - _count();
  }

  int _count() =>
      (_db.select('SELECT COUNT(*) AS n FROM transcript_logs').first['n'] as int);

  void close() => _db.close();
}
