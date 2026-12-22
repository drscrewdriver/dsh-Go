import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/motion.dart';

/// Smooth fade + gentle slide transition layer for companion tabs that keeps
/// visited tab trees mounted, pauses tickers when inactive, and moves settled
/// inactive tabs offstage so widget queries and paint costs match an
/// [IndexedStack].
class CompanionTabLayer extends StatefulWidget {
  const CompanionTabLayer({
    super.key,
    required this.active,
    required this.duration,
    this.direction = 0,
    this.ground = false,
    required this.child,
  });

  final bool active;
  final Duration duration;

  /// Direction of the active switch (`next.index.compareTo(prev.index)`):
  /// `> 0` moving right, `< 0` moving left, `0` neutral / initial display.
  final int direction;

  /// What the pages are laid on: whole for as long as one of them is about, so that between two
  /// of them there is no bare screen.
  final bool ground;
  final Widget child;

  @override
  State<CompanionTabLayer> createState() => _CompanionTabLayerState();
}

class _CompanionTabLayerState extends State<CompanionTabLayer> with SingleTickerProviderStateMixin {
  static const _verticalOffset = Offset(0, 0.015);
  static const _horizontalShift = 0.025;

  /// The page that goes is gone by this much of the way, and only then is the next one seen:
  /// two titles never stand in one place.
  static const _out = 0.38;

  late bool _offstage = !widget.active;
  late final AnimationController _controller = AnimationController(vsync: this, value: widget.active ? 1 : 0)
    ..addStatusListener(_onStatus);

  bool _initialized = false;
  bool _reduced = false;
  bool _fluid = false;
  bool _entering = true;
  Offset _hiddenOffset = _verticalOffset;

  Offset _offsetFor({required bool entering}) {
    if (_reduced || widget.duration == Duration.zero) return Offset.zero;
    final dir = widget.direction.sign;
    if (_fluid && dir != 0) {
      return Offset((entering ? _horizontalShift : -_horizontalShift) * dir, 0);
    }
    return _verticalOffset;
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.active && mounted && !_offstage) {
      setState(() => _offstage = true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduced(context);
    _fluid = AppMotion.fluid(context);
    if (!_initialized) {
      _initialized = true;
      _entering = widget.active;
      _hiddenOffset = _offsetFor(entering: widget.active);
      if (widget.active && _fluid && widget.direction != 0 && widget.duration > Duration.zero) {
        _controller.duration = widget.duration;
        unawaited(_controller.forward(from: 0));
      } else {
        _controller.value = widget.active ? 1 : 0;
        _offstage = !widget.active;
      }
      return;
    }
    if (_reduced || widget.duration == Duration.zero) {
      _controller.value = widget.active ? 1 : 0;
      _offstage = !widget.active;
    }
  }

  @override
  void didUpdateWidget(CompanionTabLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final instant = _reduced || widget.duration == Duration.zero;
    if (widget.active != oldWidget.active) {
      _entering = widget.active;
      _hiddenOffset = _offsetFor(entering: widget.active);
      if (widget.active) {
        _offstage = false;
        if (instant) {
          _controller.value = 1;
        } else {
          _controller.duration = widget.duration;
          unawaited(_controller.forward());
        }
      } else {
        if (instant) {
          _controller.value = 0;
          _offstage = true;
        } else {
          _controller.reverseDuration = widget.duration * (widget.ground ? 1 : _out);
          unawaited(_controller.reverse());
        }
      }
    } else if (instant) {
      if (widget.active && _controller.value != 1) {
        _controller.value = 1;
      } else if (!widget.active && (_controller.value != 0 || !_offstage)) {
        _controller.value = 0;
        _offstage = true;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: Offstage(
      offstage: _offstage,
      child: ExcludeFocus(
        excluding: !widget.active,
        child: IgnorePointer(
          ignoring: !widget.active,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final v = _controller.value;
              final Offset offset;
              final double opacity;
              if (widget.ground) return child!;
              if (v <= 0) {
                offset = _hiddenOffset;
                opacity = 0;
              } else if (v >= 1) {
                offset = Offset.zero;
                opacity = 1;
              } else if (_entering) {
                offset = Offset.lerp(_hiddenOffset, Offset.zero, AppMotion.enter.transform(v))!;
                opacity = const Interval(_out, 1).transform(v);
              } else {
                final exitT = 1 - v;
                offset = Offset.lerp(Offset.zero, _hiddenOffset, AppMotion.exit.transform(exitT))!;
                opacity = AppMotion.std.transform(v);
              }
              return FractionalTranslation(
                translation: offset,
                child: Opacity(opacity: opacity.clamp(0.0, 1.0), child: child),
              );
            },
            // Keep the exit slide/fade ticking while muting the inactive tab's
            // own child tickers (stage, timers, subpage animations) immediately.
            child: TickerMode(enabled: widget.active, child: widget.child),
          ),
        ),
      ),
    ),
  );
}
