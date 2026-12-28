import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_remote/dsh_remote.dart' show RemoteTunnelCarrier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connection_state.dart';
import 'hosts_state.dart';

/// One progress-union board row rendered by the session extension panel.
final class ProgressPanelRow {
  const ProgressPanelRow({required this.title, required this.status});
  final String title;
  final String status;
}

/// One union-taskboard card, or one live/stalled lane row, rendered by the
/// host-level taskboard entry.
final class TaskboardPanelCard {
  const TaskboardPanelCard({
    required this.title,
    required this.stage,
    this.id,
    this.objective,
    this.sessionId,
    this.percent,
    this.laneState,
    this.staleMin = 0,
    this.planTitle,
    this.planSlug,
  });

  final String title;
  final String stage;
  final String? id;
  final String? objective;

  /// Set only for a lane row (`execution.sessions` / `parked.stalled`); a
  /// ledger card has no session id and must not be confused with a session.
  final String? sessionId;
  final int? percent;
  final String? laneState;
  final int staleMin;
  final String? planTitle;
  final String? planSlug;

  bool get isLaneRow => sessionId != null && sessionId!.isNotEmpty;

  TaskboardPanelCard copyWithStage(String nextStage) => TaskboardPanelCard(
    title: title,
    stage: nextStage,
    id: id,
    objective: objective,
    sessionId: sessionId,
    percent: percent,
    laneState: laneState,
    staleMin: staleMin,
    planTitle: planTitle,
    planSlug: planSlug,
  );
}

/// The five union-taskboard zones, in their desktop order.
enum TaskboardStage { requirements, plan, execution, parked, done }

TaskboardStage taskboardStageOf(TaskboardPanelCard card) => switch (card.stage.trim().toLowerCase()) {
  'plan' => TaskboardStage.plan,
  'execution' || 'doing' || 'running' || 'in_progress' => TaskboardStage.execution,
  'parked' || 'park' || 'interrupted' || 'paused' => TaskboardStage.parked,
  'done' || 'completed' => TaskboardStage.done,
  _ => TaskboardStage.requirements,
};

/// A session's progress snapshot. The message-stream cursor is untouched.
final class ExtensionDockSnapshot {
  const ExtensionDockSnapshot({
    this.sessionId = '',
    this.progressDone = 0,
    this.progressTotal = 0,
    this.progressPercent = 0,
    this.progressRows = const [],
  });

  final String sessionId;
  final int progressDone;
  final int progressTotal;
  final double progressPercent;
  final List<ProgressPanelRow> progressRows;

  bool get isEmpty => progressRows.isEmpty && progressTotal == 0;
}

int _intOf(Object? value) => value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;
double _doubleOf(Object? value) => value is num ? value.toDouble() : double.tryParse('${value ?? ''}') ?? 0;

ExtensionDockSnapshot parseProgressSnapshot(String sessionId, Object? json) {
  final root = json is Map ? Map<String, Object?>.from(json) : const <String, Object?>{};
  if (root['ok'] == false) return ExtensionDockSnapshot(sessionId: sessionId);
  final items = root['items'] is List ? root['items'] as List : const [];
  final rows = <ProgressPanelRow>[];
  var done = 0;
  for (final raw in items) {
    if (raw is! Map) continue;
    final status = '${raw['status'] ?? 'todo'}';
    final title = '${raw['title'] ?? raw['text'] ?? ''}'.trim();
    if (status == 'done') done++;
    if (title.isNotEmpty && status != 'done') {
      rows.add(ProgressPanelRow(title: title, status: status));
    }
  }
  final summary = root['summary'] is Map ? root['summary'] as Map : const {};
  final total = _intOf(summary['total'] ?? items.length);
  final summaryDone = _intOf(summary['done'] ?? done);
  final percent = _doubleOf(summary['percent'] ?? (total > 0 ? summaryDone * 100 / total : 0));
  return ExtensionDockSnapshot(
    sessionId: sessionId,
    progressDone: summaryDone,
    progressTotal: total,
    progressPercent: percent.clamp(0, 100),
    progressRows: rows.take(4).toList(growable: false),
  );
}

/// Upper bound protects the mobile process from a malformed unbounded reply.
const int maxTaskboardCards = 500;

int? _intOrNull(Object? value) {
  if (value is num) return value.round();
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    return int.tryParse(trimmed) ?? double.tryParse(trimmed)?.round();
  }
  return null;
}

/// Progress carried by a ledger card: the host's live session aggregate first
/// (what a running/parked task is currently at), then its parsed plan cache
/// (`tasks.md` done/total), then a direct numeric `percent` field.
int? _taskboardPercent(Map raw) {
  final sessionPercent = _intOrNull(raw['sessionPercent']);
  if (sessionPercent != null) return sessionPercent.clamp(0, 100);
  final plan = raw['plan'];
  if (plan is Map) {
    final total = _intOrNull(plan['tasksTotal']) ?? 0;
    final done = _intOrNull(plan['tasksDone']) ?? 0;
    if (total > 0) return (done * 100 / total).round().clamp(0, 100);
  }
  return _intOrNull(raw['percent'])?.clamp(0, 100);
}

TaskboardPanelCard? _parseTaskboardCard(Object? raw, {String? stageOverride}) {
  if (raw is! Map) return null;
  final title = '${raw['title'] ?? raw['name'] ?? raw['objective'] ?? ''}'.trim();
  if (title.isEmpty) return null;
  final stage = (stageOverride ?? '${raw['stage'] ?? raw['status'] ?? raw['column'] ?? ''}').trim();
  final id = raw['id'] is String ? raw['id'] as String : null;
  final objective = raw['objective'] is String ? raw['objective'] as String : null;
  return TaskboardPanelCard(
    id: id,
    title: title,
    stage: stage.isEmpty ? 'requirements' : stage,
    objective: objective,
    percent: _taskboardPercent(raw),
  );
}

/// Live sessions (execution) and non-running unfinished sessions (parked).
/// The host already partitions them; mobile only mirrors those projections,
/// so a stalled or running session never has to own a ledger card first.
void _appendLaneRows(List<TaskboardPanelCard> out, Set<String> seenSessions, List<dynamic> rows, String stage) {
  for (final raw in rows) {
    if (out.length >= maxTaskboardCards) break;
    if (raw is! Map) continue;
    final sessionId = '${raw['sessionId'] ?? ''}'.trim();
    if (sessionId.isEmpty || !seenSessions.add(sessionId)) continue;
    final objective = '${raw['objective'] ?? ''}'.trim();
    final planTitle = '${raw['planTitle'] ?? ''}'.trim();
    final planSlug = '${raw['planSlug'] ?? ''}'.trim();
    final step = '${raw['step'] ?? ''}'.trim();
    // The plan name is the row's identity; the initial goal objective is
    // only a fallback for sessions that have no plan at all.
    final title = planTitle.isNotEmpty
        ? planTitle
        : planSlug.isNotEmpty
        ? planSlug
        : objective.isNotEmpty
        ? objective
        : step.isNotEmpty
        ? step
        : sessionId.length > 8
        ? sessionId.substring(0, 8)
        : sessionId;
    out.add(
      TaskboardPanelCard(
        id: sessionId,
        sessionId: sessionId,
        title: title,
        stage: stage,
        objective: objective.isEmpty ? null : objective,
        percent: _intOrNull(raw['percent'])?.clamp(0, 100),
        laneState: '${raw['state'] ?? ''}'.trim(),
        staleMin: _intOf(raw['staleMin']),
        planTitle: planTitle.isEmpty ? null : planTitle,
        planSlug: planSlug.isEmpty ? null : planSlug,
      ),
    );
  }
}

List<TaskboardPanelCard> parseTaskboardState(Object? json) {
  final root = json is Map ? Map<String, Object?>.from(json) : const <String, Object?>{};
  final tasks = root['tasks'] is List ? root['tasks'] as List : const [];

  // The host's `stages.byStage` is authoritative: it already relocated a
  // parked card whose bound session is running back into execution.
  final stages = root['stages'];
  final byStage = stages is Map && stages['byStage'] is Map ? stages['byStage'] as Map : null;
  final moved = <String, String>{};
  const stageOrder = ['requirements', 'plan', 'execution', 'parked', 'done'];
  if (byStage != null) {
    for (final stage in stageOrder) {
      final list = byStage[stage];
      if (list is! List) continue;
      for (final raw in list) {
        if (raw is! Map) continue;
        final id = raw['id'];
        if (id is String && id.isNotEmpty) moved[id] = stage;
      }
    }
  }

  final cards = <TaskboardPanelCard>[];
  final emitted = <String>{};
  for (final raw in tasks) {
    if (cards.length >= maxTaskboardCards) break;
    final card = _parseTaskboardCard(raw);
    if (card == null) continue;
    final id = card.id;
    final relocated = id != null && moved.containsKey(id) && moved[id] != card.stage;
    final resolved = relocated ? card.copyWithStage(moved[id]!) : card;
    cards.add(resolved);
    if (id != null) emitted.add(id);
  }
  if (byStage != null && cards.length < maxTaskboardCards) {
    for (final stage in stageOrder) {
      final list = byStage[stage];
      if (list is! List) continue;
      for (final raw in list) {
        if (cards.length >= maxTaskboardCards) break;
        if (raw is! Map) continue;
        final id = raw['id'];
        if (id is String && id.isNotEmpty && emitted.contains(id)) continue;
        final extra = _parseTaskboardCard(raw, stageOverride: stage);
        if (extra == null) continue;
        cards.add(extra);
        if (id is String && id.isNotEmpty) emitted.add(id);
      }
    }
  }

  final laneRows = <TaskboardPanelCard>[];
  final seenSessions = <String>{};
  final execution = root['execution'];
  if (execution is Map && execution['sessions'] is List) {
    _appendLaneRows(laneRows, seenSessions, execution['sessions'] as List, 'execution');
  }
  final parked = root['parked'];
  if (parked is Map && parked['stalled'] is List) {
    _appendLaneRows(laneRows, seenSessions, parked['stalled'] as List, 'parked');
  }
  // Alternate host shape: stalled rows beside the execution lane.
  if (execution is Map && execution['stalled'] is List) {
    _appendLaneRows(laneRows, seenSessions, execution['stalled'] as List, 'parked');
  }
  if (laneRows.isEmpty) return cards;
  final combined = <TaskboardPanelCard>[...laneRows, ...cards];
  return combined.length > maxTaskboardCards ? combined.sublist(0, maxTaskboardCards) : combined;
}

typedef ExtensionDockFetch = Future<Object?> Function(String extension, String endpoint, Map<String, Object?> query);

/// Reads the session-scoped progress snapshot. It never consumes or advances
/// a taskboard cursor: the taskboard is host-instance state, not session state.
class ExtensionDockReader {
  ExtensionDockReader({required this.fetch});

  final ExtensionDockFetch fetch;

  Future<Object?> _safe(String extension, String endpoint, Map<String, Object?> query) async {
    try {
      return await fetch(extension, endpoint, query);
    } catch (_) {
      return null;
    }
  }

  Future<ExtensionDockSnapshot?> read(String sessionId) async {
    final progressJson = await _safe('progress', 'snapshot', {'sessionId': sessionId});
    final progress = parseProgressSnapshot(sessionId, progressJson);
    return progress.isEmpty ? null : progress;
  }
}

class _ExtensionRouteAbsent implements Exception {
  const _ExtensionRouteAbsent();
}

/// Reads union-taskboard host state with its own event cursor. A successful
/// state with no cards returns an empty list (the entry stays available); a
/// missing route is marked [routeAbsent] so UI can hide an unsupported entry;
/// a timeout/5xx is marked [failed] and keeps the last successful snapshot.
class TaskboardReader {
  TaskboardReader({required this.fetch});

  final ExtensionDockFetch fetch;
  int? cursor;
  bool routeAbsent = false;
  bool failed = false;

  Future<List<TaskboardPanelCard>?> read() async {
    routeAbsent = false;
    failed = false;
    Object? json;
    try {
      json = await fetch('taskboard', 'state', {'limit': 50, if (cursor != null) 'cursor': cursor});
    } on _ExtensionRouteAbsent {
      routeAbsent = true;
      return null;
    } catch (_) {
      failed = true;
      return null;
    }
    if (json is! Map) {
      failed = true;
      return null;
    }
    final root = Map<String, Object?>.from(json);
    if (root['ok'] == false) {
      failed = true;
      return null;
    }
    final next = root['cursor'];
    if (next is num && next >= 0) {
      cursor = next.toInt();
    } else if (next is String) {
      cursor = int.tryParse(next) ?? cursor;
    }
    return parseTaskboardState(root);
  }
}

const String _extensionRoutePrefix = 'api/dsh-go-mobile-sync/v1/extensions';

/// Default bound for extension reads (progress snapshots and other small
/// replies). Taskboard state has its own, larger bound below.
const int _extensionDefaultMaxResponseBytes = 512 * 1024;

/// Taskboard state returns every card with no server-side projection (older
/// adapters ignore `limit`): a few hundred cards already exceed 1 MiB. Keep a
/// bound, but one that fits the full board state.
const int _taskboardStateMaxResponseBytes = 8 * 1024 * 1024;

Future<Object?> _extensionGetJson(
  DshClient client,
  String extension,
  String endpoint,
  Map<String, Object?> query, {
  int maxResponseBytes = _extensionDefaultMaxResponseBytes,
}) async {
  final route = '$_extensionRoutePrefix/$extension/$endpoint';
  final carrier = client.carrier;
  if (carrier is RemoteTunnelCarrier) {
    final reply = await carrier.callPluginRoute(route, query, timeout: const Duration(seconds: 4));
    if (reply.status == 404 || reply.status == 405 || reply.status == 501) throw const _ExtensionRouteAbsent();
    if (reply.status != 200) throw StateError('extension HTTP ${reply.status}');
    return reply.json;
  }
  if (carrier is DshHttpCarrier) {
    final response = await client.connection.get(
      '/$route',
      query: {for (final entry in query.entries) entry.key: '${entry.value}'},
      timeout: const Duration(seconds: 4),
      maxResponseBytes: maxResponseBytes,
    );
    if (response.statusCode == 404 || response.statusCode == 405 || response.statusCode == 501) {
      throw const _ExtensionRouteAbsent();
    }
    if (response.statusCode != 200) throw StateError('extension HTTP ${response.statusCode}');
    try {
      return jsonDecode(response.text);
    } on FormatException {
      throw StateError('extension returned invalid JSON');
    }
  }
  throw StateError('carrier does not support extension reads');
}

ExtensionDockReader extensionDockReaderFor(DshClient client) =>
    ExtensionDockReader(fetch: (extension, endpoint, query) => _extensionGetJson(client, extension, endpoint, query));

TaskboardReader taskboardReaderFor(DshClient client) => TaskboardReader(
  fetch: (extension, endpoint, query) =>
      _extensionGetJson(client, extension, endpoint, query, maxResponseBytes: _taskboardStateMaxResponseBytes),
);

Future<ExtensionDockSnapshot?> readExtensionDock(
  DshClient client,
  String sessionId, {
  ExtensionDockReader? reader,
}) async {
  try {
    return await (reader ?? extensionDockReaderFor(client)).read(sessionId);
  } catch (_) {
    return null;
  }
}

Future<List<TaskboardPanelCard>?> readTaskboardHost(DshClient client, {TaskboardReader? reader}) async {
  try {
    return await (reader ?? taskboardReaderFor(client)).read();
  } catch (_) {
    return null;
  }
}

Stream<T?> _polled<T>(Ref ref, Future<T?> Function() read) {
  late final StreamController<T?> controller;
  Timer? timer;
  var stopped = false;
  Future<void> tick() async {
    if (stopped) return;
    final value = await read();
    if (stopped || controller.isClosed) return;
    controller.add(value);
  }

  controller = StreamController<T?>(
    onListen: () {
      unawaited(tick());
      timer = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(tick()));
    },
    onCancel: () {
      stopped = true;
      timer?.cancel();
    },
  );
  ref.onDispose(() {
    stopped = true;
    timer?.cancel();
    if (!controller.isClosed) unawaited(controller.close());
  });
  return controller.stream;
}

final extensionDockProvider = StreamProvider.autoDispose.family<ExtensionDockSnapshot?, String>((ref, sessionId) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  if (client == null) return Stream.value(null);
  final reader = extensionDockReaderFor(client);
  return _polled<ExtensionDockSnapshot?>(ref, () => readExtensionDock(client, sessionId, reader: reader));
});

/// What the host-level taskboard entry can show right now. Loading, a failed
/// probe with a cached snapshot, an actually empty board, and an unsupported
/// route are distinct: only [TaskboardHostStatus.unsupported] hides the entry.
enum TaskboardHostStatus { loading, available, unavailable, unsupported }

final class TaskboardHostState {
  const TaskboardHostState({required this.status, this.cards = const [], this.stale = false, this.refreshing = false});

  final TaskboardHostStatus status;
  final List<TaskboardPanelCard> cards;
  final bool stale;
  final bool refreshing;
}

/// Persistent last successful host-level taskboard snapshot. It only keeps
/// small display fields (never prompts, credentials or session content).
const String taskboardSnapshotKey = 'taskboard_host_snapshot_v1';
const int _maxTaskboardScopes = 16;

List<TaskboardPanelCard> _decodeCachedCards(Object? raw) {
  if (raw is! List || raw.length > maxTaskboardCards) return const [];
  final cards = <TaskboardPanelCard>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final title = item['title'];
    final stage = item['stage'];
    if (title is! String || title.trim().isEmpty || title.length > 512) continue;
    if (stage is! String || stage.length > 32) continue;
    final id = item['id'];
    final objective = item['objective'];
    final sessionId = item['sessionId'];
    final percent = item['percent'];
    final laneState = item['laneState'];
    final staleMin = item['staleMin'];
    final planTitle = item['planTitle'];
    final planSlug = item['planSlug'];
    cards.add(
      TaskboardPanelCard(
        id: id is String && id.length <= 256 ? id : null,
        sessionId: sessionId is String && sessionId.isNotEmpty && sessionId.length <= 256 ? sessionId : null,
        title: title.trim(),
        stage: stage,
        objective: objective is String && objective.length <= 2000 ? objective : null,
        percent: percent is num ? percent.toInt().clamp(0, 100) : null,
        laneState: laneState is String && laneState.length <= 32 ? laneState : null,
        staleMin: staleMin is num ? staleMin.toInt().clamp(0, 100000) : 0,
        planTitle: planTitle is String && planTitle.isNotEmpty && planTitle.length <= 512 ? planTitle : null,
        planSlug: planSlug is String && planSlug.isNotEmpty && planSlug.length <= 512 ? planSlug : null,
      ),
    );
  }
  return cards;
}

List<Map<String, Object?>> _encodeCachedCards(List<TaskboardPanelCard> cards) => [
  for (final card in cards.take(maxTaskboardCards))
    {
      if (card.id != null) 'id': card.id,
      'title': card.title.length > 512 ? card.title.substring(0, 512) : card.title,
      'stage': card.stage,
      if (card.objective != null)
        'objective': card.objective!.length > 2000 ? card.objective!.substring(0, 2000) : card.objective,
      if (card.sessionId != null) 'sessionId': card.sessionId,
      if (card.percent != null) 'percent': card.percent,
      if (card.laneState != null && card.laneState!.isNotEmpty) 'laneState': card.laneState,
      if (card.staleMin > 0) 'staleMin': card.staleMin,
      if (card.planTitle != null && card.planTitle!.isNotEmpty)
        'planTitle': card.planTitle!.length > 512 ? card.planTitle!.substring(0, 512) : card.planTitle,
      if (card.planSlug != null && card.planSlug!.isNotEmpty)
        'planSlug': card.planSlug!.length > 512 ? card.planSlug!.substring(0, 512) : card.planSlug,
    },
];

/// Last taskboard snapshot partitioned by stable host key.
class TaskboardSnapshotStore {
  TaskboardSnapshotStore(this._prefs, {DateTime Function()? now}) : _now = now ?? DateTime.now;
  final SharedPreferences _prefs;
  final DateTime Function() _now;
  Future<void> _tail = Future.value();

  Map<String, Map<String, Object?>> _load() {
    final raw = _prefs.getString(taskboardSnapshotKey);
    if (raw == null) return {};
    try {
      final root = jsonDecode(raw);
      if (root is! Map || root['version'] != 1 || root['hosts'] is! Map) return {};
      final hosts = <String, Map<String, Object?>>{};
      for (final entry in (root['hosts'] as Map).entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        final body = Map<String, Object?>.from(entry.value as Map);
        if (body['savedAt'] is! int || body['cards'] is! List) continue;
        hosts[entry.key as String] = {
          'savedAt': body['savedAt'],
          'cards': _encodeCachedCards(_decodeCachedCards(body['cards'])),
        };
      }
      return hosts;
    } on FormatException {
      return {};
    }
  }

  TaskboardHostState? read(String hostKey) {
    final body = _load()[hostKey];
    if (body == null) return null;
    if (body['savedAt'] is! int) return null;
    final cards = _decodeCachedCards(body['cards']);
    return TaskboardHostState(status: TaskboardHostStatus.available, cards: cards, stale: true, refreshing: true);
  }

  Future<void> write(String hostKey, List<TaskboardPanelCard> cards) {
    return _tail = _tail.then((_) async {
      try {
        final hosts = _load();
        hosts[hostKey] = {'savedAt': _now().millisecondsSinceEpoch, 'cards': _encodeCachedCards(cards)};
        if (hosts.length > _maxTaskboardScopes) {
          final ordered = hosts.entries.toList()
            ..sort((a, b) => (b.value['savedAt']! as int).compareTo(a.value['savedAt']! as int));
          for (final old in ordered.skip(_maxTaskboardScopes)) {
            hosts.remove(old.key);
          }
        }
        await _prefs.setString(taskboardSnapshotKey, jsonEncode({'version': 1, 'hosts': hosts}));
      } catch (_) {
        // A cache write is best-effort and never blocks the live board.
      }
    });
  }
}

final taskboardSnapshotStoreProvider = FutureProvider<TaskboardSnapshotStore>((ref) async {
  return TaskboardSnapshotStore(await SharedPreferences.getInstance());
});

Stream<TaskboardHostState> _taskboardStream(Ref ref, DshClient client, String hostKey) {
  late final StreamController<TaskboardHostState> controller;
  Timer? timer;
  var stopped = false;
  void emit(TaskboardHostState state) {
    if (!stopped && !controller.isClosed) controller.add(state);
  }

  Future<void> waitForNext() {
    final done = Completer<void>();
    timer = Timer(const Duration(seconds: 5), () {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  Future<void> run() async {
    TaskboardSnapshotStore? store;
    try {
      store = await ref.read(taskboardSnapshotStoreProvider.future);
    } catch (_) {}
    if (stopped) return;
    var current = const TaskboardHostState(status: TaskboardHostStatus.loading);
    final cached = store?.read(hostKey);
    if (cached != null) {
      current = cached;
      emit(current);
    }
    final reader = taskboardReaderFor(client);
    while (!stopped) {
      final cards = await reader.read();
      if (stopped) return;
      if (cards != null) {
        current = TaskboardHostState(status: TaskboardHostStatus.available, cards: cards);
        emit(current);
        unawaited(store?.write(hostKey, cards));
      } else if (reader.routeAbsent) {
        emit(TaskboardHostState(status: TaskboardHostStatus.unsupported, cards: current.cards, stale: current.stale));
        return;
      } else if (current.cards.isNotEmpty) {
        current = TaskboardHostState(status: TaskboardHostStatus.available, cards: current.cards, stale: true);
        emit(current);
      } else {
        current = const TaskboardHostState(status: TaskboardHostStatus.unavailable);
        emit(current);
      }
      await waitForNext();
    }
  }

  controller = StreamController<TaskboardHostState>(
    onListen: () => unawaited(run()),
    onCancel: () {
      stopped = true;
      timer?.cancel();
    },
  );
  ref.onDispose(() {
    stopped = true;
    timer?.cancel();
    if (!controller.isClosed) unawaited(controller.close());
  });
  return controller.stream;
}

/// Host-instance taskboard state. Independent from any open session and its
/// own polling loop: persisted last-good first, then an authoritative refresh.
final taskboardHostProvider = StreamProvider.autoDispose<TaskboardHostState>((ref) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  final hostKey = ref.watch(activeHostProvider).encode();
  if (client == null) return Stream.value(const TaskboardHostState(status: TaskboardHostStatus.unavailable));
  return _taskboardStream(ref, client, hostKey);
});
