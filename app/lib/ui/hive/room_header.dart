import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_comb.dart';
import 'hive_recipient.dart';

/// The top of a room: back, what it is about and how far it is, and everybody in it. A tap on
/// its name opens what else there is to know; everybody, held, is the dial that picks whom the
/// next words are for (hive_recipient.dart).
class RoomHeader extends StatelessWidget {
  const RoomHeader({
    super.key,
    required this.room,
    required this.dial,
    required this.to,
    required this.onTo,
    required this.onMembers,
    this.onSide,
    this.onManage,
  });

  final HiveRoom room;

  /// The dial's own: nothing else may take its slide to the left.
  final GlobalKey dial;

  /// Whom the next words are for: a seat; null: everybody.
  final String? to;
  final ValueChanged<String?> onTo;
  final VoidCallback onMembers;

  /// Opens the side, where there is one; the same as the pull to the left, for who does not pull.
  final VoidCallback? onSide;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, view = room.view;
    final seat = view.seats[to], tasks = view.tasks.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Row(
        spacing: 8,
        children: [
          GlassIconButton(
            icon: AppIcons.back,
            tooltip: l10n.commonBack,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          // As wide as its words and no wider than the room.
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: GlassSurface(
                tier: GlassTier.chrome,
                stadium: true,
                onTap: onSide,
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(tasks > 0 ? 9 : 16, 5, 16, 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 9,
                    children: [
                      // How far the whole room is, as a cell of the hive.
                      if (tasks > 0)
                        HiveComb.far(done: room.done, total: tasks, waiting: room.question != null, size: 28),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              namesRoute: true,
                              child: Text(
                                view.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            Text(
                              // Where they are is worth a word once that is more than one place.
                              room.spread
                                  ? l10n.hiveCountsQuiet(
                                      {for (final seat in view.seats.values) seat.node}.length,
                                      view.seats.length,
                                    )
                                  : l10n.roomMembers(view.seats.length),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          HiveDial(
            key: dial,
            semanticLabel: l10n.hiveRecipientKey(seat == null ? l10n.hiveEverybody : hiveSeatName(seat)),
            options: [
              (id: null, agent: '', name: l10n.hiveEverybody),
              for (final seat in view.seats.values) (id: seat.id, agent: seat.agent, name: hiveSeatName(seat)),
            ],
            selected: seat?.id,
            onChanged: onTo,
            onTap: onMembers,
            // More members than the dial has places for: the rest are in the same sheet.
            onMore: onMembers,
            moreLabel: l10n.commonMore,
            child: GlassSurface(
              tier: GlassTier.chrome,
              stadium: true,
              child: Padding(
                padding: const EdgeInsets.all(8),
                // One picked: that one alone; else everybody.
                child: AnimatedSize(
                  duration: AppMotion.of(context, AppMotion.standard),
                  curve: AppMotion.glide,
                  child: AnimatedSwitcher(
                    duration: AppMotion.of(context, AppMotion.standard),
                    switchInCurve: AppMotion.enter,
                    layoutBuilder: (current, _) => current ?? const SizedBox.shrink(),
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: Tween(begin: 0.7, end: 1.0).animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: seat != null
                        ? Row(
                            key: ValueKey(seat.id),
                            mainAxisSize: MainAxisSize.min,
                            spacing: 4,
                            children: [
                              Text(
                                '@',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              HiveMark(seat.agent, name: seat.label, size: 27),
                            ],
                          )
                        : view.seats.isEmpty
                        ? Padding(
                            key: const ValueKey('room-dial-empty'),
                            padding: const EdgeInsets.all(4),
                            child: Icon(AppIcons.addMember, size: 19, color: scheme.onSurfaceVariant),
                          )
                        : HiveMarkStack(roomMarks(room), key: const ValueKey('all'), size: 27),
                  ),
                ),
              ),
            ),
          ),
          if (onManage case final onManage?)
            GlassIconButton(
              key: const ValueKey('room-manage-button'),
              icon: AppIcons.more,
              tooltip: l10n.roomManage,
              onPressed: onManage,
            ),
        ],
      ),
    );
  }
}
