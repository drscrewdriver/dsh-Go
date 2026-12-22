// Who is at work in a room right now, and on what: a line each under the talk, alive while
// they are. Agents say nothing while they work, so this is what tells the person that
// something is happening, and what.
//
// ```
//  ⬢ Codex  补登录测试                              3/5
//    编辑 login_test.dart    (a light runs over it)  19 分钟
//    运行 flutter test   读取 auth.dart     (what it did just before, fainter)
// ```

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../common/text_shimmer.dart';
import '../theme/theme.dart';
import 'hive_comb.dart';
import 'hive_doing.dart';
import 'hive_items.dart';

/// "12 分钟", "1 小时 5 分": how long something has been going on.
String roomSpan(L10n l10n, int from, int to) {
  final minutes = (to - from) ~/ 60_000;
  return minutes < 60 ? l10n.roomSpanMinutes(minutes) : l10n.roomSpanHours(minutes ~/ 60, minutes % 60);
}

/// Something an agent did or does: its sign and its words.
typedef HiveDeed = ({IconData icon, String text});

/// One who shows: its cell, the task it has in hand, and (where that is not plain) where it is.
typedef HiveLiveOf = ({HiveCell cell, RoomTask? task, String? where});

/// The members of [room] that are at work.
List<HiveLiveOf> roomWorkers(HiveRoom room, HiveModel model) => [
  for (final seat in room.view.seats.values)
    if (model.cells[room.cells[seat.id]] case final cell? when cell.busy)
      (cell: cell, task: room.view.held(seat.id), where: null),
];

/// What each of those watched does now, what it did just before (the latest last), and since
/// when it is at it. The Host tells only what goes on now; what went before is what was seen
/// here, so this is kept by whoever stays while the lines themselves come and go.
class HiveLiveMemory {
  final doing = <String, HiveDeed>{}, before = <String, List<HiveDeed>>{}, since = <String, int>{};

  void note(List<HiveLiveOf> who, int now) {
    final here = {for (final each in who) each.cell.id};
    for (final gone in since.keys.where((id) => !here.contains(id)).toList()) {
      doing.remove(gone);
      before.remove(gone);
      since.remove(gone);
    }
    for (final (:cell, task: _, where: _) in who) {
      since.putIfAbsent(cell.id, () => now);
      final call = cell.doing;
      if (call == null) continue;
      final deed = (icon: hiveDoingIcon(call), text: hiveDoingText(call));
      if (deed.text == doing[cell.id]?.text) continue;
      if (doing[cell.id] case final was?) {
        final earlier = before.putIfAbsent(cell.id, () => [])..add(was);
        if (earlier.length > 2) earlier.removeAt(0);
      }
      doing[cell.id] = deed;
    }
  }
}

/// Whoever of [who] is at work or waits, two lines each: who and on what, and what they do now.
class HiveLive extends StatefulWidget {
  const HiveLive({
    super.key,
    required this.who,
    required this.now,
    required this.onOpen,
    this.memory,
    this.trail = false,
  });

  final List<HiveLiveOf> who;
  final int now;
  final ValueChanged<HiveCell> onOpen;

  /// Kept by the one that shows this, when the lines may go while that one stays.
  final HiveLiveMemory? memory;

  /// Also what each did just before.
  final bool trail;

  @override
  State<HiveLive> createState() => _HiveLiveState();
}

class _HiveLiveState extends State<HiveLive> {
  late final _own = HiveLiveMemory();
  HiveLiveMemory get _memory => widget.memory ?? _own;

  @override
  void initState() {
    super.initState();
    _memory.note(widget.who, widget.now);
  }

  @override
  void didUpdateWidget(HiveLive old) {
    super.didUpdateWidget(old);
    _memory.note(widget.who, widget.now);
  }

  @override
  Widget build(BuildContext context) => HiveItems(
    items: [
      for (final (:cell, :task, :where) in widget.who)
        (
          id: cell.id,
          child: _Line(
            cell: cell,
            task: task,
            where: where,
            doing: _memory.doing[cell.id],
            before: widget.trail ? _memory.before[cell.id] ?? const [] : const [],
            since: task?.since ?? _memory.since[cell.id] ?? widget.now,
            now: widget.now,
            onTap: () => widget.onOpen(cell),
          ),
        ),
    ],
  );
}

class _Line extends StatelessWidget {
  const _Line({
    required this.cell,
    required this.task,
    required this.where,
    required this.doing,
    required this.before,
    required this.since,
    required this.now,
    required this.onTap,
  });

  final HiveCell cell;
  final RoomTask? task;

  /// The device it is on, where that is not plain from the page.
  final String? where;
  final HiveDeed? doing;
  final List<HiveDeed> before;
  final int since;
  final int now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final faint = AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary));
    final task = this.task, still = cell.still;
    // What it is at: waiting for the person, silent for long, a call it makes, or thinking.
    final (icon, words, alive) = cell.waiting
        ? (null, l10n.hiveWaitsForYou, false)
        : still != null
        ? (null, l10n.hiveStill(hiveStillMinutes(still, now)), false)
        : (doing?.icon, doing?.text ?? l10n.roomLiveThinking, cell.busy);
    return Semantics(
      button: true,
      label: '${cell.name}，$words',
      excludeSemantics: true,
      onTap: onTap,
      child: Pressable(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            spacing: 12,
            children: [
              HiveComb.of(cell, size: 38),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 3,
                  children: [
                    Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: cell.name,
                                  style: const TextStyle(fontWeight: FontWeight.w600),
                                ),
                                if ([?task?.title, ?where].join(' · ') case final about when about.isNotEmpty)
                                  TextSpan(
                                    text: '  $about',
                                    style: TextStyle(color: scheme.onSurfaceVariant),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        if (task != null && task.steps.isNotEmpty)
                          Text('${task.step}/${task.steps.length}', style: faint),
                      ],
                    ),
                    Row(
                      spacing: 8,
                      children: [
                        Expanded(
                          child: FluidTextSwap(
                            value: words,
                            child: Row(
                              spacing: 6,
                              children: [
                                if (icon != null) Icon(icon, size: 13, color: colors.textTertiary),
                                Expanded(
                                  child: TextShimmer(
                                    words,
                                    active: alive,
                                    exclusive: true,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cell.waiting ? scheme.primary : scheme.onSurfaceVariant,
                                      fontWeight: cell.waiting ? FontWeight.w600 : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (now - since >= 60_000) Text(roomSpan(l10n, since, now), style: faint),
                      ],
                    ),
                    // What it did just before, the latest first, fading as it gets older.
                    if (before.isNotEmpty && alive)
                      Text.rich(
                        TextSpan(
                          children: [
                            for (final (index, deed) in before.reversed.indexed)
                              TextSpan(
                                text: index == 0 ? deed.text : '   ${deed.text}',
                                style: TextStyle(color: colors.textTertiary.withValues(alpha: index == 0 ? 0.85 : 0.5)),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
