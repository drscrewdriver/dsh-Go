// The foot of her stage. Low water stands there with the input and the section's bar in it; it
// comes up to carry her words while she speaks and goes back down after. Opening the log is
// the same water, risen over the room (companion_tide.dart, companion_log_water.dart).

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import 'companion_log_water.dart';
import 'companion_tide.dart';

/// Water behind [child], its surface [air] above it.
class CompanionShore extends StatefulWidget {
  const CompanionShore({super.key, this.rise, this.said, this.air = companionShoreAir, required this.child});

  /// How far it has come up as the log's: from the first of it the log draws the water.
  final Animation<double>? rise;

  /// What was said last: each new thing sends a ring out along the surface.
  final Object? said;
  final double air;
  final Widget child;

  @override
  State<CompanionShore> createState() => _CompanionShoreState();
}

class _CompanionShoreState extends State<CompanionShore> with SingleTickerProviderStateMixin {
  late final _ripple = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));

  Animation<double> get _rise => widget.rise ?? kAlwaysDismissedAnimation;

  @override
  void didUpdateWidget(CompanionShore old) {
    super.didUpdateWidget(old);
    if (widget.said != null && widget.said != old.said && !AppMotion.reduced(context)) _ripple.forward(from: 0);
  }

  @override
  void dispose() {
    _ripple.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _ShorePainter(
                _ripple,
                _rise,
                CompanionLogWaterColors.of(context),
                clear: math.max(12, widget.air),
              ),
            ),
          ),
        ),
      ),
      AnimatedBuilder(
        animation: _rise,
        child: widget.child,
        builder: (_, child) => Padding(
          padding: EdgeInsets.only(top: widget.air * (1 - _rise.value)),
          child: child,
        ),
      ),
    ],
  );
}

/// What stands in the low water: under before the log's lines are out, and up again after them.
/// Under, it is still there, as her words go on arriving in it. [onHeight]: how tall it stands.
class CompanionAshore extends StatelessWidget {
  const CompanionAshore({super.key, required this.rise, required this.onHeight, required this.child});

  final Animation<double> rise;
  final ValueChanged<double> onHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: rise,
    child: CompanionUnder(
      water: rise,
      child: CompanionMeasured(onHeight: onHeight, child: child),
    ),
    builder: (_, child) => ClipRect(
      clipBehavior: rise.value > 0 ? Clip.hardEdge : Clip.none,
      child: Align(alignment: Alignment.topCenter, heightFactor: 1 - rise.value, child: child),
    ),
  );
}

class _ShorePainter extends CustomPainter {
  _ShorePainter(this.ripple, this.rise, this.colors, {required this.clear})
    : super(repaint: Listenable.merge([ripple, rise]));

  final Animation<double> ripple;
  final Animation<double> rise;
  final CompanionLogWaterColors colors;

  /// How far down it can still be seen through.
  final double clear;

  @override
  void paint(Canvas canvas, Size size) {
    if (rise.value > 0) return;
    paintCompanionWater(
      canvas,
      size,
      surface: companionShoreSurface,
      from: size.width / 2,
      ripple: ripple.value,
      clear: clear,
      colors: colors,
    );
  }

  @override
  bool shouldRepaint(_ShorePainter old) => old.colors != colors || old.clear != clear || old.rise != rise;
}
