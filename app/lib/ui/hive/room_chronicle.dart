// A room read at a glance and read back: at the side, first where it stands in three parts
// (what got done, what is held up, what waits for the person), then its hours down a slim
// axis as the chat's own timeline has them: a square for work, a ring for talk, the time
// beside the mark and what it was under it, a stretch with nothing in it folded to a dashed line.
// All of it is worked out from the room's records; no model writes it.
//
// ```
//  ● 时间解析要不要引一个小依赖？
//  ✓ 找出重复提交  连点两次会发出两个请求
//
//  ■ 21:40
//  │ ✳ 做完了「给提交按钮上锁」
//  ┊ 休止 35 分钟
//  ○ 21:02 · 3 句话
// ```

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/smooth_size.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_ask.dart' show hiveAsksOf;
import 'hive_bits.dart';
import 'hive_doing.dart';
import 'hive_tint.dart';
import 'room_live.dart' show roomSpan;

/// Where [room] stands: what waits for the person, what is held up, and what got done, the
/// latest first. A line each, a mark in front that says which of the three it is.
class RoomDigest extends StatefulWidget {
  const RoomDigest._({required this.yours, required this.held, required this.done});

  final List<String> yours;
  final List<String> held;
  final List<RoomTask> done;

  /// Null where there is nothing to say.
  static RoomDigest? of(HiveRoom room, HiveModel model, L10n l10n, int now) {
    final view = room.view;
    String nameOf(String? seat) => view.seats[seat] == null ? '' : hiveSeatName(view.seats[seat]!);
    final done = view.tasks.values.where((task) => task.state == RoomTaskState.done).toList()
      ..sort((a, b) => b.time.compareTo(a.time));
    final held = <String>[
      if (view.paused) l10n.roomPaused,
      for (final task in view.tasks.values)
        if (task.state == RoomTaskState.doing)
          if (model.cells[room.cells[task.who]]?.still case final since?)
            l10n.roomDigestSilent(nameOf(task.who), task.title, hiveStillMinutes(since, now)),
      if (model.stuck(room, now) case final task?) l10n.roomStuck(task.title),
      if (!room.over && room.away.isNotEmpty) l10n.roomAway(room.away.map((seat) => hiveSeatName(seat)).join('、')),
      // What cannot start before something else is done, the first two of them.
      ...[
        for (final task in view.tasks.values)
          if (task.state == RoomTaskState.open)
            if (task.needs
                    .map((id) => view.tasks[id])
                    .nonNulls
                    .where((each) => each.state != RoomTaskState.done)
                    .firstOrNull
                case final other?)
              l10n.roomDigestWaits(task.title, other.title),
      ].take(2),
    ];
    final yours = <String>[
      for (final task in view.tasks.values)
        if (task.state == RoomTaskState.need)
          headlineOf(task.question ?? '').isEmpty ? task.title : headlineOf(task.question!),
      for (final ask in hiveAsksOf(model, room: room.id)) '${ask.name}：${ask.title}',
      for (final cell in model.heldUp(room))
        if (cell.asks.isEmpty) l10n.roomHeldUp(cell.name),
    ];
    if (done.isEmpty && held.isEmpty && yours.isEmpty) return null;
    return RoomDigest._(yours: yours, held: held, done: done);
  }

  @override
  State<RoomDigest> createState() => _RoomDigestState();
}

class _RoomDigestState extends State<RoomDigest> {
  static const _few = 3;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), tint = HiveTint.of(context), colors = DshColors.of(context);
    final done = widget.done;
    return SmoothSize(
      duration: AppMotion.of(context, AppMotion.collapse),
      curve: AppMotion.collapseCurve,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 7,
        children: [
          for (final line in widget.yours) _Line(line, mark: tint.accent, ink: tint.accent, says: l10n.roomDigestYours),
          for (final line in widget.held) _Line(line, mark: colors.warning, says: l10n.roomDigestStuck),
          // What it came to after its name.
          for (final task in _all ? done : done.take(_few)) _Line(headlineOf(task.result ?? ''), lead: task.title),
          if (!_all && done.length > _few)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 22),
                child: Pressable(
                  onTap: feelTap(() => setState(() => _all = true)),
                  behavior: HitTestBehavior.opaque,
                  child: Text(
                    '+${done.length - _few}',
                    style: AppType.tabular(
                      theme.textTheme.labelLarge!.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A line of the digest: ticked off when it is [lead] that got done, else a dot in [mark].
class _Line extends StatelessWidget {
  const _Line(this.text, {this.lead, this.mark, this.ink, this.says});

  final String text;

  /// Said first, a little heavier: what the line is about.
  final String? lead;
  final Color? mark;
  final Color? ink;

  /// What [mark] says to whoever does not see it.
  final String? says;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, mark = this.mark;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        SizedBox(
          width: 14,
          height: 20,
          child: Center(
            child: mark == null
                ? Icon(AppIcons.done, size: 13, color: HiveTint.of(context).honeyInk)
                : DecoratedBox(
                    decoration: ShapeDecoration(shape: const CircleBorder(), color: mark),
                    child: const SizedBox.square(dimension: 6),
                  ),
          ),
        ),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                if (lead case final lead?) TextSpan(text: text.isEmpty ? lead : '$lead  '),
                TextSpan(
                  text: text,
                  style: lead == null ? null : TextStyle(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            semanticsLabel: says == null ? null : '$says：$text',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: ink ?? scheme.onSurface, height: 1.5),
          ),
        ),
      ],
    );
  }
}

/// Work events or words close together: one entry on the axis.
typedef _Entry = ({bool talk, List<HiveEvent> events});

/// The hours of [room] down an axis, the latest first.
class RoomChronicle extends StatefulWidget {
  const RoomChronicle({super.key, required this.room, required this.model, required this.now});

  final HiveRoom room;
  final HiveModel model;
  final int now;

  /// Things this close together are one burst.
  static const burst = 5 * 60 * 1000;

  /// A pause at least this long shows as a gap on the axis.
  static const idle = 30 * 60 * 1000;

  /// How many entries show before the rest is asked for.
  static const first = 8;

  @override
  State<RoomChronicle> createState() => _RoomChronicleState();
}

class _RoomChronicleState extends State<RoomChronicle> {
  bool _all = false;

  List<_Entry> _entries() {
    final entries = <_Entry>[];
    for (final event in widget.model.events.where((event) => event.room == widget.room.id)) {
      final talk = event.kind == HiveEventKind.say, last = entries.lastOrNull;
      if (last != null && last.talk == talk && event.time - last.events.last.time <= RoomChronicle.burst) {
        last.events.add(event);
      } else {
        entries.add((talk: talk, events: [event]));
      }
    }
    return entries.reversed.toList();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, entries = _entries();
    if (entries.isEmpty) return const SizedBox.shrink();
    final shown = _all ? entries : entries.take(RoomChronicle.first).toList();
    final clock = DateFormat.Hm(l10n.localeName), day = DateFormat.Md(l10n.localeName);
    final today = DateTime.fromMillisecondsSinceEpoch(widget.now);
    String at(int ms) {
      final time = DateTime.fromMillisecondsSinceEpoch(ms);
      return DateUtils.isSameDay(time, today) ? clock.format(time) : '${day.format(time)} ${clock.format(time)}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, entry) in shown.indexed) ...[
          // Steps and nothing else: a line on the axis, no card.
          if (!entry.talk && entry.events.every((event) => event.kind == HiveEventKind.step))
            _AxisRow(
              time: at(entry.events.last.time),
              sub: [
                {for (final event in entry.events) ?widget.model.who(event.from)?.name}.join('、'),
                l10n.roomChronicleSteps(entry.events.length),
              ].join(' '),
              above: index > 0,
              below: index < shown.length - 1 || shown.length < entries.length,
              mark: _Mark.square(DshColors.of(context).textTertiary.withValues(alpha: 0.6)),
            )
          else
            _AxisRow(
              time: at(entry.events.last.time),
              // A burst that ran on for a while says for how long.
              sub: entry.talk
                  ? l10n.roomChronicleSaid(entry.events.length)
                  : entry.events.last.time - entry.events.first.time >= 60_000
                  ? roomSpan(l10n, entry.events.first.time, entry.events.last.time)
                  : null,
              above: index > 0,
              below: index < shown.length - 1 || shown.length < entries.length,
              mark: entry.talk
                  ? _Mark.ring(DshColors.of(context).textTertiary)
                  : _Mark.square(_colour(context, entry.events)),
              child: entry.talk ? _Talk(entry.events, model: widget.model) : _Work(entry.events, model: widget.model),
            ),
          if (index < shown.length - 1)
            if (entry.events.first.time - shown[index + 1].events.last.time case final gap
                when gap >= RoomChronicle.idle)
              _Gap(l10n.roomChronicleGap(roomSpan(l10n, 0, gap))),
        ],
        if (shown.length < entries.length)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: const EdgeInsets.only(left: _axisWidth + _axisGap - 10),
              child: TextButton(
                onPressed: feelTap(() => setState(() => _all = true)),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: Text(l10n.roomChronicleMore(entries.length - shown.length)),
              ),
            ),
          ),
      ],
    );
  }

  /// A burst takes the colour of the weightiest thing in it.
  static Color _colour(BuildContext context, List<HiveEvent> events) {
    final tint = HiveTint.of(context);
    bool has(HiveEventKind kind) => events.any((event) => event.kind == kind);
    if (has(HiveEventKind.need)) return tint.accent;
    if (has(HiveEventKind.trouble) || has(HiveEventKind.back)) return DshColors.of(context).warning;
    if (has(HiveEventKind.done)) return tint.honey;
    return DshColors.of(context).textTertiary;
  }
}

const _axisWidth = 14.0, _axisGap = 8.0, _timeLine = 18.0;

/// The mark on the axis: a square for work, a ring for talk.
class _Mark extends StatelessWidget {
  const _Mark.square(this.color) : ring = false;
  const _Mark.ring(this.color) : ring = true;

  final Color color;
  final bool ring;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: AppMotion.of(context, AppMotion.standard),
    width: ring ? 9 : 8,
    height: ring ? 9 : 8,
    decoration: ring
        ? BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 1.6),
          )
        : BoxDecoration(borderRadius: BorderRadius.circular(2.5), color: color),
  );
}

/// One entry on the axis: its mark with its time beside it, its card under them, the axis
/// running on above and below.
class _AxisRow extends StatelessWidget {
  const _AxisRow({
    required this.time,
    required this.mark,
    required this.above,
    required this.below,
    this.child,
    this.sub,
  });

  final String time;
  final String? sub;
  final Widget mark;
  final bool above;
  final bool below;

  /// The card under the time; without one the row is the line alone.
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CustomPaint(
      painter: _Axis(above: above, below: below, color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _axisWidth,
            height: _timeLine,
            child: Center(child: mark),
          ),
          const SizedBox(width: _axisGap),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: child == null ? 8 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  SizedBox(
                    height: _timeLine,
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text.rich(
                        TextSpan(
                          text: time,
                          children: [
                            if (sub case final sub?)
                              TextSpan(
                                text: '  ·  $sub',
                                style: TextStyle(
                                  color: DshColors.of(context).textTertiary,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        style: AppType.tabular(
                          theme.textTheme.labelMedium!.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  ?child,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「┊ 休止 35 分钟」: a stretch with nothing in it, the axis dashed through it.
class _Gap extends StatelessWidget {
  const _Gap(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CustomPaint(
      painter: _Axis(
        above: false,
        below: true,
        dashed: true,
        color: theme.colorScheme.outlineVariant.withValues(alpha: 0.8),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(_axisWidth + _axisGap, 2, 0, 14),
        child: Text(
          text,
          style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary)),
        ),
      ),
    );
  }
}

/// The axis through a row: above the mark, below it, or dashed the whole way for a gap.
class _Axis extends CustomPainter {
  const _Axis({required this.above, required this.below, required this.color, this.dashed = false});

  final bool above;
  final bool below;
  final bool dashed;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const x = _axisWidth / 2, y = _timeLine / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    if (dashed) {
      for (var top = 2.0; top < size.height; top += 6) {
        canvas.drawLine(Offset(x, top), Offset(x, (top + 2.5).clamp(0, size.height)), paint);
      }
      return;
    }
    // The axis stops short of the mark, so a ring stays a ring.
    if (above) canvas.drawLine(const Offset(x, 0), const Offset(x, y - 8), paint);
    if (below) canvas.drawLine(const Offset(x, y + 8), Offset(x, size.height), paint);
  }

  @override
  bool shouldRepaint(_Axis old) =>
      old.above != above || old.below != below || old.dashed != dashed || old.color != color;
}

/// A burst of work: who took, finished, gave back or asked what; steps in between as a number.
class _Work extends StatelessWidget {
  const _Work(this.events, {required this.model});

  final List<HiveEvent> events;
  final HiveModel model;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), tint = HiveTint.of(context);
    final faint = DshColors.of(context).textTertiary;
    // Taking a task says nothing more once the same burst has it done.
    final done = {
      for (final event in events)
        if (event.kind == HiveEventKind.done) (event.from, event.task?.id),
    };
    final lines = [
      for (final event in events.reversed)
        if (event.kind != HiveEventKind.step)
          if (event.kind != HiveEventKind.claim || !done.contains((event.from, event.task?.id))) event,
    ];
    final steps = events.where((event) => event.kind == HiveEventKind.step).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        for (final event in lines.take(4))
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 7,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2.5), child: HiveGlyph.of(model.who(event.from), size: 14)),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: hiveEventText(l10n, event),
                    children: [
                      // What it came to, after that it is done.
                      if (event.kind == HiveEventKind.done)
                        if (headlineOf(event.task?.result ?? '') case final said when said.isNotEmpty)
                          TextSpan(
                            text: '  $said',
                            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                          ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    height: 1.45,
                    color: switch (event.kind) {
                      HiveEventKind.need => tint.accent,
                      HiveEventKind.trouble || HiveEventKind.back => DshColors.of(context).warning,
                      _ => theme.colorScheme.onSurface,
                    },
                    fontWeight: event.kind == HiveEventKind.done ? FontWeight.w600 : null,
                  ),
                ),
              ),
            ],
          ),
        if (lines.length > 4 || steps > 0)
          Text(
            [if (lines.length > 4) '+${lines.length - 4}', if (steps > 0) l10n.roomChronicleSteps(steps)].join(' · '),
            style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: faint)),
          ),
      ],
    );
  }
}

/// Words that went back and forth: the last few, who said each.
class _Talk extends StatelessWidget {
  const _Talk(this.events, {required this.model});

  final List<HiveEvent> events;
  final HiveModel model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        for (final event in events.reversed.take(3))
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 7,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2.5), child: HiveGlyph.of(model.who(event.from), size: 14)),
              Expanded(
                child: Text(
                  event.headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(height: 1.45, color: theme.colorScheme.onSurface),
                ),
              ),
            ],
          ),
        if (events.length > 3)
          Text(
            '+${events.length - 3}',
            style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary)),
          ),
      ],
    );
  }
}
