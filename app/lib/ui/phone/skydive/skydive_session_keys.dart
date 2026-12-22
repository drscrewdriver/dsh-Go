part of 'skydive_lab_page.dart';

/// Everything on the card's bottom row is this tall.
const _keyHeight = 44.0;

/// The quiet fill of a key that is not the one to press.
Color _keyFill(BuildContext context) {
  final theme = Theme.of(context);
  return theme.brightness == Brightness.dark
      ? Colors.white.withValues(alpha: 0.07)
      : theme.colorScheme.onSurface.withValues(alpha: 0.06);
}

enum _MainAction { signIn, signingIn, start, stop, stopping }

/// The one key that matters: it signs in, starts and stops from the same spot, one shape
/// changing colour, width and word.
class _MainKey extends StatefulWidget {
  const _MainKey({super.key, required this.action, required this.onTap, this.voice = false, this.ready = true});

  final _MainAction action;

  final VoidCallback onTap;
  final bool voice;

  /// Whether there is something to start; the key is quiet until then.
  final bool ready;

  @override
  State<_MainKey> createState() => _MainKeyState();
}

class _MainKeyState extends State<_MainKey> {
  /// Starting puts Stop under the finger: a double tap must not press both.
  static const _guard = Duration(milliseconds: 450);
  Timer? _guarding;

  @override
  void didUpdateWidget(_MainKey old) {
    super.didUpdateWidget(old);
    if (old.action != _MainAction.start || widget.action != _MainAction.stop) return;
    _guarding?.cancel();
    _guarding = Timer(_guard, () => setState(() => _guarding = null));
  }

  @override
  void dispose() {
    _guarding?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final action = widget.action;
    final (label, name) = switch (action) {
      _MainAction.signIn || _MainAction.signingIn => (l10n.skydiveSignIn, 'skydive-sign-in-button'),
      _MainAction.start => (l10n.skydiveStart, 'skydive-start-button'),
      _MainAction.stop => (l10n.commonStop, 'skydive-stop-button'),
      _MainAction.stopping => (l10n.commonStopping, 'skydive-stop-button'),
    };
    final onTap = switch (action) {
      _MainAction.signingIn || _MainAction.stopping => null,
      _ => widget.onTap,
    };
    final stops = action == _MainAction.stop || action == _MainAction.stopping;
    // Colours come in over the quiet fill, not out of it: grey to red would pass through mud.
    final (fill, ink) = stops
        ? (colors.dangerContainer, colors.onDangerContainer)
        : action == _MainAction.start && !widget.ready
        ? (scheme.primary.withValues(alpha: 0), colors.textTertiary)
        : (scheme.primary, scheme.onPrimary);
    final duration = AppMotion.of(context, AppMotion.standard);
    final glyph = switch (action) {
      _MainAction.signIn => null,
      _MainAction.signingIn => QuietArc(size: 15, color: ink),
      _MainAction.start => Icon(widget.voice ? AppIcons.voice : AppIcons.play, size: 17, color: ink),
      _ => Icon(AppIcons.stopGenerating, size: 16, color: ink),
    };
    return Pressable(
      enabled: onTap != null,
      child: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: ShapeDecoration(color: _keyFill(context), shape: const StadiumBorder()),
            ),
          ),
          AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            constraints: const BoxConstraints(minHeight: _keyHeight),
            decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: SmoothSize(
              duration: duration,
              curve: AppMotion.std,
              clipBehavior: Clip.none,
              child: AnimatedSwitcher(
                duration: duration,
                reverseDuration: AppMotion.of(context, AppMotion.press),
                switchInCurve: AppMotion.enter,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(scale: Tween(begin: 0.9, end: 1.0).animate(animation), child: child),
                ),
                // The old word fades where it stood; only the new one sets the width.
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    for (final old in previous)
                      Positioned.fill(
                        child: OverflowBox(maxWidth: double.infinity, child: old),
                      ),
                    ?current,
                  ],
                ),
                child: Row(
                  key: ValueKey((label, widget.voice)),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (glyph != null) ...[glyph, const SizedBox(width: 6)],
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: theme.textTheme.labelLarge?.copyWith(color: ink, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            // Keyed by what it does: a press begun as Start can never land as Stop.
            child: Semantics(
              key: ValueKey(name),
              button: true,
              enabled: onTap != null,
              label: label,
              child: Material(
                type: MaterialType.transparency,
                shape: const StadiumBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(onTap: feelTap(_guarding == null ? onTap : null, Haptic.press)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A round key that is on or off: lit in [onColor] when on, quiet when off, and struck
/// through when off means something is being kept back ([strike]).
class _RoundToggle extends StatelessWidget {
  const _RoundToggle({
    super.key,
    required this.icon,
    required this.label,
    required this.on,
    required this.onChanged,
    this.strike = false,
  });

  final IconData icon;
  final String label;
  final bool on;
  final ValueChanged<bool>? onChanged;
  final bool strike;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = DshColors.of(context);
    final tint = strike ? colors.warningContainer : scheme.primary.withValues(alpha: 0.14);
    final lit = strike ? !on : on;
    final fill = lit ? tint : tint.withValues(alpha: 0);
    final ink = !lit
        ? scheme.onSurfaceVariant
        : strike
        ? colors.onWarningContainer
        : scheme.primary;
    final duration = AppMotion.of(context, AppMotion.standard);
    return Semantics(
      toggled: on,
      button: true,
      enabled: onChanged != null,
      label: label,
      onTap: onChanged == null ? null : () => onChanged!(!on),
      excludeSemantics: true,
      child: Pressable(
        haptic: false,
        enabled: onChanged != null,
        onTap: () => feelToggle(onChanged)?.call(!on),
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: strike ? _keyFill(context) : Colors.transparent,
            shape: const CircleBorder(),
          ),
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.std,
            width: _keyHeight,
            height: _keyHeight,
            decoration: ShapeDecoration(color: fill, shape: const CircleBorder()),
            alignment: Alignment.center,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: strike && !on ? 1 : 0),
              duration: duration,
              curve: AppMotion.std,
              builder: (context, drawn, child) =>
                  CustomPaint(foregroundPainter: _StrikePainter(drawn, ink, tint), child: child),
              child: Icon(icon, size: 20, color: ink),
            ),
          ),
        ),
      ),
    );
  }
}

/// The line through a muted icon, drawn from the top left, with a sliver of the key's own
/// colour beside it so the icon stays readable.
class _StrikePainter extends CustomPainter {
  _StrikePainter(this.drawn, this.ink, this.gap);

  final double drawn;
  final Color ink;
  final Color gap;

  @override
  void paint(Canvas canvas, Size size) {
    if (drawn == 0) return;
    final from = size.topLeft(Offset.zero) + const Offset(2.5, 2.5);
    final to = Offset.lerp(from, size.bottomRight(Offset.zero) - const Offset(2.5, 2.5), drawn)!;
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.6
      ..color = gap;
    canvas.drawLine(from + const Offset(1.4, -1.4), to + const Offset(1.4, -1.4), paint);
    canvas.drawLine(
      from,
      to,
      paint
        ..strokeWidth = 1.6
        ..color = ink,
    );
  }

  @override
  bool shouldRepaint(_StrikePainter old) => old.drawn != drawn || old.ink != ink || old.gap != gap;
}

/// The mode in use, opening the choice of one.
class _ModeKey extends StatelessWidget {
  const _ModeKey({required this.mode, required this.onTap});

  final SkydiveCaptureMode mode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = _modeName(context.l10n, mode);
    return Pressable(
      key: const ValueKey('skydive-capture-mode-row'),
      onTap: onTap,
      semanticLabel: '${context.l10n.skydivePickScreen}, $name',
      child: Container(
        constraints: const BoxConstraints(minHeight: _keyHeight),
        padding: const EdgeInsets.only(right: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SmoothSize(
                duration: AppMotion.of(context, AppMotion.standard),
                curve: AppMotion.std,
                alignment: AlignmentDirectional.centerStart,
                child: _WordSwap(
                  value: name,
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurface),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(AppIcons.expand, size: 14, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// One line that says what is missing, with the key that fixes it.
class _FixLine extends StatelessWidget {
  const _FixLine({super.key, required this.text, required this.action, required this.onTap, this.padding});

  final String text;
  final String action;
  final VoidCallback onTap;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding ?? const EdgeInsets.only(bottom: 10),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).warning),
          ),
        ),
        const SizedBox(width: 12),
        FixButton(label: action, onPressed: onTap),
      ],
    ),
  );
}
