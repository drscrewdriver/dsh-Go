// What was said and settled, the latest first: one after another in the same room stand under
// its name. A conclusion or a question reads at once; that somebody took a task or put it down
// is said small.
//
// ```
//   登录重构                                      11 分钟前
//   ◉  好，我这边一起改。                     › ✳
//   ✳  做完了「给提交按钮上锁」                  ✓   21 分钟前
// ```

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_items.dart';
import 'hive_tint.dart';

/// Events of one room one after another, the latest first; [room] null: outside any.
typedef HiveNewsRun = ({HiveRoom? room, List<HiveEvent> events});

/// What of [model] is worth telling: the latest [most] of it.
List<HiveEvent> hiveNews(HiveModel model, {int most = 24}) {
  // That a task was taken says nothing more once it is done.
  final finished = {
    for (final event in model.events)
      if (event.kind == HiveEventKind.done) (event.from, event.room, event.task?.id),
  };
  return model.events.reversed
      .where(hiveEventListed)
      .where(
        (event) => event.kind != HiveEventKind.claim || !finished.contains((event.from, event.room, event.task?.id)),
      )
      .take(most)
      .toList();
}

List<HiveNewsRun> hiveNewsRuns(HiveModel model, List<HiveEvent> events) {
  final runs = <HiveNewsRun>[];
  for (final event in events) {
    if (runs.lastOrNull case final last? when last.room?.id == event.room) {
      last.events.add(event);
    } else {
      runs.add((room: model.room(event.room), events: [event]));
    }
  }
  return runs;
}

/// The news, a sliver.
class HiveNewsList extends StatelessWidget {
  const HiveNewsList({
    super.key,
    required this.model,
    required this.events,
    required this.now,
    required this.onOpen,
    required this.onPick,
  });

  final HiveModel model;
  final List<HiveEvent> events;
  final int now;

  final ValueChanged<String> onOpen;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final runs = hiveNewsRuns(model, events);
    return SliverList.builder(
      itemCount: runs.length,
      // The oldest event of a run stays while newer ones join it.
      itemBuilder: (context, index) => _Run(
        key: ValueKey(runs[index].events.last.id),
        run: runs[index],
        model: model,
        now: now,
        first: index == 0,
        onOpen: onOpen,
        onPick: onPick,
      ),
    );
  }
}

class _Run extends StatelessWidget {
  const _Run({
    super.key,
    required this.run,
    required this.model,
    required this.now,
    required this.first,
    required this.onOpen,
    required this.onPick,
  });

  final HiveNewsRun run;
  final HiveModel model;
  final int now;
  final bool first;
  final ValueChanged<String> onOpen;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), room = run.room, events = run.events;
    final faint = AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary));
    final latest = hiveAgo(l10n, events.first.time, now);
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Where it happened, and when it last did.
          if (room != null && model.rooms.length > 1)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: feelTap(() => onOpen(room.id)),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: Text(
                        room.view.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                    Text(latest, style: faint),
                  ],
                ),
              ),
            ),
          HiveItems(
            items: [
              for (final (index, event) in events.indexed)
                (
                  id: event.id,
                  child: _Row(
                    event: event,
                    model: model,
                    // Each time is said once.
                    time: () {
                      final time = hiveAgo(l10n, event.time, now);
                      final above = index == 0
                          ? (room != null && model.rooms.length > 1 ? latest : null)
                          : hiveAgo(l10n, events[index - 1].time, now);
                      return time == above ? null : time;
                    }(),
                    onTap: () => event.room == null ? onPick(event.from) : onOpen(event.room!),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Who, what, to whom: one line.
class _Row extends StatelessWidget {
  const _Row({required this.event, required this.model, required this.time, required this.onTap});

  final HiveEvent event;
  final HiveModel model;
  final String? time;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final to = event.kind == HiveEventKind.say && !event.all ? model.who(event.to.firstOrNull) : null;
    final small = switch (event.kind) {
      HiveEventKind.claim || HiveEventKind.back || HiveEventKind.afresh => true,
      _ => false,
    };
    final ink = switch (event.kind) {
      HiveEventKind.need => scheme.primary,
      HiveEventKind.trouble => colors.warning,
      _ => small ? colors.textTertiary : scheme.onSurface,
    };
    return Semantics(
      button: true,
      child: Pressable(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: small ? 5 : 7),
          child: Row(
            children: [
              SizedBox(
                width: 20,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: HiveGlyph.of(model.who(event.from), size: small ? 14 : 17),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hiveEventText(l10n, event),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: (small ? theme.textTheme.bodySmall : theme.textTheme.bodyMedium)?.copyWith(
                    color: ink,
                    fontWeight: event.kind == HiveEventKind.need ? FontWeight.w600 : null,
                  ),
                ),
              ),
              // Whom it was for, or that it is done: after the words, so that those all begin on
              // one line, and in a column of its own.
              if (to != null) ...[
                const SizedBox(width: 10),
                Icon(AppIcons.disclosure, size: 9, color: colors.textTertiary),
                const SizedBox(width: 5),
                HiveGlyph.of(to, size: 15),
              ] else if (event.kind == HiveEventKind.done) ...[
                const SizedBox(width: 10),
                SizedBox(width: 15, child: Icon(AppIcons.done, size: 13, color: HiveTint.of(context).honeyInk)),
              ],
              if (time != null || to != null || event.kind == HiveEventKind.done)
                SizedBox(
                  width: MediaQuery.textScalerOf(context).scale(58),
                  child: Text(
                    time ?? '',
                    maxLines: 1,
                    textAlign: TextAlign.end,
                    style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
