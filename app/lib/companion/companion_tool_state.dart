import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'companion_light.dart' show CompanionAgentToolResult;

/// Lifecycle state of one tool invocation recorded during a Light Mode turn.
enum CompanionLightToolStatus { running, succeeded, failed, denied, cancelled }

/// Strips the optional Host bridge `companion_` prefix from a session tool name.
String companionCanonicalToolName(String name) =>
    name.startsWith('companion_') ? name.substring('companion_'.length) : name;

/// Short human-readable target extracted from tool arguments for live stage badges.
String? companionLiveToolTarget(String name, Map<String, Object?>? args) {
  if (args == null || args.isEmpty) return null;
  final canonical = companionCanonicalToolName(name);
  String? firstString(List<String> keys) {
    for (final key in keys) {
      final value = args[key];
      if (value is String && value.trim().isNotEmpty) {
        final line = value.trim().split(RegExp(r'[\r\n]')).first.trim();
        if (line.isNotEmpty) return line;
      }
    }
    return null;
  }

  switch (canonical) {
    case 'hive_start':
      return firstString(const ['title', 'job']);
    case 'hive_invite':
      if (args['members'] case final List members when members.isNotEmpty) {
        final names = [
          for (final item in members)
            if (item is Map)
              (item['name'] is String && (item['name']! as String).trim().isNotEmpty
                  ? (item['name']! as String).trim()
                  : item['agent'] is String
                  ? (item['agent']! as String).trim()
                  : ''),
        ].where((s) => s.isNotEmpty).toList();
        if (names.isNotEmpty) return names.join('、');
      }
      if (args['agents'] case final List agents when agents.isNotEmpty) {
        final names = agents.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        if (names.isNotEmpty) return names.join('、');
      }
      return firstString(const ['room']);
    case 'hive_kick' || 'hive_member_config':
      return firstString(const ['member', 'name', 'room']);
    case 'hive_task':
      return firstString(const ['title', 'task', 'to', 'room']);
    case 'hive_say':
      return firstString(const ['to', 'text', 'room']);
    case 'hive_answer':
      return firstString(const ['text', 'task', 'room']);
    case 'hive_look' || 'hive_stop' || 'hive_delete':
      return firstString(const ['room']);
    default:
      return firstString(const [
        'title',
        'member',
        'name',
        'command',
        'file_path',
        'path',
        'query',
        'url',
        'address',
        'text',
        'description',
      ]);
  }
}

/// Snapshot of a currently executing tool in either Full Mode or Light Mode.
@immutable
class CompanionLiveTool {
  const CompanionLiveTool({required this.name, this.target, this.args, required this.startedAt});

  final String name;
  final String? target;
  final Map<String, Object?>? args;
  final DateTime startedAt;

  @override
  bool operator ==(Object other) =>
      other is CompanionLiveTool &&
      other.name == name &&
      other.target == target &&
      other.startedAt == startedAt &&
      mapEquals(other.args, args);

  @override
  int get hashCode => Object.hash(
    name,
    target,
    startedAt,
    args == null ? null : Object.hashAllUnordered(args!.entries.map((e) => (e.key, e.value))),
  );
}

/// Snapshot of currently streaming thinking/reasoning in either Full Mode or Light Mode.
@immutable
class CompanionLiveThinking {
  const CompanionLiveThinking({required this.text, required this.startedAt});

  final String text;
  final DateTime startedAt;

  @override
  bool operator ==(Object other) =>
      other is CompanionLiveThinking && other.text == text && other.startedAt == startedAt;

  @override
  int get hashCode => Object.hash(text, startedAt);
}

/// Structured thinking/reasoning record captured during a Light Mode turn.
@immutable
class CompanionLightThinking {
  const CompanionLightThinking({
    required this.id,
    required this.text,
    required this.streaming,
    required this.startedAt,
    this.finishedAt,
  });

  final String id;
  final String text;
  final bool streaming;
  final DateTime startedAt;
  final DateTime? finishedAt;

  Duration? get duration => finishedAt?.difference(startedAt);

  CompanionLightThinking copyWith({
    String? text,
    bool? streaming,
    DateTime? finishedAt,
  }) => CompanionLightThinking(
    id: id,
    text: text ?? this.text,
    streaming: streaming ?? this.streaming,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
  );

  @override
  bool operator ==(Object other) =>
      other is CompanionLightThinking &&
      other.id == id &&
      other.text == text &&
      other.streaming == streaming &&
      other.startedAt == startedAt &&
      other.finishedAt == finishedAt;

  @override
  int get hashCode => Object.hash(id, text, streaming, startedAt, finishedAt);
}

/// Whether Companion shows her thinking process and tool call steps on stage and in chat log.
class CompanionShowProcess extends Notifier<bool> {
  static const _key = 'companion.show_process';
  Future<void>? _loaded;
  bool _written = false;

  Future<void> get ready => _loaded ?? Future<void>.value();

  @override
  bool build() {
    _written = false;
    _loaded = _load();
    return false;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(_key);
      if (ref.mounted && !_written && saved != null) state = saved;
    } on Object {
      // Keep default false when preferences cannot be read.
    }
  }

  Future<void> set(bool value) async {
    _written = true;
    state = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, value);
  }

  Future<void> toggle() => set(!state);
}

final companionShowProcessProvider = NotifierProvider<CompanionShowProcess, bool>(
  CompanionShowProcess.new,
);

/// Structured tool execution record for Light Mode turns so Light Mode renders
/// rich tool cards with parity to Full Mode's [ToolChatItem].
@immutable
class CompanionLightToolCall {
  const CompanionLightToolCall({
    required this.id,
    required this.name,
    required this.args,
    required this.status,
    this.resultJson,
    this.resultText,
    this.error,
    required this.startedAt,
    this.finishedAt,
    this.resolvedRoomId,
    this.resolvedRoomTitle,
  });

  final String id;
  final String name;
  final Map<String, Object?> args;
  final CompanionLightToolStatus status;
  final Map<String, Object?>? resultJson;
  final String? resultText;
  final String? error;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final String? resolvedRoomId;
  final String? resolvedRoomTitle;

  Duration? get duration => finishedAt?.difference(startedAt);

  CompanionLightToolCall copyWith({
    CompanionLightToolStatus? status,
    Map<String, Object?>? resultJson,
    String? resultText,
    String? error,
    DateTime? finishedAt,
    String? resolvedRoomId,
    String? resolvedRoomTitle,
  }) => CompanionLightToolCall(
    id: id,
    name: name,
    args: args,
    status: status ?? this.status,
    resultJson: resultJson ?? this.resultJson,
    resultText: resultText ?? this.resultText,
    error: error ?? this.error,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    resolvedRoomId: resolvedRoomId ?? this.resolvedRoomId,
    resolvedRoomTitle: resolvedRoomTitle ?? this.resolvedRoomTitle,
  );
}

/// Builds the completed [CompanionLightToolCall] from [started] and [result].
CompanionLightToolCall companionFinishLightToolCall(
  CompanionLightToolCall started,
  CompanionAgentToolResult result, {
  DateTime? finishedAt,
}) {
  Map<String, Object?>? decoded;
  try {
    final parsed = jsonDecode(result.content);
    if (parsed is Map<String, Object?>) decoded = Map<String, Object?>.unmodifiable(parsed);
  } on FormatException {
    // Non-JSON tool output stays in resultText.
  }
  final code = decoded?['code'] is String ? decoded!['code']! as String : null;
  final isDenied =
      result.isError &&
      (code == 'user_denied' ||
          code == 'needs_approval' ||
          decoded?['denied'] == true ||
          decoded?['needs_approval'] == true);
  final status = !result.isError
      ? CompanionLightToolStatus.succeeded
      : isDenied
      ? CompanionLightToolStatus.denied
      : CompanionLightToolStatus.failed;
  final error = result.isError
      ? (decoded?['message'] is String && (decoded!['message']! as String).trim().isNotEmpty
            ? (decoded['message']! as String).trim()
            : result.content)
      : null;
  final canonical = companionCanonicalToolName(started.name);
  final resultRoom = decoded?['room'];
  final resolvedRoomId = canonical.startsWith('hive_') && resultRoom is String && resultRoom.isNotEmpty
      ? resultRoom
      : null;
  final resultTitle = decoded?['title'];
  final argTitle = started.args['title'];
  final resolvedRoomTitle = resultTitle is String && resultTitle.isNotEmpty
      ? resultTitle
      : (canonical == 'hive_start' && argTitle is String && argTitle.isNotEmpty ? argTitle : null);
  return started.copyWith(
    status: status,
    resultJson: decoded,
    resultText: result.content,
    error: error,
    finishedAt: finishedAt ?? DateTime.now(),
    resolvedRoomId: resolvedRoomId,
    resolvedRoomTitle: resolvedRoomTitle,
  );
}
