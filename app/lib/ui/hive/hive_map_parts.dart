// The parts of the hive map that are widgets: an agent's mark in its cell with a word on
// what it is at, a device's name, and what was just said.

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../chat/agent/agent_mark.dart';
import '../common/fluid_bits.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_doing.dart';
import 'hive_layout.dart';
import 'hive_map_paint.dart' show hiveVeil;
import 'hive_motion.dart';
import 'hive_tint.dart';

/// A cell in words, for a screen reader and the panel: who, where, doing what.
String hiveCellLabel(L10n l10n, HiveModel model, HiveCell cell) =>
    [cell.name, if (!cell.isYou) model.devices[cell.device].name, hiveCellState(l10n, cell)].join('，');

String hiveCellState(L10n l10n, HiveCell cell) {
  if (cell.isYou) return l10n.hiveOnline;
  if (cell.waiting) return l10n.hiveWaitsForYou;
  if (cell.task case final task?) return task.title;
  return cell.busy ? l10n.hiveBusy : l10n.hiveIdle;
}

/// The few letters under a mark that tell one DSH from another: its task, else what it does.
/// Who is at nothing has none.
String? hiveCellNote(L10n l10n, HiveCell cell) {
  if (cell.isYou) return null;
  if (cell.task case final task?) return task.title;
  if (cell.waiting) return l10n.roomYourCall;
  if (!cell.busy) return null;
  final doing = cell.doing;
  return doing == null ? l10n.hiveBusy : hiveDoingVerb(doing);
}

/// Keeps [child] where the motion has the cell at [at], as large and as clear.
class HiveStand extends StatelessWidget {
  const HiveStand({
    super.key,
    required this.id,
    required this.at,
    required this.layout,
    required this.motion,
    this.child,
  });

  final String id;
  final Offset at;
  final HiveLayout layout;
  final HiveMotion motion;
  final Widget? child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: motion,
    builder: (context, child) {
      final pose = motion.pose(id);
      return Transform.translate(
        offset: pose.shift,
        child: Transform.scale(
          scale: pose.scale,
          child: Opacity(
            opacity: (pose.show * hiveVeil(motion, layout, at)).clamp(0.0, 1.0),
            alwaysIncludeSemantics: true,
            child: child,
          ),
        ),
      );
    },
    child: child,
  );
}

class HiveCellMark extends StatelessWidget {
  const HiveCellMark({
    super.key,
    required this.cell,
    required this.radius,
    required this.motion,
    required this.label,
    required this.onTap,
  });

  final HiveCell cell;
  final double radius;
  final HiveMotion motion;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), tint = HiveTint.of(context), size = radius * 0.86;
    // In a small cell the letters would only be a smear.
    final note = radius < 33 ? null : hiveCellNote(context.l10n, cell);
    final slide = AppMotion.of(context, AppMotion.standard);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedSlide(
              offset: Offset(0, note == null ? 0 : -0.24),
              duration: slide,
              curve: AppMotion.glide,
              child: AnimatedScale(
                scale: note == null ? 1 : 0.8,
                duration: slide,
                curve: AppMotion.glide,
                child: cell.isYou
                    ? Icon(AppIcons.account, size: size * 0.96, color: theme.colorScheme.onSurfaceVariant)
                    : AgentGlyph(id: cell.agent, label: cell.name, size: size),
              ),
            ),
            Positioned(
              top: radius * 1.27,
              width: radius * 1.46,
              child: FluidTextSwap(
                value: note ?? '',
                child: ListenableBuilder(
                  // White only once there is something behind it.
                  listenable: motion,
                  builder: (context, _) => Text(
                    note ?? '',
                    maxLines: 1,
                    softWrap: false,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.fade,
                    textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.12),
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: (radius * 0.245).clamp(8.5, 11.5),
                      height: 1.15,
                      letterSpacing: 0,
                      fontWeight: FontWeight.w600,
                      color: Color.lerp(
                        theme.colorScheme.onSurface.withValues(alpha: 0.88),
                        tint.onAccent,
                        (motion.badge(cell.id) * 1.6).clamp(0.0, 1.0),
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
  }
}

/// A device's name under its cells; tapped, what is on it.
class HiveDeviceName extends StatelessWidget {
  const HiveDeviceName({super.key, required this.device, required this.tint, required this.onTap});

  final HiveSource device;
  final HiveTint tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Icon(
                device.mobile ? AppIcons.thisPhone : AppIcons.computer,
                size: 13,
                color: tint.ink.withValues(alpha: 0.75),
              ),
              Flexible(
                child: Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                  style: theme.textTheme.labelMedium?.copyWith(color: tint.ink, height: 1.2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What was just said, or the step just reached, by its cell for as long as it takes to
/// read. It grows out of the cell and goes back towards it.
class HiveSpoken extends StatefulWidget {
  const HiveSpoken({
    super.key,
    required this.caption,
    required this.at,
    required this.layout,
    required this.tint,
    required this.onRead,
  });

  final HiveCaption caption;
  final Offset at;
  final HiveLayout layout;
  final HiveTint tint;
  final VoidCallback onRead;

  static const _width = 176.0;

  static TextStyle? _style(ThemeData theme, HiveTint tint, bool note) => note
      ? theme.textTheme.labelSmall?.copyWith(color: tint.honeyInk, fontWeight: FontWeight.w600)
      : theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurface, height: 1.35);

  /// On the side of the cell where it covers nobody, and within the map.
  static ({double left, bool below, double origin}) _side(HiveLayout layout, Offset at) {
    final radius = layout.radius;
    bool crowded(double side) => layout.cells.values.any((other) {
      final apart = other - at;
      return apart.dx.abs() < _width / 2 + radius * 0.6 &&
          apart.dy * side > radius * 0.5 &&
          apart.dy * side < radius * 3;
    });
    final left = (at.dx - _width / 2).clamp(4.0, max(4.0, layout.size.width - _width - 4)).toDouble();
    return (
      left: left,
      below: at.dy < radius * 2.2 || (crowded(-1) && !crowded(1)),
      origin: ((at.dx - left) / _width * 2 - 1).clamp(-1.0, 1.0),
    );
  }

  /// What of the map [caption] covers, said by the cell at [at].
  static Rect box(BuildContext context, HiveCaption caption, HiveLayout layout, Offset at) {
    final side = _side(layout, at), note = caption.note;
    final words = TextPainter(
      text: TextSpan(text: caption.text, style: _style(Theme.of(context), HiveTint.of(context), note)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: note ? 1 : 2,
    )..layout(maxWidth: _width - 22);
    final size = Size(words.width + 22, words.height + (note ? 10 : 14));
    words.dispose();
    return Offset(
          side.left + (_width - size.width) * (side.origin + 1) / 2,
          side.below ? at.dy + layout.radius + 5 : at.dy - layout.radius - 3 - size.height,
        ) &
        size;
  }

  @override
  State<HiveSpoken> createState() => _HiveSpokenState();
}

class _HiveSpokenState extends State<HiveSpoken> with SingleTickerProviderStateMixin {
  late final _here = AnimationController(vsync: this);
  Timer? _stay;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stay != null) return;
    _here
      ..duration = AppMotion.of(context, AppMotion.emphasized)
      ..reverseDuration = AppMotion.of(context, AppMotion.quick);
    unawaited(_here.forward());
    _stay = Timer(Duration(milliseconds: widget.caption.note ? 2200 : 3200), () {
      _here.reverse().whenCompleteOrCancel(widget.onRead);
    });
  }

  @override
  void dispose() {
    _stay?.cancel();
    _here.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), tint = widget.tint, note = widget.caption.note, radius = widget.layout.radius;
    final side = HiveSpoken._side(widget.layout, widget.at), left = side.left, below = side.below;
    final origin = Alignment(side.origin, below ? -1 : 1);
    final words = AnimatedBuilder(
      animation: _here,
      builder: (context, child) {
        final leaving = _here.status == AnimationStatus.reverse;
        final t = _here.value, grown = leaving ? t : AppMotion.riseCurve.transform(t);
        return Opacity(
          opacity: AppMotion.enter.transform((t * (leaving ? 1 : 1.6)).clamp(0.0, 1.0)),
          child: Transform.translate(
            offset: Offset(0, (1 - grown) * (below ? -10 : 10)),
            child: Transform.scale(scale: 0.9 + 0.1 * grown, alignment: origin, child: child),
          ),
        );
      },
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: tint.solid,
          shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
          shadows: [
            BoxShadow(color: tint.shadow, blurRadius: 22, offset: const Offset(0, 7)),
            BoxShadow(
              color: tint.shadow.withValues(alpha: tint.shadow.a * 0.5),
              blurRadius: 3,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 11, vertical: note ? 5 : 7),
          child: Text(
            widget.caption.text,
            maxLines: note ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: HiveSpoken._style(theme, tint, note),
          ),
        ),
      ),
    );
    return Positioned(
      left: left,
      width: HiveSpoken._width,
      top: below ? widget.at.dy + radius + 5 : null,
      bottom: below ? null : widget.layout.size.height - widget.at.dy + radius + 3,
      child: Align(alignment: Alignment(side.origin, 0), child: words),
    );
  }
}
