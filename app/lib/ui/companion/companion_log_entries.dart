// What her log is made of: each line said, thought or done in this room, read from the phone's
// own conversation or from her session on the host.

import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../companion/companion_light.dart';
import '../../companion/companion_reply.dart';
import '../../companion/companion_tool_state.dart'
    show CompanionLightThinking, CompanionLightToolCall, CompanionLightToolStatus, companionLiveToolTarget;
import '../../l10n/l10n.dart';
import '../../state/app_notes.dart';
import '../../state/artifacts.dart' show TurnArtifacts;
import '../chat/dsh_ui/dsh_ui_block.dart' show dshUiReplyChip;
import '../chat/render/math_syntax.dart' show normalizeMath;
import '../chat/tool_view.dart';
import '../common/tool_glyph.dart';
import 'companion_tool_card.dart' show CompanionToolEntry, CompanionToolStatus;

/// Markdown the chat draws differently from plain words: images, code, lists,
/// headings, quotes, tables, emphasis, links, folds, formulas, views.
final _richMarkdown = RegExp(
  r'!\[|```|^\s{0,3}(?:[-*+]|\d+[.)])\s|^\s{0,3}#{1,6}\s|^\s{0,3}>|^\s*\|.*\|\s*$|\*\*|__|~~|`[^`\n]|'
  r'(?<![*\w])\*(?![\s*])[^*\n]*[^\s*]\*(?![*\w])|(?<![_\w])_(?![\s_])[^_\n]*[^\s_]_(?![_\w])|'
  r'\[[^\]\n]+\]\(|<details|\$\$|^\s*\{',
  multiLine: true,
);

/// Markdown, or a formula by the chat's own rules (a price between dollars is
/// not one).
bool _looksRich(String text) =>
    _richMarkdown.hasMatch(text) ||
    text.contains(r'\(') ||
    text.contains(r'\[') ||
    (text.contains(r'$') && normalizeMath(text) != text);

/// One line of the log.
@immutable
class CompanionLogEntry {
  const CompanionLogEntry.her(
    this.text, {
    this.who,
    this.tone,
    this.messageId,
    this.at,
    this.screen = false,
    this.streaming = false,
  }) : speaker = CompanionLogSpeaker.her,
       code = false,
       duration = null,
       tool = null,
       toolEntry = null,
       files = null;

  const CompanionLogEntry.you(this.text, {this.at})
    : speaker = CompanionLogSpeaker.you,
      code = false,
      who = null,
      tone = null,
      messageId = null,
      screen = false,
      streaming = false,
      duration = null,
      tool = null,
      toolEntry = null,
      files = null;

  /// What she thought before speaking or acting; hidden by default until
  /// process visibility is enabled.
  const CompanionLogEntry.thinking(this.text, {this.streaming = false, this.duration, this.at, this.messageId})
    : speaker = CompanionLogSpeaker.thinking,
      code = false,
      who = null,
      tone = null,
      screen = false,
      tool = null,
      toolEntry = null,
      files = null;

  /// Projects a Light Mode thinking segment into [CompanionLogEntry.thinking].
  factory CompanionLogEntry.fromLightThinking(CompanionLightThinking item) => CompanionLogEntry.thinking(
    item.text,
    streaming: item.streaming,
    duration: item.duration,
    at: item.startedAt,
    messageId: item.id,
  );

  /// What she did, not said: [text] is the verb and what it was done to, and
  /// [toolEntry] carries structured metadata for rich expandable tool cards.
  const CompanionLogEntry.did(this.text, {this.code = false, this.tool, this.toolEntry, this.at})
    : speaker = CompanionLogSpeaker.narration,
      who = null,
      tone = null,
      messageId = null,
      screen = false,
      streaming = false,
      duration = null,
      files = null;

  /// Projects a Light Mode tool call into a rich [CompanionLogEntry.did] with
  /// full parity to Full Mode's [CompanionToolEntry.fromChatItem].
  factory CompanionLogEntry.fromLightTool(CompanionLightToolCall call, {String? resolvedRoomTitle}) {
    final toolEntry = CompanionToolEntry.fromLight(
      id: call.id,
      name: call.name,
      status: _toolStatusFromLight(call.status),
      args: call.args,
      resultJson: call.resultJson,
      resultText: call.resultText,
      errorText: call.error,
      startedAt: call.startedAt,
      finishedAt: call.finishedAt,
      resolvedRoomId: call.resolvedRoomId,
      resolvedRoomTitle: resolvedRoomTitle ?? call.resolvedRoomTitle,
    );
    final verb = toolEntry.verb;
    final target = toolEntry.resolvedRoomTitle ?? companionLiveToolTarget(call.name, call.args);
    final text = target != null && target.isNotEmpty ? '$verb  $target' : verb;
    return CompanionLogEntry.did(text, toolEntry: toolEntry, at: call.startedAt);
  }

  /// Files a turn of hers left on the host; [text] is their names.
  CompanionLogEntry.files(TurnArtifacts this.files)
    : speaker = CompanionLogSpeaker.files,
      text = files.files.map((file) => file.name).join('、'),
      code = false,
      who = null,
      tone = null,
      messageId = null,
      at = null,
      screen = false,
      streaming = false,
      duration = null,
      tool = null,
      toolEntry = null;

  /// A room in the hive she opened for the person; [text] is its id.
  const CompanionLogEntry.room(this.text)
    : speaker = CompanionLogSpeaker.room,
      code = false,
      who = null,
      tone = null,
      messageId = null,
      at = null,
      screen = false,
      streaming = false,
      duration = null,
      tool = null,
      toolEntry = null,
      files = null;

  final CompanionLogSpeaker speaker;
  final String text;

  /// Narration whose subject is a command or a path (set in monospace).
  final bool code;

  /// Who says a line of hers when it is someone other than [CompanionLog.name]
  /// (the tavern: one of a group, the narrator), and their colour; null: her.
  final String? who;
  final Color? tone;

  /// Her reply in the host conversation it came from (full mode): it reads as
  /// the chat reads it, and a view in it answers there.
  final String? messageId;

  /// When it was said, when known: the full log marks the long pauses.
  final DateTime? at;

  /// Something she said about the screen.
  final bool screen;

  /// Whether what she says or thinks is still arriving.
  final bool streaming;

  /// Elapsed thinking duration when known ([CompanionLogSpeaker.thinking]).
  final Duration? duration;

  /// What she used, when it brought images back.
  final ToolView? tool;

  /// Rich tool snapshot for [CompanionProcessCard].
  final CompanionToolEntry? toolEntry;

  final TurnArtifacts? files;

  /// More than words: drawn as the chat draws it.
  bool get rich => speaker == CompanionLogSpeaker.her && messageId != null && _looksRich(text);

  /// Something to look at (the log's 图片和文件).
  bool get media =>
      files != null || tool != null || (speaker == CompanionLogSpeaker.her && messageId != null && text.contains('!['));

  /// Hive room cards and Hive tool invocations (the log's 蜂巢 filter).
  bool get isHive => speaker == CompanionLogSpeaker.room || (toolEntry?.isHiveTool ?? false);

  static bool _sameToolEntry(CompanionToolEntry? a, CompanionToolEntry? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          a.id == b.id &&
          a.name == b.name &&
          a.status == b.status &&
          a.duration == b.duration &&
          a.errorText == b.errorText &&
          a.resolvedRoomId == b.resolvedRoomId &&
          a.resolvedRoomTitle == b.resolvedRoomTitle &&
          a.resultText == b.resultText);

  /// A thought still going shows as one; words of hers read the same either way.
  bool get _live => streaming && speaker == CompanionLogSpeaker.thinking;

  // Two entries are the same when they read the same.
  @override
  bool operator ==(Object other) =>
      other is CompanionLogEntry &&
      other.speaker == speaker &&
      other.text == text &&
      other.code == code &&
      other.who == who &&
      other.tone == tone &&
      other._live == _live &&
      other.duration == duration &&
      _sameToolEntry(other.toolEntry, toolEntry);

  @override
  int get hashCode => Object.hash(
    speaker,
    text,
    code,
    who,
    tone,
    _live,
    duration,
    toolEntry?.id,
    toolEntry?.name,
    toolEntry?.status,
    toolEntry?.duration,
    toolEntry?.resolvedRoomId,
    toolEntry?.resolvedRoomTitle,
  );

  @override
  String toString() => '${speaker.name}: $text';
}

CompanionToolStatus _toolStatusFromLight(CompanionLightToolStatus status) => switch (status) {
  CompanionLightToolStatus.running => CompanionToolStatus.running,
  CompanionLightToolStatus.succeeded => CompanionToolStatus.succeeded,
  CompanionLightToolStatus.failed => CompanionToolStatus.failed,
  CompanionLightToolStatus.denied => CompanionToolStatus.denied,
  CompanionLightToolStatus.cancelled => CompanionToolStatus.cancelled,
};

enum CompanionLogSpeaker { her, you, thinking, narration, files, room }

/// How the log sits: the tavern's whole-screen veil, or her room's drawer at
/// half or full height.
enum CompanionLogLayout { page, half, full }

enum CompanionLogFilter { all, hive, media, screen }

/// The log of a light conversation, kept on this phone. Her marks are taken
/// out; so is the aside the page put in front of the person's lines.
/// [speaking]: what she is saying right now, still arriving.
List<CompanionLogEntry> companionLogFromLight(
  List<CompanionLine> lines, {
  Map<String, String> emotions = const {},
  Map<String, String> actions = const {},
  String? speaking,
}) => [
  for (final line in lines)
    if (line.fromHer)
      ?_her(line.text, emotions, actions)
    else if (companionSaidText(line.text) case final said when said.isNotEmpty)
      CompanionLogEntry.you(said),
  if (speaking != null) ?_her(speaking, emotions, actions, streaming: true),
];

final _visibleScreenCharacter = RegExp(r'[^\s\p{Cc}\p{Default_Ignorable_Code_Point}]', unicode: true);

/// Whether the wording drawn for an archived screen line has a visible character.
bool companionLogHasVisibleText(String words) => _visibleScreenCharacter.hasMatch(words);

/// A saved line can contain marks split by an embedded direction or NUL.
String companionLogScreenWords(String text) {
  var words = text;
  for (;;) {
    final next = companionWithoutCompleteMarks(words).replaceAll('\u0000', '');
    if (next == words) return words;
    words = next;
  }
}

/// The log of her full-mode session: what the person said, what she said, and
/// what she used on the host in between. [phoneScreenLines] retain old phone
/// lines absent from the fetched host events. [hostScreenLineIds] are canonical
/// message IDs, not the transcript's `a<seq>` display IDs. Dated screen lines
/// merge by speaking time; other host items keep journal order. [artifacts]
/// are the files her turns left, each after its turn;
/// [olderToCome] while earlier turns are still to be fetched.
/// [includeThinking] controls whether [AssistantChatItem.reasoning] emits
/// [CompanionLogEntry.thinking] entries (defaults to `true`).
List<CompanionLogEntry> companionLogFromChat(
  List<ChatItem> items, {
  Map<String, String> emotions = const {},
  Map<String, String> actions = const {},
  List<({String id, DateTime at, String text})> phoneScreenLines = const [],
  Set<String> hostScreenLineIds = const {},
  List<TurnArtifacts> artifacts = const [],
  List<TurnTrace> turns = const [],
  String? Function(String roomId)? roomTitleFor,
  bool olderToCome = false,
  bool includeThinking = true,
}) {
  // Items don't change once made (an update is a new item), so what one reads
  // as is kept with it; her labels changing starts over.
  final labels = Object.hash(
    appL10n.localeName,
    Object.hashAllUnordered(emotions.entries.map((e) => (e.key, e.value))),
    Object.hashAllUnordered(actions.entries.map((e) => (e.key, e.value))),
  );
  if (labels != _readLabels) {
    _read = Expando();
    _readLabels = labels;
  }
  final spansByCallId = <String, TraceSpan>{};
  final modelSpansBySeq = <int, TraceSpan>{};
  final modelSpansByStep = <(int, int), TraceSpan>{};
  for (final turn in turns) {
    for (final span in turn.spans) {
      if (span.kind == TraceKind.tool && span.callId != null) {
        spansByCallId[span.callId!] = span;
      } else if (span.kind == TraceKind.model) {
        if (span.seq >= 0) modelSpansBySeq[span.seq] = span;
        modelSpansByStep[(turn.turn, span.step)] = span;
      }
    }
  }
  TraceSpan? modelSpanFor(AssistantChatItem item) {
    if (item.seq case final seq?) {
      if (modelSpansBySeq[seq] case final span?) return span;
    }
    if (item.rowKey case final rowKey?) {
      final match = _modelRowKey.firstMatch(rowKey);
      if (match != null) {
        final turn = int.tryParse(match.group(1)!);
        final step = int.tryParse(match.group(2)!);
        if (turn != null && step != null) return modelSpansByStep[(turn, step)];
      }
    }
    return null;
  }

  final out = <CompanionLogEntry>[];
  // A late host append can carry an earlier speaking time than its predecessor.
  final start = olderToCome
      ? items
            .map(_timeOf)
            .nonNulls
            .fold<DateTime?>(null, (first, at) => first == null || at.isBefore(first) ? at : first)
      : null;
  // Equal times keep each source's order, with host lines before phone lines.
  final asides =
      <CompanionLogEntry>[
        for (final item in items)
          if (item is AssistantChatItem && item.screenLine && item.time != null)
            ...(_read[item] ??= [?_entryOf(item, emotions, actions)]),
        for (final line in phoneScreenLines)
          if (!hostScreenLineIds.contains(line.id) && (!olderToCome || (start != null && !line.at.isBefore(start))))
            if (companionLogScreenWords(line.text) case final words when companionLogHasVisibleText(words))
              CompanionLogEntry.her(words, at: line.at, screen: true),
      ].indexed.toList()..sort((a, b) {
        final time = a.$2.at!.compareTo(b.$2.at!);
        return time == 0 ? a.$1.compareTo(b.$1) : time;
      });
  final rooms = <CompanionLogEntry>[];
  void takeRooms() {
    out.addAll(rooms);
    rooms.clear();
  }

  var aside = 0;
  // Files of turns before the earliest one fetched wait for that turn.
  var file = 0;
  if (olderToCome) {
    final first = items.map(_seqOf).nonNulls.firstOrNull;
    final at = first == null ? -1 : artifacts.indexWhere((group) => group.endSeq >= first);
    file = at < 0 ? artifacts.length : at;
  }
  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    final seq = _seqOf(item);
    while (seq != null && file < artifacts.length && artifacts[file].endSeq < seq) {
      out.add(CompanionLogEntry.files(artifacts[file++]));
    }
    // Its original seq still anchors files even when its words move earlier.
    if (item is AssistantChatItem && item.screenLine && item.time != null) {
      continue;
    }
    final at = _timeOf(item);
    while (at != null && aside < asides.length && asides[aside].$2.at!.isBefore(at)) {
      out.add(asides[aside++].$2);
    }
    // Tool items and reasoning-bearing replies resolve live TraceSpan durations
    // and room titles dynamically so they never freeze stale running snapshots.
    final List<CompanionLogEntry> kept;
    if (item is ToolChatItem) {
      kept = [?_entryOf(item, emotions, actions, span: spansByCallId[item.callId], roomTitleFor: roomTitleFor)];
    } else if (includeThinking && item is AssistantChatItem && !item.screenLine && item.reasoning.trim().isNotEmpty) {
      final modelSpan = modelSpanFor(item);
      final rawDuration = modelSpan?.duration;
      final thinkingDuration = rawDuration != null && !rawDuration.isNegative ? rawDuration : null;
      final thinkingStreaming =
          item.streaming && item.text.trim().isEmpty && !(index + 1 < items.length && items[index + 1] is ToolChatItem);
      kept = [
        CompanionLogEntry.thinking(
          item.reasoning,
          streaming: thinkingStreaming,
          duration: thinkingStreaming ? null : thinkingDuration,
          at: modelSpan?.start ?? item.time,
          messageId: item.id,
        ),
        ?_entryOf(item, emotions, actions),
      ];
    } else {
      kept = _read[item] ??= [?_entryOf(item, emotions, actions)];
    }
    for (final entry in kept) {
      if (entry.speaker == CompanionLogSpeaker.room) {
        rooms.add(entry);
        continue;
      }
      // A room stands under what she says of it, in the turn it was opened in.
      if (entry.speaker == CompanionLogSpeaker.you) takeRooms();
      out.add(entry);
      if (entry.speaker == CompanionLogSpeaker.her) takeRooms();
    }
  }
  takeRooms();
  // Files of the last fetched turn follow its messages.
  for (final group in artifacts.skip(file)) {
    out.add(CompanionLogEntry.files(group));
  }
  for (final line in asides.skip(aside)) {
    out.add(line.$2);
  }
  return out;
}

Expando<List<CompanionLogEntry>> _read = Expando();
int? _readLabels;
final _modelRowKey = RegExp(r'^m([0-9]+)[.]([0-9]+)$');

DateTime? _timeOf(ChatItem item) => switch (item) {
  UserChatItem(:final time) => time,
  AssistantChatItem(:final time) => time,
  _ => null,
};

int? _seqOf(ChatItem item) => switch (item) {
  UserChatItem(:final seq) => seq,
  AssistantChatItem(:final seq) => seq,
  ToolChatItem(:final seq) => seq,
  _ => null,
};

CompanionLogEntry? _entryOf(
  ChatItem item,
  Map<String, String> emotions,
  Map<String, String> actions, {
  TraceSpan? span,
  String? Function(String roomId)? roomTitleFor,
}) {
  switch (item) {
    case UserChatItem(:final text, :final time):
      final said = companionSaidText(withoutAppNotes(text));
      // A view of hers answered: what was picked, as the chat shows it.
      return said.isEmpty ? null : CompanionLogEntry.you(dshUiReplyChip(said) ?? said, at: time);
    case AssistantChatItem(:final id, :final text, :final streaming, :final time, :final screenLine):
      return _her(text, emotions, actions, streaming: streaming, messageId: id, at: time, screen: screenLine);
    case ToolChatItem(name: 'companion_hive_start' || 'hive_start', :final resultText) when _roomOf(resultText) != null:
      return CompanionLogEntry.room(_roomOf(resultText)!);
    case ToolChatItem():
      final view = ToolView.of(item);
      final subject = view.summary.trim();
      final canonical = ToolGlyphs.canonicalName(item.name);
      String? resolvedRoomId;
      String? liveTitle;
      if (canonical.startsWith('hive_')) {
        final fromResult = view.resultJson?['room'];
        final fromArgs = view.args?['room'];
        if (fromResult is String && fromResult.isNotEmpty) {
          resolvedRoomId = fromResult;
          liveTitle = roomTitleFor?.call(fromResult);
        } else if (fromArgs is String && fromArgs.isNotEmpty) {
          final matchedTitle = roomTitleFor?.call(fromArgs);
          if (matchedTitle != null && matchedTitle.isNotEmpty) {
            resolvedRoomId = fromArgs;
            liveTitle = matchedTitle;
          }
        }
      }
      final toolEntry = CompanionToolEntry.fromChatItem(
        item,
        span: span,
        resolvedRoomId: resolvedRoomId,
        resolvedRoomTitle: liveTitle != null && liveTitle.isNotEmpty ? liveTitle : null,
      );
      return CompanionLogEntry.did(
        subject.isEmpty ? view.verb : '${view.verb}  $subject',
        code: subject.isNotEmpty && view.summaryIsCode,
        tool: view.hasImages ? view : null,
        toolEntry: toolEntry,
        at: span?.start,
      );
    default:
      return null;
  }
}

/// The room `hive_start` opened (companion_hive_tools.dart); null while it runs or when it failed.
String? _roomOf(String result) {
  try {
    return switch (jsonDecode(result)) {
      {'ok': true, 'room': final String room} => room,
      _ => null,
    };
  } on FormatException {
    return null;
  }
}

CompanionLogEntry? _her(
  String text,
  Map<String, String> emotions,
  Map<String, String> actions, {
  bool streaming = false,
  String? messageId,
  DateTime? at,
  bool screen = false,
}) {
  if (screen) {
    text = companionLogScreenWords(text);
  }
  final words = parseCompanionReply(text, streaming: streaming, emotions: emotions, actions: actions).words;
  if (words.isEmpty || (screen && !companionLogHasVisibleText(words))) return null;
  if (messageId == null) return CompanionLogEntry.her(words, at: at, streaming: streaming);
  // Drawn as Markdown, it keeps its own spacing (a code block's indents): only
  // her marks come out, as in the main chat.
  final markup = companionWithoutMarks(text, streaming: streaming);
  return CompanionLogEntry.her(
    _looksRich(markup) ? markup : words,
    messageId: messageId,
    at: at,
    screen: screen,
    streaming: streaming,
  );
}

/// The turn a reply or tool call of the host conversation belongs to, as the
/// chat finds it: from its stable row key (`m<turn>.…`, which holds in a
/// partial page of history too), else from where its [seq] falls in [turns].
int? companionLogTurnOf(List<TurnTrace> turns, {int? seq, String? rowKey}) {
  final key = rowKey == null ? null : RegExp(r'^m([0-9]+)[.]').firstMatch(rowKey);
  if (key != null) return int.tryParse(key.group(1)!);
  if (seq == null) return null;
  for (final trace in turns.reversed) {
    if (seq > trace.startSeq && (trace.endSeq == null || seq < trace.endSeq!)) return trace.turn;
  }
  return null;
}
