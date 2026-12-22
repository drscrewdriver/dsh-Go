part of 'skydive_lab_page.dart';

/// A small screen on which Skydive turns a switch on: the pointer glides or jumps over and presses, a
/// mark is drawn, a caption is read out, the edge glows. Each only while it is switched on, and
/// switching one on plays from where it comes in.
///
/// It plays a few times and then holds a finished frame; reduced motion starts there.
class _ScreenSketch extends StatefulWidget {
  const _ScreenSketch({
    required this.marks,
    required this.capsule,
    required this.pointer,
    required this.glides,
    required this.glow,
  });

  final bool marks;
  final bool capsule;
  final bool pointer;
  final bool glides;
  final bool glow;

  @override
  State<_ScreenSketch> createState() => _ScreenSketchState();
}

class _ScreenSketchState extends State<_ScreenSketch> with SingleTickerProviderStateMixin {
  static const _cycle = Duration(seconds: 8);
  static const _rounds = 3;

  /// Everything out at once.
  static const _held = 4.6 / 8;

  late final _clock = AnimationController(vsync: this, duration: _cycle)
    ..addStatusListener((status) {
      if (status != AnimationStatus.completed || _left == 0) return;
      _left--;
      _run(0);
    });
  final _passive = PassiveMotionHandle();
  int _left = 0;

  void _run(double from) {
    _clock.value = from;
    unawaited(_left > 0 ? _clock.forward() : _clock.animateTo(_held, duration: _cycle * _held, curve: Curves.linear));
  }

  void _play([double seconds = 0]) {
    if (AppMotion.reduced(context)) return;
    _left = _rounds - 1;
    _run(seconds * 1000 / _cycle.inMilliseconds);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduced(context);
    if (reduced) {
      _left = 0;
      _clock.value = _held;
    } else if (!_clock.isAnimating && _clock.value == 0) {
      _play();
    }
    _passive.setActive(!reduced && TickerMode.valuesOf(context).enabled);
  }

  @override
  void didUpdateWidget(_ScreenSketch old) {
    super.didUpdateWidget(old);
    if (widget.pointer && (!old.pointer || widget.glides != old.glides)) {
      _play(0.35);
    } else if (widget.marks && !old.marks) {
      _play(2.05);
    } else if (widget.capsule && !old.capsule || widget.glow && !old.glow) {
      _play(0.45);
    }
  }

  @override
  void dispose() {
    _passive.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: SizedBox(
        height: 140,
        child: _SketchParts(
          duration: AppMotion.of(context, AppMotion.standard),
          clock: _clock,
          marks: widget.marks ? 1 : 0,
          capsule: widget.capsule ? 1 : 0,
          pointer: widget.pointer ? 1 : 0,
          glides: widget.glides,
          glow: widget.glow ? 1 : 0,
        ),
      ),
    ),
  );
}

/// Fades each part in and out as its switch is thrown, whatever the clock says.
class _SketchParts extends ImplicitlyAnimatedWidget {
  const _SketchParts({
    required super.duration,
    required this.clock,
    required this.marks,
    required this.capsule,
    required this.pointer,
    required this.glides,
    required this.glow,
  }) : super(curve: AppMotion.std);

  final Animation<double> clock;
  final double marks;
  final double capsule;
  final double pointer;
  final bool glides;
  final double glow;

  @override
  AnimatedWidgetBaseState<_SketchParts> createState() => _SketchPartsState();
}

class _SketchPartsState extends AnimatedWidgetBaseState<_SketchParts> {
  final List<Tween<double>?> _tweens = List.filled(4, null);

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    for (final (i, target) in [widget.marks, widget.capsule, widget.pointer, widget.glow].indexed) {
      _tweens[i] = visitor(_tweens[i], target, (value) => Tween<double>(begin: value as double)) as Tween<double>?;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final [marks, capsule, pointer, glow] = [for (final tween in _tweens) tween!.evaluate(animation)];
    return CustomPaint(
      painter: _SketchPainter(
        clock: widget.clock,
        marks: marks,
        capsule: capsule,
        pointer: pointer,
        glides: widget.glides,
        glow: glow,
        ink: theme.colorScheme.onSurface,
        accent: theme.colorScheme.primary,
        dark: theme.brightness == Brightness.dark,
        caption: context.l10n.skydiveSketchCaption,
        captionStyle: theme.textTheme.labelSmall!.copyWith(fontSize: 11, height: 1.2, color: _SketchPainter.onSurface),
      ),
    );
  }
}

class _SketchPainter extends CustomPainter {
  _SketchPainter({
    required this.clock,
    required this.marks,
    required this.capsule,
    required this.pointer,
    required this.glides,
    required this.glow,
    required this.ink,
    required this.accent,
    required this.dark,
    required this.caption,
    required this.captionStyle,
  }) : super(repaint: clock);

  final Animation<double> clock;
  final double marks;
  final double capsule;
  final double pointer;
  final bool glides;
  final double glow;
  final Color ink;
  final Color accent;
  final bool dark;
  final String caption;
  final TextStyle captionStyle;

  /// The overlay's own material (SkydiveLook.SURFACE and INK), the same in either theme.
  static const surface = Color(0xF7232529);
  static const onSurface = Color(0xFFF4F5F8);

  static final _arrow = Path()
    ..moveTo(0, 0)
    ..lineTo(5, 15.6)
    ..lineTo(8, 9.4)
    ..lineTo(14.5, 6.8)
    ..close();

  /// How far through [from]–[to] (in seconds) the clock is, eased.
  double _at(double from, double to, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((clock.value * 8 - from) / (to - from)).clamp(0.0, 1.0));

  /// Up at [enter], down again at [leave].
  double _stay(double enter, double leave) => _at(enter, enter + 0.24) * (1 - _at(leave, leave + 0.2));

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
    canvas
      ..save()
      ..clipRRect(bounds)
      ..drawRRect(
        bounds,
        Paint()..color = dark ? Colors.white.withValues(alpha: 0.04) : accent.withValues(alpha: 0.07),
      );

    final width = math.min(size.width * 0.66, 236.0);
    final left = (size.width - width) / 2;
    final top = Rect.fromLTWH(left, 33, width, 30);
    final low = top.shift(const Offset(0, 34));
    final card = Paint()..color = dark ? Colors.white.withValues(alpha: 0.07) : Colors.white.withValues(alpha: 0.82);
    for (final (row, length) in [(top, 58.0), (low, 78.0)]) {
      canvas.drawRRect(RRect.fromRectAndRadius(row, const Radius.circular(9)), card);
      _bar(canvas, Offset(row.left + 12, row.center.dy), length, ink.withValues(alpha: 0.2));
    }
    final value = Offset(top.right - 43, top.center.dy);
    _bar(canvas, value, 26, ink.withValues(alpha: 0.5));

    // The switch it is after.
    final turned = _at(1.45, 1.75, Curves.easeInOutCubic) * (1 - _at(6.8, 7.1, Curves.easeInOutCubic));
    final toggle = Rect.fromCenter(center: Offset(low.right - 25, low.center.dy), width: 26, height: 15);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(toggle, const Radius.circular(8)),
        Paint()..color = Color.lerp(ink.withValues(alpha: 0.18), accent, turned)!,
      )
      ..drawCircle(
        Offset(toggle.left + 7.5 + 11 * turned, toggle.center.dy),
        5.5,
        Paint()..color = dark && turned < 0.5 ? Colors.white.withValues(alpha: 0.8) : Colors.white,
      );

    _paintGlow(canvas, bounds);
    _paintMark(canvas, Rect.fromLTRB(value.dx - 9, top.top + 4, value.dx + 35, top.bottom - 4));
    _paintCapsule(canvas, size);
    _paintCaption(canvas, size);
    _paintPointer(canvas, size, toggle.center + const Offset(5, 5));
    canvas.restore();
  }

  void _bar(Canvas canvas, Offset start, double length, Color color) => canvas.drawLine(
    start + const Offset(2.5, 0),
    start + Offset(length - 2.5, 0),
    Paint()
      ..color = color
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round,
  );

  void _paintGlow(Canvas canvas, RRect bounds) {
    if (glow == 0) return;
    final busy = 0.45 + 0.55 * _at(0.4, 1.0) * (1 - _at(5.8, 7.2));
    Color light(double alpha) => accent.withValues(alpha: alpha * busy * glow);
    final center = bounds.center;
    Shader drift(double strong, double weak) => ui.Gradient.sweep(
      center,
      [light(strong), light(weak), light(strong), light(weak), light(strong)],
      const [0, 0.25, 0.5, 0.75, 1],
      TileMode.clamp,
      0,
      math.pi * 2,
      (Matrix4.translationValues(center.dx, center.dy, 0)
            ..rotateZ(clock.value * math.pi)
            ..translateByDouble(-center.dx, -center.dy, 0, 1))
          .storage,
    );
    final line = Paint()..style = PaintingStyle.stroke;
    canvas
      ..drawRRect(
        bounds,
        line
          ..strokeWidth = 8
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6)
          ..shader = drift(0.46, 0.14),
      )
      ..drawRRect(
        bounds,
        line
          ..strokeWidth = 2
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1)
          ..shader = drift(0.36, 0.08),
      );
  }

  /// Drawn as by hand: round in one go, slowing into the corners' end, a touch past the start.
  void _paintMark(Canvas canvas, Rect box) {
    final drawn = _at(2.15, 2.95, Curves.easeInOutCubic);
    final alpha = marks * (1 - _at(6.0, 6.2));
    if (alpha == 0 || drawn == 0) return;
    final outline = Path()..addRRect(RRect.fromRectAndRadius(box, const Radius.circular(7)));
    final metric = outline.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * drawn),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.5
        ..color = accent.withValues(alpha: alpha),
    );
  }

  void _surface(Canvas canvas, Rect rect, double alpha) {
    final shape = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));
    canvas
      ..drawRRect(
        shape.shift(const Offset(0, 2)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.16 * alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawRRect(shape, Paint()..color = surface.withValues(alpha: surface.a * alpha));
  }

  void _paintCapsule(Canvas canvas, Size size) {
    if (capsule == 0) return;
    final open = _at(0.5, 0.85) * (1 - _at(6.3, 6.65));
    final width = 34 + 26 * open;
    final rect = Rect.fromCenter(center: Offset(size.width / 2, 14), width: width * (0.8 + 0.2 * capsule), height: 14);
    _surface(canvas, rect, capsule);
    final dot = Offset(rect.left + 9, rect.center.dy);
    canvas.drawCircle(dot, 2.2, Paint()..color = Color.lerp(accent, onSurface, 0.45)!.withValues(alpha: capsule));
    _bar(canvas, dot + const Offset(6, 0), rect.width - 24, onSurface.withValues(alpha: 0.72 * capsule));
  }

  void _paintCaption(Canvas canvas, Size size) {
    final alpha = math.max(marks, capsule) * _stay(2.9, 6.1);
    if (alpha == 0) return;
    final text = TextPainter(
      text: TextSpan(text: caption, style: captionStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: size.width - 60);
    // Read out behind a soft edge with the bubble opening just ahead of it, like the real ones.
    final front = _at(3.0, 3.7, Curves.linear) * (text.width + 22);
    final rect = Rect.fromLTWH(
      (size.width - text.width) / 2 - 11,
      size.height - 29 + 4 * (1 - _at(2.9, 3.2)),
      math.min(front + 12, text.width) + 22,
      22,
    );
    _surface(canvas, rect, alpha);
    final at = Offset(rect.left + 11, rect.center.dy - text.height / 2);
    final area = at & text.size;
    canvas.saveLayer(area, Paint()..color = Colors.black.withValues(alpha: alpha));
    text.paint(canvas, at);
    canvas
      ..drawRect(
        area,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.linear(Offset(at.dx + front - 22, 0), Offset(at.dx + front, 0), const [
            Colors.black,
            Colors.transparent,
          ]),
      )
      ..restore();
    text.dispose();
  }

  void _paintPointer(Canvas canvas, Size size, Offset target) {
    final alpha = pointer * (1 - _at(6.0, 6.25)) + pointer * _at(7.3, 7.7);
    if (alpha == 0) return;
    final home = Offset(size.width * 0.2, size.height * 0.78);
    final away = clock.value * 8 > 6.3;
    final go = away ? 0.0 : _at(glides ? 0.45 : 1.29, 1.3, Curves.easeInOutCubicEmphasized);
    // A hand's path bows a little to one side.
    final bow = Offset.lerp(home, target, 0.5)! + Offset(-size.width * 0.03, -20);
    final at = Offset.lerp(Offset.lerp(home, bow, go), Offset.lerp(bow, target, go), go)!;
    final press = _at(1.34, 1.46) * (1 - _at(1.5, 1.72));

    final ring = _at(1.44, 1.95);
    if (ring > 0 && ring < 1) {
      canvas.drawCircle(
        target,
        3 + 13 * ring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 * (1 - ring) + 0.4
          ..color = accent.withValues(alpha: 0.7 * (1 - ring) * pointer),
      );
    }
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(1 - 0.12 * press)
      ..drawPath(
        _arrow.shift(const Offset(0, 1.5)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.28 * alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
      )
      ..drawPath(
        _arrow,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 3
          ..color = onSurface.withValues(alpha: alpha),
      )
      ..drawPath(_arrow, Paint()..color = surface.withValues(alpha: surface.a * alpha))
      ..restore();
  }

  @override
  bool shouldRepaint(_SketchPainter old) =>
      old.marks != marks ||
      old.capsule != capsule ||
      old.pointer != pointer ||
      old.glides != glides ||
      old.glow != glow ||
      old.ink != ink ||
      old.accent != accent ||
      old.caption != caption ||
      old.captionStyle != captionStyle;
}
