// What one cell or one device of the hive is about, over the foot of the page: the map
// above stays in view, with the cell's company standing out on it. It grows out of the cell
// it is about; with another cell in hand it is the same panel that comes to be about that
// one. It goes with the finger, down.

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../state/hive_state.dart';
import '../../state/hosts_state.dart';
import '../common/smooth_size.dart';
import '../shell/page_frame.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_panel_parts.dart';

export 'hive_open.dart';

class HivePanel extends StatefulWidget {
  const HivePanel({
    super.key,
    required this.model,
    required this.cell,
    required this.device,
    required this.now,
    required this.onClose,
    this.onPick,
    this.from,
    this.onHeight,
  });

  final HiveModel model;
  final String? cell;
  final int? device;
  final int now;
  final VoidCallback onClose;

  /// A cell of the device shown, picked here.
  final ValueChanged<String>? onPick;

  /// Where on the page the finger was: it grows from under there.
  final Offset? from;

  /// How tall it is, or comes to be; 0 when it goes.
  final ValueChanged<double>? onHeight;

  @override
  State<HivePanel> createState() => _HivePanelState();
}

class _HivePanelState extends State<HivePanel> with TickerProviderStateMixin {
  /// 1: here.
  late final _here = AnimationController.unbounded(vsync: this, value: 0)
    ..addStatusListener((status) {
      // Gone: nothing of it is kept.
      if (!status.isAnimating && !_open && mounted) setState(() => _last = (null, null));
    });

  /// How far the finger has it down.
  late final _down = AnimationController.unbounded(vsync: this, value: 0);

  /// What it showed last, while it goes away.
  (String?, HostRef?) _last = (null, null);
  double _tall = 0;

  /// From the left of the panel to where it grows from, -1 to 1.
  double _under = 0;

  bool get _open => widget.cell != null || widget.device != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_open && _last == (null, null)) _come();
  }

  @override
  void didUpdateWidget(HivePanel old) {
    super.didUpdateWidget(old);
    final was = old.cell != null || old.device != null;
    if (was == _open) return;
    _open ? _come() : _go();
  }

  void _come() {
    final width = MediaQuery.sizeOf(context).width;
    _under = widget.from == null ? 0 : (widget.from!.dx / width * 2 - 1).clamp(-0.9, 0.9);
    _down.value = 0;
    if (AppMotion.reduced(context)) {
      _here.value = 1;
    } else {
      unawaited(_here.animateWith(AppMotion.settle(AppMotion.sheetSpring, _here.value, 1, max(0, _here.velocity))));
    }
  }

  void _go() {
    // Whoever listens is building this very moment.
    SchedulerBinding.instance.addPostFrameCallback((_) => mounted && !_open ? widget.onHeight?.call(0) : null);
    if (AppMotion.reduced(context)) {
      _here.value = 0;
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => mounted && !_open ? setState(() => _last = (null, null)) : null,
      );
    } else {
      unawaited(_here.animateTo(0, duration: AppMotion.sheetOut, curve: AppMotion.sheetFall));
    }
  }

  /// Let go of: down if it was thrown there or most of the way, else back up.
  void _let(double velocity) {
    if (velocity > 500 || _down.value > _tall * 0.4) {
      unawaited(_down.animateTo(_tall + 60, duration: AppMotion.sheetOut, curve: AppMotion.sheetFall));
      widget.onClose();
      return;
    }
    if (AppMotion.reduced(context)) {
      _down.value = 0;
      return;
    }
    unawaited(_down.animateWith(AppMotion.settle(AppMotion.layoutSpring, _down.value, 0, velocity, extent: 200)));
  }

  void _measured(double height) {
    _tall = height;
    if (_open) widget.onHeight?.call(height);
  }

  @override
  void dispose() {
    _here.dispose();
    _down.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model, media = MediaQuery.of(context);
    if (_open) _last = (widget.cell, widget.device == null ? null : model.devices[widget.device!].host);
    final (id, host) = _last;
    final device = host == null ? -1 : model.devices.indexWhere((source) => source.host == host);
    final cell = id == null ? null : model.who(id);
    if (cell == null && device < 0) return const SizedBox.shrink();
    final insets = media.viewInsets.bottom, side = AppPage.sideFor(media.size.width);
    final foot = insets + 8 + (insets > 0 ? 0 : media.padding.bottom);
    final about = cell != null
        ? HivePanelCell(key: ValueKey(cell.id), model: model, cell: cell, now: widget.now, onClose: widget.onClose)
        : HivePanelDevice(
            key: ValueKey(host),
            model: model,
            device: device,
            onClose: widget.onClose,
            onPick: widget.onPick,
          );
    return Positioned(
      left: side + 8,
      right: side + 8,
      bottom: foot,
      child: IgnorePointer(
        ignoring: !_open,
        child: AnimatedBuilder(
          animation: Listenable.merge([_here, _down]),
          builder: (context, child) {
            final here = _here.value;
            return Opacity(
              // The surface is there at once; what is on it follows, so that nothing shows through.
              opacity: (here * 4).clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, (1 - here) * 72 + _down.value),
                child: Transform.scale(scale: 0.88 + 0.12 * here, alignment: Alignment(_under, -1), child: child),
              ),
            );
          },
          child: GestureDetector(
            onVerticalDragStart: (_) => _down.stop(),
            onVerticalDragUpdate: (details) {
              final to = _down.value + details.delta.dy;
              // Up it gives a little and no more.
              _down.value = to >= 0 ? to : -AppMotion.rubberBand(-to, limit: 24);
            },
            onVerticalDragEnd: (details) => _let(details.primaryVelocity ?? 0),
            onVerticalDragCancel: () => _let(0),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: max(160, media.size.height - media.padding.top - 12 - foot)),
              child: HivePane(
                solid: true,
                radius: AppShape.xl,
                child: AnimatedBuilder(
                  animation: _here,
                  builder: (context, child) =>
                      Opacity(opacity: ((_here.value - 0.2) / 0.55).clamp(0.0, 1.0), child: child),
                  child: SmoothSize(
                    duration: AppMotion.of(context, AppMotion.emphasized),
                    curve: AppMotion.glide,
                    alignment: Alignment.topCenter,
                    child: AnimatedSwitcher(
                      duration: AppMotion.of(context, AppMotion.standard),
                      reverseDuration: AppMotion.of(context, AppMotion.press),
                      switchInCurve: const Interval(0.25, 1, curve: Curves.easeOut),
                      // As tall as what it is about now; what it was about only fades.
                      layoutBuilder: (current, previous) => Stack(
                        children: [
                          for (final each in previous) Positioned(left: 0, right: 0, top: 0, child: each),
                          ?current,
                        ],
                      ),
                      child: _Measured(key: about.key, onHeight: _measured, child: about),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tells how tall [child] came out, after the frame it did.
class _Measured extends SingleChildRenderObjectWidget {
  const _Measured({super.key, required this.onHeight, super.child});

  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured render) => render.onHeight = onHeight;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onHeight);

  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    if (size.height == _told) return;
    final height = _told = size.height;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached) onHeight(height);
    });
  }
}
