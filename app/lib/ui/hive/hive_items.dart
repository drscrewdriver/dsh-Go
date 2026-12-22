import 'dart:async';

import 'package:flutter/material.dart';

import '../common/expand_reveal.dart' show RevealClipper;
import '../theme/theme.dart';

typedef HiveItem = ({String id, Widget child});

/// A column whose items grow out of nothing when they come and go back to it when they leave,
/// while the others move over; those there from the start simply are.
class HiveItems extends StatefulWidget {
  const HiveItems({super.key, required this.items, this.gap = 0});

  final List<HiveItem> items;

  /// Between items: it comes and goes with them.
  final double gap;

  @override
  State<HiveItems> createState() => _HiveItemsState();
}

class _HiveItemsState extends State<HiveItems> {
  late List<({String id, Widget child, bool here})> _shown = _now;
  late final _first = {for (final each in widget.items) each.id};

  List<({String id, Widget child, bool here})> get _now => [
    for (final (:id, :child) in widget.items) (id: id, child: child, here: true),
  ];

  @override
  void didUpdateWidget(HiveItems old) {
    super.didUpdateWidget(old);
    final next = _now, here = {for (final each in next) each.id};
    // Those that leave keep their place, and what they last showed, until they are gone.
    for (final (index, each) in _shown.indexed) {
      if (here.contains(each.id)) continue;
      final after = _shown
          .take(index)
          .toList()
          .reversed
          .map((other) => next.indexWhere((kept) => kept.id == other.id))
          .where((at) => at >= 0)
          .firstOrNull;
      next.insert(after == null ? 0 : after + 1, (id: each.id, child: each.child, here: false));
    }
    _shown = next;
  }

  void _gone(String id) {
    _first.remove(id);
    if (mounted) setState(() => _shown = [..._shown]..removeWhere((each) => each.id == id && !each.here));
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (index, each) in _shown.indexed)
        HiveComing(
          key: ValueKey(each.id),
          here: each.here,
          still: _first.contains(each.id),
          onGone: () => _gone(each.id),
          child: Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : widget.gap),
            child: each.child,
          ),
        ),
    ],
  );
}

/// One thing coming into a list or leaving it: room is made first, then it shows.
class HiveComing extends StatefulWidget {
  const HiveComing({
    super.key,
    required this.child,
    this.here = true,
    this.still = false,
    this.from = AlignmentDirectional.topCenter,
    this.onGone,
  });

  final Widget child;
  final bool here;

  /// It was there before anybody looked: it does not come in.
  final bool still;

  /// The corner it grows out of.
  final AlignmentGeometry from;
  final VoidCallback? onGone;

  @override
  State<HiveComing> createState() => _HiveComingState();
}

class _HiveComingState extends State<HiveComing> with SingleTickerProviderStateMixin {
  late final _here =
      AnimationController(
        vsync: this,
        duration: AppMotion.emphasized,
        reverseDuration: AppMotion.collapse,
        value: widget.still ? 1 : 0,
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) widget.onGone?.call();
      });
  late final _room = CurvedAnimation(parent: _here, curve: AppMotion.glide, reverseCurve: AppMotion.collapseCurve);
  late final _seen = CurvedAnimation(
    parent: _here,
    curve: const Interval(0.25, 0.9, curve: Curves.easeOut),
    reverseCurve: const Interval(0.35, 1, curve: Curves.easeIn),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _here.value = widget.here ? 1 : 0;
    } else if (widget.here && _here.value == 0) {
      unawaited(_here.forward());
    }
  }

  @override
  void didUpdateWidget(HiveComing old) {
    super.didUpdateWidget(old);
    if (old.here == widget.here) return;
    if (AppMotion.reduced(context)) {
      // The one that keeps the list is still building.
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _here.value = widget.here ? 1 : 0 : null);
      return;
    }
    unawaited(widget.here ? _here.forward() : _here.reverse());
  }

  @override
  void dispose() {
    _room.dispose();
    _seen.dispose();
    _here.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _here,
    // The same tree all along, or what comes in would start over once it is there.
    builder: (context, child) => ClipRect(
      // Its shadow comes out with it, not cut to a box; at rest nothing is clipped.
      clipper: RevealClipper(_room.value.clamp(0.0, 1.0)),
      clipBehavior: _here.isCompleted ? Clip.none : Clip.hardEdge,
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: _room.value.clamp(0.0, 1.0),
        child: Opacity(
          opacity: _seen.value.clamp(0.0, 1.0),
          child: Transform.scale(scale: 0.96 + 0.04 * _room.value, alignment: widget.from, child: child),
        ),
      ),
    ),
    child: SizedBox(
      width: double.infinity,
      child: IgnorePointer(ignoring: !widget.here, child: widget.child),
    ),
  );
}
