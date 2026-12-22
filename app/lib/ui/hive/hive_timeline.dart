// The last hour as a thin band under the map: how much was going on when. Dragging along it
// shows the hive as it was, the moment said over the finger; let go and it plays on from
// there, up to now.
//
// ```
//                  ( 12 分钟前 )
//   . . ▁ ▂ . ▁ ▅ ▂ ▁ | . ▁ ▃ . ▁ ▂     回到现在
// ```

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../common/pressable.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_map.dart' show HiveTint;

class HiveTimeline extends StatefulWidget {
  const HiveTimeline({
    super.key,
    required this.times,
    required this.now,
    required this.head,
    required this.span,
    required this.onSeek,
    required this.onRelease,
    required this.onLive,
  });

  /// When things happened, in milliseconds.
  final List<int> times;
  final int now;

  /// The moment shown; null: now.
  final int? head;

  /// How far back it reaches.
  final int span;

  /// 0 to 1 along it.
  final ValueChanged<double> onSeek;
  final VoidCallback onRelease;
  final VoidCallback onLive;

  static const height = 40.0;

  @override
  State<HiveTimeline> createState() => _HiveTimelineState();
}

class _HiveTimelineState extends State<HiveTimeline> with TickerProviderStateMixin {
  static const _bars = 48;

  /// Where the head is drawn: with the finger, and gliding there when it is set elsewhere.
  late final _at = AnimationController(vsync: this, value: _part);

  /// 1 while the past is shown: the bars by the head stand up, the moment is said over it.
  late final _past = AnimationController.unbounded(vsync: this, value: widget.head == null ? 0 : 1);
  bool _held = false;
  int? _bar;

  double get _part => switch (widget.head) {
    null => 1,
    final head => (1 - (widget.now - head) / widget.span).clamp(0.0, 1.0),
  };

  @override
  void didUpdateWidget(HiveTimeline old) {
    super.didUpdateWidget(old);
    if (old.head == widget.head) return;
    final to = _part, far = (to - _at.value).abs() > 0.03;
    if (_held || !far || AppMotion.reduced(context)) {
      _at.value = to;
    } else {
      unawaited(_at.animateTo(to, duration: AppMotion.standard, curve: AppMotion.glide));
    }
    if ((old.head == null) == (widget.head == null)) return;
    final up = widget.head == null ? 0.0 : 1.0;
    if (AppMotion.reduced(context)) {
      _past.value = up;
    } else {
      unawaited(_past.animateWith(AppMotion.settle(AppMotion.thumbSpring, _past.value, up, _past.velocity)));
    }
  }

  @override
  void dispose() {
    _at.dispose();
    _past.dispose();
    super.dispose();
  }

  List<int> _counts() {
    final counts = List.filled(_bars, 0);
    for (final time in widget.times) {
      final bar = _bars - 1 - ((widget.now - time) / widget.span * _bars).floor();
      if (bar >= 0 && bar < _bars) counts[bar]++;
    }
    return counts;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), colors = DshColors.of(context), tint = HiveTint.of(context);
    final head = widget.head, now = widget.now, counts = _counts();
    final part = head == null ? 1.0 : 1 - (now - head) / widget.span;
    int moment(double by) => now - ((1 - (part + by).clamp(0.0, 1.0)) * widget.span).round();
    void step(double by) {
      widget.onSeek((part + by).clamp(0.0, 1.0));
      widget.onRelease();
    }

    final quiet = theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary);
    return SizedBox(
      height: HiveTimeline.height,
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                void seek(double x) {
                  final to = (x / width).clamp(0.0, 1.0), bar = min(_bars - 1, (to * _bars).floor());
                  // A light tick for each minute something happened in.
                  if (bar != _bar && _bar != null && counts[bar] > 0) Feel.tick();
                  _bar = bar;
                  widget.onSeek(to);
                }

                void let() {
                  _held = false;
                  _bar = null;
                  widget.onRelease();
                }

                return Semantics(
                  slider: true,
                  label: l10n.hiveLastHour,
                  value: hiveAgo(l10n, head ?? now, now),
                  increasedValue: hiveAgo(l10n, moment(1 / 12), now),
                  decreasedValue: hiveAgo(l10n, moment(-1 / 12), now),
                  onDecrease: () => step(-1 / 12),
                  onIncrease: () => step(1 / 12),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (details) {
                      Feel.tick();
                      seek(details.localPosition.dx);
                      _held = true;
                    },
                    onHorizontalDragUpdate: (details) => seek(details.localPosition.dx),
                    onHorizontalDragEnd: (_) => let(),
                    onHorizontalDragCancel: let,
                    onTapUp: (details) {
                      seek(details.localPosition.dx);
                      let();
                    },
                    child: Stack(
                      clipBehavior: Clip.none,
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(
                          child: CustomPaint(painter: _Bars(counts, _at, _past, tint, theme.colorScheme.onSurface)),
                        ),
                        // The moment, over the finger so it can be read under it.
                        AnimatedBuilder(
                          animation: Listenable.merge([_at, _past]),
                          builder: (context, child) {
                            final past = _past.value;
                            if (past < 0.01) return const Positioned(child: SizedBox.shrink());
                            return Positioned(
                              left: (_at.value * width).clamp(26.0, max(26.0, width - 26)),
                              bottom: HiveTimeline.height - 2,
                              child: FractionalTranslation(
                                translation: const Offset(-0.5, 0),
                                child: Opacity(
                                  opacity: past.clamp(0.0, 1.0),
                                  child: Transform.scale(
                                    scale: 0.8 + 0.2 * past,
                                    alignment: Alignment.bottomCenter,
                                    child: child,
                                  ),
                                ),
                              ),
                            );
                          },
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                color: theme.colorScheme.inverseSurface,
                                shape: const StadiumBorder(),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                child: Text(
                                  hiveAgo(l10n, head ?? now, now),
                                  style: AppType.tabular(
                                    theme.textTheme.labelMedium!.copyWith(
                                      color: theme.colorScheme.onInverseSurface,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          // What it is; while the past is shown, the way back, in the same place.
          Stack(
            alignment: AlignmentDirectional.centerEnd,
            children: [
              _Word(
                shown: head == null,
                child: Text(l10n.hiveLastHour, style: quiet),
              ),
              _Word(
                shown: head != null,
                child: head == null
                    // Its room is kept, its words are not there.
                    ? ExcludeSemantics(
                        child: Text(l10n.hiveLastHour, style: quiet.copyWith(color: Colors.transparent)),
                      )
                    : Pressable(
                        onTap: widget.onLive,
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          child: Text(
                            l10n.hiveBackToNow,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Word extends StatelessWidget {
  const _Word({required this.shown, required this.child});

  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: !shown,
    child: AnimatedOpacity(opacity: shown ? 1 : 0, duration: AppMotion.of(context, AppMotion.quick), child: child),
  );
}

class _Bars extends CustomPainter {
  _Bars(this.counts, this.at, this.past, this.tint, this.ink) : super(repaint: Listenable.merge([at, past]));

  final List<int> counts;
  final Animation<double> at;
  final Animation<double> past;
  final HiveTint tint;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    const foot = 13.0;
    final step = size.width / counts.length, wide = min(4.0, step * 0.52), round = Radius.circular(wide / 2);
    final paint = Paint(), most = counts.fold(4, max), room = size.height - foot - 13;
    final head = at.value * counts.length, near = past.value;
    for (final (index, count) in counts.indexed) {
      final middle = (index + 0.5) * step, off = index + 0.5 - head;
      // Those by the finger stand up to it.
      final up = 1 + 0.55 * near * exp(-off * off / 9);
      final tall = count == 0 ? wide * 0.72 : max(wide, (5 + count / most * room) * up);
      // What is yet to come, seen from an earlier moment, waits in grey.
      final ahead = near.clamp(0.0, 1.0) * (off > 0 ? 1 : 0);
      paint.color = count == 0
          ? tint.ghost.withValues(alpha: tint.dark ? 0.2 : 0.17)
          : Color.lerp(
              tint.honey.withValues(alpha: (0.42 + 0.3 * index / counts.length) + 0.28 * near.clamp(0.0, 1.0)),
              tint.ghost.withValues(alpha: 0.24),
              ahead,
            )!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(middle, size.height - foot - tall / 2 + wide / 2), width: wide, height: tall),
          round,
        ),
        paint,
      );
    }
    if (near > 0.01) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH((at.value * size.width - 1).clamp(0.0, size.width - 2), 4, 2, size.height - foot + 1),
          const Radius.circular(1),
        ),
        paint..color = ink.withValues(alpha: 0.8 * near.clamp(0.0, 1.0)),
      );
    }
  }

  @override
  bool shouldRepaint(_Bars old) => old.tint != tint || '${old.counts}' != '$counts';
}
