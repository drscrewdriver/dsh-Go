import 'package:flutter/material.dart';

/// The few colours of the hive, off the theme. Honey is its only one of its own: work, how
/// far it is, and words on their way.
class HiveTint {
  HiveTint._(this.dark, ThemeData theme)
    : honey = dark ? const Color(0xFFF0B548) : const Color(0xFFD9931A),
      honeyIn = dark ? const Color(0x42F0B548) : const Color(0x5EFFBE3C),
      honeyInk = dark ? const Color(0xFFF6CE85) : const Color(0xFF8A5A08),
      accent = theme.colorScheme.primary,
      onAccent = theme.colorScheme.onPrimary,
      ink = theme.colorScheme.onSurfaceVariant,
      ghost = dark ? const Color(0xFFBECDFF) : const Color(0xFF425AA0),
      cell = dark
          ? Color.lerp(theme.colorScheme.surfaceContainerHighest, Colors.white, 0.10)!
          : Color.lerp(theme.colorScheme.surfaceContainerLowest, Colors.white, 0.8)!,
      cellFoot = dark
          ? Color.lerp(theme.colorScheme.surfaceContainerHigh, theme.colorScheme.primary, 0.04)!
          : Color.lerp(theme.colorScheme.surfaceContainer, theme.colorScheme.primary, 0.035)!,
      plate = Colors.white.withValues(alpha: dark ? 0.055 : 0.5),
      shadow = dark ? const Color(0x59000000) : const Color(0x29324690),
      pane = Colors.white.withValues(alpha: dark ? 0.065 : 0.66),
      solid = dark ? theme.colorScheme.surfaceContainerHigh : theme.colorScheme.surfaceContainerLowest;

  factory HiveTint.of(BuildContext context) {
    final theme = Theme.of(context);
    return HiveTint._(theme.brightness == Brightness.dark, theme);
  }

  final bool dark;
  final Color honey;

  /// Honey one sees through, as it stands in a cell, and what is written in honey.
  final Color honeyIn;
  final Color honeyInk;

  /// The person's: what is picked, what waits for them.
  final Color accent;
  final Color onAccent;
  final Color ink;
  final Color ghost;

  /// A cell is lit from above: its top, and its foot.
  final Color cell;
  final Color cellFoot;
  final Color plate;
  final Color shadow;

  /// What lies on the page, which shows through it a little.
  final Color pane;

  /// Under words that float over the map, and what must not let anything through.
  final Color solid;

  /// How something stands off what is under it: hardly at all on the page, more when it is
  /// [solid] and lies over other things.
  List<BoxShadow> lift({bool solid = false}) => solid
      ? [
          BoxShadow(
            color: shadow.withValues(alpha: shadow.a * 0.8),
            blurRadius: 28,
            offset: const Offset(0, 9),
          ),
          BoxShadow(
            color: shadow.withValues(alpha: shadow.a * 0.4),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ]
      : const [];

  @override
  bool operator ==(Object other) =>
      other is HiveTint &&
      other.dark == dark &&
      other.accent == accent &&
      other.ink == ink &&
      other.cell == cell &&
      other.cellFoot == cellFoot &&
      other.solid == solid;

  @override
  int get hashCode => Object.hash(dark, accent, ink, cell, cellFoot, solid);
}
