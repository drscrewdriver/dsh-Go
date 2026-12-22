// The water her log is written on is the water at the foot of her stage, come up. How far it
// has come is one number here, and everything goes by it: what stands on her stage is under
// before the log's lines are out, so nothing is ever there twice.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../theme/motion.dart';
import 'companion_log_water.dart';

/// Where [rise] stands as the last of her stage goes under and the first of the log comes out.
const _turn = 0.5;

class CompanionTide extends StatefulWidget {
  const CompanionTide({super.key, required this.open, required this.full, required this.child});

  /// Her log is open, and has all of the screen.
  final bool open;
  final bool full;
  final Widget child;

  /// 0 with her stage as it is, 1 with her log open.
  static Animation<double>? riseOf(BuildContext context) => _of(context)?.rise;

  /// 0 with her top bar in sight, 1 with the full log's in its place.
  static Animation<double>? coverOf(BuildContext context) => _of(context)?.cover;

  static _Tide? _of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Tide>();

  /// How much of the log can be seen at [rise].
  static double out(double rise) => ((rise - _turn) / 0.42).clamp(0, 1);

  @override
  State<CompanionTide> createState() => _CompanionTideState();
}

class _CompanionTideState extends State<CompanionTide> with TickerProviderStateMixin {
  late final _rise = AnimationController(vsync: this, value: widget.open ? 1 : 0);
  late final _cover = AnimationController(vsync: this, value: widget.open && widget.full ? 1 : 0);

  @override
  void didUpdateWidget(CompanionTide old) {
    super.didUpdateWidget(old);
    if (widget.open != old.open) _go(_rise, widget.open);
    if ((widget.open && widget.full) != (old.open && old.full)) _go(_cover, widget.open && widget.full);
  }

  void _go(AnimationController water, bool up) {
    if (AppMotion.reduced(context)) {
      water.value = up ? 1 : 0;
    } else if (up) {
      water.animateTo(1, duration: CompanionStageEase.duration, curve: const CompanionStageEase());
    } else {
      water.animateBack(0, duration: CompanionStageEase.duration, curve: const CompanionStageEase());
    }
  }

  @override
  void dispose() {
    _rise.dispose();
    _cover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Tide(rise: _rise, cover: _cover, child: widget.child);
}

class _Tide extends InheritedWidget {
  const _Tide({required this.rise, required this.cover, required super.child});

  final Animation<double> rise;
  final Animation<double> cover;

  @override
  bool updateShouldNotify(_Tide old) => false;
}

/// The log, for as long as the water is up: closed, it goes down with it.
class CompanionTideLog extends StatefulWidget {
  const CompanionTideLog({super.key, this.child});

  final Widget? child;

  @override
  State<CompanionTideLog> createState() => _CompanionTideLogState();
}

class _CompanionTideLogState extends State<CompanionTideLog> {
  Widget? _last;

  @override
  Widget build(BuildContext context) {
    final rise = CompanionTide.riseOf(context)!;
    _last = widget.child ?? _last;
    return AnimatedBuilder(
      animation: rise,
      builder: (_, _) {
        if (widget.child == null && rise.isDismissed) _last = null;
        final log = _last;
        return log == null ? const SizedBox.shrink() : IgnorePointer(ignoring: widget.child == null, child: log);
      },
    );
  }
}

/// What is gone from her stage by the time [water] is half up: her top bar, the section's bar.
class CompanionUnder extends StatelessWidget {
  const CompanionUnder({super.key, required this.water, this.by = _turn, required this.child});

  final Animation<double> water;

  /// Out of sight from here on.
  final double by;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: water,
    child: child,
    builder: (_, child) {
      final seen = (1 - water.value / by).clamp(0.0, 1.0);
      return Visibility(
        visible: seen > 0,
        maintainState: true,
        maintainAnimation: true,
        child: IgnorePointer(
          ignoring: seen < 0.5,
          child: Opacity(opacity: seen, child: child),
        ),
      );
    },
  );
}

/// Says its child's height after a layout that changed it.
class CompanionMeasured extends SingleChildRenderObjectWidget {
  const CompanionMeasured({super.key, required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderCompanionMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, RenderCompanionMeasured renderObject) =>
      renderObject.onHeight = onHeight;
}

class RenderCompanionMeasured extends RenderProxyBox {
  RenderCompanionMeasured(this.onHeight);

  ValueChanged<double> onHeight;
  double? _said;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _said) return;
    _said = height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}
