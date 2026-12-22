// Her glass ball at the top of the full log: her stage draws her inside it, and what is drawn
// here is the glass, which tells what she is doing by the light on it.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/motion.dart';
import 'companion_chrome.dart' show CompanionActivity;

/// How big the ball is.
const companionOrbSize = 76.0;

class CompanionOrb extends StatefulWidget {
  const CompanionOrb({super.key, this.activity, this.framing = false});

  final CompanionActivity? activity;

  /// Being moved in it: its rim lit, steady.
  final bool framing;

  @override
  State<CompanionOrb> createState() => _CompanionOrbState();
}

/// What the light on the ball does.
enum _Light {
  still,

  /// Rings closing in on it: it takes in what is being typed or said.
  hearing,

  /// A light going round its rim.
  thinking,

  /// Rings going out from it.
  speaking,

  /// The light down.
  dim,
}

class _CompanionOrbState extends State<CompanionOrb> with TickerProviderStateMixin {
  late final _round = AnimationController(vsync: this, duration: AppMotion.breath);

  /// From the light it had to the one it has.
  late final _turn = AnimationController(vsync: this, duration: AppMotion.emphasized, value: 1);
  late _Light _light = _of(widget.activity);
  late _Light _was = _light;

  static _Light _of(CompanionActivity? activity) => switch (activity) {
    CompanionActivity.listening => _Light.hearing,
    CompanionActivity.thinking => _Light.thinking,
    CompanionActivity.speaking => _Light.speaking,
    CompanionActivity.sleeping || CompanionActivity.away => _Light.dim,
    _ => _Light.still,
  };

  @override
  void initState() {
    super.initState();
    _turn.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) setState(() => _was = _light);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _go();
  }

  @override
  void didUpdateWidget(CompanionOrb old) {
    super.didUpdateWidget(old);
    final light = _of(widget.activity);
    if (light != _light) {
      _was = _light;
      _light = light;
      _turn.duration = AppMotion.of(context, AppMotion.emphasized);
      _turn.forward(from: 0);
    }
    _go();
  }

  /// Turns only while something is going on, and the room is the page on screen; reduced, the
  /// light stands still.
  void _go() {
    final moving =
        !AppMotion.reduced(context) &&
        Visibility.of(context) &&
        !widget.framing &&
        _light.index > 0 &&
        _light != _Light.dim;
    if (moving) {
      if (!_round.isAnimating) _round.repeat();
    } else {
      _round
        ..stop()
        ..value = 0.35;
    }
  }

  @override
  void dispose() {
    _round.dispose();
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RepaintBoundary(
      child: CustomPaint(
        size: const Size.square(companionOrbSize),
        painter: _OrbPainter(
          round: _round,
          turn: _turn,
          light: _light,
          was: _was,
          framing: widget.framing,
          glow: theme.colorScheme.primary,
          dark: theme.brightness == Brightness.dark,
        ),
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({
    required this.round,
    required this.turn,
    required this.light,
    required this.was,
    required this.framing,
    required this.glow,
    required this.dark,
  }) : super(repaint: Listenable.merge([round, turn]));

  final Animation<double> round;
  final Animation<double> turn;
  final _Light light;
  final _Light was;
  final bool framing;
  final Color glow;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final ball = Rect.fromCircle(center: centre, radius: radius);
    final to = AppMotion.std.transform(turn.value);
    if (was != light) _lit(canvas, centre, radius, was, 1 - to);
    _lit(canvas, centre, radius, light, was == light ? 1 : to);

    canvas.drawCircle(
      centre,
      radius - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = framing ? 1.8 : 1
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: framing
              ? [glow, glow.withValues(alpha: 0.55)]
              : dark
              ? const [Color(0x73FFFFFF), Color(0x12FFFFFF)]
              : const [Color(0xF2FFFFFF), Color(0x1A20304C)],
        ).createShader(ball),
    );
    // A sheen across the top of the glass.
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius - 4),
      math.pi * 1.16,
      math.pi * 0.34,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: dark ? 0.2 : 0.42)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2),
    );
  }

  void _lit(Canvas canvas, Offset centre, double radius, _Light light, double share) {
    if (share <= 0) return;
    void ring(double out, double alpha) => canvas.drawCircle(
      centre,
      radius + out,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = glow.withValues(alpha: alpha * share),
    );
    void halo(double alpha) => canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..color = glow.withValues(alpha: alpha * share)
        ..maskFilter = const MaskFilter.blur(BlurStyle.outer, 8),
    );
    switch (light) {
      case _Light.still:
        break;
      case _Light.hearing:
        final t = Curves.easeOutCubic.transform(round.value);
        ring(9 * (1 - t), 0.42 * math.sin(round.value * math.pi));
        halo(0.18);
      case _Light.speaking:
        for (final at in [round.value, (round.value + 0.5) % 1]) {
          ring(10 * Curves.easeOut.transform(at), 0.42 * (1 - at) * math.min(1, at * 6));
        }
        halo(0.34);
      case _Light.thinking:
        halo(0.16);
        canvas.drawCircle(
          centre,
          radius + 1.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2
            ..strokeCap = StrokeCap.round
            ..shader = SweepGradient(
              transform: GradientRotation(round.value * 2 * math.pi),
              colors: [
                glow.withValues(alpha: 0),
                glow.withValues(alpha: 0.9 * share),
                glow.withValues(alpha: 0),
              ],
              stops: const [0.45, 0.94, 1],
            ).createShader(Rect.fromCircle(center: centre, radius: radius + 2)),
        );
      case _Light.dim:
        canvas.drawCircle(
          centre,
          radius,
          Paint()..color = (dark ? const Color(0xFF05080F) : const Color(0xFFE8ECF6)).withValues(alpha: 0.42 * share),
        );
    }
  }

  @override
  bool shouldRepaint(_OrbPainter old) =>
      old.light != light || old.was != was || old.framing != framing || old.glow != glow || old.dark != dark;
}
