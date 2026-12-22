import 'package:flutter/material.dart';

import '../../desktop/platform.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_tint.dart';

typedef HiveMenuItem = ({Key? key, IconData icon, String label, bool danger, VoidCallback onTap});

/// What is seldom done to something, behind three dots at its end.
class HiveMenu extends StatefulWidget {
  const HiveMenu({super.key, required this.items, this.label, this.dots, this.size});

  final List<HiveMenuItem> items;
  final String? label;

  /// The key of the dots themselves.
  final Key? dots;

  /// How much of the page the dots take, both ways; as much as a finger needs by default.
  final double? size;

  @override
  State<HiveMenu> createState() => _HiveMenuState();
}

class _HiveMenuState extends State<HiveMenu> {
  final _menu = GlobalKey<PopupMenuButtonState<int>>();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = DshColors.of(context), tint = HiveTint.of(context);
    final label = widget.label ?? context.l10n.commonMore;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: () => _menu.currentState?.showButtonMenu(),
      child: Material(
        type: MaterialType.transparency,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: PopupMenuButton<int>(
          key: _menu,
          tooltip: label,
          padding: EdgeInsets.zero,
          elevation: 8,
          shadowColor: Colors.black.withValues(alpha: tint.dark ? 0.42 : 0.16),
          position: PopupMenuPosition.under,
          offset: const Offset(0, 4),
          color: tint.solid,
          surfaceTintColor: Colors.transparent,
          constraints: const BoxConstraints(minWidth: 112),
          shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusMd),
          onSelected: (index) {
            Feel.tap();
            widget.items[index].onTap();
          },
          itemBuilder: (context) => [
            for (final (index, item) in widget.items.indexed)
              PopupMenuItem<int>(
                key: item.key,
                value: index,
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 9,
                  children: [
                    Icon(item.icon, size: 16, color: item.danger ? colors.danger : theme.colorScheme.onSurfaceVariant),
                    Text(
                      item.label,
                      style: theme.textTheme.bodyMedium?.copyWith(color: item.danger ? colors.danger : null),
                    ),
                  ],
                ),
              ),
          ],
          child: SizedBox.square(
            key: widget.dots,
            dimension: widget.size ?? (isDesktop ? 36 : 44),
            child: Center(child: Icon(AppIcons.more, size: 16, color: colors.textTertiary)),
          ),
        ),
      ),
    );
  }
}
