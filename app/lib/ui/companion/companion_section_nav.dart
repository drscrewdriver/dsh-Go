// The section's bar: her room, what she remembers, what you asked of her, the porch, and she
// herself. It has no surface of its own, the water at the foot of each page is under it. The
// mark goes to the page picked, its front ahead of its back, as a drop runs.

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../common/pressable.dart';
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';

/// One page of the 伙伴小屋 section, as its bar shows it.
typedef CompanionSectionItem = ({IconData icon, IconData? activeIcon, String label});

class CompanionSectionNav extends StatefulWidget {
  const CompanionSectionNav({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelect,
    this.dots = const {},
  });

  /// Pages with something new on them: a small dot by the icon.
  final Set<int> dots;

  /// How tall the bar is; pages keep this much clear above the bottom edge.
  static const height = 50.0;

  /// The mark, behind the icon.
  static const _mark = Size(54, 28);

  final List<CompanionSectionItem> items;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  State<CompanionSectionNav> createState() => _CompanionSectionNavState();
}

class _CompanionSectionNavState extends State<CompanionSectionNav> with SingleTickerProviderStateMixin {
  late final _run = AnimationController(vsync: this, value: 1);

  /// The mark's place in slots: where it sets out from, and a finger holding it.
  late double _from = widget.selected.toDouble();
  double? _held;

  @override
  void didUpdateWidget(CompanionSectionNav old) {
    super.didUpdateWidget(old);
    if (widget.selected != old.selected && _held == null) {
      // From wherever it is by now, if it was still on its way.
      _go(from: _from + (old.selected - _from) * AppMotion.glide.transform(_run.value));
    }
  }

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  void _go({required double from}) {
    _from = from;
    _run
      ..duration = AppMotion.of(context, AppMotion.emphasized)
      ..forward(from: 0);
  }

  int _slot(double at) => at.round().clamp(0, widget.items.length - 1);

  void _release() {
    final held = _held;
    if (held == null) return;
    setState(() => _held = null);
    _go(from: held);
    final to = _slot(held);
    if (to != widget.selected) widget.onSelect(to);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = widget.items;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Center(
        child: SizedBox(
          width: 420,
          height: CompanionSectionNav.height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final slot = constraints.maxWidth / items.length;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (_) => setState(() => _held = widget.selected.toDouble()),
                onHorizontalDragUpdate: (details) {
                  final from = _held ?? widget.selected.toDouble();
                  final to = (from + details.delta.dx / slot).clamp(0.0, items.length - 1.0);
                  if (_slot(to) != _slot(from)) Feel.tick();
                  setState(() => _held = to);
                },
                onHorizontalDragEnd: (_) => _release(),
                onHorizontalDragCancel: _release,
                child: Stack(
                  children: [
                    AnimatedBuilder(
                      animation: _run,
                      builder: (context, _) {
                        final to = widget.selected.toDouble();
                        double along(Curve curve) => _held ?? _from + (to - _from) * curve.transform(_run.value);
                        final front = along(AppMotion.glide), back = along(AppMotion.collapseCurve);
                        final left = front < back ? front : back, right = front < back ? back : front;
                        const mark = CompanionSectionNav._mark;
                        final rest = (slot - mark.width) / 2;
                        return Positioned(
                          left: left * slot + rest,
                          width: (right - left) * slot + mark.width,
                          top: 2,
                          height: mark.height,
                          child: DecoratedBox(
                            key: const ValueKey('companion-section-highlight'),
                            decoration: ShapeDecoration(
                              color: scheme.primary.withValues(
                                alpha: Theme.of(context).brightness == Brightness.dark ? 0.2 : 0.12,
                              ),
                              shape: const StadiumBorder(),
                            ),
                          ),
                        );
                      },
                    ),
                    Row(
                      children: [
                        for (final (index, item) in items.indexed)
                          Expanded(
                            child: _Tab(
                              item: item,
                              dot: widget.dots.contains(index),
                              selected: index == (_held == null ? widget.selected : _slot(_held!)),
                              onTap: () {
                                if (index == widget.selected) return;
                                Feel.tick();
                                widget.onSelect(index);
                              },
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({required this.item, required this.dot, required this.selected, required this.onTap});

  final CompanionSectionItem item;
  final bool dot;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final color = selected ? primary : DshColors.of(context).textTertiary;
    final duration = AppMotion.of(context, AppMotion.standard);
    return Semantics(
      selected: selected,
      button: true,
      inMutuallyExclusiveGroup: true,
      label: item.label,
      onTap: onTap,
      excludeSemantics: true,
      child: Pressable(
        scale: 0.94,
        haptic: false,
        onTap: onTap,
        child: Column(
          children: [
            SizedBox(
              height: 32,
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  // The filled one comes up out of the outline.
                  AnimatedSwitcher(
                    duration: duration,
                    switchInCurve: AppMotion.enter,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: ScaleTransition(scale: Tween(begin: 0.72, end: 1.0).animate(animation), child: child),
                    ),
                    child: Icon(
                      selected ? item.activeIcon ?? item.icon : item.icon,
                      key: ValueKey(selected),
                      size: 20,
                      color: color,
                    ),
                  ),
                  if (dot)
                    PositionedDirectional(
                      top: 6,
                      end: -4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: primary, shape: BoxShape.circle),
                        child: const SizedBox.square(dimension: 5),
                      ),
                    ),
                ],
              ),
            ),
            AnimatedDefaultTextStyle(
              duration: duration,
              style: theme.textTheme.labelSmall!.copyWith(
                color: color,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                fontSize: 11,
                height: 1.3,
              ),
              child: Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}
