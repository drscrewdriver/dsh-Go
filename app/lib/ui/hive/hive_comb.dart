import 'package:flutter/material.dart';

import '../../state/hive_state.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_layout.dart' show hiveHexagon;
import 'hive_tint.dart';

/// A cell of the map in small, for a line of text: who it is, and by the honey in it how far
/// it is; one that waits for the person has their colour at its foot, as on the map.
class HiveComb extends StatelessWidget {
  const HiveComb({
    super.key,
    required this.agent,
    required this.name,
    this.level = 0,
    this.waiting = false,
    this.size = 34,
    this.mark,
  });

  /// How far something is that is nobody's in particular; ticked off once it is all done.
  HiveComb.far({super.key, required int done, required int total, this.waiting = false, this.size = 34})
    : agent = '',
      name = '',
      level = total == 0 ? 0 : done / total,
      mark = total > 0 && done == total
          ? Builder(
              builder: (context) => Icon(AppIcons.done, size: size * 0.5, color: HiveTint.of(context).honeyInk),
            )
          : const SizedBox.shrink();

  HiveComb.of(HiveCell cell, {super.key, this.size = 34})
    : agent = cell.agent,
      name = cell.name,
      waiting = cell.waiting,
      mark = null,
      level = hiveLevel(cell);

  final String agent;
  final String name;

  /// 0 to 1.
  final double level;
  final bool waiting;
  final double size;

  /// In place of who it is.
  final Widget? mark;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: size,
      child: TweenAnimationBuilder<Offset>(
        // How far it is, and whether it waits.
        tween: Tween(end: Offset(level.clamp(0.0, 1.0), waiting ? 1 : 0)),
        duration: AppMotion.of(context, AppMotion.slow),
        curve: AppMotion.glide,
        builder: (context, at, child) => CustomPaint(painter: _Comb(at.dx, at.dy, HiveTint.of(context)), child: child),
        child: Center(
          child: mark ?? HiveGlyph(agent, name: name, size: size * 0.44),
        ),
      ),
    ),
  );
}

/// How full the cell of [cell] stands.
double hiveLevel(HiveCell cell) => switch (cell.task) {
  // At work on nothing that has steps: there is honey, but how much says nothing.
  null => cell.busy ? 0.1 : 0,
  final task => (task.step + 0.35) / ((task.steps.isEmpty ? 1 : task.steps.length) + 0.35),
};

class _Comb extends CustomPainter {
  _Comb(this.level, this.yours, this.tint);

  final double level;
  final double yours;
  final HiveTint tint;

  @override
  void paint(Canvas canvas, Size size) {
    final at = size.center(Offset.zero), outer = size.width / 2, shape = hiveHexagon(at, outer), fill = Paint();
    canvas
      ..drawPath(
        shape,
        fill
          ..color = Color.lerp(
            tint.ghost.withValues(alpha: tint.dark ? 0.1 : 0.075),
            tint.accent.withValues(alpha: 0.14),
            yours,
          )!,
      )
      ..save()
      ..clipPath(shape);
    if (level > 0.004) {
      // The tip holds little: a first step already shows.
      final top = at.dy + outer - outer * 2 * (0.16 + level * 0.84);
      canvas.drawRect(
        Rect.fromLTRB(0, top, size.width, size.height),
        fill..color = tint.honeyIn.withValues(alpha: (tint.honeyIn.a * 1.25).clamp(0.0, 1.0) * (1 - yours)),
      );
    }
    if (yours > 0) {
      canvas.drawRect(
        Rect.fromLTRB(0, at.dy + outer - outer * 0.62 * yours, size.width, size.height),
        fill..color = tint.accent.withValues(alpha: yours),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Comb old) => old.level != level || old.yours != yours || old.tint != tint;
}
