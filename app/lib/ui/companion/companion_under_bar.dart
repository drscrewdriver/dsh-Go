import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// The rows of a page of hers, gone by the time they come up to its title: what the page's own
/// veil lets through would stand behind the words there.
class CompanionUnderBar extends SingleChildRenderObjectWidget {
  const CompanionUnderBar({super.key, required Widget sliver}) : super(child: sliver);

  /// The bar of [AppPage].
  static double _bar(BuildContext context) => MediaQuery.paddingOf(context).top + 56;

  @override
  RenderCompanionUnderBar createRenderObject(BuildContext context) => RenderCompanionUnderBar(_bar(context));

  @override
  void updateRenderObject(BuildContext context, RenderCompanionUnderBar renderObject) =>
      renderObject.bar = _bar(context);
}

class RenderCompanionUnderBar extends RenderProxySliver {
  RenderCompanionUnderBar(this._bar);

  double _bar;
  set bar(double bar) {
    if (bar == _bar) return;
    _bar = bar;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final top = constraints.viewportMainAxisExtent - constraints.remainingPaintExtent;
    final from = _bar - 13, to = _bar + 13;
    if (top >= to) {
      layer = null;
      return super.paint(context, offset);
    }
    final size = Size(constraints.crossAxisExtent, constraints.viewportMainAxisExtent);
    context.pushLayer(
      layer = (layer as ShaderMaskLayer? ?? ShaderMaskLayer())
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: [from / size.height, to / size.height],
          colors: const [Color(0x00FFFFFF), Color(0xFFFFFFFF)],
        ).createShader(Offset.zero & size)
        ..maskRect = offset.translate(0, -top) & size
        ..blendMode = BlendMode.dstIn,
      super.paint,
      offset,
    );
  }
}
