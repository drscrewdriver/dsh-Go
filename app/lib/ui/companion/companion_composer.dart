// Where the person speaks to her. One round key at its end does what the moment asks: the
// microphone while there is nothing written, sending once there is, stopping her while she is
// at it. Listening, the field fills with water that moves.

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_backdrop.dart' show companionCardGlass;
import 'companion_water.dart' show companionRipple;

class CompanionComposer extends StatelessWidget {
  const CompanionComposer({
    super.key,
    required this.input,
    required this.focus,
    required this.hint,
    required this.running,
    required this.busy,
    required this.listening,
    required this.voiceAvailable,
    required this.onSend,
    required this.onStop,
    required this.onVoice,
    this.onUserInput,
    this.onCall,
  });

  /// 语音通话 with her; null hides the key.
  final VoidCallback? onCall;

  /// The person tapped into the field or typed: not text set by the page.
  final VoidCallback? onUserInput;

  final TextEditingController input;
  final FocusNode focus;
  final String hint;
  final bool running;
  final bool busy;
  final bool listening;
  final bool voiceAvailable;
  final VoidCallback onSend;
  final VoidCallback onStop;
  final VoidCallback onVoice;

  /// The round keys sit concentric in the field's ends.
  static const _key = 40.0;
  static const _inset = 6.0;

  /// Text or focus changes rebuild the composer, not her room.
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: Listenable.merge([input, focus]), builder: (context, _) => _field(context));

  Widget _field(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final written = input.text.trim().isNotEmpty;
    final (key, icon, label, onTap) = switch (null) {
      _ when written => ('send', AppIcons.send, l10n.companionSend, busy ? null : onSend),
      _ when running => ('stop', AppIcons.stopGenerating, l10n.companionStop, onStop),
      _ when listening => ('listening', AppIcons.stopGenerating, l10n.companionVoice, onVoice),
      _ when voiceAvailable => ('voice', AppIcons.voice, l10n.companionVoice, onVoice),
      _ => ('idle', AppIcons.send, l10n.companionSend, null),
    };
    final radius = BorderRadius.circular(_key / 2 + _inset);
    final standard = AppMotion.of(context, AppMotion.standard);
    return GlassSurface(
      tier: GlassTier.chrome,
      style: companionCardGlass(context),
      grouped: true,
      borderRadius: radius,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: radius,
              child: AnimatedSwitcher(
                duration: AppMotion.of(context, AppMotion.slow),
                transitionBuilder: (child, animation) => SlideTransition(
                  position: Tween(
                    begin: const Offset(0, 1),
                    end: Offset.zero,
                  ).animate(CurvedAnimation(parent: animation, curve: AppMotion.glide)),
                  child: child,
                ),
                child: listening ? const _Hearing() : const SizedBox.expand(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, _inset, _inset, _inset),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: SmoothSize(
                    duration: AppMotion.of(context, AppMotion.quick),
                    curve: AppMotion.std,
                    alignment: Alignment.bottomLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: _key),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        heightFactor: 1,
                        child: TextField(
                          controller: input,
                          focusNode: focus,
                          onTap: onUserInput,
                          onChanged: onUserInput == null ? null : (_) => onUserInput!(),
                          minLines: 1,
                          maxLines: 5,
                          textInputAction: TextInputAction.newline,
                          style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
                          decoration: InputDecoration(
                            isCollapsed: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(vertical: 8),
                            hintText: listening ? l10n.companionListening : hint,
                            hintMaxLines: 1,
                            hintStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.5, color: colors.textTertiary),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                // The call steps aside for what is being written.
                if (onCall case final call?)
                  _Aside(
                    shown: !written && !running && !listening && !busy,
                    duration: standard,
                    child: _RoundKey(id: 'call', icon: AppIcons.call, label: l10n.speechCallTile, onTap: call),
                  ),
                _RoundKey(id: key, icon: icon, label: label, onTap: onTap, filled: written || running || listening),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// [child] giving up its width, and taking it again.
class _Aside extends StatelessWidget {
  const _Aside({required this.shown, required this.duration, required this.child});

  final bool shown;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: shown ? 1 : 0),
    duration: duration,
    curve: AppMotion.glide,
    child: child,
    builder: (context, t, child) => t == 0
        ? const SizedBox.shrink()
        : IgnorePointer(
            ignoring: !shown,
            child: Opacity(
              opacity: t,
              child: Align(
                alignment: Alignment.centerRight,
                widthFactor: t,
                heightFactor: 1,
                child: Transform.scale(scale: 0.7 + 0.3 * t, child: child),
              ),
            ),
          ),
  );
}

/// The key at the end: its disc fills as there is something to do with it, and one sign goes
/// up out of it as the next comes in.
class _RoundKey extends StatelessWidget {
  const _RoundKey({required this.id, required this.icon, required this.label, this.onTap, this.filled = false});

  final String id;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final duration = AppMotion.of(context, AppMotion.standard);
    return Pressable(
      onTap: onTap,
      enabled: enabled,
      semanticLabel: label,
      child: SizedBox.square(
        dimension: CompanionComposer._key,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedScale(
              scale: filled ? 1 : 0.5,
              duration: duration,
              curve: filled && AppMotion.fluid(context) ? AppMotion.thumbCurve : AppMotion.std,
              child: AnimatedOpacity(
                opacity: filled ? (enabled ? 1 : 0.45) : 0,
                duration: AppMotion.of(context, AppMotion.quick),
                child: DecoratedBox(
                  decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                  child: const SizedBox.square(dimension: 36),
                ),
              ),
            ),
            AnimatedSwitcher(
              duration: duration,
              switchInCurve: AppMotion.enter,
              switchOutCurve: AppMotion.enter,
              transitionBuilder: (child, animation) {
                final coming = child.key == ValueKey(id);
                return ClipOval(
                  child: FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween(begin: Offset(0, coming ? 0.4 : -0.4), end: Offset.zero).animate(animation),
                      child: child,
                    ),
                  ),
                );
              },
              child: SizedBox.square(
                key: ValueKey(id),
                dimension: 36,
                child: Icon(
                  icon,
                  size: 20,
                  color: filled ? scheme.onPrimary : scheme.onSurfaceVariant.withValues(alpha: enabled ? 1 : 0.42),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Water in the field while she listens.
class _Hearing extends StatefulWidget {
  const _Hearing();

  @override
  State<_Hearing> createState() => _HearingState();
}

class _HearingState extends State<_Hearing> with SingleTickerProviderStateMixin {
  late final _wave = AnimationController(vsync: this, duration: AppMotion.breath);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppMotion.reduced(context) ? _wave.stop() : _wave.repeat();
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: _HearingPainter(_wave, Theme.of(context).colorScheme.primary)),
  );
}

class _HearingPainter extends CustomPainter {
  _HearingPainter(this.wave, this.color) : super(repaint: wave);

  final Animation<double> wave;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (phase, length, alpha) in [(-wave.value, 130.0, 0.10), (wave.value + 0.4, 170.0, 0.09)]) {
      final top = companionRipple(size, length: length, phase: phase, swell: (_) => 4.5);
      canvas.drawPath(
        top
          ..lineTo(size.width, size.height)
          ..lineTo(0, size.height)
          ..close(),
        Paint()..color = color.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_HearingPainter old) => old.color != color;
}
