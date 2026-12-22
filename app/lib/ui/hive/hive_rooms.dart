// The rooms at a glance: what each is about and how far, who is at what in it, and the one
// line that matters now. Who is idle is not mentioned.
//
// ```
//   ╭ 登录重构                 1 分钟前 ⋯ ╮
//   │ ▬▬▬▬ ▬▬▬▬ ▬▬    ▬              2/5  │
//   │ ◉ 编辑 login_test.dart              │
//   ╰ Codex  好，我这边一起改。           ╯
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show headlineOf;
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_menu.dart';
import 'hive_doing.dart';
import 'room_actions.dart';

class HiveRoomCard extends StatelessWidget {
  const HiveRoomCard({super.key, required this.room, required this.model, required this.now, required this.onTap});

  final HiveRoom room;
  final HiveModel model;
  final int now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final (status, mine) = roomStatus(l10n, room, model, now);
    final tasks = room.view.tasks.length, hasMenu = room.source.watch != null;
    final last = room.view.records.reversed.where((record) => record.say != null).firstOrNull;
    final speaker = last == null ? null : room.view.seats[last.by];
    // Who moves in it now; the rest goes without saying.
    final atWork = [
      for (final seat in room.view.seats.values)
        if (model.cells[room.cells[seat.id]] case final cell? when cell.busy && !cell.waiting) (seat: seat, cell: cell),
    ];
    final said = last == null ? '' : headlineOf(last.say!);
    final card = HivePane(
      onTap: onTap,
      label: '${room.view.title}，$status',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 13, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Text(
                    room.view.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  hiveAgo(l10n, room.last, now),
                  maxLines: 1,
                  style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary)),
                ),
                if (hasMenu) const SizedBox(width: 20),
              ],
            ),
            if (tasks > 0) ...[
              const SizedBox(height: 10),
              Row(
                spacing: 10,
                children: [
                  Expanded(child: HiveSegments(room.view)),
                  RollingCount(
                    '${room.done}/$tasks',
                    style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: scheme.onSurfaceVariant)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 7),
            for (final (:seat, :cell) in atWork.take(mine ? 1 : 2))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  spacing: 8,
                  children: [
                    HiveGlyph(seat.agent, name: hiveSeatName(seat), size: 15),
                    Expanded(
                      child: Text(
                        hiveNowText(l10n, cell, now) ?? cell.task?.title ?? l10n.roomLiveThinking,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 3),
            // What waits for the person, else the last thing said.
            if (mine || last == null)
              Text(
                status,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: mine ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: mine ? FontWeight.w600 : null,
                ),
              )
            else
              Text.rich(
                TextSpan(
                  children: [
                    if (speaker != null || last.by == HiveCell.you)
                      TextSpan(
                        text: '${speaker == null ? l10n.hiveYou : hiveSeatName(speaker)}  ',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    TextSpan(text: said),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
    if (!hasMenu) return card;
    return Stack(
      // In a row of them they are all as tall as the tallest.
      fit: StackFit.passthrough,
      children: [
        card,
        PositionedDirectional(top: 0, end: 0, child: _Menu(room: room)),
      ],
    );
  }
}

/// Rooms side by side, each wide enough to say who is at what; one alone has the page.
class HiveRoomRow extends StatelessWidget {
  const HiveRoomRow({super.key, required this.model, required this.now, required this.onOpen});

  final HiveModel model;
  final int now;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final rooms = model.rooms;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        physics: AppMotion.scrollPhysics(context),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              for (final room in rooms)
                SizedBox(
                  key: ValueKey(room.id),
                  width: rooms.length == 1 ? box.maxWidth - 32 : (box.maxWidth * 0.74).clamp(240.0, 320.0),
                  child: HiveRoomCard(room: room, model: model, now: now, onTap: () => onOpen(room.id)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Deleting a room without opening it first.
class _Menu extends StatelessWidget {
  const _Menu({required this.room});

  final HiveRoom room;

  @override
  Widget build(BuildContext context) => HiveMenu(
    dots: ValueKey('room-card-menu-${room.id}'),
    items: [
      (
        key: ValueKey('room-card-delete-${room.id}'),
        icon: AppIcons.delete,
        label: context.l10n.roomDelete,
        danger: true,
        onTap: () => unawaited(confirmDeleteHiveRoom(context, room)),
      ),
    ],
  );
}

/// 「拉一个群」 at the foot of the rooms, quieter than a room.
class HiveNewRoomRow extends StatelessWidget {
  const HiveNewRoomRow({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      button: true,
      child: Pressable(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          height: 44,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 8,
            children: [
              Icon(AppIcons.add, size: 16, color: scheme.primary),
              Flexible(
                child: Text(
                  context.l10n.hiveNewRoom,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Before the first room: what one is, and the way to open it. With nobody in the hive, how
/// somebody gets there.
class HiveFirstRoom extends StatelessWidget {
  const HiveFirstRoom({super.key, required this.nobody, this.onNew});

  final bool nobody;
  final VoidCallback? onNew;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(36, 30, 36, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            nobody ? l10n.hiveNoAgents : l10n.hiveEmptyTitle,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: MediaQuery.textScalerOf(context).scale(240)),
            child: Text(
              nobody ? l10n.hiveNoAgentsText : l10n.hiveEmptyText,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant, height: 1.5),
            ),
          ),
          if (onNew case final onNew?) ...[
            const SizedBox(height: 18),
            Pressable(
              onTap: onNew,
              semanticLabel: l10n.hiveNewRoom,
              child: DecoratedBox(
                decoration: ShapeDecoration(color: scheme.primary, shape: const StadiumBorder()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
                  child: Text(
                    l10n.hiveNewRoom,
                    style: theme.textTheme.labelLarge?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
