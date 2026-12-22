// Something she wants to do in the hive that is not hers to decide (put someone out, delete a
// room, let one of them do anything unasked): said and answered over her stage and over the
// open log alike.

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../companion/companion_agent.dart'
    show CompanionHiveApprovalDecision, CompanionHiveApprovalReason, CompanionHiveApprovalRequest;
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../common/pressable.dart';
import '../common/tool_glyph.dart';
import '../hive/hive_mode_badge.dart' show hiveModeLabel;
import '../theme/theme.dart';
import 'companion_backdrop.dart' show companionCardGlass;

class CompanionHiveApprovalCard extends StatelessWidget {
  const CompanionHiveApprovalCard({super.key, required this.request, required this.onDecide, this.grouped = false});

  final CompanionHiveApprovalRequest? request;
  final void Function(String requestId, CompanionHiveApprovalDecision decision) onDecide;

  /// True when placed inside the stage's shared `GlassOverNativeView` backdrop group.
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final req = request;
    final duration = AppMotion.of(context, AppMotion.standard);
    return AnimatedSwitcher(
      duration: duration,
      switchInCurve: AppMotion.enter,
      switchOutCurve: AppMotion.exit,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SizeTransition(sizeFactor: animation, alignment: Alignment.bottomCenter, child: child),
      ),
      child: req == null
          ? const SizedBox(key: ValueKey('companion-hive-approval-none'), width: double.infinity)
          : Padding(
              key: ValueKey('companion-hive-approval-${req.id}'),
              padding: const EdgeInsets.only(bottom: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.max(180.0, MediaQuery.sizeOf(context).height * 0.44)),
                child: SingleChildScrollView(
                  child: _Asking(request: req, onDecide: onDecide, grouped: grouped),
                ),
              ),
            ),
    );
  }
}

class _Asking extends StatelessWidget {
  const _Asking({required this.request, required this.onDecide, required this.grouped});

  final CompanionHiveApprovalRequest request;
  final void Function(String requestId, CompanionHiveApprovalDecision decision) onDecide;
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final elevates = request.reason == CompanionHiveApprovalReason.elevateBypass;
    final tone = switch (request.reason) {
      CompanionHiveApprovalReason.deleteRoom || CompanionHiveApprovalReason.kickMember => colors.danger,
      _ => scheme.primary,
    };
    final where = [
      request.roomTitle?.trim() ?? '',
      request.memberName?.trim().isNotEmpty == true ? request.memberName!.trim() : request.memberSeat?.trim() ?? '',
      if (elevates) l10n.hiveModeBypass else if (request.targetMode case final mode?) hiveModeLabel(l10n, mode),
    ].where((part) => part.isNotEmpty).join(' · ');

    Widget key(String id, String label, CompanionHiveApprovalDecision decision, {Color? fill, required Color ink}) =>
        Pressable(
          child: TextButton(
            key: ValueKey('companion-hive-approval-$id'),
            style: TextButton.styleFrom(
              foregroundColor: ink,
              backgroundColor: fill,
              shape: const StadiumBorder(),
              minimumSize: const Size(0, 38),
              padding: EdgeInsets.symmetric(horizontal: fill == null ? 12 : 18),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () {
              Feel.press();
              onDecide(request.id, decision);
            },
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: GlassSurface(
        key: const ValueKey('companion-hive-approval-card'),
        tier: GlassTier.card,
        style: companionCardGlass(context),
        grouped: grouped,
        borderRadius: BorderRadius.circular(22),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              ToolGlyphs.labelFor(request.toolName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (where.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  where,
                  key: const ValueKey('companion-hive-approval-where'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: elevates ? colors.warning : colors.textTertiary),
                ),
              ),
            if (request.summary.trim() case final summary when summary.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 7, right: 4),
                child: Text(
                  summary,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                ),
              ),
            const SizedBox(height: 11),
            // The two answers together; the way never to be asked again apart from them.
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.start,
              overflowSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    key(
                      'allow-once',
                      l10n.chatAllowOnce,
                      CompanionHiveApprovalDecision.allowOnce,
                      fill: tone.withValues(alpha: 0.13),
                      ink: tone,
                    ),
                    key('deny', l10n.chatDecline, CompanionHiveApprovalDecision.deny, ink: scheme.onSurfaceVariant),
                  ],
                ),
                key(
                  'auto-approve',
                  l10n.localeName.startsWith('zh')
                      ? '开启${l10n.companionHiveAutoApprove}'
                      : '${l10n.commonEnable} ${l10n.companionHiveAutoApprove}',
                  CompanionHiveApprovalDecision.enableAutoApprove,
                  ink: colors.textTertiary,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
