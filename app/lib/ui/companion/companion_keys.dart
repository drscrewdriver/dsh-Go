// The keys of her room's bars. Over her stage those of one side share a piece of glass; on the
// page of her log they stand bare.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_hive.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../common/sliding_number.dart';
import '../hive/hive_ask.dart';
import '../theme/app_icons.dart';
import '../theme/glass.dart';
import '../theme/surfaces.dart' show GlassTier;
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';
import '../theme/typography.dart';

/// How tall the bar is; a key is as wide as there is room for.
const companionKeySize = 40.0;

/// For an [AnimatedSwitcher] whose child may come back while it is still leaving: the default
/// one keys its fades by the child, and two of a key may not stand together.
Widget companionFade(Widget child, Animation<double> animation) => FadeTransition(opacity: animation, child: child);

/// Words changing where they stand: the old ones are up and gone before the new ones come, and
/// the line makes room for them. [fill]: as wide as it is given.
class CompanionChanging extends StatelessWidget {
  const CompanionChanging({super.key, required this.value, this.fill = false, required this.child});

  /// What the words say.
  final Object value;
  final bool fill;
  final Widget child;

  static Widget _turn(Widget child, Animation<double> animation) => DualTransitionBuilder(
    animation: animation,
    forwardBuilder: (_, coming, child) => FadeTransition(
      opacity: coming.drive(CurveTween(curve: const Interval(0.4, 1))),
      child: SlideTransition(
        position: coming.drive(
          Tween(
            begin: const Offset(0, 0.5),
            end: Offset.zero,
          ).chain(CurveTween(curve: const Interval(0.3, 1, curve: AppMotion.enter))),
        ),
        child: child,
      ),
    ),
    reverseBuilder: (_, going, child) => FadeTransition(
      opacity: going.drive(Tween(begin: 1.0, end: 0.0).chain(CurveTween(curve: const Interval(0, 0.36)))),
      child: SlideTransition(
        position: going.drive(
          Tween(begin: Offset.zero, end: const Offset(0, -0.4)).chain(CurveTween(curve: const Interval(0, 0.4))),
        ),
        child: child,
      ),
    ),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final words = KeyedSubtree(key: ValueKey(value), child: child);
    if (AppMotion.reduced(context)) return words;
    return SmoothSize(
      duration: AppMotion.standard,
      curve: AppMotion.glide,
      alignment: Alignment.centerLeft,
      clipBehavior: Clip.none,
      child: AnimatedSwitcher(
        duration: AppMotion.collapse,
        transitionBuilder: _turn,
        layoutBuilder: (current, previous) => Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.centerLeft,
          children: [
            // What is on its way out takes no room of its own.
            for (final old in previous) Positioned(left: 0, right: fill ? 0 : null, top: 0, child: old),
            ?current,
          ],
        ),
        child: words,
      ),
    );
  }
}

class CompanionKeys extends StatelessWidget {
  const CompanionKeys({super.key, required this.children, this.grouped = false});

  final List<Widget> children;
  final bool grouped;

  @override
  Widget build(BuildContext context) => GlassSurface(
    tier: GlassTier.chrome,
    grouped: grouped,
    stadium: true,
    child: Padding(
      padding: const EdgeInsets.all(2),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    ),
  );
}

class CompanionKey extends StatelessWidget {
  const CompanionKey({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.width = companionKeySize,
    this.badge,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// What it opens is open.
  final bool active;
  final double width;

  /// Beside the icon, up on its right.
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final duration = AppMotion.of(context, AppMotion.quick);
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      child: SizedBox(
        width: width,
        height: companionKeySize,
        child: Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            AnimatedSwitcher(
              duration: duration,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(scale: Tween(begin: 0.8, end: 1.0).animate(animation), child: child),
              ),
              child: Icon(
                icon,
                key: ValueKey((icon, active)),
                size: 20,
                color: active ? scheme.primary : scheme.onSurface.withValues(alpha: 0.86),
              ),
            ),
            if (badge != null) Positioned(left: width / 2 + 9, top: 4, child: badge!),
          ],
        ),
      ),
    );
  }
}

/// The hive's key: how many rooms are at work, and whether something there waits for the
/// person.
class CompanionHiveKey extends ConsumerWidget {
  const CompanionHiveKey({super.key, required this.onTap, this.width = companionKeySize, this.autoApprove = false});

  final VoidCallback onTap;
  final double width;
  final bool autoApprove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final model = ref.watch(hiveProvider);
    final kept = ref.watch(companionHiveProvider.select((s) => s.rooms));
    final asks = hiveAsksOf(model);
    final asked = {for (final ask in asks) ask.cell};
    final heldUp = {
      for (final room in model.rooms)
        for (final cell in model.heldUp(room))
          if (!asked.contains(cell.id)) cell.id,
    };
    final waiting = asks.length + heldUp.length + model.rooms.where((room) => room.question != null).length;
    final active = {
      for (final room in model.rooms)
        if ((!room.view.paused && room.view.tasks.isNotEmpty && !room.over) ||
            room.question != null ||
            model.heldUp(room).isNotEmpty ||
            room.cells.values.any((id) => model.cells[id]?.busy ?? false))
          room.id,
      for (final room in kept)
        if (room.watched && !room.finished) room.id,
    }.length;
    final shown = active > 0 ? active : model.busy;
    final tone = waiting > 0 ? colors.warning : Theme.of(context).colorScheme.onSurfaceVariant;
    return CompanionKey(
      key: const ValueKey('companion-hive-badge-button'),
      icon: AppIcons.hive,
      label: waiting > 0 ? l10n.companionHiveBadgeAttention(waiting) : l10n.companionHiveBadgeLabel(active),
      onTap: onTap,
      width: width,
      badge: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          if (shown > 0)
            SlidingNumber(
              shown,
              key: const ValueKey('companion-hive-badge-count'),
              style: AppType.tabular(
                Theme.of(context).textTheme.labelSmall!
                    .copyWith(fontSize: 10, fontWeight: FontWeight.w600, color: tone),
              ),
            ),
          if (waiting > 0)
            Container(
              key: const ValueKey('companion-hive-badge-attention-dot'),
              width: 5,
              height: 5,
              decoration: BoxDecoration(color: colors.warning, shape: BoxShape.circle),
            ),
          if (autoApprove)
            Icon(
              AppIcons.autoApprove,
              key: const ValueKey('companion-hive-badge-auto-approve'),
              size: 10,
              color: colors.warning,
            ),
        ],
      ),
    );
  }
}
