// What the tasks of a room produced. Whoever finishes a task names the files that are its
// result; they are named under the line that says the task is done, and all of them are at
// the room's side. A tap shows one, read from the Host that holds it.
//
// ```
//        ◉ Codex 做完了「写调研」
//      ▤ plain-language.md  ▤ 03-relay-tunnels.md  +3
// ```

import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../chat/render/markdown_body.dart';
import '../common/app_sheet.dart';
import '../common/smooth_size.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_files.dart' show hiveFileSize;

/// The bytes of something a task made, fetched once from the Host that holds it.
final _madeProvider = FutureProvider.autoDispose.family<Uint8List, (HiveWatch, String, String, String)>((ref, key) {
  ref.keepAlive();
  return key.$1.roomMade(key.$2, key.$3, key.$4);
});

/// What a file is called, off its [path].
String madeName(String path) => path.split(RegExp(r'[/\\]')).last;

const _pictures = {'png', 'jpg', 'jpeg', 'gif', 'webp'};

/// What [task] made, by name; [most] of them and how many more.
class RoomMadeChips extends StatelessWidget {
  const RoomMadeChips({super.key, required this.room, required this.task, this.most, this.centred = false});

  final HiveRoom room;
  final RoomTask task;

  /// How many are named before the rest is a number; null: all.
  final int? most;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final made = task.made, shown = most == null ? made : made.take(most!).toList();
    if (made.isEmpty) return const SizedBox.shrink();
    return Wrap(
      alignment: centred ? WrapAlignment.center : WrapAlignment.start,
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final each in shown)
          HiveChip(
            label: madeName(each.path),
            faint: !each.here,
            icon: AppIcons.file,
            onTap: () => unawaited(showRoomMade(context, room, task, each)),
          ),
        if (shown.length < made.length)
          HiveChip(
            label: '+${made.length - shown.length}',
            onTap: () => unawaited(
              showAppSheet<void>(
                context,
                isScrollControlled: true,
                builder: (context) => SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SheetHeader(task.title, maxLines: 2),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                        child: RoomMadeChips(room: room, task: task),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Shows one thing [task] made.
Future<void> showRoomMade(BuildContext context, HiveRoom room, RoomTask task, RoomMade made) => showAppSheet<void>(
  context,
  isScrollControlled: true,
  heightFactor: 0.86,
  builder: (context) => _Made(room: room, task: task, made: made),
);

class _Made extends ConsumerWidget {
  const _Made({required this.room, required this.task, required this.made});

  final HiveRoom room;
  final RoomTask task;
  final RoomMade made;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, watch = room.source.watch;
    final quiet = theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant);
    final kind = made.path.contains('.') ? made.path.split('.').last.toLowerCase() : '';
    Widget note(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 40, 24, 40),
      child: Text(text, textAlign: TextAlign.center, style: quiet),
    );
    final Widget body;
    if (!made.here || watch == null) {
      // Known, but its bytes are on another device.
      body = note(l10n.hiveFilesElsewhere);
    } else {
      body = switch (ref.watch(_madeProvider((watch, room.id, task.id, made.path)))) {
        AsyncData(:final value) when _pictures.contains(kind) => InteractiveViewer(
          child: Padding(padding: const EdgeInsets.all(16), child: Image.memory(value)),
        ),
        // Text reads as text whatever it is called; anything with a zero byte in it is not text.
        AsyncData(:final value) when !value.take(2048).contains(0) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
          child: kind == 'md' || kind == 'markdown'
              ? MarkdownBody(text: utf8.decode(value, allowMalformed: true))
              : SelectableText(
                  utf8.decode(value, allowMalformed: true),
                  style: AppType.mono(size: 12.5, height: 1.5, color: scheme.onSurface),
                ),
        ),
        AsyncData() => note(l10n.roomMadeNoPreview),
        AsyncError() => note(l10n.roomMadeGone),
        _ => const Padding(
          padding: EdgeInsets.all(48),
          child: Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2))),
        ),
      };
    }
    return SafeArea(
      top: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader(
            madeName(made.path),
            actions: [
              IconButton(
                tooltip: l10n.commonCopy,
                iconSize: 18,
                onPressed: () {
                  Feel.tap();
                  unawaited(Clipboard.setData(ClipboardData(text: made.path)));
                },
                icon: const Icon(AppIcons.copy),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Text(
              '${made.path} · ${hiveFileSize(made.size)}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppType.monoSmall(color: DshColors.of(context).textTertiary),
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

/// Every file the tasks of [room] made, the latest first; a few, and the rest when asked.
class RoomMadeList extends StatefulWidget {
  const RoomMadeList({super.key, required this.room});

  final HiveRoom room;

  static bool has(HiveRoom room) => room.view.tasks.values.any((task) => task.made.isNotEmpty);

  @override
  State<RoomMadeList> createState() => _RoomMadeListState();
}

class _RoomMadeListState extends State<RoomMadeList> {
  static const _few = 8;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final room = widget.room, tasks = room.view.tasks.values.toList()..sort((a, b) => b.time.compareTo(a.time));
    final made = [
      for (final task in tasks)
        for (final each in task.made) (task, each),
    ];
    return SmoothSize(
      duration: AppMotion.of(context, AppMotion.collapse),
      curve: AppMotion.collapseCurve,
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (task, each) in _all ? made : made.take(_few))
            HiveChip(
              label: madeName(each.path),
              faint: !each.here,
              icon: AppIcons.file,
              onTap: () => unawaited(showRoomMade(context, room, task, each)),
            ),
          if (!_all && made.length > _few)
            HiveChip(label: '+${made.length - _few}', onTap: () => setState(() => _all = true)),
        ],
      ),
    );
  }
}
