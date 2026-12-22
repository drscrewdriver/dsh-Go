// Who is in a room and what each is at: at its side, and in a sheet of its own from the key
// with everybody on it. What a member is set up with is one tap further, under its row.
//
// ```
//  ⬡ Codex                        ↩  ⌄
//    编辑 login_test.dart
//    [自动编辑 ▾] [gpt-5.4 · 高] [backend]
//    任务 2 · 发言 5                  ⋯
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show RoomTaskState;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_settings_state.dart' show agentModeIsBypass;
import '../../state/hive_state.dart';
import '../chat/model_sheet.dart' show effortLabel;
import '../common/app_sheet.dart';
import '../common/expand_reveal.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_comb.dart';
import 'hive_doing.dart';
import 'hive_member_config_sheet.dart';
import 'hive_mode_badge.dart';
import 'hive_page.dart' show hiveClockProvider;
import 'room_actions.dart';

/// Whether somebody may still be asked into [room] from here.
bool roomTakesMembers(HiveModel model, HiveRoom room) =>
    room.source.watch != null &&
    room.view.seats.length < hiveMaxRoomSeats &&
    hiveAddableDevices(model, room).isNotEmpty;

/// The members of [room], a row each.
class RoomMembers extends StatelessWidget {
  const RoomMembers({
    super.key,
    required this.room,
    required this.model,
    required this.now,
    required this.onEnter,
    required this.onSayTo,
    this.onSeatRemoved,
  });

  final HiveRoom room;
  final HiveModel model;
  final int now;

  /// Into a member's own conversation.
  final ValueChanged<HiveCell> onEnter;

  /// The next words are for this seat.
  final ValueChanged<String> onSayTo;
  final ValueChanged<String>? onSeatRemoved;

  @override
  Widget build(BuildContext context) {
    final view = room.view, watch = room.source.watch;
    void add() => unawaited(showAddHiveMemberSheet(context, room: room, model: model));
    if (view.seats.isEmpty) {
      final adds = roomTakesMembers(model, room);
      return RoomMembersEmpty(canAdd: adds, onAdd: adds ? add : null);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final seat in view.seats.values)
          if (model.who(room.cells[seat.id]) case final cell?)
            RoomMemberRow(
              key: ValueKey(seat.id),
              cell: cell,
              name: hiveSeatName(seat),
              place: room.places[seat.id],
              spread: room.spread,
              now: now,
              mode: hiveSeatEffectiveMode(room, seat, cell),
              model: hiveSeatEffectiveModel(room, seat, cell),
              effort: hiveSeatEffectiveEffort(room, seat, cell),
              cwd: hiveSeatEffectiveCwd(room, seat, cell),
              roomCwd: view.cwd,
              syntheticBypass: hiveSeatSyntheticBypass(room, cell),
              // What it has brought to the room so far.
              done: view.tasks.values.where((task) => task.who == seat.id && task.state == RoomTaskState.done).length,
              said: view.records.where((record) => record.by == seat.id && record.say != null).length,
              onTap: cell.device < 0 ? null : () => onEnter(cell),
              onSayTo: watch == null ? null : () => onSayTo(seat.id),
              onModeTap: watch == null || cell.device < 0 || cell.isYou
                  ? null
                  : () => unawaited(
                      showHiveSeatModeSheet(
                        context,
                        agentId: seat.agent,
                        name: hiveSeatName(seat),
                        currentMode: hiveSeatEffectiveMode(room, seat, cell),
                        syntheticBypass: hiveSeatSyntheticBypass(room, cell),
                        onApply: (next) => setHiveSeatMode(room, seat.id, next),
                      ),
                    ),
              onConfigure: watch == null || cell.isYou
                  ? null
                  : () async {
                      final outcome = await showConfigureHiveMemberSheet(
                        context,
                        room: room,
                        model: model,
                        seat: seat,
                        cell: cell,
                      );
                      if (outcome == HiveMemberEditOutcome.removed) onSeatRemoved?.call(seat.id);
                    },
              onManage: watch == null || cell.isYou
                  ? null
                  : () async {
                      final removed = await showHiveSeatActionsSheet(
                        context,
                        room: room,
                        model: model,
                        seat: seat,
                        cell: cell,
                      );
                      if (removed) onSeatRemoved?.call(seat.id);
                    },
            ),
      ],
    );
  }
}

/// A member of a room: who, and what it is at. A tap goes to its own conversation, the keys at
/// its end speak to it and show what it is set up with.
class RoomMemberRow extends StatefulWidget {
  const RoomMemberRow({
    super.key,
    required this.cell,
    this.name,
    required this.place,
    this.spread = false,
    required this.now,
    this.mode,
    this.model,
    this.effort,
    this.cwd,
    this.roomCwd,
    this.syntheticBypass = false,
    this.done = 0,
    this.said = 0,
    this.onTap,
    this.onSayTo,
    this.onModeTap,
    this.onConfigure,
    this.onManage,
  });

  final HiveCell cell;

  /// Display name for this room seat (falls back to [cell.name]).
  final String? name;

  /// The device it is on, as the person calls it; null while that is out of reach.
  final String? place;

  /// The room is on more than one device: where each is says something.
  final bool spread;
  final int now;
  final String? mode;
  final String? model;
  final String? effort;
  final String? cwd;
  final String? roomCwd;
  final bool syntheticBypass;
  final VoidCallback? onTap;
  final VoidCallback? onSayTo;
  final VoidCallback? onModeTap;
  final VoidCallback? onConfigure;
  final VoidCallback? onManage;

  /// Tasks it finished and times it spoke in the room; shown when there are any.
  final int done;
  final int said;

  @override
  State<RoomMemberRow> createState() => _RoomMemberRowState();
}

class _RoomMemberRowState extends State<RoomMemberRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final cell = widget.cell, you = cell.isYou, label = widget.name ?? cell.name, mode = widget.mode ?? cell.mode;
    final effort = widget.effort ?? cell.effort ?? '', cwd = widget.cwd ?? cell.cwd ?? '';
    final setUp = [
      if (hiveShortModelLabel(widget.model ?? cell.model) case final model when model.isNotEmpty) model,
      if (effort.isNotEmpty) effortLabel(effort),
    ].join(' · ');
    final brought = [
      if (widget.done > 0) '${l10n.roomSideTasks} ${widget.done}',
      if (widget.said > 0) '${l10n.roomSideSaid} ${widget.said}',
    ].join(' · ');
    // Idle says nothing; where it is only where that differs.
    final at = [
      if (widget.place == null && !you) l10n.roomMemberAway else if (widget.spread) ?widget.place,
      if (cell.waiting) l10n.hiveWaitsForYou else ?hiveNowText(l10n, cell, widget.now),
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: widget.onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 6, 8, 6),
              child: Row(
                children: [
                  HiveComb.of(cell, size: 36),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 1,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            // The one thing it is set up with that must be seen without asking.
                            if (!you && !_open && agentModeIsBypass(mode))
                              Icon(
                                AppIcons.permissionRisky,
                                size: 13,
                                color: colors.warning,
                                semanticLabel: hiveModeLabel(l10n, mode),
                              ),
                          ],
                        ),
                        if (at.isNotEmpty)
                          Text(
                            at,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cell.waiting ? scheme.primary : scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (widget.onSayTo != null && !you)
                    IconButton(
                      tooltip: l10n.roomSideSayTo(label),
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      color: scheme.onSurfaceVariant,
                      onPressed: feelTap(widget.onSayTo!),
                      icon: const Icon(AppIcons.reply),
                    ),
                  if (!you)
                    IconButton(
                      key: ValueKey('room-seat-more-${cell.id}'),
                      tooltip: l10n.roomSeatConfigure,
                      iconSize: 14,
                      visualDensity: VisualDensity.compact,
                      color: colors.textTertiary,
                      onPressed: feelTap(() => setState(() => _open = !_open)),
                      icon: AnimatedRotation(
                        turns: _open ? 0.5 : 0,
                        duration: AppMotion.of(context, AppMotion.collapse),
                        curve: AppMotion.collapseCurve,
                        child: const Icon(AppIcons.expand),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        ExpandReveal(
          open: _open,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(68, 2, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          HiveModeBadge(
                            mode: mode,
                            memberName: label,
                            syntheticBypass: widget.syntheticBypass || cell.syntheticBypass,
                            onTap: widget.onModeTap,
                          ),
                          if (setUp.isNotEmpty) HiveChip(label: setUp, icon: AppIcons.model, onTap: widget.onConfigure),
                          if (cwd.isNotEmpty && cwd != widget.roomCwd)
                            HiveChip(label: hiveFolderTail(cwd), icon: AppIcons.folder, onTap: widget.onConfigure),
                        ],
                      ),
                    ),
                    // In line with what it stands for, and under the key that opened this.
                    if (widget.onManage != null)
                      IconButton(
                        key: ValueKey('room-seat-manage-${cell.id}'),
                        tooltip: l10n.roomSeatActions(label),
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(minWidth: 40, minHeight: 34),
                        padding: EdgeInsets.zero,
                        color: scheme.onSurfaceVariant,
                        onPressed: feelTap(widget.onManage!),
                        icon: const Icon(AppIcons.more),
                      ),
                  ],
                ),
                if (brought.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      brought,
                      style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Nobody is in the room yet: how that is changed.
class RoomMembersEmpty extends StatelessWidget {
  const RoomMembersEmpty({super.key, required this.canAdd, this.onAdd});

  final bool canAdd;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context);
    return Padding(
      key: const ValueKey('room-members-empty'),
      padding: const EdgeInsets.fromLTRB(32, 14, 32, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const HiveComb(agent: '', name: '', size: 44, mark: SizedBox.shrink()),
          const SizedBox(height: 12),
          Text(
            l10n.roomNoMembers,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 3),
          Text(
            l10n.roomNoMembersAbout,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          if (canAdd && onAdd != null) ...[
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('room-members-empty-add'),
              onPressed: feelTap(onAdd!),
              child: Text(l10n.roomAddMember),
            ),
          ],
        ],
      ),
    );
  }
}

/// A row at the end of the members that asks one more in.
class RoomAddMemberButton extends StatelessWidget {
  const RoomAddMemberButton({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: feelTap(onTap),
      child: InkWell(
        onTap: feelTap(onTap),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 7, 20, 7),
          child: Row(
            spacing: 12,
            children: [
              HiveComb(
                agent: '',
                name: '',
                size: 36,
                mark: Icon(AppIcons.add, size: 16, color: scheme.primary),
              ),
              Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.primary)),
            ],
          ),
        ),
      ),
    );
  }
}

/// What was picked in the sheet: whose conversation to enter, or whom the next words are for.
typedef RoomMemberPick = ({HiveCell? enter, String? sayTo, bool deleted});

/// The members of the room in a sheet; [onSeatRemoved] is told as one leaves while it is up.
Future<RoomMemberPick?> showRoomMembers(
  BuildContext context, {
  required HiveRoom room,
  required ValueChanged<String> onSeatRemoved,
}) => showAppSheet<RoomMemberPick>(
  context,
  isScrollControlled: true,
  builder: (context) => Consumer(
    builder: (context, ref, _) {
      final l10n = context.l10n, model = ref.watch(hiveProvider), live = model.room(room.id) ?? room;
      final now = ref.read(hiveClockProvider)(), watched = live.source.watch != null;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.76),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.roomMembersTitle),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 14),
                children: [
                  RoomMembers(
                    room: live,
                    model: model,
                    now: now,
                    onEnter: (cell) => Navigator.of(context).pop((enter: cell, sayTo: null, deleted: false)),
                    onSayTo: (seat) => Navigator.of(context).pop((enter: null, sayTo: seat, deleted: false)),
                    onSeatRemoved: onSeatRemoved,
                  ),
                  if (roomTakesMembers(model, live) && live.view.seats.isNotEmpty)
                    RoomAddMemberButton(
                      key: const ValueKey('room-members-add-member'),
                      label: l10n.roomAddMember,
                      onTap: () => unawaited(showAddHiveMemberSheet(context, room: live, model: model)),
                    )
                  else if (watched && live.view.seats.length >= hiveMaxRoomSeats)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                      child: Text(
                        l10n.hiveRoomSeatLimitReached(hiveMaxRoomSeats),
                        key: const ValueKey('room-members-seat-limit'),
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: DshColors.of(context).textTertiary),
                      ),
                    ),
                  const RoomTalkStylePick(),
                  if (watched) ...[
                    const SizedBox(height: 14),
                    RoomDeleteButton(
                      key: const ValueKey('room-members-delete-button'),
                      label: l10n.roomDelete,
                      onTap: () => unawaited(
                        confirmDeleteHiveRoom(context, live).then((deleted) {
                          if (deleted && context.mounted) {
                            Navigator.of(context).pop((enter: null, sayTo: null, deleted: true));
                          }
                        }),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    },
  ),
);
