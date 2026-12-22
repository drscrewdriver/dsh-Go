// The room's one ornament: a line of water. It parts the days in her log, moves while she
// is thinking, carries the pearls of how close you are, and has a tail, a pearl or a paper
// boat on it where there is nothing yet.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import '../theme/semantic_colors.dart';

/// A ripple from [size]'s left edge to its right, about its middle. [swell] is how high the
/// water stands at a point along it (0 to 1 from the left).
Path companionRipple(Size size, {double length = 18, double phase = 0, required double Function(double at) swell}) {
  final path = Path();
  final middle = size.height / 2;
  for (var x = 0.0; ; x = math.min(x + 1.5, size.width)) {
    final y = middle + math.sin((x / length + phase) * 2 * math.pi) * swell(x / size.width);
    x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    if (x >= size.width) return path;
  }
}

const _nacre = Color(0xFFFF9DB5);

/// A pearl, faintly pink and with the [water] it is in on its underside.
void paintCompanionPearl(Canvas canvas, Offset centre, double radius, Color water, [double shown = 1]) {
  canvas.drawCircle(
    centre,
    radius,
    Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.42),
        radius: 0.95,
        colors: [
          for (final color in [
            Colors.white,
            Color.lerp(Colors.white, _nacre, 0.4)!,
            Color.lerp(_nacre, water.withValues(alpha: 1), 0.35)!,
          ])
            color.withValues(alpha: shown),
        ],
        stops: const [0.12, 0.6, 1],
      ).createShader(Rect.fromCircle(center: centre, radius: radius)),
  );
}

/// A still line of water that fades out towards an end (or both).
class CompanionWaterline extends StatelessWidget {
  const CompanionWaterline({
    super.key,
    this.height = 6,
    this.swell = 1.5,
    this.fadeStart = false,
    this.fadeEnd = false,
    this.color,
  });

  final double height;
  final double swell;
  final bool fadeStart;
  final bool fadeEnd;
  final Color? color;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size(double.infinity, height),
    painter: _WaterlinePainter(
      color: color ?? DshColors.of(context).textTertiary.withValues(alpha: 0.42),
      swell: swell,
      fadeStart: fadeStart,
      fadeEnd: fadeEnd,
    ),
  );
}

class _WaterlinePainter extends CustomPainter {
  const _WaterlinePainter({required this.color, required this.swell, required this.fadeStart, required this.fadeEnd});

  final Color color;
  final double swell;
  final bool fadeStart;
  final bool fadeEnd;

  @override
  void paint(Canvas canvas, Size size) {
    final clear = color.withValues(alpha: 0);
    canvas.drawPath(
      companionRipple(size, swell: (_) => swell),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..strokeCap = StrokeCap.round
        ..shader = LinearGradient(
          colors: [fadeStart ? clear : color, color, fadeEnd ? clear : color],
          stops: const [0, 0.5, 1],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(_WaterlinePainter old) =>
      old.color != color || old.swell != swell || old.fadeStart != fadeStart || old.fadeEnd != fadeEnd;
}

/// She is thinking: a short line of water with one swell going along it, and a bubble that
/// comes up from where it passes. It stands one line of her words tall, in the place they
/// will come in.
class CompanionPondering extends StatefulWidget {
  const CompanionPondering({super.key, this.height = 26, this.color});

  final double height;
  final Color? color;

  @override
  State<CompanionPondering> createState() => _CompanionPonderingState();
}

class _CompanionPonderingState extends State<CompanionPondering> with SingleTickerProviderStateMixin {
  late final _water = AnimationController(vsync: this, duration: AppMotion.breath);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced, the swell rests halfway along.
    if (AppMotion.reduced(context)) {
      _water
        ..stop()
        ..value = 0.5;
    } else if (!Visibility.of(context)) {
      _water.stop();
    } else if (!_water.isAnimating) {
      _water.repeat();
    }
  }

  @override
  void dispose() {
    _water.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size(52, widget.height),
      painter: _PonderingPainter(_water, widget.color ?? Theme.of(context).colorScheme.primary),
    ),
  );
}

class _PonderingPainter extends CustomPainter {
  _PonderingPainter(this.water, this.color) : super(repaint: water);

  final Animation<double> water;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final t = water.value;
    // From just off one end to just off the other, so the loop has no seam.
    final at = -0.3 + 1.6 * t;
    canvas.drawPath(
      companionRipple(
        size,
        length: 17,
        phase: -t * 2,
        swell: (x) => 0.7 + 3.1 * math.exp(-math.pow((x - at) / 0.2, 2)),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..strokeCap = StrokeCap.round
        ..shader = LinearGradient(
          colors: [color.withValues(alpha: 0.16), color.withValues(alpha: 0.85), color.withValues(alpha: 0.16)],
          stops: [(at - 0.45).clamp(0.0, 0.98), at.clamp(0.01, 0.99), (at + 0.45).clamp(0.02, 1.0)],
        ).createShader(Offset.zero & size),
    );
    final rise = ((t - 0.42) / 0.4).clamp(0.0, 1.0);
    if (rise > 0 && rise < 1) {
      canvas.drawCircle(
        Offset(size.width * 0.58, size.height / 2 - 4 - 7 * Curves.easeOut.transform(rise)),
        1.2 + 0.9 * rise,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = color.withValues(alpha: 0.6 * math.sin(rise * math.pi)),
      );
    }
  }

  @override
  bool shouldRepaint(_PonderingPainter old) => old.color != color;
}

/// What is on the water where a page has nothing yet.
enum CompanionSceneKind {
  /// Her log: her tail, going under.
  tail,

  /// What she remembers: a pearl beneath.
  pearl,

  /// What you asked of her: a paper boat.
  boat,
}

/// A small drawing in the one stroke the room's water has. What is on it rides the swell it
/// came with, and the water comes to rest.
class CompanionScene extends StatefulWidget {
  const CompanionScene(this.kind, {super.key, this.scale = 1});

  final CompanionSceneKind kind;
  final double scale;

  static const size = Size(148, 84);

  @override
  State<CompanionScene> createState() => _CompanionSceneState();
}

class _CompanionSceneState extends State<CompanionScene> with SingleTickerProviderStateMixin {
  late final _swell = AnimationController(vsync: this, duration: AppMotion.breath * 3);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _swell.value = 1;
    } else if (_swell.isDismissed) {
      _swell.forward();
    }
  }

  @override
  void dispose() {
    _swell.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(
        size: CompanionScene.size * widget.scale,
        painter: _ScenePainter(
          _swell,
          widget.kind,
          scale: widget.scale,
          line: DshColors.of(context).textTertiary,
          tone: Theme.of(context).colorScheme.primary,
        ),
      ),
    ),
  );
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.swell, this.kind, {required this.scale, required this.line, required this.tone})
    : super(repaint: swell);

  final Animation<double> swell;
  final CompanionSceneKind kind;
  final double scale;
  final Color line;
  final Color tone;

  static const _surface = 56.0;

  double get _gone => Curves.easeOut.transform(swell.value);

  Paint _stroke(Color color, [double width = 1.6]) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = width / scale
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = color;

  /// A ripple [width] wide about the middle, [down] below the surface, fading at both ends.
  void _water(Canvas canvas, Size size, double down, double width, double alpha) {
    final rect = Rect.fromLTWH((size.width - width) / 2, _surface + down - 4, width, 8);
    canvas
      ..save()
      ..translate(rect.left, rect.top)
      ..drawPath(
        companionRipple(rect.size, length: 24, phase: -_gone * 2.5, swell: (_) => 1.8),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 / scale
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            colors: [
              line.withValues(alpha: 0),
              line.withValues(alpha: alpha),
              line.withValues(alpha: 0),
            ],
          ).createShader(Offset.zero & rect.size),
      )
      ..restore();
  }

  @override
  void paint(Canvas canvas, Size _) {
    const size = CompanionScene.size;
    final wave = math.sin(swell.value * 6 * math.pi) * (1 - swell.value);
    canvas
      ..scale(scale)
      ..save()
      ..translate(size.width / 2, _surface);
    switch (kind) {
      case CompanionSceneKind.tail:
        _tail(canvas, wave);
      case CompanionSceneKind.boat:
        _boat(canvas, wave);
      case CompanionSceneKind.pearl:
        _pearl(canvas, wave);
    }
    canvas.restore();
    _water(canvas, size, 0, 132, 0.75);
    _water(canvas, size, kind == CompanionSceneKind.pearl ? 42 : 9, 72, 0.42);
  }

  /// Two flukes over a stem that narrows and widens into the water.
  void _tail(Canvas canvas, double wave) {
    canvas
      ..translate(0, 1.5 + wave * 1.5)
      ..rotate(wave * 0.035);
    final tail = Path()
      ..moveTo(-13, 0)
      ..cubicTo(-9, -9, -4.5, -17, -4, -27)
      ..cubicTo(-9, -31, -20, -31, -31, -41)
      ..cubicTo(-19, -44, -6, -43, 0, -35)
      ..cubicTo(6, -43, 19, -44, 31, -41)
      ..cubicTo(20, -31, 9, -31, 4, -27)
      ..cubicTo(4.5, -17, 9, -9, 13, 0);
    canvas
      ..drawPath(tail, Paint()..color = tone.withValues(alpha: 0.10))
      ..drawPath(tail, _stroke(line.withValues(alpha: 0.85)));
  }

  void _boat(Canvas canvas, double wave) {
    canvas
      ..translate(0, -1 + wave * 1.6)
      ..rotate(wave * 0.05);
    final hull = Path()
      ..moveTo(-27, -13)
      ..lineTo(-15, 1)
      ..lineTo(15, 1)
      ..lineTo(27, -13)
      ..lineTo(11, -13)
      ..lineTo(0, -31)
      ..lineTo(-11, -13)
      ..close();
    canvas
      ..drawPath(hull, Paint()..color = tone.withValues(alpha: 0.10))
      ..drawPath(hull, _stroke(line.withValues(alpha: 0.85)))
      ..drawPath(
        Path()
          ..moveTo(-11, -13)
          ..lineTo(11, -13)
          ..moveTo(0, -31)
          ..lineTo(0, -13),
        _stroke(line.withValues(alpha: 0.4), 1.2),
      );
  }

  /// Under the water, two bubbles on their way up from it.
  void _pearl(Canvas canvas, double wave) {
    canvas.translate(0, -20);
    for (final (at, radius, alpha) in [(const Offset(9, 24), 1.9, 0.5), (const Offset(13.5, 13), 1.2, 0.36)]) {
      canvas.drawCircle(at + Offset(wave, 6 * (1 - _gone)), radius, _stroke(line.withValues(alpha: alpha), 1.1));
    }
    paintCompanionPearl(canvas, Offset(0, 38 + wave * 1.4), 9, tone);
  }

  @override
  bool shouldRepaint(_ScenePainter old) => old.kind != kind || old.line != line || old.tone != tone;
}
