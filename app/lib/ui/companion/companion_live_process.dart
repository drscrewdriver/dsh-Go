// What she is doing right now, over her words on her stage, for those who asked to see it: one
// line that says what, and while she thinks, the end of the thought. All of it is in the log a
// tap away.

import 'package:flutter/material.dart';

import '../../companion/companion_tool_state.dart' show CompanionLiveTool;
import '../../l10n/l10n.dart';
import '../chat/run_info.dart' show formatSpan;
import '../chat/widgets/live_clock.dart';
import '../chat/widgets/thinking_pill.dart' show thinkingTickerText;
import '../common/edge_fade.dart';
import '../common/pressable.dart';
import '../common/text_shimmer.dart';
import '../common/tool_glyph.dart';
import '../theme/semantic_colors.dart';
import '../theme/typography.dart';
import 'companion_keys.dart' show CompanionChanging;

class CompanionLiveProcess extends StatelessWidget {
  const CompanionLiveProcess({super.key, this.tool, this.thinking, this.thinkingStartedAt, this.onTap});

  final CompanionLiveTool? tool;
  final String? thinking;
  final DateTime? thinkingStartedAt;
  final VoidCallback? onTap;

  /// The time says something only once it is a wait.
  static const _wait = Duration(seconds: 2);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quiet = DshColors.of(context).textTertiary;
    final tool = this.tool, thinking = this.thinking;
    final since = tool == null ? thinkingStartedAt : tool.startedAt;
    final target = tool?.target?.trim() ?? '';
    final label = tool == null
        ? context.l10n.companionProcessThinkingActive
        : [ToolGlyphs.labelFor(tool.name), if (target.isNotEmpty) target].join(' · ');
    return Pressable(
      key: const ValueKey('companion-live-process'),
      onTap: onTap,
      enabled: onTap != null,
      scale: 0.985,
      semanticLabel: label,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              spacing: 7,
              children: [
                if (tool != null) Icon(ToolGlyphs.iconFor(tool.name), size: 14, color: quiet),
                Expanded(
                  child: CompanionChanging(
                    value: label,
                    fill: true,
                    child: TextShimmer(
                      label,
                      active: true,
                      exclusive: true,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
                if (since != null)
                  LiveElapsed(
                    since: since,
                    builder: (_, elapsed) => elapsed == null || elapsed < _wait
                        ? const SizedBox.shrink()
                        : Text(
                            formatSpan(Duration(seconds: elapsed.inSeconds)),
                            key: const ValueKey('companion-live-process-elapsed'),
                            style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: quiet)),
                          ),
                  ),
              ],
            ),
            if (tool == null && thinking != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: _ThoughtEnd(key: const ValueKey('companion-live-thinking'), thinking),
              ),
          ],
        ),
      ),
    );
  }
}

/// The last two lines of a thought as it goes on, the one before fading out above.
class _ThoughtEnd extends StatelessWidget {
  const _ThoughtEnd(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall!
        .copyWith(height: 1.5, color: DshColors.of(context).textTertiary);
    final line = MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: line * 2),
      child: EdgeFadeMask(
        axis: Axis.vertical,
        start: 1,
        end: 0,
        extent: line * 0.7,
        child: SingleChildScrollView(
          reverse: true,
          physics: const NeverScrollableScrollPhysics(),
          child: Text(thinkingTickerText(text), style: style),
        ),
      ),
    );
  }
}
