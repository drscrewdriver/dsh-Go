part of 'skydive_lab_page.dart';

/// What Skydive draws over the phone while it works. The small screen acts it out with whatever
/// is switched on below, which says more than a line under each switch would.
class _FeedbackCard extends ConsumerWidget {
  const _FeedbackCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          marks: s.drawingEnabled,
          capsule: s.overlayEnabled,
          pointer: s.pointerEnabled,
          glides: s.pointerGlides,
          active: s.sessionActive,
          mode: s.captureMode,
          native: s.nativeStatus,
        ),
      ),
    );
    final glow = ref.watch(phoneOverlayPrefsProvider.select((p) => p.edgeGlow));
    final ctrl = ref.read(skydiveStateProvider.notifier);
    final l10n = context.l10n;
    final onScreen = s.mode != SkydiveCaptureMode.backgroundVirtual;
    final a11y = ref.watch(phoneProvider.select((s) => s.status.a11y.serviceConnected));
    final needsAccess =
        (s.marks || s.capsule || (onScreen && (s.pointer || glow))) &&
        s.native.ready &&
        !a11y &&
        !s.native.overlayAvailable;

    final tiles = [
      _FeedbackTile(
        key: const ValueKey('skydive-drawing-switch'),
        icon: AppIcons.edit,
        label: l10n.skydiveDraw,
        on: s.marks,
        locked: s.active,
        onChanged: ctrl.setDrawingEnabled,
      ),
      _FeedbackTile(
        key: const ValueKey('skydive-overlay-switch'),
        icon: AppIcons.systemIsland,
        label: onScreen ? l10n.skydiveOverlay : l10n.skydiveFloatingPreview,
        on: s.capsule,
        locked: s.active,
        onChanged: ctrl.setOverlayEnabled,
      ),
      _FeedbackTile(
        key: const ValueKey('skydive-pointer-switch'),
        icon: AppIcons.operate,
        label: l10n.skydivePointer,
        on: s.pointer,
        onChanged: ctrl.setPointerEnabled,
      ),
      _FeedbackTile(
        key: const ValueKey('skydive-edge-glow-switch'),
        icon: AppIcons.edgeGlow,
        label: l10n.skydiveGlow,
        on: glow,
        onChanged: ref.read(phoneOverlayPrefsProvider.notifier).setEdgeGlow,
      ),
    ];
    return ListPageCard(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Once a session runs the real screen shows all this.
              ExpandReveal(
                open: !s.active,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _ScreenSketch(
                    marks: s.marks,
                    capsule: s.capsule,
                    pointer: s.pointer,
                    glides: s.glides,
                    glow: glow,
                  ),
                ),
              ),
              Row(
                children: [
                  for (final (i, tile) in tiles.indexed) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Expanded(child: tile),
                  ],
                ],
              ),
              // Nothing points on a screen of its own.
              ExpandReveal(
                open: s.pointer && onScreen,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 10, 0, 4),
                  child: Row(
                    children: [
                      Text(l10n.skydivePointer, style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SegmentedPill<bool>(
                          key: const ValueKey('skydive-pointer-pill'),
                          segments: [
                            PillSegment(true, l10n.skydivePointerSmooth),
                            PillSegment(false, l10n.skydivePointerFast),
                          ],
                          selected: s.glides,
                          onChanged: ctrl.setPointerGlides,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ExpandReveal(
                open: needsAccess,
                child: _FixLine(
                  key: const ValueKey('skydive-overlay-permission-note'),
                  text: l10n.skydiveOverlayMissing,
                  action: l10n.skydiveEnable,
                  onTap: ctrl.openOverlaySettings,
                  padding: const EdgeInsets.fromLTRB(8, 10, 4, 6),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One of the four, on or off as a whole.
class _FeedbackTile extends StatelessWidget {
  const _FeedbackTile({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.onChanged,
    this.locked = false,
  });

  final IconData icon;
  final String label;
  final bool on;
  final bool locked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final duration = AppMotion.of(context, AppMotion.standard);
    final off = DshColors.of(context).textTertiary;
    return Semantics(
      toggled: on,
      button: true,
      enabled: !locked,
      label: label,
      onTap: locked ? null : () => onChanged(!on),
      excludeSemantics: true,
      child: Pressable(
        haptic: false,
        onTap: () => locked ? showBriefNotice(context, context.l10n.skydiveLocked) : feelToggle(onChanged)?.call(!on),
        child: AnimatedOpacity(
          duration: duration,
          opacity: locked ? 0.5 : 1,
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            decoration: ShapeDecoration(
              color: scheme.primary.withValues(
                alpha: !on
                    ? 0
                    : theme.brightness == Brightness.dark
                    ? 0.16
                    : 0.09,
              ),
              shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                BounceToggleIcon(
                  active: on,
                  child: Icon(icon, size: 20, color: on ? scheme.primary : off),
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: duration,
                  style: theme.textTheme.labelMedium!.copyWith(color: on ? scheme.onSurface : off),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  child: Text(label),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
