/// Mobile incremental-sync state machine and transcript cache for dsh-go.
///
/// This layer is deliberately independent of Flutter and of the wire framing:
/// the adapter (`dsh-go-mobile-adapter`) supplies [MobileMessagesResponse]
/// envelopes, while [ChatTranscript] remains the renderer. Cursors are per
/// `(hostId, sessionId, instanceId)` and never advance on unsequenced drafts.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

/// Cache identity. `instanceId` is local to the client/adapter connection and
/// is never part of DS Harness Remote protocol v1.
final class SessionSyncEpoch {
  const SessionSyncEpoch({
    required this.hostId,
    required this.sessionId,
    required this.instanceId,
  });

  final String hostId;
  final String sessionId;
  final String instanceId;

  String get key => jsonEncode([hostId, sessionId, instanceId]);

  @override
  bool operator ==(Object other) =>
      other is SessionSyncEpoch &&
      other.hostId == hostId &&
      other.sessionId == sessionId &&
      other.instanceId == instanceId;

  @override
  int get hashCode => Object.hash(hostId, sessionId, instanceId);
}

final class SyncToolPatch {
  const SyncToolPatch({
    required this.callId,
    required this.itemId,
    required this.state,
    required this.resultSeq,
    required this.revisionSeq,
    this.output,
  });

  factory SyncToolPatch.fromJson(Map<String, Object?> json) => SyncToolPatch(
    callId: json['callId'] as String? ?? '',
    itemId: json['itemId'] as String? ?? '',
    state: json['state'] as String? ?? 'succeeded',
    resultSeq: (json['resultSeq'] as num?)?.toInt() ?? -1,
    revisionSeq: (json['revisionSeq'] as num?)?.toInt() ?? -1,
    output: json['output'] as String?,
  );

  final String callId;
  final String itemId;
  final String state;
  final int resultSeq;
  final int revisionSeq;

  /// Present on snapshots/history pages; increment patches carry state only.
  final String? output;

  Map<String, Object?> toJson() => {
    'callId': callId,
    'itemId': itemId,
    'state': state,
    'resultSeq': resultSeq,
    'revisionSeq': revisionSeq,
    if (output != null) 'output': output,
  };
}

/// One adapter display row. The map stays open for forward-compatible fields.
final class SyncDisplayItem {
  SyncDisplayItem(Map<String, Object?> json)
    : raw = Map<String, Object?>.from(json);

  factory SyncDisplayItem.fromJson(Map<String, Object?> json) => SyncDisplayItem(json);

  final Map<String, Object?> raw;

  String get id => raw['id'] as String? ?? '';
  String get kind => raw['kind'] as String? ?? 'message';
  int get seq => (raw['seq'] as num?)?.toInt() ?? -1;
  int get revisionSeq => (raw['revisionSeq'] as num?)?.toInt() ?? seq;
  bool get structural => raw['structural'] == true;

  SyncDisplayItem copy() => SyncDisplayItem(raw);

  Map<String, Object?> toJson() => Map<String, Object?>.from(raw);
}

final class MobileMessagesResponse {
  const MobileMessagesResponse({
    required this.items,
    required this.lastSeq,
    required this.hasMore,
    this.oldestSeq,
    this.resyncRequired = false,
    this.toolResults = const [],
  });

  factory MobileMessagesResponse.fromJson(Map<String, Object?> json) => MobileMessagesResponse(
    items: [
      for (final raw in json['items'] as List? ?? const [])
        if (raw is Map) SyncDisplayItem.fromJson(Map<String, Object?>.from(raw)),
    ],
    lastSeq: (json['lastSeq'] as num?)?.toInt() ?? -1,
    hasMore: json['hasMore'] == true,
    oldestSeq: (json['oldestSeq'] as num?)?.toInt(),
    resyncRequired: json['resyncRequired'] == true,
    toolResults: [
      for (final raw in json['toolResults'] as List? ?? const [])
        if (raw is Map) SyncToolPatch.fromJson(Map<String, Object?>.from(raw)),
    ],
  );

  final List<SyncDisplayItem> items;
  final int lastSeq;
  final bool hasMore;
  final int? oldestSeq;
  final bool resyncRequired;
  final List<SyncToolPatch> toolResults;
}

enum SyncEffect { applied, ignored, backfillRequired, resyncRequired }

final class SyncApplyResult {
  const SyncApplyResult(this.state, this.effect);
  final SessionSyncState state;
  final SyncEffect effect;
}

/// Immutable snapshot of one session's client-side sync state.
final class SessionSyncState {
  const SessionSyncState({
    required this.epoch,
    this.cursor = -1,
    this.items = const [],
    this.stale = true,
    this.needsResync = false,
    this.needsBackfill = false,
    this.hasMore = false,
    this.draft = '',
    this.droppedDrafts = 0,
    this.gapAtSeq,
  });

  final SessionSyncEpoch epoch;

  /// Highest durable seq applied, `-1` before any snapshot.
  final int cursor;
  final List<SyncDisplayItem> items;

  /// True while showing a persisted cache not yet revalidated.
  final bool stale;

  /// A server snapshot is required; no increment may be applied meanwhile.
  final bool needsResync;

  /// A durable gap must be filled from history/afterSeq before continuing.
  final bool needsBackfill;
  final int? gapAtSeq;

  /// Older durable history exists before the first item; load with beforeSeq.
  final bool hasMore;

  /// Unsequenced live assistant text. Never moves [cursor].
  final String draft;

  /// Number of unsequenced drafts dropped under backpressure.
  final int droppedDrafts;

  /// Oldest display row seq, used as `beforeSeq` for scrolling older history.
  int? get oldestSeq {
    int? oldest;
    for (final item in items) {
      if (item.seq >= 0 && (oldest == null || item.seq < oldest)) oldest = item.seq;
    }
    return oldest;
  }

  SessionSyncState copyWith({
    List<SyncDisplayItem>? items,
    int? cursor,
    bool? stale,
    bool? needsResync,
    bool? needsBackfill,
    bool? hasMore,
    String? draft,
    int? droppedDrafts,
    int? gapAtSeq,
    bool clearGap = false,
  }) => SessionSyncState(
    epoch: epoch,
    cursor: cursor ?? this.cursor,
    items: items ?? this.items,
    stale: stale ?? this.stale,
    needsResync: needsResync ?? this.needsResync,
    needsBackfill: needsBackfill ?? this.needsBackfill,
    hasMore: hasMore ?? this.hasMore,
    draft: draft ?? this.draft,
    droppedDrafts: droppedDrafts ?? this.droppedDrafts,
    gapAtSeq: clearGap ? null : gapAtSeq ?? this.gapAtSeq,
  );
}

/// Resume cursor formatted as the adapter's `Last-Event-ID` value.
/// Absent until at least one durable event has been applied.
String? sessionLastEventId(SessionSyncState state) =>
    state.cursor >= 0 ? '${state.epoch.sessionId}:${state.cursor}' : null;

List<SyncDisplayItem> _applyPatches(
  List<SyncDisplayItem> items,
  List<SyncToolPatch> patches,
) {
  if (patches.isEmpty) return [for (final item in items) item.copy()];
  return [
    for (final item in items)
      () {
        final next = item.copy();
        if (next.kind == 'tool') {
          final tool = Map<String, Object?>.from(next.raw['tool'] as Map? ?? const {});
          final callId = tool['callId'] as String?;
          for (final patch in patches) {
            if (callId != patch.callId && next.id != patch.itemId) continue;
            tool['state'] = patch.state;
            if (patch.output != null) tool['output'] = patch.output;
          }
          next.raw['tool'] = tool;
        }
        return next;
      }(),
  ];
}

/// Client-side durable/draft synchronization rules.
final class SessionSyncEngine {
  SessionSyncState _state;
  SessionSyncEngine(SessionSyncEpoch epoch) : _state = SessionSyncState(epoch: epoch);

  SessionSyncState get state => _state;

  /// Seed from a verified same-epoch cache without pretending it was
  /// revalidated; the loaded state stays stale until refresh/stream lands.
  void restoreCache(SessionSyncState cached) {
    if (cached.epoch != _state.epoch) {
      throw ArgumentError('cache epoch does not match engine epoch');
    }
    _state = cached;
  }

  /// Replace state from an authoritative snapshot. On an epoch change the
  /// previous draft and drop counter belong to the old identity and are lost.
  SessionSyncState applySnapshot(SessionSyncEpoch epoch, MobileMessagesResponse response) {
    final same = _state.epoch == epoch;
    final base = List<SyncDisplayItem>.from(response.items);
    final cleaned = _applyPatches(base, response.toolResults).toList()
      ..sort((a, b) => a.seq.compareTo(b.seq));
    _state = SessionSyncState(
      epoch: epoch,
      cursor: response.lastSeq,
      items: cleaned,
      stale: false,
      needsResync: false,
      needsBackfill: false,
      hasMore: response.hasMore,
      draft: same ? _state.draft : '',
      droppedDrafts: same ? _state.droppedDrafts : 0,
    );
    return _state;
  }

  /// Apply one batch from `session/messages?afterSeq=cursor`.
  ///
  /// Structural rows are replaced by id even when their row seq predates the
  /// cursor. A non-structural new row before the cursor is a duplicate and is
  /// dropped. If the first unseen durable row lies beyond `cursor + 1`, the
  /// batch is held back as `backfillRequired` so history can fill the hole.
  SyncApplyResult applyIncrement(MobileMessagesResponse response) {
    if (response.resyncRequired) {
      _state = _state.copyWith(needsResync: true, stale: true);
      return SyncApplyResult(_state, SyncEffect.resyncRequired);
    }
    if (_state.needsResync) {
      return SyncApplyResult(_state, SyncEffect.resyncRequired);
    }
    if (response.lastSeq <= _state.cursor) {
      return SyncApplyResult(_state, SyncEffect.ignored);
    }

    // First pass only inspects ordering; nothing is mutated on a gap.
    int? firstNewSeq;
    for (final item in response.items) {
      final known = _state.items.any((existing) => existing.id == item.id);
      if (known || item.structural) continue;
      if (item.seq <= _state.cursor) continue;
      if (item.seq > response.lastSeq) continue;
      if (firstNewSeq == null || item.seq < firstNewSeq) firstNewSeq = item.seq;
    }
    if (firstNewSeq != null && firstNewSeq > _state.cursor + 1) {
      _state = _state.copyWith(
        needsBackfill: true,
        stale: true,
        gapAtSeq: _state.cursor + 1,
      );
      return SyncApplyResult(_state, SyncEffect.backfillRequired);
    }

    final byId = {for (final item in _state.items) item.id: item.copy()};
    for (final raw in response.items) {
      final item = raw.copy();
      if (byId.containsKey(item.id) || item.structural) {
        byId[item.id] = item;
        continue;
      }
      if (item.seq <= _state.cursor) continue;
      if (item.seq > response.lastSeq) continue;
      byId[item.id] = item;
    }
    final merged = byId.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
    final patched = _applyPatches(merged, response.toolResults);
    final durableAssistantLanded = response.items.any(
      (item) =>
          item.kind == 'message' &&
          item.raw['role'] == 'assistant' &&
          item.seq > _state.cursor,
    );
    _state = _state.copyWith(
      items: patched,
      cursor: response.lastSeq,
      stale: false,
      needsBackfill: false,
      draft: durableAssistantLanded ? '' : _state.draft,
      clearGap: true,
    );
    return SyncApplyResult(_state, SyncEffect.applied);
  }

  /// Prepend one older page. Cursor and existing rows stay untouched.
  SyncApplyResult applyHistory(MobileMessagesResponse response) {
    if (_state.needsResync) {
      return SyncApplyResult(_state, SyncEffect.resyncRequired);
    }
    final byId = {for (final item in _state.items) item.id: item};
    final oldest = _state.oldestSeq;
    var added = 0;
    for (final raw in response.items) {
      if (byId.containsKey(raw.id)) continue;
      if (oldest != null && raw.seq >= oldest) continue;
      byId[raw.id] = raw.copy();
      added++;
    }
    final merged = byId.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
    final patched = _applyPatches(merged, response.toolResults);
    _state = _state.copyWith(items: patched, hasMore: response.hasMore);
    return SyncApplyResult(_state, added == 0 ? SyncEffect.ignored : SyncEffect.applied);
  }

  /// Apply one durable event seq. Contiguous events advance; duplicates drop;
  /// a hole asks for backfill and leaves the cursor untouched.
  SyncApplyResult applyDurableEvent(int seq, {Map<String, Object?>? event}) {
    if (!_state.needsResync && seq <= _state.cursor) {
      return SyncApplyResult(_state, SyncEffect.ignored);
    }
    if (_state.needsResync) {
      return SyncApplyResult(_state, SyncEffect.resyncRequired);
    }
    if (seq > _state.cursor + 1) {
      _state = _state.copyWith(
        needsBackfill: true,
        stale: true,
        gapAtSeq: _state.cursor + 1,
      );
      return SyncApplyResult(_state, SyncEffect.backfillRequired);
    }
    var items = _state.items;
    var draft = _state.draft;
    final type = event?['type'] as String?;
    if (type == 'assistant/message' || event == null) {
      final id = 'msg:$seq';
      final row = _messageRow(seq, event ?? const {});
      items = [
        for (final item in items)
          if (item.id != id) item,
        row,
      ]..sort((a, b) => a.seq.compareTo(b.seq));
      if (type == 'assistant/message') draft = '';
    }
    _state = _state.copyWith(
      items: items,
      cursor: seq,
      draft: draft,
      stale: false,
      needsBackfill: false,
      clearGap: true,
    );
    return SyncApplyResult(_state, SyncEffect.applied);
  }

  SyncDisplayItem _messageRow(int seq, Map<String, Object?> event) {
    final data = Map<String, Object?>.from(event['data'] as Map? ?? const {});
    final message = Map<String, Object?>.from(data['message'] as Map? ?? const {});
    final content = message['content'];
    final text = content is String
        ? content
        : content is List
        ? content
              .map((block) {
                if (block is Map && block['type'] == 'text') return block['text']?.toString() ?? '';
                return '';
              })
              .join('\n')
              .trim()
        : '';
    return SyncDisplayItem({
      'id': 'msg:$seq',
      'kind': 'message',
      'seq': seq,
      'revisionSeq': seq,
      'role': 'assistant',
      if (data['turn'] is num) 'turn': (data['turn'] as num).toInt(),
      if (data['step'] is num) 'step': (data['step'] as num).toInt(),
      'text': text,
    });
  }

  SessionSyncState applyDraftText(String text, {bool replace = false}) {
    if (_state.needsResync) return _state;
    _state = _state.copyWith(draft: replace ? text : '${_state.draft}$text');
    return _state;
  }

  /// Backpressure dropped an unsequenced chunk. This is accounted for only;
  /// it never advances the cursor or asks for a resync.
  SessionSyncState noteDroppedDraft() {
    _state = _state.copyWith(droppedDrafts: _state.droppedDrafts + 1);
    return _state;
  }

  SessionSyncState requestResync() {
    _state = _state.copyWith(needsResync: true, stale: true);
    return _state;
  }
}

final class TranscriptRecord {
  const TranscriptRecord({
    required this.hostId,
    required this.sessionId,
    required this.epoch,
    required this.cursor,
    required this.itemsJson,
    required this.updatedAt,
  });

  final String hostId;
  final String sessionId;
  final String epoch;
  final int cursor;
  final String itemsJson;
  final int updatedAt;
}

/// SQLite-backed transcript cache keyed by `(hostId, sessionId)`.
final class SyncTranscriptStore {
  SyncTranscriptStore(this._db) {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS transcripts (
        hostId TEXT NOT NULL,
        sessionId TEXT NOT NULL,
        epoch TEXT NOT NULL,
        cursor INTEGER NOT NULL,
        itemsJson TEXT NOT NULL,
        updatedAt INTEGER NOT NULL,
        PRIMARY KEY (hostId, sessionId)
      );
      CREATE INDEX IF NOT EXISTS transcripts_updated_at ON transcripts (updatedAt);
      PRAGMA user_version = $schemaVersion;
    ''');
  }

  static const int schemaVersion = 1;
  final Database _db;

  TranscriptRecord? load(String hostId, String sessionId) {
    final rows = _db.select(
      'SELECT hostId, sessionId, epoch, cursor, itemsJson, updatedAt '
      'FROM transcripts WHERE hostId = ? AND sessionId = ?',
      [hostId, sessionId],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return TranscriptRecord(
      hostId: row['hostId'] as String,
      sessionId: row['sessionId'] as String,
      epoch: row['epoch'] as String,
      cursor: row['cursor'] as int,
      itemsJson: row['itemsJson'] as String,
      updatedAt: row['updatedAt'] as int,
    );
  }

  void save(TranscriptRecord record) {
    if (record.cursor < -1) throw RangeError('transcript cursor must be >= -1');
    _db.execute(
      'INSERT INTO transcripts (hostId, sessionId, epoch, cursor, itemsJson, updatedAt) '
      'VALUES (?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(hostId, sessionId) DO UPDATE SET '
      'epoch = excluded.epoch, cursor = excluded.cursor, '
      'itemsJson = excluded.itemsJson, updatedAt = excluded.updatedAt',
      [
        record.hostId,
        record.sessionId,
        record.epoch,
        record.cursor,
        record.itemsJson,
        record.updatedAt,
      ],
    );
  }

  void delete(String hostId, String sessionId) {
    _db.execute(
      'DELETE FROM transcripts WHERE hostId = ? AND sessionId = ?',
      [hostId, sessionId],
    );
  }

  int deleteHost(String hostId) {
    final before = _count();
    _db.execute('DELETE FROM transcripts WHERE hostId = ?', [hostId]);
    return before - _count();
  }

  int deleteSession(String sessionId) {
    final before = _count();
    _db.execute('DELETE FROM transcripts WHERE sessionId = ?', [sessionId]);
    return before - _count();
  }

  /// Remove all rows; used when the local schema version changes.
  int clear() {
    final before = _count();
    _db.execute('DELETE FROM transcripts');
    return before;
  }

  /// Keep the most recently updated [maxEntries] rows, oldest evicted.
  int prune(int maxEntries) {
    final keep = maxEntries < 0 ? 0 : maxEntries;
    final before = _count();
    if (keep == 0) {
      _db.execute('DELETE FROM transcripts');
      return before;
    }
    _db.execute(
      'DELETE FROM transcripts WHERE rowid IN ('
      'SELECT rowid FROM transcripts ORDER BY updatedAt DESC, rowid DESC '
      'LIMIT -1 OFFSET ?)',
      [keep],
    );
    return before - _count();
  }

  int _count() => (_db.select('SELECT COUNT(*) AS n FROM transcripts').first['n'] as int);

  /// Persist after a durable state change (write-behind). Never call for an
  /// unsequenced draft chunk.
  void saveState(SessionSyncState state, {int? nowMs}) {
    save(
      TranscriptRecord(
        hostId: state.epoch.hostId,
        sessionId: state.epoch.sessionId,
        epoch: state.epoch.key,
        cursor: state.cursor,
        itemsJson: jsonEncode([for (final item in state.items) item.toJson()]),
        updatedAt: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }

  /// Load a warm first screen. A different epoch or corrupt JSON invalidates
  /// the row instead of presenting stale state from another identity.
  SessionSyncState? loadState(SessionSyncEpoch epoch) {
    final record = load(epoch.hostId, epoch.sessionId);
    if (record == null) return null;
    if (record.epoch != epoch.key) {
      delete(epoch.hostId, epoch.sessionId);
      return null;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(record.itemsJson);
    } on FormatException {
      delete(epoch.hostId, epoch.sessionId);
      return null;
    }
    if (decoded is! List) {
      delete(epoch.hostId, epoch.sessionId);
      return null;
    }
    final items = <SyncDisplayItem>[];
    for (final raw in decoded) {
      if (raw is! Map) {
        delete(epoch.hostId, epoch.sessionId);
        return null;
      }
      items.add(SyncDisplayItem.fromJson(Map<String, Object?>.from(raw)));
    }
    return SessionSyncState(
      epoch: epoch,
      cursor: record.cursor,
      items: items,
      stale: true,
      needsResync: false,
      needsBackfill: false,
      hasMore: true,
      draft: '',
      droppedDrafts: 0,
    );
  }

  void close() => _db.close();
}

/// Transport face used by [SessionSyncSession]. The real implementation binds
/// this to the host adapter: messages over
/// `/api/mobile/v1/session/messages` and an SSE stream with `Last-Event-ID`.
abstract interface class MobileSyncTransport {
  Future<MobileMessagesResponse> fetchMessages(
    SessionSyncEpoch epoch, {
    int? afterSeq,
    int? beforeSeq,
    int? limit,
    bool thin,
  });

  /// Opens the resumable stream. [lastEventId] is `<sessionId>:<cursor>`.
  Stream<Map<String, Object?>> openStream(
    SessionSyncEpoch epoch, {
    String? lastEventId,
  });
}

/// Client-side session coordinator: warm first screen, incremental refresh,
/// resumable stream, gap fill and older-history paging.
///
/// No network work happens in the constructor, so a cached transcript can be
/// rendered immediately while the stream reconnects in the background.
final class SessionSyncSession {
  SessionSyncSession._(this.epoch, this._transport, this._store, this._engine);

  /// Restore a cached first screen if its epoch matches; otherwise start fresh.
  static SessionSyncSession open({
    required SessionSyncEpoch epoch,
    required MobileSyncTransport transport,
    required SyncTranscriptStore store,
  }) {
    final cached = store.loadState(epoch);
    final engine = SessionSyncEngine(epoch);
    if (cached != null) {
      engine.restoreCache(cached);
    }
    return SessionSyncSession._(epoch, transport, store, engine);
  }

  final SessionSyncEpoch epoch;
  final MobileSyncTransport _transport;
  final SyncTranscriptStore _store;
  final SessionSyncEngine _engine;

  SessionSyncState get state => _engine.state;

  /// Whether there is something to paint before the network answers.
  bool get hasFirstScreen => state.items.isNotEmpty || state.cursor >= 0;

  /// Value for the next `Last-Event-ID` header. Absent before any cursor.
  String? get lastEventId => sessionLastEventId(state);

  void _persist() => _store.saveState(state);

  /// Refresh from the adapter. Warm cache asks for `afterSeq=cursor`; cold
  /// starts with the latest snapshot. A server `resyncRequired` falls back to
  /// an authoritative snapshot instead of accepting a partial increment.
  Future<SyncApplyResult> refresh({int limit = 50}) async {
    if (state.needsResync || state.cursor < 0) {
      return resyncSnapshot(limit: limit);
    }
    var response = await _transport.fetchMessages(
      epoch,
      afterSeq: state.cursor,
      limit: limit,
    );
    var result = _engine.applyIncrement(response);
    if (result.effect == SyncEffect.backfillRequired) {
      // The adapter reported a gap before the first new row; re-read from the
      // old cursor. If it still cannot cover it, the snapshot is authoritative.
      response = await _transport.fetchMessages(
        epoch,
        afterSeq: state.cursor,
        limit: limit,
      );
      result = _engine.applyIncrement(response);
    }
    if (result.effect == SyncEffect.applied || result.effect == SyncEffect.ignored) {
      _persist();
      return result;
    }
    return resyncSnapshot(limit: limit);
  }

  /// Pull the authoritative snapshot and replace cache/cursor atomically.
  Future<SyncApplyResult> resyncSnapshot({int limit = 50}) async {
    final response = await _transport.fetchMessages(epoch, limit: limit);
    _engine.applySnapshot(epoch, response);
    _persist();
    return SyncApplyResult(state, SyncEffect.applied);
  }

  /// Keep only the newest [maxRows] display rows at the bottom of the view.
  /// The cursor and epoch stay untouched; the dropped older rows remain
  /// reachable through `loadOlder()` (beforeSeq from the oldest kept row).
  void trimToFirstScreen(int maxRows) {
    if (maxRows <= 0) return;
    final current = _engine.state;
    if (current.items.length <= maxRows) return;
    final kept = current.items.sublist(current.items.length - maxRows);
    _engine._state = current.copyWith(items: kept, hasMore: true);
    _persist();
  }

  /// Scroll-to-top history request: `beforeSeq=oldestSeq`.
  Future<SyncApplyResult> loadOlder({int limit = 50}) async {
    final oldest = state.oldestSeq;
    if (oldest == null || !state.hasMore || state.needsResync) {
      return SyncApplyResult(state, SyncEffect.ignored);
    }
    final response = await _transport.fetchMessages(
      epoch,
      beforeSeq: oldest,
      limit: limit,
    );
    final result = _engine.applyHistory(response);
    if (result.effect == SyncEffect.applied) _persist();
    return result;
  }

  /// Open the resumable stream with the current cursor as `Last-Event-ID`.
  Stream<Map<String, Object?>> connect() async* {
    final frames = _transport.openStream(epoch, lastEventId: lastEventId);
    await for (final frame in frames) {
      await handleStreamFrame(frame);
      yield frame;
    }
  }

  /// Apply one stream frame. Resync requests fall back to a snapshot; durable
  /// events that leave a hole trigger history backfill. Unsequenced drafts
  /// never move the cursor.
  Future<void> handleStreamFrame(Map<String, Object?> frame) async {
    if (frame['type'] == 'session/resync-required' || frame['resyncRequired'] == true) {
      _engine.requestResync();
      await resyncSnapshot();
      return;
    }
    if (frame['type'] == 'mobile/messages') {
      final response = frame['response'];
      if (response is! MobileMessagesResponse) {
        throw const FormatException('mobile/messages frame has no MobileMessagesResponse');
      }
      if (_engine.state.cursor < 0) {
        _engine.applySnapshot(epoch, response);
        _persist();
        return;
      }
      final result = _engine.applyIncrement(response);
      if (result.effect == SyncEffect.applied || result.effect == SyncEffect.ignored) {
        _persist();
      } else {
        await resyncSnapshot();
      }
      return;
    }
    if (frame['type'] == 'draft') {
      if (frame['drop'] == true) {
        _engine.noteDroppedDraft();
      } else {
        _engine.applyDraftText(
          frame['text'] as String? ?? '',
          replace: frame['replace'] == true,
        );
      }
      return;
    }
    final event = frame['event'];
    final eventMap = event is Map ? Map<String, Object?>.from(event) : null;
    final seq = (eventMap?['seq'] as num?)?.toInt() ?? (frame['seq'] as num?)?.toInt();
    if (seq == null) return;
    final result = _engine.applyDurableEvent(seq, event: eventMap ?? frame);
    if (result.effect == SyncEffect.backfillRequired) {
      await refresh();
    } else if (result.effect == SyncEffect.applied) {
      _persist();
    }
  }
}
