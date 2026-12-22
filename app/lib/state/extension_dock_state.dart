import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';

/// One progress-union board row rendered by the mobile extension panel.
final class ProgressPanelRow {
  const ProgressPanelRow({required this.title, required this.status});
  final String title;
  final String status;
}

/// One union-taskboard card rendered by the mobile extension panel.
final class TaskboardPanelCard {
  const TaskboardPanelCard({required this.title, required this.stage});
  final String title;
  final String stage;
}

/// Independent extension domains read by the chat dock. Neither field shares
/// the message-stream cursor: progress is a session snapshot, taskboard is a
/// host state read with its own events stream/cursor.
final class ExtensionDockSnapshot {
  const ExtensionDockSnapshot({
    this.sessionId = '',
    this.progressDone = 0,
    this.progressTotal = 0,
    this.progressPercent = 0,
    this.progressRows = const [],
    this.taskboardCards = const [],
  });

  final String sessionId;
  final int progressDone;
  final int progressTotal;
  final double progressPercent;
  final List<ProgressPanelRow> progressRows;
  final List<TaskboardPanelCard> taskboardCards;

  bool get isEmpty =>
      progressRows.isEmpty && progressTotal == 0 && taskboardCards.isEmpty;
}

int _intOf(Object? value) => value is num ? value.toInt() : int.tryParse('${value ?? ''}') ?? 0;
double _doubleOf(Object? value) =>
    value is num ? value.toDouble() : double.tryParse('${value ?? ''}') ?? 0;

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

List<TaskboardPanelCard> parseTaskboardState(Object? json) {
  final root = json is Map ? Map<String, Object?>.from(json) : const <String, Object?>{};
  final tasks = root['tasks'] is List ? root['tasks'] as List : const [];
  final cards = <TaskboardPanelCard>[];
  for (final raw in tasks) {
    if (raw is! Map) continue;
    final title = '${raw['title'] ?? raw['name'] ?? ''}'.trim();
    if (title.isEmpty) continue;
    final stage = '${raw['stage'] ?? raw['status'] ?? raw['column'] ?? ''}'.trim();
    cards.add(TaskboardPanelCard(title: title, stage: stage));
    if (cards.length >= 4) break;
  }
  return cards;
}

ExtensionDockSnapshot mergeExtensionSnapshots(
  String sessionId, {
  ExtensionDockSnapshot? progress,
  List<TaskboardPanelCard>? cards,
}) {
  final p = progress ?? ExtensionDockSnapshot(sessionId: sessionId);
  return ExtensionDockSnapshot(
    sessionId: sessionId,
    progressDone: p.progressDone,
    progressTotal: p.progressTotal,
    progressPercent: p.progressPercent,
    progressRows: p.progressRows,
    taskboardCards: cards ?? const [],
  );
}

Future<Object?> _getJson(DshClient client, String path, Map<String, String> query) async {
  final response = await client.connection.get(
    path,
    query: query,
    timeout: const Duration(seconds: 4),
    maxResponseBytes: 256 * 1024,
  );
  if (response.statusCode != 200) return null;
  try {
    return jsonDecode(response.text);
  } on FormatException {
    return null;
  }
}

Future<ExtensionDockSnapshot?> readExtensionDock(
  DshClient client,
  String sessionId,
) async {
  try {
    final progressJson = await _getJson(
      client,
      '/api/mobile/v1/extensions/progress/snapshot',
      {'sessionId': sessionId},
    );
    Object? boardJson;
    try {
      boardJson = await _getJson(
        client,
        '/api/mobile/v1/extensions/taskboard/state',
        {'limit': '50'},
      );
    } catch (_) {
      boardJson = null;
    }
    final progress = parseProgressSnapshot(sessionId, progressJson);
    final cards = parseTaskboardState(boardJson);
    final merged = mergeExtensionSnapshots(sessionId, progress: progress, cards: cards);
    return merged.isEmpty ? null : merged;
  } catch (_) {
    // Hosts without the adapter or HTTP carrier simply show no panel.
    return null;
  }
}

final extensionDockProvider =
    StreamProvider.autoDispose.family<ExtensionDockSnapshot?, String>((ref, sessionId) async* {
      final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
      if (client == null) {
        yield null;
        return;
      }
      while (true) {
        yield await readExtensionDock(client, sessionId);
        await Future<void>.delayed(const Duration(seconds: 5));
      }
    });
