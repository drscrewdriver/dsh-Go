// What she thought and did for one answer, among her words: one line that says it all, and
// opened, the thought and each step along a single hairline.

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../chat/render/markdown_body.dart';
import '../chat/run_info.dart' show formatSpan;
import '../chat/widgets/thinking_pill.dart' show ThinkingTicker, thinkingPreview;
import '../common/expand_reveal.dart';
import '../common/smooth_size.dart';
import '../common/text_shimmer.dart';
import '../common/think_glyph.dart';
import '../common/tool_glyph.dart';
import '../fx/orbs/thinking_orb.dart';
import '../hive/hive_tint.dart' show HiveTint;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_tool_card.dart';

/// Borderless editorial process row unifying a Companion turn's thinking and
/// tool calls on a strict 3-axis grid (left 16px icon/rail axis, aligned 22px
/// content axis, flush-right tabular duration & chevron axis).
class CompanionProcessCard extends StatefulWidget {
  const CompanionProcessCard({
    super.key,
    this.thinkingText,
    this.thinkingStreaming = false,
    this.thinkingDuration,
    this.tools = const [],
    this.onOpenRoom,
    this.expandedImagesBuilder,
    this.initiallyExpanded = false,
  });

  final String? thinkingText;
  final bool thinkingStreaming;
  final Duration? thinkingDuration;
  final List<CompanionToolEntry> tools;
  final ValueChanged<String>? onOpenRoom;

  /// Optional lazy builder for tool-output image previews, forwarded to each
  /// embedded [CompanionToolCard] so collapsed process folds never leak images.
  final Widget? Function(CompanionToolEntry entry)? expandedImagesBuilder;
  final bool initiallyExpanded;

  @override
  State<CompanionProcessCard> createState() => _CompanionProcessCardState();
}

class _CompanionProcessCardState extends State<CompanionProcessCard> {
  static const _expandDuration = Duration(milliseconds: 240);

  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    Feel.tick();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final cleanThinking = widget.thinkingText?.trim() ?? '';
    final hasThinking = cleanThinking.isNotEmpty;
    final tools = widget.tools;
    final hasTools = tools.isNotEmpty;
    if (!hasThinking && !hasTools && !widget.thinkingStreaming) {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = dark ? Color.lerp(scheme.primary, Colors.white, 0.24)! : scheme.primary;

    CompanionToolEntry? activeTool;
    var failedCount = 0;
    var completedCount = 0;
    var hiveCount = 0;
    var toolsMs = 0;

    for (final entry in tools) {
      if (entry.isHiveTool) hiveCount++;
      if (entry.isFailed && !entry.isNeedsApproval && !entry.isDenied) {
        failedCount++;
      }
      if (entry.isRunning) {
        activeTool = entry;
      } else {
        completedCount++;
      }
      if (entry.duration case final d?) toolsMs += d.inMilliseconds;
    }

    final anyToolRunning = activeTool != null;
    final active = widget.thinkingStreaming || anyToolRunning;
    final thinkingMs = widget.thinkingDuration?.inMilliseconds ?? 0;
    final totalMs = thinkingMs + toolsMs;
    final showInlineThinkingSpan = !active && hasThinking && hasTools && widget.thinkingDuration != null;
    final showTrailingDuration = !anyToolRunning && totalMs > 0 && !(showInlineThinkingSpan && toolsMs == 0);
    final showCollapsedTicker = widget.thinkingStreaming && !anyToolRunning && hasThinking && !_expanded;

    final semanticSummary = _semanticSummary(
      l10n: l10n,
      activeTool: activeTool,
      thinkingStreaming: widget.thinkingStreaming,
      hasThinking: hasThinking,
      cleanThinking: cleanThinking,
      thinkingDuration: widget.thinkingDuration,
      tools: tools,
    );

    return Material(
      key: const ValueKey('companion-process-card'),
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            label: semanticSummary,
            child: InkWell(
              key: const ValueKey('companion-process-header'),
              onTap: _toggle,
              borderRadius: AppShape.radiusSm,
              splashColor: Colors.transparent,
              focusColor: Colors.transparent,
              hoverColor: scheme.onSurface.withValues(alpha: 0.035),
              highlightColor: scheme.onSurface.withValues(alpha: 0.05),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      _ProcessLeadIcon(
                        active: active,
                        activeTool: activeTool,
                        hasTools: hasTools,
                        tools: tools,
                        hiveCount: hiveCount,
                        hasFailed: failedCount > 0,
                        accent: accent,
                      ),
                      const SizedBox(width: CompanionProcessGrid.gap),
                      Expanded(
                        child: _buildCenterSummary(
                          context,
                          l10n: l10n,
                          activeTool: activeTool,
                          thinkingStreaming: widget.thinkingStreaming,
                          hasThinking: hasThinking,
                          cleanThinking: cleanThinking,
                          tools: tools,
                          failedCount: failedCount,
                        ),
                      ),
                      if (anyToolRunning && tools.length > 1) ...[
                        const SizedBox(width: CompanionProcessGrid.trailGap),
                        Text(
                          '${completedCount + 1}/${tools.length}',
                          key: const ValueKey('companion-process-progress'),
                          style: AppType.tabular(
                            theme.textTheme.labelSmall!.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                      ] else if (showTrailingDuration) ...[
                        const SizedBox(width: CompanionProcessGrid.trailGap),
                        Text(
                          formatSpan(Duration(milliseconds: totalMs)),
                          key: const ValueKey('companion-process-duration'),
                          style: AppType.tabular(
                            theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary, fontSize: 11.5),
                          ),
                        ),
                      ],
                      const SizedBox(width: CompanionProcessGrid.trailGap),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0.0,
                        duration: AppMotion.of(context, AppMotion.quick),
                        curve: AppMotion.collapseCurve,
                        child: Icon(AppIcons.expand, size: CompanionProcessGrid.chevronSize, color: dsh.textTertiary),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SmoothSize(
            duration: AppMotion.of(context, AppMotion.quick),
            curve: AppMotion.glide,
            alignment: AlignmentDirectional.topStart,
            child: showCollapsedTicker
                ? CompanionProcessRail(
                    key: const ValueKey('companion-process-live-ticker'),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2, bottom: 4),
                      child: ThinkingTicker(text: widget.thinkingText!),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          ExpandReveal(
            open: _expanded,
            duration: _expandDuration,
            curve: AppMotion.collapseCurve,
            child: CompanionProcessRail(
              key: const ValueKey('companion-process-rail'),
              topInset: 4,
              bottomInset: 6,
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (hasThinking)
                      Semantics(
                        key: const ValueKey('companion-process-thinking-well'),
                        label: l10n.companionProcessThinkingHeader,
                        child: Theme(
                          data: theme.copyWith(
                            textTheme: theme.textTheme.copyWith(
                              bodyLarge: theme.textTheme.bodyLarge?.copyWith(fontSize: 13.5, height: 1.56),
                            ),
                          ),
                          child: MarkdownBody(
                            text: cleanThinking,
                            streaming: widget.thinkingStreaming,
                            secondary: true,
                            selectable: false,
                          ),
                        ),
                      ),
                    if (hasThinking && hasTools) const SizedBox(height: 12),
                    if (hasTools)
                      Semantics(
                        key: const ValueKey('companion-process-tools-rail'),
                        label: l10n.companionProcessToolsHeader(tools.length),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 8,
                          children: [
                            for (final entry in tools)
                              CompanionToolCard(
                                key: ValueKey('companion-process-tool-${entry.id}'),
                                entry: entry,
                                onOpenRoom: widget.onOpenRoom,
                                expandedImagesBuilder: widget.expandedImagesBuilder == null
                                    ? null
                                    : (_) => widget.expandedImagesBuilder!(entry),
                                embedded: true,
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCenterSummary(
    BuildContext context, {
    required L10n l10n,
    required CompanionToolEntry? activeTool,
    required bool thinkingStreaming,
    required bool hasThinking,
    required String cleanThinking,
    required List<CompanionToolEntry> tools,
    required int failedCount,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primaryStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: scheme.onSurfaceVariant,
      height: 1.25,
    );
    final activeStyle = primaryStyle?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface);
    final subtleStyle = theme.textTheme.bodySmall?.copyWith(fontSize: 12.5, color: dsh.textTertiary, height: 1.25);

    // 1. Active tool running.
    if (activeTool != null) {
      final target = companionToolTargetLabel(activeTool);
      final label = target != null && target.isNotEmpty ? '${activeTool.verb} · $target' : activeTool.verb;
      return TextShimmer(
        label,
        active: true,
        exclusive: true,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: activeStyle,
      );
    }

    // 2. Active thinking (no tool running).
    if (thinkingStreaming) {
      return TextShimmer(
        l10n.companionProcessThinkingActive,
        active: true,
        exclusive: true,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: activeStyle,
      );
    }

    // 3. Settled thinking + tools.
    if (hasThinking && tools.isNotEmpty) {
      final thinkingPart = widget.thinkingDuration != null
          ? l10n.companionProcessThinkingSpan(formatSpan(widget.thinkingDuration!))
          : l10n.chatThinking;
      final toolsPart = tools.length == 1
          ? _singleToolHeadline(tools.single)
          : companionToolCategorySummary(l10n, tools);
      return Row(
        children: [
          Flexible(
            child: Text(
              '$thinkingPart · $toolsPart',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: primaryStyle,
            ),
          ),
          if (failedCount > 0) _FailedInline(label: l10n.companionToolFailedCount(failedCount)),
        ],
      );
    }

    // 4. Settled thinking only.
    if (hasThinking) {
      final preview = thinkingPreview(cleanThinking);
      return Row(
        children: [
          Text(l10n.chatThinking, style: primaryStyle),
          if (preview.isNotEmpty) ...[
            const _InlineDot(),
            Expanded(
              child: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: subtleStyle),
            ),
          ],
        ],
      );
    }

    // 5. Settled tools only.
    if (tools.length == 1) {
      final single = tools.single;
      final roomTitle = single.resolvedRoomTitle;
      final hasRoom = roomTitle != null && roomTitle.isNotEmpty;
      final target = hasRoom ? null : companionToolTargetLabel(single);
      final roomColor = dark ? Color.lerp(scheme.primary, Colors.white, 0.22)! : scheme.primary;
      return Row(
        children: [
          Flexible(
            child: Text(single.verb, maxLines: 1, overflow: TextOverflow.ellipsis, style: primaryStyle),
          ),
          if (hasRoom) ...[
            const _InlineDot(),
            Flexible(
              child: Text(
                roomTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: subtleStyle?.copyWith(color: roomColor, fontWeight: FontWeight.w500),
              ),
            ),
          ] else if (target != null && target.isNotEmpty) ...[
            const _InlineDot(),
            Flexible(
              child: Text(target, maxLines: 1, overflow: TextOverflow.ellipsis, style: subtleStyle),
            ),
          ],
          if (failedCount > 0) _FailedInline(label: l10n.companionToolFailedCount(failedCount)),
        ],
      );
    }

    return Row(
      children: [
        Flexible(
          child: Text(
            companionToolCategorySummary(l10n, tools),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: primaryStyle,
          ),
        ),
        if (failedCount > 0) _FailedInline(label: l10n.companionToolFailedCount(failedCount)),
      ],
    );
  }

  static String _singleToolHeadline(CompanionToolEntry entry) {
    final room = entry.resolvedRoomTitle;
    if (room != null && room.isNotEmpty) return '${entry.verb} · $room';
    return entry.verb;
  }

  static String _semanticSummary({
    required L10n l10n,
    required CompanionToolEntry? activeTool,
    required bool thinkingStreaming,
    required bool hasThinking,
    required String cleanThinking,
    required Duration? thinkingDuration,
    required List<CompanionToolEntry> tools,
  }) {
    if (activeTool != null) {
      final target = companionToolTargetLabel(activeTool);
      return target != null && target.isNotEmpty ? '${activeTool.verb} $target' : activeTool.verb;
    }
    if (thinkingStreaming) return l10n.companionProcessThinkingActive;
    if (hasThinking && tools.isNotEmpty) {
      final thinkingPart = thinkingDuration != null
          ? l10n.companionProcessThinkingSpan(formatSpan(thinkingDuration))
          : l10n.chatThinking;
      final toolsPart = tools.length == 1
          ? _singleToolHeadline(tools.single)
          : companionToolCategorySummary(l10n, tools);
      return '$thinkingPart · $toolsPart';
    }
    if (hasThinking) {
      final preview = thinkingPreview(cleanThinking);
      return preview.isNotEmpty ? '${l10n.chatThinking} · $preview' : l10n.chatThinking;
    }
    if (tools.length == 1) return _singleToolHeadline(tools.single);
    return companionToolCategorySummary(l10n, tools);
  }
}

// ── Internal visual building blocks ──────────────────────────────────────────

class _ProcessLeadIcon extends StatelessWidget {
  const _ProcessLeadIcon({
    required this.active,
    required this.activeTool,
    required this.hasTools,
    required this.tools,
    required this.hiveCount,
    required this.hasFailed,
    required this.accent,
  });

  final bool active;
  final CompanionToolEntry? activeTool;
  final bool hasTools;
  final List<CompanionToolEntry> tools;
  final int hiveCount;
  final bool hasFailed;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final dsh = DshColors.of(context);

    Widget icon;
    if (active) {
      final orbState = activeTool != null ? companionToolOrbState(activeTool!) : OrbState.weaving;
      icon = _LuminousOrb(state: orbState, size: activeTool != null ? 15.5 : 16, accent: accent, haloRadius: 8);
    } else if (!hasTools) {
      icon = ThinkGlyph(size: 14.5, color: accent.withValues(alpha: 0.90));
    } else if (tools.length == 1) {
      final (_, color) = dsh.tool(ToolGlyphs.toneFor(tools.single.name));
      icon = Icon(ToolGlyphs.iconFor(tools.single.name), size: 15, color: color);
    } else if (hiveCount > 0) {
      icon = Icon(AppIcons.hive, size: 15, color: HiveTint.of(context).honey);
    } else {
      final (_, color) = dsh.tool(ToolGlyphs.toneFor(tools.first.name));
      icon = Icon(ToolGlyphs.iconFor(tools.first.name), size: 15, color: color);
    }

    final slot = SizedBox(
      width: CompanionProcessGrid.lead,
      height: 18,
      child: Center(child: icon),
    );
    if (!hasFailed || active) return slot;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        slot,
        Positioned(
          top: 0,
          right: -1,
          child: Container(
            key: const ValueKey('companion-process-error-dot'),
            width: 5.5,
            height: 5.5,
            decoration: BoxDecoration(color: dsh.danger, shape: BoxShape.circle),
          ),
        ),
      ],
    );
  }
}

class _InlineDot extends StatelessWidget {
  const _InlineDot();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 5),
    child: Text(
      '·',
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: 12, color: DshColors.of(context).textTertiary.withValues(alpha: 0.55), height: 1.2),
    ),
  );
}

class _FailedInline extends StatelessWidget {
  const _FailedInline({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dsh = DshColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _InlineDot(),
        Text(
          label,
          key: const ValueKey('companion-process-failed-pill'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: dsh.danger, fontWeight: FontWeight.w500, fontSize: 12),
        ),
      ],
    );
  }
}

class _LuminousOrb extends StatelessWidget {
  const _LuminousOrb({required this.state, required this.size, required this.accent, this.haloRadius = 10});

  final OrbState state;
  final double size;
  final Color accent;
  final double haloRadius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final inkColor = dark
        ? Color.lerp(accent, Colors.white, 0.52)!
        : Color.lerp(scheme.primary, scheme.onSurface, 0.30)!;
    final auraSize = size + haloRadius * 1.3;

    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          IgnorePointer(
            child: OverflowBox(
              maxWidth: auraSize,
              maxHeight: auraSize,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      accent.withValues(alpha: dark ? 0.34 : 0.22),
                      accent.withValues(alpha: dark ? 0.10 : 0.06),
                      accent.withValues(alpha: 0.0),
                    ],
                    stops: const [0.0, 0.52, 1.0],
                  ),
                ),
                child: SizedBox.square(dimension: auraSize),
              ),
            ),
          ),
          ThinkingOrb(state: state, size: OrbSize.px20, displaySize: size, ink: OrbInk.tint(inkColor)),
        ],
      ),
    );
  }
}
