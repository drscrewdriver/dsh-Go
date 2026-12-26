/// Drives [SessionSyncSession] for a live remote chat: warm cache first, then
/// an authoritative snapshot, then a resumable cursor stream with reconnect.
library;

import 'dart:async';

import 'session_sync.dart';

/// Called after every applied cache/snapshot/increment/history state.
/// [stale] is true only for the unvalidated persisted warm cache.
typedef RemoteChatSyncListener = void Function(SessionSyncState state, {required bool stale});

final class RemoteChatSync {
  RemoteChatSync({
    required MobileSyncTransport transport,
    required SessionSyncEpoch epoch,
    required SyncTranscriptStore store,
    required this.onState,
    this.onError,
    this.firstScreenLimit = 12,
    this.pageLimit = 50,
    this.initialTimeout = const Duration(seconds: 12),
  }) : _session = SessionSyncSession.open(epoch: epoch, transport: transport, store: store);

  final RemoteChatSyncListener onState;
  final void Function(Object error)? onError;

  /// Rows fetched on a cold first screen or a fresh resync.
  final int firstScreenLimit;

  /// Rows fetched incrementally and when paging older history.
  final int pageLimit;

  /// The first network answer is bounded even when a carrier does not time
  /// out: weak-network cached screens must become readable, not spin forever.
  final Duration initialTimeout;
  final SessionSyncSession _session;
  bool _closed = false;
  bool _started = false;
  SessionSyncState? _lastEmitted;

  SessionSyncState get state => _session.state;

  void _emit({required bool stale, bool force = false}) {
    if (_closed) return;
    final state = _session.state;
    if (!force && identical(state, _lastEmitted)) return;
    _lastEmitted = state;
    onState(state, stale: stale);
  }

  /// Paint verified cache (if any), fetch the authoritative snapshot, then
  /// start following increments. Throws when the initial probe fails so the
  /// caller can fall back to the legacy watch without taking over items.
  Future<void> start() async {
    if (_started || _closed) return;
    _started = true;
    if (_session.hasFirstScreen) {
      // A restarted phone already has a cursor: paint its first screen from
      // cache, then ask only for rows after that cursor.
      _session.trimToFirstScreen(firstScreenLimit);
      _emit(stale: true);
      await _session.refresh(limit: pageLimit).timeout(initialTimeout);
      _session.trimToFirstScreen(firstScreenLimit);
    } else {
      // No cache: fetch only what the first phone screen can show. Older
      // rows stay behind beforeSeq until the user scrolls up.
      await _session.resyncSnapshot(limit: firstScreenLimit).timeout(initialTimeout);
      _session.trimToFirstScreen(firstScreenLimit);
    }
    if (_closed) return;
    _emit(stale: false);
    unawaited(_pump());
    await Future<void>.delayed(Duration.zero);
  }

  StreamSubscription<Map<String, Object?>>? _subscription;

  Future<void> _pump() async {
    var backoff = const Duration(milliseconds: 500);
    const maxBackoff = Duration(seconds: 10);
    while (!_closed) {
      final ended = Completer<void>();
      _subscription = _session.connect().listen(
        (frame) {
          if (_closed) return;
          backoff = const Duration(milliseconds: 500);
          _emit(stale: false, force: frame['type'] == 'mobile/connected');
        },
        onError: (Object error, StackTrace stack) {
          if (!ended.isCompleted) ended.completeError(error, stack);
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
        cancelOnError: true,
      );
      try {
        await ended.future;
      } catch (error) {
        if (_closed) return;
        onError?.call(error);
      } finally {
        final subscription = _subscription;
        _subscription = null;
        await subscription?.cancel();
      }
      if (_closed) return;
      await Future<void>.delayed(backoff);
      if (_closed) return;
      if (backoff < maxBackoff) {
        final doubled = backoff * 2;
        backoff = doubled > maxBackoff ? maxBackoff : doubled;
      }
    }
  }

  /// Manual resync from the UI. Returns whether a snapshot was applied.
  Future<bool> resync() async {
    if (_closed) return false;
    try {
      await _session.resyncSnapshot(limit: firstScreenLimit);
      _session.trimToFirstScreen(firstScreenLimit);
      _emit(stale: false);
      return true;
    } catch (error) {
      if (!_closed) onError?.call(error);
      return false;
    }
  }

  /// Pull one older history page; returns whether the visible rows changed.
  Future<bool> loadOlder() async {
    if (_closed) return false;
    try {
      final result = await _session.loadOlder(limit: pageLimit);
      if (result.effect == SyncEffect.applied) _emit(stale: false);
      return result.effect == SyncEffect.applied;
    } catch (error) {
      if (!_closed) onError?.call(error);
      return false;
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(subscription.cancel());
  }
}
