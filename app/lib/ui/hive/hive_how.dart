// The two ways a room goes about something, as small pictures of cells: one job parted among
// three, or three whole answers that run together into one. The honey takes its way once when
// a way is picked, and stays where it came to.

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../common/pressable.dart';
import '../theme/theme.dart';
import 'hive_layout.dart' show hiveHexagon;
import 'hive_tint.dart';

class HiveHow extends StatefulWidget {
  const HiveHow({super.key, required this.each, required this.on, required this.onTap});

  /// Everybody answers on their own; else the job is split.
  final bool each;
  final bool on;
  final VoidCallback onTap;

  @override
  State<HiveHow> createState() => _HiveHowState();
}

class _HiveHowState extends State<HiveHow> with SingleTickerProviderStateMixin {
  late final _way = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500), value: 1);
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_shown) return;
    _shown = true;
    if (widget.on) _play();
  }

  @override
  void didUpdateWidget(HiveHow old) {
    super.didUpdateWidget(old);
    if (widget.on && !old.on) _play();
  }

  void _play() {
    if (!AppMotion.reduced(context)) unawaited(_way.forward(from: 0));
  }

  @override
  void dispose() {
    _way.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, tint = HiveTint.of(context);
    final on = widget.on, each = widget.each;
    return Semantics(
      button: true,
      selected: on,
      inMutuallyExclusiveGroup: true,
      child: Pressable(
        onTap: feelTap(() {
          widget.onTap();
          // Picked already: once more, for whoever wants to see.
          if (on) _play();
        }),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.std,
          decoration: ShapeDecoration(
            color: on
                ? scheme.primary.withValues(alpha: tint.dark ? 0.2 : 0.1)
                : scheme.onSurface.withValues(alpha: tint.dark ? 0.05 : 0.035),
            shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusLg),
          ),
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(end: on ? 1 : 0),
                duration: AppMotion.of(context, AppMotion.standard),
                builder: (context, lit, _) => RepaintBoundary(
                  child: CustomPaint(
                    size: const Size(116, 52),
                    painter: _HowPainter(each: each, at: _way, lit: lit, tint: tint),
                  ),
                ),
              ),
              const SizedBox(height: 11),
              Text(
                each ? l10n.hiveHowEach : l10n.hiveHowSplit,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: on ? scheme.primary : null,
                ),
              ),
              Text(
                each ? l10n.hiveHowEachAbout : l10n.hiveHowSplitAbout,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HowPainter extends CustomPainter {
  _HowPainter({required this.each, required this.at, required this.lit, required this.tint}) : super(repaint: at);

  final bool each;

  /// 0: the honey is where it was; 1: where it goes.
  final Animation<double> at;

  /// Picked: in colour.
  final double lit;
  final HiveTint tint;

  static double _part(double t, double from, double to) =>
      Curves.easeInOutCubic.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final t = at.value, mid = size.height / 2;
    const small = 10.0, large = 17.0;
    // One on its side, three on the other, as they would sit in the comb.
    final one = Offset(each ? size.width - large : large, mid);
    final three = [
      for (var k = 0; k < 3; k++)
        Offset(each ? small + (k == 1 ? 13 : 0) : size.width - small - (k == 1 ? 13 : 0), small + k * (mid - small)),
    ];
    final empty = Paint()..color = tint.ghost.withValues(alpha: tint.dark ? 0.13 : 0.11);
    final quiet = tint.ghost.withValues(alpha: tint.dark ? 0.24 : 0.2);
    final full = Paint()..color = Color.lerp(quiet, tint.honeyIn.withValues(alpha: min(1, tint.honeyIn.a * 1.7)), lit)!;

    void cell(Offset at, double r, double level) {
      final shape = hiveHexagon(at, r);
      canvas.drawPath(shape, empty);
      if (level <= 0) return;
      final top = at.dy + r - 2 * r * level, lean = sin(t * pi * 6) * 1.6 * (1 - t);
      canvas
        ..save()
        ..clipPath(shape)
        ..drawPath(
          Path()
            ..moveTo(at.dx - r, top - lean)
            ..quadraticBezierTo(at.dx, top + lean, at.dx + r, top - lean)
            ..lineTo(at.dx + r, at.dy + r)
            ..lineTo(at.dx - r, at.dy + r)
            ..close(),
          full,
        )
        ..restore();
    }

    for (final (k, way) in three.indexed) {
      // Each starts a little after the one before.
      final begin = each ? 0.34 + k * 0.08 : 0.06 + k * 0.08, end = begin + 0.42;
      final from = each ? way : one, to = each ? one : way, reach = to - from, unit = reach / reach.distance;
      final a = from + unit * ((each ? small : large) + 3), b = to - unit * ((each ? large : small) + 3);
      final link = Path()
        ..moveTo(a.dx, a.dy)
        ..cubicTo((a.dx + b.dx) / 2, a.dy, (a.dx + b.dx) / 2, b.dy, b.dx, b.dy);
      canvas.drawPath(
        link,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1.4
          ..color = tint.ghost.withValues(alpha: tint.dark ? 0.24 : 0.2),
      );
      final gone = _part(t, begin, end);
      if (gone > 0 && gone < 1 && lit > 0) {
        final metric = link.computeMetrics().first, spot = metric.getTangentForOffset(metric.length * gone);
        if (spot != null) {
          canvas.drawCircle(spot.position, 2.6, Paint()..color = tint.honey.withValues(alpha: lit));
        }
      }
      // Each has the whole of it, or a part.
      cell(way, small, each ? _part(t, k * 0.06, 0.32 + k * 0.06) : 0.62 * _part(t, end - 0.12, end + 0.2));
    }
    cell(one, large, each ? 0.8 * _part(t, 0.62, 0.98) : 0.86 - 0.6 * _part(t, 0.06, 0.6));
  }

  @override
  bool shouldRepaint(_HowPainter old) => old.lit != lit || old.each != each || old.tint != tint;
}
