import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../shell/drawer_drag.dart';
import '../theme/theme.dart';

/// [child] with [side] a pull to the left away. Without [side] it is [child] alone.
class RoomSideSheet extends StatefulWidget {
  const RoomSideSheet({super.key, required this.child, required this.side, this.keepOut});

  final Widget child;
  final Widget? side;

  /// A widget the pull never starts on: its own gestures run on raw pointers (the dial's slide to the left),
  /// which no arena can tell from this pull.
  final GlobalKey? keepOut;

  @override
  State<RoomSideSheet> createState() => RoomSideSheetState();
}

class RoomSideSheetState extends State<RoomSideSheet> with SingleTickerProviderStateMixin {
  late final _side = AnimationController(vsync: this)..addListener(_shownChanged);
  bool _shown = false;

  @override
  void dispose() {
    _side.dispose();
    super.dispose();
  }

  /// "Back" closes the side first; that needs a rebuild only when it comes or goes.
  void _shownChanged() {
    if ((_side.value > 0) != _shown) setState(() => _shown = _side.value > 0);
  }

  double get _width => (MediaQuery.sizeOf(context).width * 0.86).clamp(280.0, 380.0);

  void open() {
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(_side.animateTo(1, curve: AppMotion.glide, duration: AppMotion.of(context, AppMotion.emphasized)));
  }

  void close() =>
      unawaited(_side.animateBack(0, curve: AppMotion.glide, duration: AppMotion.of(context, AppMotion.standard)));

  /// [velocity]: widths a second towards open.
  void _let(double velocity) {
    if (velocity.abs() * _width < kMinFlingVelocity) return _side.value >= 0.5 ? open() : close();
    final target = velocity > 0 ? 1.0 : 0.0;
    if (AppMotion.reduced(context)) {
      _side.value = target;
      return;
    }
    // The controller's bounds clip the spring: its bounce shapes the arrival, nothing passes the edge.
    final spring = AppMotion.settle(AppMotion.flingSpring, _side.value, target, velocity, landing: false);
    unawaited(velocity > 0 ? _side.animateWith(spring) : _side.animateBackWith(spring));
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    if (side == null) return widget.child;
    final theme = Theme.of(context), settings = MediaQuery.maybeGestureSettingsOf(context);
    return PopScope(
      canPop: !_shown,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) close();
      },
      child: RawGestureDetector(
        gestures: {
          _SideDrag: GestureRecognizerFactoryWithHandlers<_SideDrag>(
            () => _SideDrag(
              keepOut: widget.keepOut,
              isOpen: () => _side.value > 0,
              onStart: () {
                _side.stop();
                FocusManager.instance.primaryFocus?.unfocus();
              },
              onDelta: (dx) => _side.value = (_side.value - dx / _width).clamp(0.0, 1.0),
              onEnd: (velocity) => _let(-velocity / _width),
              debugOwner: this,
            ),
            (recognizer) => recognizer.gestureSettings = settings,
          ),
        },
        child: Stack(
          children: [
            widget.child,
            if (_shown) ...[
              // The page steps back; a tap on it puts the side away.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: close,
                  child: FadeTransition(
                    opacity: _side,
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: theme.brightness == Brightness.dark ? 0.5 : 0.28),
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                top: 0,
                bottom: 0,
                end: 0,
                width: _width,
                child: SlideTransition(
                  position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(_side),
                  child: DecoratedBox(
                    // A soft shade on the page it lies over, not an edge.
                    decoration: BoxDecoration(
                      borderRadius: const BorderRadiusDirectional.horizontal(start: Radius.circular(AppShape.xl)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: theme.brightness == Brightness.dark ? 0.4 : 0.14),
                          blurRadius: 36,
                          offset: const Offset(-6, 0),
                        ),
                      ],
                    ),
                    child: Material(
                      color: Color.alphaBlend(
                        theme.colorScheme.onSurface.withValues(alpha: 0.02),
                        theme.colorScheme.surface,
                      ),
                      shape: const RoundedSuperellipseBorder(
                        borderRadius: BorderRadiusDirectional.horizontal(start: Radius.circular(AppShape.xl)),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: side,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SideDrag extends QuickPanelDragRecognizer {
  _SideDrag({
    required this.keepOut,
    required super.isOpen,
    required super.onStart,
    required super.onDelta,
    required super.onEnd,
    super.debugOwner,
  });

  final GlobalKey? keepOut;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    final box = keepOut?.currentContext?.findRenderObject();
    final out =
        box is RenderBox && box.attached && (box.localToGlobal(Offset.zero) & box.size).contains(event.position);
    return !out && super.isPointerAllowed(event);
  }
}
