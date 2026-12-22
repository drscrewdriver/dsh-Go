// Her on the water, and how close you are: six pearls along it from her. Those you have come to
// are up on the surface, the one you are at the largest and named; the rest are still under.

import 'dart:async';

import 'package:flutter/material.dart';

import '../common/app_sheet.dart';
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';
import 'companion_log_water.dart';
import 'companion_orb.dart';
import 'companion_water.dart';

class CompanionHerWater extends StatefulWidget {
  const CompanionHerWater({super.key, required this.her, required this.name, this.title, this.label, this.step = 0});

  final Widget her;
  final Widget name;

  /// What the pearls are, for who can't see them, and what the one you are at is called. Null: she
  /// has no bond yet, and there is only water.
  final String? title;
  final String? label;
  final int step;

  static const steps = 6;

  /// How deep she floats.
  static const _draught = 17.0;
  static const _start = kSheetGutter + companionOrbSize + 24;
  static const _end = 34.0;

  static double _at(int step, double width) => _start + step * (width - _start - _end) / (steps - 1);

  @override
  State<CompanionHerWater> createState() => _CompanionHerWaterState();
}

class _CompanionHerWaterState extends State<CompanionHerWater> with SingleTickerProviderStateMixin {
  /// The pearls coming up, and then the ring the last one makes.
  late final _up = AnimationController(vsync: this, duration: const Duration(milliseconds: 1900));
  late final _named = CurvedAnimation(parent: _up, curve: const Interval(0.3, 0.55));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _up.value = 1;
    } else if (_up.isDismissed) {
      unawaited(_up.forward());
    }
  }

  @override
  void didUpdateWidget(CompanionHerWater old) {
    super.didUpdateWidget(old);
    if (widget.step != old.step && !AppMotion.reduced(context)) unawaited(_up.forward(from: 0));
  }

  @override
  void dispose() {
    _named.dispose();
    _up.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final below = MediaQuery.textScalerOf(context).scale(16) + 16;
    return CustomPaint(
      foregroundPainter: _HerWaterPainter(
        _up,
        below: below,
        step: widget.label == null ? -1 : widget.step,
        water: CompanionLogWaterColors.of(context),
        under: DshColors.of(context).textTertiary,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(kSheetGutter, 6, kSheetGutter, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                widget.her,
                const SizedBox(width: 16),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: CompanionHerWater._draught + 14),
                    child: widget.name,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: below,
            child: switch (widget.label) {
              null => null,
              final label => CustomSingleChildLayout(
                delegate: _Under(widget.step),
                child: FadeTransition(
                  opacity: _named,
                  child: Text(
                    label,
                    semanticsLabel: '${widget.title} $label',
                    style: Theme.of(context).textTheme.labelMedium
                        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// The name under the pearl it is of.
class _Under extends SingleChildLayoutDelegate {
  const _Under(this.step);

  final int step;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (CompanionHerWater._at(step, size.width) - childSize.width / 2).clamp(0, size.width - childSize.width - 8),
    -1,
  );

  @override
  bool shouldRelayout(_Under old) => old.step != step;
}

class _HerWaterPainter extends CustomPainter {
  _HerWaterPainter(this.up, {required this.below, required this.step, required this.water, required this.under})
    : super(repaint: up);

  final Animation<double> up;
  final double below;

  /// The pearl you are at, or -1 for none of them.
  final int step;
  final CompanionLogWaterColors water;
  final Color under;

  @override
  void paint(Canvas canvas, Size size) {
    final surface = size.height - below - CompanionHerWater._draught;
    final from = CompanionHerWater._at(step < 0 ? 0 : step, size.width);
    final top = companionSwell(size.width, surface, from: from, ripple: const Interval(0.35, 1).transform(up.value));
    Color line(double share) => water.line.withValues(alpha: water.line.a * share);
    canvas
      ..drawPath(
        Path.from(top)
          ..lineTo(size.width, size.height)
          ..lineTo(0, size.height)
          ..close(),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [line(0.34), line(0)],
          ).createShader(Rect.fromLTRB(0, surface, size.width, size.height)),
      )
      ..drawPath(
        top,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..shader = LinearGradient(colors: [line(0.3), line(1), line(1), line(0.3)]).createShader(Offset.zero & size),
      );
    if (step < 0) return;
    for (var at = 0; at < CompanionHerWater.steps; at++) {
      final x = CompanionHerWater._at(at, size.width);
      if (at > step) {
        canvas.drawCircle(Offset(x, surface + 9), 2.2, Paint()..color = under.withValues(alpha: 0.32));
        continue;
      }
      // One after another, each from under the surface.
      final t = Interval(0.05 * at, 0.05 * at + 0.26, curve: AppMotion.enter).transform(up.value);
      paintCompanionPearl(canvas, Offset(x, surface + 9 * (1 - t)), at == step ? 8 : 5.5, water.line, t);
    }
  }

  @override
  bool shouldRepaint(_HerWaterPainter old) =>
      old.step != step || old.below != below || old.water != water || old.under != under;
}
