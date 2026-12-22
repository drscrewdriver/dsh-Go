// The hive's painters: the honeycomb it lies in, its cells with the honey in them and the
// ways between devices, and what goes over the marks.

import 'dart:math';

import 'package:flutter/material.dart';

import '../../state/hive_state.dart';
import 'hive_layout.dart';
import 'hive_motion.dart';
import 'hive_tint.dart';

/// A cell of a device where nobody lives: its device's own.
String hiveEmptyCell(int device) => '\x00empty:$device';

/// Cells that slid out over the top or the foot of the map, while another is in hand, are
/// gone before they lie on what is there.
double hiveVeil(HiveMotion motion, HiveLayout layout, Offset at) {
  final y = at.dy + motion.camera.dy, soft = layout.radius * 1.3;
  if (motion.camera.dy.abs() < 1) return 1;
  return min(((y + soft * 0.4) / soft).clamp(0.0, 1.0), ((layout.size.height + soft * 0.4 - y) / soft).clamp(0.0, 1.0));
}

/// What stays: the honeycomb round about, faint and going out from the hive, and the light
/// each device stands in.
class HiveGround extends CustomPainter {
  HiveGround(this.layout, this.tint, this.motion, this.nests) : super(repaint: motion.ground);

  final HiveLayout layout;
  final HiveTint tint;
  final HiveMotion motion;
  final List<({Offset at, double reach})> nests;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = layout.radius, field = motion.field;
    double there(Offset at) => ((field - (at - layout.heart).distance) / 90).clamp(0.0, 1.0);
    for (final nest in nests) {
      final alpha = there(nest.at) * (tint.dark ? 0.05 : 0.07);
      if (alpha <= 0) continue;
      canvas.drawCircle(
        nest.at,
        nest.reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              tint.honey.withValues(alpha: alpha),
              tint.honey.withValues(alpha: alpha * 0.42),
              tint.honey.withValues(alpha: 0),
            ],
            stops: const [0, 0.5, 1],
          ).createShader(Rect.fromCircle(center: nest.at, radius: nest.reach)),
      );
    }
    final fill = Paint(),
        line = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8;
    for (final ghost in layout.ghosts) {
      final shown = there(ghost.at);
      if (shown <= 0) continue;
      final wax = ghost.wax * shown, fade = ghost.fade * shown;
      if (fade < 0.02 && wax < 0.02) continue;
      final shape = hiveHexagon(ghost.at, radius - 2.5);
      // Pressed into the page rather than drawn on it: a little lighter, darker at its top.
      canvas
        ..drawPath(
          shape,
          fill
            ..color = Colors.white.withValues(
              alpha: (tint.dark ? 0.016 : 0.16) * fade + (tint.dark ? 0.02 : 0.2) * wax,
            ),
        )
        ..drawPath(shape, line..color = tint.ghost.withValues(alpha: (tint.dark ? 0.05 : 0.055) * fade + 0.03 * wax));
    }
  }

  @override
  bool shouldRepaint(HiveGround old) => old.layout != layout || old.tint != tint;
}

/// The cells, the honey in them, and the ways between.
class HiveCells extends CustomPainter {
  HiveCells(this.layout, this.tint, this.motion, this.model, this.picked)
    : super(repaint: Listenable.merge([motion, motion.sway]));

  final HiveLayout layout;
  final HiveTint tint;
  final HiveMotion motion;
  final HiveModel model;
  final String? picked;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = layout.radius;
    _rings(canvas, radius);
    _ways(canvas, radius);
    final spots = <({String id, Offset at, double outer, double show})>[
      for (final MapEntry(:key, :value) in layout.cells.entries)
        if (motion.pose(key) case final pose when pose.show > 0.004)
          (
            id: key,
            at: value + pose.shift,
            outer: (radius - 2.2) * pose.scale,
            show: pose.show * hiveVeil(motion, layout, value),
          ),
    ];
    // Shadows lie under all cells, never on a neighbour. The one in hand is drawn last.
    for (final spot in spots) {
      _under(canvas, spot.id, spot.at, spot.outer, spot.show);
    }
    for (final spot in spots) {
      if (spot.id != picked) _cell(canvas, spot.id, spot.at, spot.outer, spot.show);
    }
    for (final spot in spots) {
      if (spot.id != picked) continue;
      _under(canvas, spot.id, spot.at, spot.outer, spot.show);
      _cell(canvas, spot.id, spot.at, spot.outer, spot.show);
    }
  }

  /// Between devices the way is a thread of light in the gaps of the comb that thins out where
  /// it meets them; words on it warm it.
  void _ways(Canvas canvas, double radius) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    Shader fading(HivePath way, Color color, double alpha) {
      final ends = min(0.4, 16 / max(1, (way.points.last - way.points.first).distance));
      return LinearGradient(
        colors: [
          color.withValues(alpha: alpha * 0.1),
          color.withValues(alpha: alpha),
          color.withValues(alpha: alpha),
          color.withValues(alpha: alpha * 0.1),
        ],
        stops: [0, ends, 1 - ends, 1],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        transform: _Along(way.points.first, way.points.last),
      ).createShader(const Rect.fromLTWH(0, 0, 1, 1));
    }

    final joined = motion.joined, still = picked == null ? 1.0 : 0.5;
    if (joined > 0) {
      final calm = Color.lerp(tint.honey, tint.dark ? tint.ink : tint.ghost, 0.22)!;
      for (final (index, way) in layout.links.indexed) {
        if (way.length < 1) continue;
        final path = way.part(0, way.length * joined), heat = min(1.0, motion.heat[index] ?? 0);
        final color = Color.lerp(calm, tint.honey, heat)!;
        canvas
          ..drawPath(
            path,
            line
              ..strokeWidth = 9 + heat * 2
              ..shader = fading(way, color, (tint.dark ? 0.09 : 0.11) * still + heat * 0.12),
          )
          ..drawPath(
            path,
            line
              ..strokeWidth = 2.6
              ..shader = fading(way, color, (tint.dark ? 0.5 : 0.52) * still + heat * 0.4),
          );
      }
    }
    line.shader = null;
    // Whom the one in hand has to do with.
    if (picked case final picked? when layout.cells.containsKey(picked) && motion.lift(picked) > 0.02) {
      final lift = motion.lift(picked).clamp(0.0, 1.0);
      line.strokeWidth = 2.2;
      for (final mate in model.matesOf(picked)) {
        if (!layout.cells.containsKey(mate)) continue;
        final way = layout.route(picked, mate);
        canvas.drawPath(way.part(0, way.length * lift), line..color = tint.honey.withValues(alpha: 0.55 * lift));
      }
    }
  }

  /// Words that arrived go out through the honeycomb, a ring that thins as it widens.
  void _rings(Canvas canvas, double radius) {
    if (motion.rings.isEmpty || motion.still) return;
    final fill = Paint(), light = Color.lerp(tint.honey, Colors.white, tint.dark ? 0.1 : 0.4)!;
    for (final ghost in layout.ghosts) {
      var glow = 0.0;
      for (final ring in motion.rings) {
        final from = layout.cells[ring.cell], age = (motion.now - ring.start) / HiveMotion.ringSpan;
        if (from == null || age < 0 || age > 1) continue;
        final far = radius * 1.2 + (1 - pow(1 - age, 2)) * radius * 6.4;
        final off = ((ghost.at - from).distance - far) / (radius * 1.15);
        glow = max(glow, exp(-off * off) * (1 - age) * ghost.edge);
      }
      if (glow < 0.02) continue;
      canvas.drawPath(
        hiveHexagon(ghost.at, radius - 2.5 + glow * 0.8),
        fill..color = light.withValues(alpha: glow * (tint.dark ? 0.16 : 0.26)),
      );
    }
  }

  void _under(Canvas canvas, String id, Offset at, double outer, double show) {
    if (id.startsWith('\x00')) return;
    final lift = motion.lift(id).clamp(0.0, 1.2);
    void soft(Offset middle, double reach, Color color, double alpha, double from) {
      if (alpha <= 0.004) return;
      canvas.drawCircle(
        middle,
        reach,
        Paint()
          ..shader = RadialGradient(
            colors: [
              color.withValues(alpha: alpha),
              color.withValues(alpha: alpha * 0.45),
              color.withValues(alpha: 0),
            ],
            stops: [from, (from + 1) / 2, 1],
          ).createShader(Rect.fromCircle(center: middle, radius: reach)),
      );
    }

    final dark = tint.dark ? 0.5 : 0.17;
    soft(
      at + Offset(0, outer * (0.12 + lift * 0.24)),
      outer * (1.2 + lift * 0.34),
      tint.shadow.withValues(alpha: 1),
      show * dark * (1 + lift * (tint.dark ? -0.2 : 0.3)),
      0.62 - lift * 0.18,
    );
  }

  void _cell(Canvas canvas, String id, Offset at, double outer, double show) {
    final empty = id.startsWith('\x00'), shape = hiveHexagon(at, outer);
    final box = Rect.fromCircle(center: at, radius: outer);
    Color seen(Color color, [double alpha = 1]) => color.withValues(alpha: color.a * alpha * show);
    // What waits for the person is theirs, down to the cell it is in.
    final calls = empty ? 0.0 : motion.badge(id).clamp(0.0, 1.0);
    Color body(Color color) => Color.lerp(color, tint.accent, calls * (tint.dark ? 0.2 : 0.09))!;
    canvas.drawPath(
      shape,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [seen(body(tint.cell), empty ? 0.6 : 1), seen(body(tint.cellFoot), empty ? 0.6 : 1)],
          stops: const [0.15, 1],
        ).createShader(box),
    );
    if (!empty) {
      _honey(canvas, id, at, outer, show * (1 - calls), shape);
      if (calls > 0.01) _yours(canvas, at, outer, show, calls, shape);
    }
    // Light caught by the upper edge, and the lower one turning away: how thick the cell is.
    canvas.drawPath(
      hiveHexagon(at, outer - 0.7),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            seen(Colors.white, tint.dark ? 0.26 : 1),
            seen(Colors.white, 0),
            seen(tint.dark ? Colors.black : tint.ghost, 0),
            seen(tint.dark ? Colors.black : tint.ghost, tint.dark ? 0.3 : 0.13),
          ],
          stops: const [0.04, 0.46, 0.58, 1],
        ).createShader(box),
    );
  }

  /// The foot of the cell, with the words in it, turns to the person.
  void _yours(Canvas canvas, Offset at, double outer, double show, double calls, Path shape) {
    final top = at.dy + outer * (1 - 0.82 * calls);
    canvas
      ..save()
      ..clipPath(shape)
      ..drawRect(
        Rect.fromLTRB(at.dx - outer, top, at.dx + outer, at.dy + outer + 1),
        Paint()..color = tint.accent.withValues(alpha: show * min(1, calls * 1.6)),
      )
      ..restore();
  }

  void _honey(Canvas canvas, String id, Offset at, double outer, double show, Path shape) {
    final level = motion.level(id), done = motion.finish(id);
    if (level < 0.004 && done == null) return;
    canvas
      ..save()
      ..clipPath(shape);
    // The tip of the cell holds little: a first step already shows.
    final full = level * 0.78 + 0.16 * min(1, max(0, level) / 0.06),
        foot = at.dy + outer,
        top = foot - full * outer * 2;
    final lean = motion.lean(id).clamp(-1.4, 1.4);
    Path surface(double lift, double way) {
      final path = Path();
      for (var k = -8; k <= 8; k++) {
        final x = k / 8, y = top - lift + way * lean * outer * (0.10 * x + 0.035 * sin(x * pi * 1.6)) - pow(x, 4) * 1.6;
        k == -8 ? path.moveTo(at.dx - outer, y) : path.lineTo(at.dx + x * outer, y);
      }
      return path;
    }

    Path filled(Path top) => Path.from(top)
      ..lineTo(at.dx + outer, foot + 1)
      ..lineTo(at.dx - outer, foot + 1)
      ..close();
    final box = Rect.fromLTRB(at.dx - outer, top - 4, at.dx + outer, foot);
    // Thin: the cell shows through, and the words in it stay clear at any height.
    final wax = tint.honeyIn;
    canvas
      ..drawPath(filled(surface(outer * 0.07, -0.8)), Paint()..color = wax.withValues(alpha: wax.a * 0.3 * show))
      ..drawPath(
        filled(surface(0, 1)),
        // The same honey all through, only more of it further down.
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              wax.withValues(alpha: wax.a * 0.62 * show),
              wax.withValues(alpha: wax.a * 1.2 * show),
            ],
          ).createShader(Rect.fromLTRB(at.dx - outer, at.dy - outer, at.dx + outer, foot)),
      )
      ..drawPath(
        surface(-0.6, 1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1
          ..shader = LinearGradient(
            colors: [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: (tint.dark ? 0.34 : 0.9) * show),
              Colors.white.withValues(alpha: 0),
            ],
            stops: [0, motion.glint(id), 1],
          ).createShader(box),
      );
    if (done != null) {
      // Full, and a light goes over it once.
      final sweep = Curves.easeInOutCubic.transform((done / 0.42).clamp(0.0, 1.0)),
          over = Rect.fromCircle(center: at, radius: outer);
      if (sweep > 0 && sweep < 1) {
        canvas.drawRect(
          over,
          Paint()
            ..shader = LinearGradient(
              begin: const Alignment(-1, -0.5),
              end: const Alignment(1, 0.5),
              colors: [
                Colors.white.withValues(alpha: 0),
                Colors.white.withValues(alpha: (tint.dark ? 0.32 : 0.7) * show),
                Colors.white.withValues(alpha: 0),
              ],
              stops: [
                (sweep * 1.5 - 0.5).clamp(0.0, 1.0),
                (sweep * 1.5 - 0.25).clamp(0.0, 1.0),
                (sweep * 1.5).clamp(0.0, 1.0),
              ],
            ).createShader(over),
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(HiveCells old) =>
      old.layout != layout || old.tint != tint || old.model != model || old.picked != picked;
}

/// Turns the unit square's gradient to run from one point to another.
class _Along extends GradientTransform {
  const _Along(this.from, this.to);

  final Offset from;
  final Offset to;

  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) {
    // The square's diagonal, (0,0) to (1,1), laid on the way.
    final way = to - from, a = (way.dx + way.dy) / 2, b = (way.dy - way.dx) / 2;
    return Matrix4(a, b, 0, 0, -b, a, 0, 0, 0, 0, 1, 0, from.dx, from.dy, 0, 1);
  }
}

/// Over the marks: who waits for the person, who was asked, work just done, words on their way.
class HiveOverlay extends CustomPainter {
  HiveOverlay(this.layout, this.tint, this.motion, this.model)
    : super(repaint: Listenable.merge([motion, motion.sway]));

  final HiveLayout layout;
  final HiveTint tint;
  final HiveMotion motion;
  final HiveModel model;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = layout.radius;
    for (final cell in model.cells.values) {
      final home = layout.cells[cell.id];
      if (home == null) continue;
      final pose = motion.pose(cell.id), at = home + pose.shift, show = pose.show * hiveVeil(motion, layout, home);
      if (cell.asked && !cell.waiting) {
        for (var i = 0; i < 3; i++) {
          final beat = motion.still ? 0.5 : 0.5 + 0.5 * sin(motion.now / 2400 * 2 * pi - i * 0.9);
          canvas.drawCircle(
            at + Offset(-5.4 + i * 5.4, -radius * 0.62),
            1.7,
            Paint()..color = tint.ink.withValues(alpha: show * (0.3 + 0.5 * beat)),
          );
        }
      }
      if (motion.call(cell.id) case final call?) {
        // It calls once, in the shape it has.
        canvas.drawPath(
          hiveHexagon(at, (radius - 1) * pose.scale + call * 11),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4 * (1 - call)
            ..color = tint.accent.withValues(alpha: show * (1 - call) * 0.55),
        );
      }
      if (motion.finish(cell.id) case final done? when !cell.waiting) {
        _check(canvas, at + Offset(0, radius * 0.73), done, show);
      }
    }
    for (final drop in motion.drops) {
      _drop(canvas, drop);
    }
  }

  /// Work done: a check is drawn at the foot of the cell, stays to be seen, and goes.
  void _check(Canvas canvas, Offset at, double done, double show) {
    final drawn = Curves.easeOutCubic.transform(((done - 0.24) / 0.18).clamp(0.0, 1.0)),
        clear = show * ((1 - done) / 0.12).clamp(0.0, 1.0);
    if (clear <= 0.01 || drawn <= 0.01) return;
    final path =
        (Path()
              ..moveTo(at.dx - 4.6, at.dy + 0.2)
              ..lineTo(at.dx - 1.3, at.dy + 3.4)
              ..lineTo(at.dx + 4.8, at.dy - 3.4))
            .computeMetrics()
            .first;
    canvas.drawPath(
      path.extractPath(0, path.length * drawn),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = tint.honeyInk.withValues(alpha: clear),
    );
  }

  void _drop(Canvas canvas, HiveDrop drop) {
    final t = (motion.now - drop.start) / drop.span;
    if (t < 0) return;
    final at = drop.at(motion.now),
        head = drop.path.at(at),
        line = Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
    // It comes out of one cell and goes into the other rather than appearing beside it.
    final clear = min((t / 0.08).clamp(0.0, 1.0), ((1 - t) / 0.05).clamp(0.0, 1.0));
    final long = min(at, 46 * (0.35 + 0.65 * sin(pi * t.clamp(0.0, 1.0))));
    const parts = 12;
    for (var i = 0; i < parts; i++) {
      final from = at - long * (i + 1) / parts, to = at - long * i / parts;
      canvas.drawPath(
        drop.path.part(max(0, from), max(0, to)),
        line
          ..strokeWidth = 3.6 * (1 - i / parts * 0.7)
          ..color = tint.honey.withValues(alpha: clear * 0.9 * pow(1 - i / parts, 1.6)),
      );
    }
    final glow = Rect.fromCircle(center: head, radius: 13);
    canvas
      ..drawCircle(
        head,
        13,
        Paint()
          ..shader = RadialGradient(
            colors: [
              tint.honey.withValues(alpha: clear * 0.55),
              tint.honey.withValues(alpha: 0),
            ],
          ).createShader(glow),
      )
      ..drawCircle(head, 3.7, Paint()..color = tint.honey.withValues(alpha: clear))
      ..drawCircle(head, 2.1, Paint()..color = Colors.white.withValues(alpha: clear));
  }

  @override
  bool shouldRepaint(HiveOverlay old) => old.layout != layout || old.tint != tint || old.model != model;
}
