// Her own panel (the ⋯ key, her tab in 伙伴小屋): who she is and how close you are, the places
// people go most, and the companions on this phone.

import 'dart:io';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../common/app_sheet.dart';
import '../common/pressable.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';
import '../theme/glass.dart';
import '../theme/ink_glow.dart';
import '../theme/semantic_colors.dart';
import '../theme/shapes.dart';
import '../theme/surfaces.dart';
import 'companion_bond.dart';
import 'companion_orb.dart';

/// The top of her panel and of her page: she floats in her ball on the water, and how close you
/// are is the pearls on it beside her.
class CompanionPanelHeader extends StatelessWidget {
  const CompanionPanelHeader({
    super.key,
    required this.name,
    required this.mode,
    this.cover,
    this.bondTitle,
    this.bondLabel,
    this.bondStep = 0,
  });

  final String name;

  /// How she talks: 轻量 or 完整.
  final String mode;
  final File? cover;

  /// 「你们的关系」 and the tier's name; both null while she has no bond yet.
  final String? bondTitle;
  final String? bondLabel;
  final int bondStep;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initial = _AvatarMonogram(name.characters.firstOrNull ?? '');
    return CompanionHerWater(
      title: bondTitle,
      label: bondLabel,
      step: bondStep,
      her: SizedBox.square(
        dimension: companionOrbSize,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ClipOval(
              child: switch (cover) {
                final file? => Image(
                  image: companionRosterCover(file),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => initial,
                ),
                null => initial,
              },
            ),
            const CompanionOrb(),
          ],
        ),
      ),
      name: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 1,
        children: [
          Semantics(
            header: true,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600, height: 1.25),
            ),
          ),
          Text(mode, style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary)),
        ],
      ),
    );
  }
}

class _AvatarMonogram extends StatelessWidget {
  const _AvatarMonogram(this.letter);

  final String letter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primaryContainer, Color.lerp(scheme.primaryContainer, scheme.primary, 0.25)!],
        ),
      ),
      child: Center(
        child: Text(
          letter,
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w600, color: scheme.onPrimaryContainer),
        ),
      ),
    );
  }
}

/// One of the panel's shortcuts.
typedef CompanionPanelTile = ({IconData icon, String label, VoidCallback onTap});

/// The places people go most, side by side on one surface.
class CompanionPanelTiles extends StatelessWidget {
  const CompanionPanelTiles({super.key, required this.tiles});

  final List<CompanionPanelTile> tiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kSheetGutter, 0, kSheetGutter, 18),
      child: GlassSurface(
        tier: GlassTier.card,
        borderRadius: AppShape.radiusLg,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          children: [
            for (final tile in tiles)
              Expanded(
                child: Pressable(
                  onTap: tile.onTap,
                  semanticLabel: tile.label,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(2, 15, 2, 13),
                    child: Column(
                      spacing: 7,
                      children: [
                        Icon(tile.icon, size: 20, color: theme.colorScheme.onSurface.withValues(alpha: 0.86)),
                        Text(
                          tile.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A roster cover as its row decodes it. The one in the room keeps the same
/// path when another moves in, so her page drops it before a new roster shows.
ImageProvider companionRosterCover(File file) => ResizeImage(FileImage(file), width: 96);

/// One of the companions on this phone, in her page's 伙伴 group: her cover
/// (or her initial), her name, and a mark on the one in the room.
class CompanionRosterRow extends StatelessWidget {
  const CompanionRosterRow({
    super.key,
    required this.name,
    required this.active,
    this.cover,
    this.subtitle,
    this.onTap,
    this.onMore,
  });

  final String name;
  final bool active;
  final File? cover;
  final String? subtitle;
  final VoidCallback? onTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final initial = name.characters.firstOrNull ?? '';
    return InkWell(
      onTap: active ? null : onTap,
      onLongPress: onMore,
      splashFactory: rowSplash(context),
      highlightColor: scheme.onSurface.withValues(alpha: 0.05),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: subtitle == null ? SettingsMetrics.rowHeight : SettingsMetrics.rowHeightTwoLine,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(SettingsMetrics.inset, 6, SettingsMetrics.trailingPad, 6),
          child: Row(
            children: [
              ClipOval(
                child: SizedBox.square(
                  dimension: SettingsMetrics.icon,
                  child: switch (cover) {
                    final file? => Image(
                      image: companionRosterCover(file),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _AvatarMonogram(initial),
                    ),
                    null => _AvatarMonogram(initial),
                  },
                ),
              ),
              const SizedBox(width: SettingsMetrics.iconGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: settingsTitleStyle(context)
                          ?.copyWith(color: scheme.onSurface, fontWeight: active ? FontWeight.w600 : FontWeight.w400),
                    ),
                    if (subtitle case final sub?) ...[
                      const SizedBox(height: 1),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: active ? scheme.primary : colors.textTertiary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (active)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(AppIcons.selected, size: 18, color: scheme.primary),
                ),
              if (onMore case final more?)
                IconButton(
                  tooltip: context.l10n.companionMenu,
                  icon: Icon(AppIcons.more, size: 20, color: scheme.onSurfaceVariant),
                  onPressed: more,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
