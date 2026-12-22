import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A list that grows from the bottom up stands at the top of the page while it is short: what
/// is left of the page goes under it. [RoomSlackFoot] is the first of its slivers, at the
/// bottom, and is as tall as [RoomSlackHead], the last, finds that there is left.
class RoomSlack {
  double _left = 0;
}

class RoomSlackFoot extends LeafRenderObjectWidget {
  const RoomSlackFoot(this.slack, {super.key});

  final RoomSlack slack;

  @override
  RenderObject createRenderObject(BuildContext context) => _Foot(slack);
}

class _Foot extends RenderSliver {
  _Foot(this.slack);

  final RoomSlack slack;

  @override
  void performLayout() {
    final tall = slack._left;
    geometry = SliverGeometry(
      scrollExtent: tall,
      maxPaintExtent: tall,
      paintExtent: calculatePaintOffset(constraints, from: 0, to: tall),
    );
  }
}

class RoomSlackHead extends LeafRenderObjectWidget {
  const RoomSlackHead(this.slack, {super.key, required this.extent});

  final RoomSlack slack;

  /// The air it leaves over the list.
  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) => _Head(slack, extent);

  @override
  void updateRenderObject(BuildContext context, covariant RenderSliver renderObject) =>
      (renderObject as _Head).extent = extent;
}

class _Head extends RenderSliver {
  _Head(this.slack, this._extent);

  final RoomSlack slack;

  double _extent;
  set extent(double value) {
    if (value == _extent) return;
    _extent = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final list = constraints.precedingScrollExtent - slack._left + _extent;
    final left = max(0.0, constraints.viewportMainAxisExtent - list);
    if ((left - slack._left).abs() > 0.01) {
      slack._left = left;
      // Once more from the bottom, with the foot as tall as this. Any correction asks for that;
      // this one moves nothing.
      geometry = const SliverGeometry(scrollOffsetCorrection: 1e-7);
      return;
    }
    geometry = SliverGeometry(
      scrollExtent: _extent,
      maxPaintExtent: _extent,
      paintExtent: calculatePaintOffset(constraints, from: 0, to: _extent),
    );
  }
}
