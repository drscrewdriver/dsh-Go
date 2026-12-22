// Everything about a room that is not its talk: how far it is, what came of it, who is in it
// and its hours read back. On a phone it is a pull to the left away (room_side_sheet.dart).
//
// ```
//  登录重构
//  分工做 · 57 分钟前开始
//  ▬▬▬▬▬▬ ▬▬▬▬▬▬ ▬▬▬▭▭▭ ▭▭▭▭▭▭ ▭▭▭▭▭▭
//  任务 2/5    发言 14    用时 57 分钟
//
//  进展   · 找出重复提交  连点两次会发出两个请求
//  成员   ⬡ Codex                         ↩ ⌄
//           编辑 login_test.dart
//  产出   ▤ submit_button.dart
//  工作目录  ~/code/app                     ⧉
// ```

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_files.dart';
import 'hive_member_config_sheet.dart';
import 'room_actions.dart';
import 'room_chronicle.dart';
import 'room_live.dart' show roomSpan;
import 'room_made.dart';
import 'room_members.dart';

export 'room_members.dart' show RoomAddMemberButton, RoomMemberRow, RoomMembersEmpty;
export 'room_side_sheet.dart';

/// What the side shows of [room].
class RoomSide extends StatelessWidget {
  const RoomSide({
    super.key,
    required this.room,
    required this.model,
    required this.now,
    required this.onEnter,
    required this.onSayTo,
    this.onSeatRemoved,
    this.onDeleted,
  });

  final HiveRoom room;
  final HiveModel model;
  final int now;

  /// Into a member's own conversation.
  final ValueChanged<HiveCell> onEnter;

  /// The next words are for this seat.
  final ValueChanged<String> onSayTo;

  /// Called after a seat is removed from the room.
  final ValueChanged<String>? onSeatRemoved;

  /// Called after the person confirms deleting this room.
  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final view = room.view, watch = room.source.watch, began = view.records.firstOrNull?.time ?? now;
    final files = [for (final record in view.records) ...record.files];
    final said = view.records.where((record) => record.say != null).length;
    final busy = view.seats.values.any((seat) => model.cells[room.cells[seat.id]]?.busy ?? false);
    Widget title(String text, {Widget? key}) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(20, 26, 12, 6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 28),
        child: Row(
          children: [
            Expanded(
              child: Text(text, style: theme.textTheme.labelLarge?.copyWith(color: colors.textTertiary)),
            ),
            ?key,
          ],
        ),
      ),
    );
    final safe = MediaQuery.paddingOf(context);
    return HiveFade(
      top: safe.top + 10,
      bottom: safe.bottom,
      child: ListView(
        padding: EdgeInsets.only(top: safe.top + 18, bottom: safe.bottom + 20),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  view.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    view.each ? l10n.hiveHowEach : l10n.hiveHowSplit,
                    l10n.roomSideStarted(hiveAgo(l10n, began, now)),
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                if (view.tasks.isNotEmpty) ...[const SizedBox(height: 16), HiveSegments(view, height: 6)],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 20,
                  runSpacing: 4,
                  children: [
                    if (view.tasks.isNotEmpty)
                      _Figure(label: l10n.roomSideTasks, value: '${room.done}/${view.tasks.length}'),
                    if (said > 0) _Figure(label: l10n.roomSideSaid, value: '$said'),
                    _Figure(label: l10n.roomSideTime, value: roomSpan(l10n, began, room.over ? room.last : now)),
                  ],
                ),
              ],
            ),
          ),
          // Where it stands: what waits for the person, what is held up, what got done.
          if (RoomDigest.of(room, model, l10n, now) case final digest?) ...[
            title(l10n.roomDigestProgress),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: digest),
          ],
          title(
            l10n.roomMembersTitle,
            key: roomTakesMembers(model, room)
                ? IconButton(
                    key: const ValueKey('room-side-add-member'),
                    tooltip: l10n.roomAddMember,
                    iconSize: 17,
                    visualDensity: VisualDensity.compact,
                    color: scheme.primary,
                    onPressed: feelTap(() => unawaited(showAddHiveMemberSheet(context, room: room, model: model))),
                    icon: const Icon(AppIcons.addMember),
                  )
                : watch != null && view.seats.length >= hiveMaxRoomSeats
                ? Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: Text(
                      l10n.hiveRoomSeatLimitReached(hiveMaxRoomSeats),
                      key: const ValueKey('room-side-seat-limit'),
                      style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
                    ),
                  )
                : null,
          ),
          RoomMembers(
            room: room,
            model: model,
            now: now,
            onEnter: onEnter,
            onSayTo: onSayTo,
            onSeatRemoved: onSeatRemoved,
          ),
          // Every file the tasks named.
          if (RoomMadeList.has(room)) ...[
            title(l10n.roomMade),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: RoomMadeList(room: room),
            ),
          ],
          if (files.isNotEmpty) ...[
            title(l10n.roomSideFiles),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: HiveSaidFiles(room: room.id, files: files, watch: watch),
            ),
          ],
          if (view.cwd case final cwd? when cwd.isNotEmpty) ...[
            title(
              l10n.roomSideFolder,
              key: IconButton(
                tooltip: l10n.roomSideCopyFolder,
                iconSize: 15,
                visualDensity: VisualDensity.compact,
                color: scheme.onSurfaceVariant,
                onPressed: () {
                  Feel.tap();
                  unawaited(Clipboard.setData(ClipboardData(text: cwd)));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(l10n.commonCopied)));
                },
                icon: const Icon(AppIcons.copy),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(
                cwd,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppType.monoSmall(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
          const RoomTalkStylePick(),
          // Its hours read back, the latest first.
          if (model.events.any((event) => event.room == room.id)) ...[
            title(l10n.roomChronicleTitle),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: RoomChronicle(room: room, model: model, now: now),
            ),
          ],
          if (watch != null) ...[
            const SizedBox(height: 18),
            if (!view.paused && busy)
              RoomDeleteButton(
                icon: AppIcons.stop,
                label: l10n.roomStopAll,
                onTap: () => unawaited(hiveTry(context, () => watch.stopRoom(room.id))),
              ),
            RoomDeleteButton(
              key: const ValueKey('room-delete-button'),
              label: l10n.roomDelete,
              onTap: () => unawaited(
                confirmDeleteHiveRoom(context, room).then((deleted) {
                  if (deleted) onDeleted?.call();
                }),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 「任务 2/5」: what is counted, quiet, and how much.
class _Figure extends StatelessWidget {
  const _Figure({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), style = theme.textTheme.bodySmall!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Text(label, style: style.copyWith(color: DshColors.of(context).textTertiary)),
        Text(value, style: AppType.tabular(style.copyWith(fontWeight: FontWeight.w600))),
      ],
    );
  }
}
