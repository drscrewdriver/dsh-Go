// Where there is nothing yet. Her log: she opens, and a few ways to answer wait on the person's
// side. Her memory and what she was asked to do: what is on the water, and how to begin.

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../common/fade_in.dart';
import '../common/pressable.dart';
import '../theme/semantic_colors.dart';
import '../theme/typography.dart';
import 'companion_log_rows.dart' show CompanionEven, companionLogEdge;
import 'companion_talk.dart';
import 'companion_water.dart';

class CompanionLogBeginning extends StatelessWidget {
  const CompanionLogBeginning({super.key, this.onSay});

  /// Says one of them as the person's own words.
  final ValueChanged<String>? onSay;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hour = DateTime.now().hour;
    final hello = switch (hour) {
      >= 5 && < 11 => l10n.companionGreetMorning,
      >= 11 && < 13 => l10n.companionGreetNoon,
      >= 13 && < 18 => l10n.companionGreetAfternoon,
      >= 18 && < 23 => l10n.companionGreetEvening,
      _ => l10n.companionGreetLate,
    };
    final greeting = Theme.of(context).textTheme.titleLarge!.copyWith(fontSize: 21, height: 1.45);
    return Align(
      alignment: Alignment.bottomCenter,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(companionLogEdge, 24, companionLogEdge, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const FadeSlideIn(child: Center(child: CompanionScene(CompanionSceneKind.tail, scale: 1.5))),
            const SizedBox(height: 52),
            FadeSlideIn(
              index: 2,
              child: CompanionTalk.of(context)
                  ? CompanionBubble(child: Text(hello, style: AppType.chatBody(context)))
                  : CompanionEven(
                      text: hello,
                      style: greeting,
                      child: Text(hello, style: greeting),
                    ),
            ),
            if (onSay case final say?) ...[
              const SizedBox(height: 22),
              for (final (index, line) in [
                l10n.companionStarterDay,
                l10n.companionStarterPlan,
                l10n.companionStarterTale,
              ].indexed)
                FadeSlideIn(
                  index: 4 + index,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: _Starter(line, onTap: () => say(line)),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A line the person could say, on their side and not said yet: the shape of their words
/// without their colour.
class _Starter extends StatelessWidget {
  const _Starter(this.line, {required this.onTap});

  final String line;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerRight,
      child: Pressable(
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(15, 9, 15, 10),
            child: Text(line, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
        ),
      ),
    );
  }
}

class CompanionNothing extends StatelessWidget {
  const CompanionNothing({
    super.key,
    required this.scene,
    required this.title,
    this.message,
    this.actionLabel,
    this.onAction,
  });

  final CompanionSceneKind scene;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(40, MediaQuery.sizeOf(context).height * 0.12, 40, 40),
      child: Column(
        children: [
          FadeSlideIn(child: CompanionScene(scene, scale: 1.5)),
          const SizedBox(height: 34),
          FadeSlideIn(
            index: 2,
            child: Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium),
          ),
          if (message case final message?)
            FadeSlideIn(
              index: 3,
              child: Padding(
                padding: const EdgeInsets.only(top: 7),
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.6, color: DshColors.of(context).textTertiary),
                ),
              ),
            ),
          if (actionLabel case final label?)
            FadeSlideIn(
              index: 4,
              child: Padding(
                padding: const EdgeInsets.only(top: 22),
                child: Pressable(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.primary,
                      backgroundColor: scheme.primary.withValues(alpha: 0.1),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                    ),
                    onPressed: onAction,
                    child: Text(label, style: theme.textTheme.labelLarge?.copyWith(color: scheme.primary)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
