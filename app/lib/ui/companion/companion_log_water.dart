// The water her log is written on. Half open it stands to her waist and she has the room above
// it; all the way up, she floats at its surface in a glass ball, and reading further back takes
// the ball into the bar. One surface throughout: opening, halving and folding only move it.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/semantic_colors.dart';
import '../theme/surfaces.dart';
import 'companion_backdrop.dart' show companionNight;
import 'companion_chrome.dart' show companionEdge;
import 'companion_orb.dart' show companionOrbSize;

/// How her stage goes to where it is put (stage.js's `placeRate`): what moves with her here
/// goes the same way, so the water, the ball and she arrive together.
class CompanionStageEase extends Curve {
  const CompanionStageEase();

  static const duration = Duration(milliseconds: 560);
  static const _rate = 9 * 0.56;

  @override
  double transformInternal(double t) => (1 - math.exp(-_rate * t)) / (1 - math.exp(-_rate));
}

/// The bar's keys, and the ball once it is in the bar.
const companionLogBar = 44.0;
const _smallOrb = 34.0;

/// Where the surface stands on the ball, below its middle.
const _sink = 23.0;

/// How far under the status bar the bar and the ball start.
const _top = 4.0;

/// The half log's grip.
const companionLogGrip = 26.0;

/// The low water's surface, below the top of what it is drawn in.
const companionShoreSurface = 6.0;

/// Clear above what stands in the low water, up to its surface.
const companionShoreAir = 30.0;

/// The least of the list the half log keeps in sight.
const _halfListMin = 160.0;

/// Where everything in the room's log stands for how far the water is up ([level], 0 half to 1
/// all of it), how far the ball is folded into the bar ([fold]) and how far the water has come
/// up from the foot of her stage ([rise], from [low] over the bottom).
@immutable
class CompanionLogPlace {
  const CompanionLogPlace({
    required this.size,
    required this.safeTop,
    required this.halfTop,
    required this.bottomInset,
    required this.leftKeys,
    required this.rightKeys,
    required this.nameHeight,
    required this.level,
    required this.fold,
    required this.rise,
    this.low = 0,
  });

  final Size size;
  final double safeTop;

  /// Where the half log starts, as a share of the height.
  final double halfTop;
  final double bottomInset;

  /// How wide the keys on either side of the ball are, their edge included.
  final double leftKeys;
  final double rightKeys;
  final double nameHeight;
  final double level;
  final double fold;
  final double rise;
  final double low;

  static double _mix(double a, double b, double t) => a + (b - a) * t;

  double get bar => safeTop + _top;

  Offset get _large => Offset(size.width / 2, bar + companionOrbSize / 2);
  Offset get _small => Offset(leftKeys + _smallOrb / 2, bar + companionLogBar / 2);

  Offset ballAt(double fold) => Offset.lerp(_large, _small, fold)!;
  double radiusAt(double fold) => _mix(companionOrbSize, _smallOrb, fold) / 2;

  Offset get ball => ballAt(fold);
  double get radius => radiusAt(fold);

  /// How far her name has come out from under the ball: first of all, so that it goes up beside
  /// the ball and not through it.
  double get aside => Curves.easeOut.transform((fold / 0.4).clamp(0, 1));

  /// Her name: under the ball, or beside it in the bar.
  Rect get name {
    final left = _mix(56, ball.dx + radius + 9, aside);
    // As wide as it likes until it comes up to the keys.
    final right = size.width - _mix(_mix(56, 20, aside), rightKeys, (fold * 2 - 1).clamp(0, 1));
    final top = _mix(bar + companionOrbSize + 5, bar + (companionLogBar - nameHeight) / 2, fold);
    return Rect.fromLTRB(left, top, math.max(left, right), top + nameHeight);
  }

  /// The half log stands where she was given room, unless the keyboard and her input leave the
  /// list too little: then the water rises over her, for as long as they are up.
  double get _halfSurface =>
      math.max(0, math.min(size.height * halfTop, size.height - bottomInset - companionLogGrip - _halfListMin));

  double get _fullSurface => _mix(_large.dy + _sink, bar + companionLogBar + 8, fold);

  double get _surfaceSettled => _mix(_halfSurface, _fullSurface, level);

  double get surface => _mix(size.height - low + companionShoreSurface, _surfaceSettled, rise);

  /// The glass while the water is on its way: a bubble round her that rides on it, closing to
  /// the [ball] as she comes down to its size.
  Rect get bubble {
    final up = surface - _fullSurface;
    return Rect.fromCircle(center: ball, radius: radius + up - (companionOrbSize / 2 - _sink) * (up / 80).clamp(0, 1));
  }

  /// What maps her ball where her stage has it, at the surface, to where it is on its way to
  /// the bar.
  Matrix4 get carried {
    final from = _large, scale = radius / radiusAt(0);
    return Matrix4.translationValues(ball.dx - from.dx * scale, ball.dy - from.dy * scale, 0)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// Where the ball's part ends and the log begins.
  double get _head => _mix(bar + companionOrbSize + 5 + nameHeight + 8, bar + companionLogBar + 9, fold);

  double get list => _mix(_halfSurface + companionLogGrip, _head, level) + surface - _surfaceSettled;

  double get head => _head;
}

/// The water's surface across [width] at [level]: long and still, and after something is said a
/// ring ([ripple], 0 to 1) going out along it from her.
Path companionSwell(double width, double level, {required double from, required double ripple}) {
  final path = Path();
  final ringing = ripple > 0 && ripple < 1;
  for (var x = 0.0; ; x = math.min(x + 3, width)) {
    var y = level + 1.6 * math.sin(x / width * 5.2 * math.pi + 0.6);
    if (ringing) {
      final off = (x - from).abs() - ripple * width * 0.7;
      y += 5 * (1 - ripple) * math.exp(-off * off / 900) * math.cos(off / 9);
    }
    x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    if (x >= width) return path;
  }
}

/// Water from its [surface] down: low at the foot of her stage ([up] 0), where she is seen through
/// the first [clear] of it, or up as the log's (1), which can be read on from the surface down.
/// It stands round the [ball] she floats in, and is brightest under her ([from]).
void paintCompanionWater(
  Canvas canvas,
  Size size, {
  required double surface,
  required double from,
  required double ripple,
  required CompanionLogWaterColors colors,
  double clear = 0,
  double up = 0,
  Rect? ball,
}) {
  double mix(double low, double high) => low + (high - low) * up;
  final all = Offset.zero & size;
  final top = companionSwell(size.width, surface, from: from, ripple: ripple);
  var body = Path.from(top)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();
  if (ball != null) body = Path.combine(PathOperation.difference, body, Path()..addOval(ball));
  final depth = Rect.fromLTRB(0, surface, size.width, math.max(surface + 1, size.height));
  canvas.drawPath(
    body,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          colors.shallow.withValues(alpha: mix(0.62, 1)),
          colors.shallow,
          colors.deep,
        ],
        stops: [0, mix((clear / depth.height).clamp(0, 0.4), 0), mix(0.8, CompanionLogWaterColors.fall)],
      ).createShader(depth),
  );
  if (up > 0) {
    // Light that comes in at the surface and is soon gone.
    canvas.drawPath(
      body,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.light.withValues(alpha: colors.light.a * up),
            colors.light.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromLTWH(0, surface, size.width, CompanionLogWaterColors.reach)),
    );
  }
  final faint = colors.line.withValues(alpha: colors.line.a * mix(0.3, 0.12));
  canvas.save();
  if (ball != null) {
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(all)
        ..addOval(ball.inflate(1)),
    );
  }
  canvas
    ..drawPath(
      top,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          colors: [faint, colors.line, faint],
          stops: [0, (from / size.width).clamp(0.1, 0.9), 1],
        ).createShader(all),
    )
    ..restore();
}

class CompanionLogWaterPainter extends CustomPainter {
  CompanionLogWaterPainter({
    required Listenable motion,
    required this.place,
    required this.ripple,
    required this.colors,
  }) : super(repaint: motion);

  /// Read as it paints, so moving it needs no rebuild.
  final CompanionLogPlace Function() place;

  /// 0 to 1 while a ring goes out along the surface from her: something was said.
  final Animation<double> ripple;
  final CompanionLogWaterColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final place = this.place();
    final all = Offset.zero & size;
    final ball = place.bubble;
    final surface = place.surface;
    final air = place.level * const Interval(0.45, 1).transform(place.rise);
    if (air > 0) {
      canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(all)
          ..addOval(ball),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              colors.air.withValues(alpha: air),
              colors.shallow.withValues(alpha: air),
            ],
          ).createShader(Rect.fromLTRB(0, 0, size.width, math.max(1, surface))),
      );
    }

    paintCompanionWater(
      canvas,
      size,
      surface: surface,
      from: place.ball.dx,
      ripple: ripple.value,
      clear: companionShoreAir,
      up: (place.rise / 0.4).clamp(0, 1),
      ball: place.level > 0 ? ball : null,
      colors: colors,
    );
  }

  @override
  bool shouldRepaint(CompanionLogWaterPainter old) => true;
}

@immutable
class CompanionLogWaterColors {
  const CompanionLogWaterColors({
    required this.air,
    required this.shallow,
    required this.deep,
    required this.light,
    required this.line,
  });

  factory CompanionLogWaterColors.of(BuildContext context) {
    final surfaces = DshSurfaces.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Water takes the room's colour: a little by day, and by night enough of its deep end not
    // to be grey.
    final tint = dark ? companionNight(scheme.primary, 0.2) : scheme.primary;
    Color into(Color color, double share) => Color.lerp(color, tint, share)!.withValues(alpha: 1);
    return CompanionLogWaterColors(
      air: into(surfaces.backdropTop, dark ? 0.55 : 0.01),
      shallow: into(Color.lerp(surfaces.backdropTop, surfaces.backdropBottom, 0.25)!, dark ? 0.72 : 0.035),
      deep: into(surfaces.backdropBottom, dark ? 0.34 : 0.008),
      light: scheme.primary.withValues(alpha: dark ? 0.10 : 0.06),
      line: dark
          ? Color.lerp(scheme.primary, Colors.white, 0.45)!.withValues(alpha: 0.42)
          : scheme.primary.withValues(alpha: 0.34),
    );
  }

  /// Above the surface, over the room, once the log has all of the screen.
  final Color air;
  final Color shallow;
  final Color deep;
  final Color light;
  final Color line;

  /// How far down the light reaches, and by which share of the depth it is all deep.
  static const reach = 120.0;
  static const fall = 0.62;

  /// The water [below] its surface where it is [depth] deep.
  Color at(double below, double depth) => Color.alphaBlend(
    light.withValues(alpha: light.a * (1 - below / reach).clamp(0, 1)),
    Color.lerp(shallow, deep, (below / depth / fall).clamp(0.0, 1.0))!,
  );
}

/// Lines go under before they reach what floats over them. Water over water, so nothing is
/// drawn into a layer of its own.
class CompanionLogVeil extends StatelessWidget {
  const CompanionLogVeil({super.key, required this.color, this.up = false, this.solid = 0});

  final Color color;

  /// Clear at the top, for the bottom of the list.
  final bool up;

  /// How much of it, from its thick end, lets nothing through.
  final double solid;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: up ? Alignment.bottomCenter : Alignment.topCenter,
          end: up ? Alignment.topCenter : Alignment.bottomCenter,
          colors: [color, color.withValues(alpha: 0.86), color.withValues(alpha: 0)],
          stops: [solid, solid + (1 - solid) * 0.4, 1],
        ),
      ),
      child: const SizedBox.expand(),
    ),
  );
}

/// The half log's grip: up opens it all the way, down puts it away.
class CompanionLogGrip extends StatefulWidget {
  const CompanionLogGrip({super.key, required this.label, required this.onUp, required this.onDown});

  final String label;
  final VoidCallback onUp;
  final VoidCallback onDown;

  @override
  State<CompanionLogGrip> createState() => _CompanionLogGripState();
}

class _CompanionLogGripState extends State<CompanionLogGrip> {
  double _travel = 0;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onUp,
      onVerticalDragStart: (_) => _travel = 0,
      onVerticalDragUpdate: (details) => _travel += details.delta.dy,
      onVerticalDragEnd: (details) {
        final speed = details.primaryVelocity ?? 0;
        if (_travel < -24 || speed < -300) {
          widget.onUp();
        } else if (_travel > 24 || speed > 300) {
          widget.onDown();
        }
      },
      child: SizedBox(
        height: companionLogGrip,
        child: Center(
          child: Container(
            width: 34,
            height: 4,
            decoration: ShapeDecoration(
              color: DshColors.of(context).textTertiary.withValues(alpha: 0.5),
              shape: const StadiumBorder(),
            ),
          ),
        ),
      ),
    ),
  );
}

/// How wide each key in the log's bar is on a screen this wide: three of them still clear her
/// ball.
double companionLogKeyWidth(double width) =>
    math.min(40, ((width - companionOrbSize) / 2 - companionEdge - 8) / 3).floorToDouble();
