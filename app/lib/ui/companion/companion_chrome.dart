// What 伙伴小屋 draws over her: her name and what she's up to, what she says, what the person
// just said, short lines and offers over the input, and the first-run / arriving / failure
// screens. All of it follows the room's own theme (CompanionAppearance).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_tool_state.dart' show CompanionLiveThinking, CompanionLiveTool;
import '../../l10n/l10n.dart';
import '../../pets/pet_signals.dart';
import '../../pets/pet_state.dart';
import '../../state/companion_appearance_state.dart';
import '../common/edge_fade.dart';
import '../common/fade_in.dart';
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../common/text_scramble.dart';
import '../common/text_shimmer.dart';
import '../pets/pet_sprite.dart';
import '../theme/app_icons.dart';
import '../theme/glass.dart';
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';
import '../theme/surfaces.dart';
import '../theme/typography.dart';
import 'companion_backdrop.dart';
import 'companion_keys.dart';
import 'companion_live_process.dart';
import 'companion_log_rows.dart' show CompanionEven, CompanionLogPane, CompanionYourWords;
import 'companion_shore.dart';
import 'companion_water.dart' show CompanionPondering;

/// Screen edge to floating controls (polish-guide.md §1).
const companionEdge = 12.0;

// Over her stage (companion_page.dart): every glass here sits in one BackdropGroup and shares
// one backdrop read between them (`grouped: true`). They never overlap one another, so it
// looks the same.

/// What she's doing, for the line under her name.
enum CompanionActivity { idle, listening, thinking, speaking, sleeping, away, snacking, playing, resting }

/// What she's doing, in a word or two (her name plate, the full log's header).
String companionActivityLabel(BuildContext context, CompanionActivity activity) {
  final l10n = context.l10n;
  return switch (activity) {
    CompanionActivity.idle => l10n.companionStatusIdle,
    CompanionActivity.listening => l10n.companionStatusListening,
    CompanionActivity.thinking => l10n.companionStatusThinking,
    CompanionActivity.speaking => l10n.companionStatusSpeaking,
    CompanionActivity.sleeping => l10n.companionStatusSleeping,
    CompanionActivity.away => l10n.companionStatusAway,
    CompanionActivity.snacking => l10n.companionStatusSnacking,
    CompanionActivity.playing => l10n.companionStatusPlaying,
    CompanionActivity.resting => l10n.companionStatusResting,
  };
}

/// Her name and what she's doing, on one line: the words change in place.
class CompanionHerName extends StatelessWidget {
  const CompanionHerName({super.key, required this.name, this.doing, this.thinking = false});

  final String name;
  final String? doing;

  /// Light runs over [doing] while she is at it.
  final bool thinking;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: 8,
      children: [
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        if (doing case final doing?)
          AppMotion.textScramble(context)
              ? _CompanionScrambleStatus(text: doing, style: style, shimmer: thinking)
              : CompanionChanging(
                  value: doing,
                  child: TextShimmer(doing, maxLines: 1, style: style, active: thinking),
                ),
      ],
    );
  }
}

/// Her name over her stage; a tap goes to how her room looks.
class CompanionNamePlate extends StatelessWidget {
  const CompanionNamePlate({super.key, required this.name, required this.activity, this.status, this.onTap});

  final String name;
  final CompanionActivity activity;

  /// Says more than [activity]'s word would (「去阿哲家串门了」).
  final String? status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final doing = status ?? companionActivityLabel(context, activity);
    return Pressable(
      onTap: onTap,
      enabled: onTap != null,
      semanticLabel: '$name，$doing',
      child: GlassSurface(
        tier: GlassTier.chrome,
        grouped: true,
        stadium: true,
        child: SizedBox(
          height: companionKeySize + 4,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 17),
            child: Center(
              widthFactor: 1,
              child: CompanionHerName(name: name, doing: doing, thinking: activity == CompanionActivity.thinking),
            ),
          ),
        ),
      ),
    );
  }
}

/// The bar over her stage: back, her name, and the [keys] to what else there is. Both ends are as
/// wide as the wider one, so that her name keeps to the middle.
class CompanionTopBar extends StatelessWidget {
  const CompanionTopBar({
    super.key,
    required this.ready,
    required this.name,
    required this.activity,
    this.status,
    required this.onBack,
    required this.onName,
    required this.keys,
  });

  /// She is there; until then there is only the way back.
  final bool ready;
  final String name;
  final CompanionActivity activity;
  final String? status;
  final VoidCallback onBack;
  final VoidCallback onName;
  final List<Widget> keys;

  @override
  Widget build(BuildContext context) {
    final back = CompanionKeys(
      grouped: true,
      children: [
        CompanionKey(icon: AppIcons.back, label: MaterialLocalizations.of(context).backButtonTooltip, onTap: onBack),
      ],
    );
    if (!ready) return Align(alignment: Alignment.centerLeft, child: back);
    return Row(
      spacing: 8,
      children: [
        SizedBox(
          width: keys.length * companionKeySize + 4,
          child: Align(alignment: Alignment.centerLeft, child: back),
        ),
        Expanded(
          child: Center(
            child: CompanionNamePlate(name: name, activity: activity, status: status, onTap: onName),
          ),
        ),
        CompanionKeys(grouped: true, children: keys),
      ],
    );
  }
}

/// 伙伴名牌开启字符解码（[AppMotion.textScramble]）时的状态词容器：
/// 状态切换先做 0px 零抖动解码，进入思考态解码落定后再柔和接棒 [TextShimmer]，两者不叠播。
class _CompanionScrambleStatus extends StatefulWidget {
  const _CompanionScrambleStatus({required this.text, required this.style, required this.shimmer});

  final String text;
  final TextStyle? style;
  final bool shimmer;

  @override
  State<_CompanionScrambleStatus> createState() => _CompanionScrambleStatusState();
}

class _CompanionScrambleStatusState extends State<_CompanionScrambleStatus> {
  // TextScramble 默认 220ms / 35ms = 7 步 (245ms)，待解码完全落定后再接思考扫光。
  static const _settleDelay = Duration(milliseconds: 260);

  Timer? _timer;
  bool _scrambling = false;
  bool _pendingMountScramble = false;

  @override
  void didUpdateWidget(_CompanionScrambleStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) return;
    _timer?.cancel();
    _pendingMountScramble = true;
    if (widget.shimmer) {
      _scrambling = true;
      _timer = Timer(_settleDelay, () {
        if (!mounted) return;
        setState(() {
          _scrambling = false;
          _pendingMountScramble = false;
        });
      });
    } else {
      _scrambling = false;
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.shimmer && !_scrambling && AppMotion.textShimmer(context)) {
      return TextShimmer(widget.text, maxLines: 1, style: widget.style, active: true);
    }
    return TextScramble(widget.text, maxLines: 1, style: widget.style, animateOnMount: _pendingMountScramble);
  }
}

/// Fades in and rises softly; uses the fluid rise spring when fluid motion is enabled.
class _Rise extends StatelessWidget {
  const _Rise({required this.child, this.onFrame});

  final Widget? child;
  final VoidCallback? onFrame;

  @override
  Widget build(BuildContext context) {
    final fluid = AppMotion.fluid(context);
    final duration = AppMotion.of(context, fluid ? AppMotion.riseCurve.duration : AppMotion.standard);
    final fadeDuration = AppMotion.of(context, AppMotion.standard);
    final content = child ?? const SizedBox(key: ValueKey('nothing'), width: double.infinity);
    // Avoid zero-duration AnimatedSize's RenderAnimatedSize performLayout assertion under reduced motion.
    if (fadeDuration == Duration.zero) return content;
    return AnimatedSize(
      duration: fadeDuration,
      curve: AppMotion.glide,
      alignment: Alignment.bottomCenter,
      onEnd: onFrame,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: AppMotion.enter,
        switchOutCurve: AppMotion.exit,
        layoutBuilder: (current, previous) =>
            Stack(alignment: Alignment.bottomCenter, children: [...previous, ?current]),
        transitionBuilder: (child, animation) {
          final opacity = CurvedAnimation(
            parent: animation,
            curve: const Interval(0.0, 0.72, curve: AppMotion.enter),
          );
          final slide = fluid ? CurvedAnimation(parent: animation, curve: AppMotion.riseCurve) : animation;
          final transition = FadeTransition(
            opacity: opacity,
            child: SlideTransition(
              position: Tween(begin: Offset(0, fluid ? 0.12 : 0.06), end: Offset.zero).animate(slide),
              child: child,
            ),
          );
          if (onFrame == null) return transition;
          return AnimatedBuilder(
            animation: animation,
            child: transition,
            builder: (_, child) {
              onFrame!();
              return child!;
            },
          );
        },
        child: content,
      ),
    );
  }
}

/// What she says, on her stage: words on the water, no card round them. A tap on them or a pull
/// past their top reads further back.
///
/// Must not depend on [L10n] directly so standalone tests without localization
/// delegates can mount it safely.
class CompanionSpeech extends StatelessWidget {
  const CompanionSpeech({
    super.key,
    this.text,
    this.thinking = false,
    this.error = false,
    this.onPullBack,
    this.textKey,
    this.onFrame,
    this.showProcess = false,
    this.liveTool,
    this.liveThinking,
    this.onTapLiveTool,
  });

  final String? text;
  final bool thinking;
  final bool error;
  final Key? textKey;

  /// Whether what she is thinking and doing may show ([CompanionLiveProcess]); off by default,
  /// so the stage stays quiet.
  final bool showProcess;
  final CompanionLiveTool? liveTool;
  final CompanionLiveThinking? liveThinking;

  /// Into the log, where it is all there.
  final VoidCallback? onTapLiveTool;

  /// Schedules a read after this frame's paint, including a scroll or fade.
  final VoidCallback? onFrame;

  /// Read further back.
  final VoidCallback? onPullBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final words = text;
    final tool = showProcess ? liveTool : null;
    final thought = showProcess && liveThinking != null && liveThinking!.text.trim().isNotEmpty ? liveThinking : null;
    final doing = tool != null || thought != null;

    Widget? shown;
    if (thinking && words == null && !doing) {
      shown = const Align(
        key: ValueKey('thinking'),
        alignment: Alignment.centerLeft,
        child: Padding(padding: _inset, child: CompanionPondering()),
      );
    } else if (words != null) {
      final color = error ? colors.danger : theme.colorScheme.onSurface;
      shown = Semantics(
        key: const ValueKey('words'),
        liveRegion: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPullBack,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(56, MediaQuery.sizeOf(context).height * 0.26)),
            child: EdgeFadeMask(
              axis: Axis.vertical,
              start: 1,
              end: 0,
              extent: 14,
              child: _PullBack(
                onPull: onPullBack,
                onFrame: onFrame,
                child: SingleChildScrollView(
                  reverse: true,
                  // Even a short line can be pulled on.
                  physics: onPullBack == null
                      ? null
                      : const AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics()),
                  child: SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: _inset,
                      child: _Said(
                        words,
                        key: textKey,
                        style: AppType.chatBody(context, color: color),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SmoothSize(
          duration: AppMotion.of(context, AppMotion.quick),
          alignment: Alignment.bottomLeft,
          child: doing
              ? CompanionLiveProcess(
                  tool: tool,
                  thinking: thought?.text,
                  thinkingStartedAt: thought?.startedAt,
                  onTap: onTapLiveTool,
                )
              : const SizedBox.shrink(),
        ),
        _Rise(onFrame: onFrame, child: shown),
      ],
    );
  }

  static const _inset = EdgeInsets.fromLTRB(10, 14, 10, 6);
}

/// Her words on her stage, evened out unless they were seen coming: those stay where they came.
class _Said extends StatefulWidget {
  const _Said(this.words, {super.key, required this.style});

  final String words;
  final TextStyle style;

  @override
  State<_Said> createState() => _SaidState();
}

class _SaidState extends State<_Said> {
  bool _grew = false;

  @override
  void didUpdateWidget(_Said old) {
    super.didUpdateWidget(old);
    if (widget.words != old.words) _grew = widget.words.startsWith(old.words);
  }

  @override
  Widget build(BuildContext context) {
    final words = Text(widget.words, style: widget.style);
    return _grew ? words : CompanionEven(text: widget.words, style: widget.style, child: words);
  }
}

/// A finger dragging past the oldest end of a reversed scroll view, far enough
/// to mean it: [onPull], once per drag.
class _PullBack extends StatefulWidget {
  const _PullBack({required this.onPull, required this.child, this.onFrame});

  final VoidCallback? onPull;
  final Widget child;
  final VoidCallback? onFrame;

  @override
  State<_PullBack> createState() => _PullBackState();
}

class _PullBackState extends State<_PullBack> {
  static const _far = 48.0;
  double _pulled = 0;
  bool _fired = false;

  bool _onNotification(ScrollNotification notification) {
    if (notification.depth == 0) widget.onFrame?.call();
    final pull = widget.onPull;
    if (pull == null) return false;
    switch (notification) {
      case ScrollStartNotification():
        _pulled = 0;
        _fired = false;
      // In a reversed view the oldest end is the far end: past it is positive.
      case OverscrollNotification(:final overscroll, :final dragDetails?):
        // Down past the edge adds; any way back takes it off again.
        final dy = dragDetails.delta.dy;
        _pulled = math.max(0.0, _pulled + (dy > 0 && overscroll > 0 ? overscroll : -dy.abs()));
        if (!_fired && _pulled > _far) {
          _fired = true;
          pull();
        }
      case ScrollUpdateNotification(:final dragDetails?) when dragDetails.delta.dy < 0:
        _pulled = math.max(0.0, _pulled + dragDetails.delta.dy);
      default:
        break;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollMetricsNotification>(
    onNotification: (notification) {
      if (notification.depth == 0) widget.onFrame?.call();
      return false;
    },
    child: NotificationListener<ScrollNotification>(onNotification: _onNotification, child: widget.child),
  );
}

/// What the person just said, until she starts answering: up out of the input, looking as it
/// will in the log.
class CompanionMyLine extends StatelessWidget {
  const CompanionMyLine({super.key, this.text});

  final String? text;

  @override
  Widget build(BuildContext context) => _Rise(
    child: switch (text) {
      final line? => Padding(
        key: ValueKey(line),
        padding: const EdgeInsets.only(top: 6, bottom: 10),
        child: CompanionYourWords(text: line, maxLines: 3),
      ),
      null => null,
    },
  );
}

/// A short line over the input: a first-time hint, or, with [onTap], a way to something she
/// found or is at.
class CompanionPill extends StatelessWidget {
  const CompanionPill({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.error = false,
    this.lines = 1,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool error;

  /// How many lines [label] may take before it is cut short.
  final int lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final quiet = DshColors.of(context).textTertiary;
    final color = error
        ? DshColors.of(context).danger
        : onTap == null
        ? quiet
        : scheme.onSurface;
    final line = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 7,
      children: [
        Icon(icon, size: 15, color: onTap == null ? color : scheme.primary),
        Flexible(
          child: Text(
            label,
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
        if (onTap != null) Icon(AppIcons.disclosure, size: 13, color: quiet),
      ],
    );
    if (onTap == null) return Padding(padding: const EdgeInsets.fromLTRB(10, 5, 10, 8), child: line);
    return Align(
      alignment: Alignment.centerLeft,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: scheme.primary.withValues(alpha: theme.brightness == Brightness.dark ? 0.16 : 0.1),
              shape: const StadiumBorder(),
            ),
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 7, 11, 7), child: line),
          ),
        ),
      ),
    );
  }
}

/// The seaweed her cushion is.
const _seaweed = Color(0xFF6EB5A8);

/// Something she asks or offers, above the input (Pro C452 §6): the question, two answers, and
/// where it leaves by itself, a line closing in until then.
class CompanionInvite extends StatelessWidget {
  const CompanionInvite({
    super.key,
    required this.ticket,
    required this.text,
    required this.accept,
    required this.decline,
    required this.onAccept,
    required this.onDecline,
    this.remaining,
    this.total = const Duration(seconds: 8),
    this.mark,
  });

  /// The invitation shown, or null for none.
  final String? ticket;
  final String text;
  final String accept;
  final String decline;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  /// Until it goes by itself; null while it is held.
  final Duration? remaining;
  final Duration total;

  /// What it is about, at a glance.
  final Widget? mark;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final id = ticket;
    final left = remaining;
    ButtonStyle key(Color ink, Color fill) => TextButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: fill,
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: 17),
      minimumSize: const Size(0, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    final card = id == null
        ? null
        : Padding(
            key: ValueKey('invite-$id'),
            padding: const EdgeInsets.only(top: 8, bottom: 8),
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              child: CompanionLogPane(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(15, 13, 15, 0),
                      child: Row(
                        spacing: 10,
                        children: [
                          if (mark != null) ExcludeSemantics(child: mark),
                          Expanded(
                            child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5)),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(13, 10, 13, 12),
                      // Side by side while they fit, one above the other in large type.
                      child: OverflowBar(
                        alignment: MainAxisAlignment.end,
                        overflowAlignment: OverflowBarAlignment.end,
                        spacing: 6,
                        overflowSpacing: 6,
                        children: [
                          Pressable(
                            child: TextButton(
                              style: key(scheme.onSurfaceVariant, Colors.transparent),
                              onPressed: onDecline,
                              child: Text(decline),
                            ),
                          ),
                          Pressable(
                            child: TextButton(
                              style: key(scheme.primary, scheme.primary.withValues(alpha: 0.12)),
                              onPressed: onAccept,
                              child: Text(accept),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (left != null && !AppMotion.reduced(context))
                      _Fuse(
                        key: ValueKey('fuse-$id-${left.inMilliseconds ~/ 250}'),
                        from: (left.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0),
                        duration: left,
                      ),
                  ],
                ),
              ),
            ),
          );
    return _Rise(child: card);
  }
}

/// How long the invitation still waits: a hairline closing in from both ends.
class _Fuse extends StatelessWidget {
  const _Fuse({super.key, required this.from, required this.duration});

  final double from;
  final Duration duration;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: from, end: 0),
    duration: duration,
    builder: (context, t, _) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 6),
      child: Center(
        child: FractionallySizedBox(
          widthFactor: t,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.4),
              shape: const StadiumBorder(),
            ),
            child: const SizedBox(height: 2),
          ),
        ),
      ),
    ),
  );
}

/// Her seaweed cushion, small: what the invitation is about, at a glance.
class CompanionCushionMark extends StatelessWidget {
  const CompanionCushionMark({super.key});

  @override
  Widget build(BuildContext context) => const CustomPaint(size: Size(24, 17), painter: _CushionPainter());
}

class _CushionPainter extends CustomPainter {
  const _CushionPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    const shade = Color(0xFF3F8C7F);
    const light = Color(0xFF8ED2C3);
    // Leaf blades behind it on the right, like the one in her room.
    Path leaf(double baseX, double tipX, double tipY, double lean) => Path()
      ..moveTo(baseX - w * 0.05, h * 0.56)
      ..quadraticBezierTo(baseX - w * 0.06 + lean, h * 0.2, tipX, tipY)
      ..quadraticBezierTo(baseX + w * 0.07 + lean, h * 0.26, baseX + w * 0.05, h * 0.56)
      ..close();
    final blade = Paint()..color = _seaweed;
    canvas
      ..drawPath(leaf(w * 0.74, w * 0.78, 0, -w * 0.02), blade)
      ..drawPath(leaf(w * 0.86, w * 0.99, h * 0.1, w * 0.05), blade)
      ..drawRRect(RRect.fromLTRBR(0, h * 0.4, w, h, Radius.elliptical(w / 2, h * 0.32)), Paint()..color = shade)
      ..drawOval(Rect.fromLTRB(w * 0.04, h * 0.34, w * 0.96, h * 0.78), Paint()..color = light)
      // The quilting across the top.
      ..drawPath(
        Path()
          ..moveTo(w * 0.18, h * 0.58)
          ..quadraticBezierTo(w * 0.34, h * 0.48, w * 0.5, h * 0.57)
          ..quadraticBezierTo(w * 0.66, h * 0.66, w * 0.82, h * 0.56),
        Paint()
          ..color = _seaweed
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..strokeCap = StrokeCap.round,
      );
  }

  @override
  bool shouldRepaint(_CushionPainter oldDelegate) => false;
}

/// The room's backdrop for screens without her Live2D stage: now follows the
/// user's [CompanionAppearance] instead of a fixed blue gradient.
class CompanionWater extends ConsumerWidget {
  const CompanionWater({super.key, required this.child, this.appearanceOverride});

  final Widget child;
  final CompanionAppearance? appearanceOverride;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final CompanionAppearance appearance = appearanceOverride ?? ref.watch(companionAppearanceProvider);
    return CompanionRoomBackdrop(appearance: appearance, child: child);
  }
}

/// The little pixel whale girl the app already ships: on first run and when
/// something failed, she stands in for the Live2D one.
class CompanionPixelWhale extends ConsumerWidget {
  const CompanionPixelWhale({super.key, this.state = PetStateName.idle});

  final PetStateName state;

  /// Roughly how tall she should be, in logical pixels.
  static const _height = 92.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pack = ref.watch(petPackProvider('whale-girl')).value;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (pack == null) return const SizedBox(height: _height);
    // Whole device pixels per art pixel, or pixel art goes soft.
    final k = math.max(1, (_height * dpr / pack.contentBox.height).round());
    final scale = k / dpr;
    return SizedBox(
      width: pack.canvas.width * scale,
      height: pack.canvas.height * scale,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: PetSprite(pack: pack, anim: pack.animFor(state), scale: scale),
          ),
        ],
      ),
    );
  }
}

/// First run, and the way back when she couldn't load: the whale on the water, what this is, and
/// the way in.
class CompanionWelcome extends StatelessWidget {
  const CompanionWelcome({
    super.key,
    required this.title,
    required this.message,
    required this.action,
    required this.busy,
    required this.onAction,
    this.state = PetStateName.idle,
    this.error,
    this.secondary,
    this.onSecondary,
    this.tertiary,
    this.onTertiary,
  });

  final String title;
  final String message;
  final String action;
  final bool busy;
  final VoidCallback onAction;

  /// A quieter second way, under the button.
  final String? secondary;
  final VoidCallback? onSecondary;

  /// One more way in under the others (创意工坊).
  final String? tertiary;
  final VoidCallback? onTertiary;
  final PetStateName state;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    Widget quieter(String label, VoidCallback? onTap) => TextButton(
      style: TextButton.styleFrom(
        foregroundColor: scheme.onSurfaceVariant,
        textStyle: theme.textTheme.labelLarge,
        shape: const StadiumBorder(),
      ),
      onPressed: onTap,
      child: Text(label),
    );
    return _Afloat(
      state: state,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.6, color: scheme.onSurfaceVariant),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 26),
          child: AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.standard),
            transitionBuilder: companionFade,
            child: busy
                ? const SizedBox(
                    key: ValueKey('busy'),
                    height: 50,
                    child: Center(
                      child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.2)),
                    ),
                  )
                : SizedBox(
                    key: const ValueKey('action'),
                    width: double.infinity,
                    height: 50,
                    child: Pressable(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          textStyle: theme.textTheme.titleSmall,
                          shape: const StadiumBorder(),
                        ),
                        onPressed: onAction,
                        child: Text(action),
                      ),
                    ),
                  ),
          ),
        ),
        if (secondary case final label? when !busy)
          Padding(padding: const EdgeInsets.only(top: 6), child: quieter(label, onSecondary)),
        if (tertiary case final label? when !busy) quieter(label, onTertiary),
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Text(
            error ?? context.l10n.companionPrivacyLine,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.5,
              color: error == null ? colors.textTertiary : colors.danger,
            ),
          ),
        ),
      ],
    );
  }
}

/// The pixel whale up to her waist in the water, always at the same height, and what stands in the
/// water under her.
class _Afloat extends StatelessWidget {
  const _Afloat({this.state = PetStateName.idle, required this.children});

  final PetStateName state;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => CompanionWater(
    child: Column(
      children: [
        Expanded(
          flex: 11,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Transform.translate(
              offset: const Offset(0, 20),
              child: FadeSlideIn(child: CompanionPixelWhale(state: state)),
            ),
          ),
        ),
        Expanded(
          flex: 15,
          child: CompanionShore(
            child: Center(
              heightFactor: 1,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(36, 10, 36, MediaQuery.paddingOf(context).bottom + 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 340),
                  child: Column(
                    children: [
                      for (final (index, child) in children.indexed) FadeSlideIn(index: index + 1, child: child),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// While the stage loads: she is on her way over the water.
class CompanionArriving extends StatelessWidget {
  const CompanionArriving({super.key});

  @override
  Widget build(BuildContext context) => _Afloat(
    children: [
      Text(
        context.l10n.companionArriving,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
      ),
    ],
  );
}
