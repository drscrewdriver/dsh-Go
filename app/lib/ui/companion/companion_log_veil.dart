// A line of the tavern's log: the backlog of a visual novel, every line under its speaker's
// name where the speaker changes.

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../chat/render/markdown_body.dart';
import 'companion_log_entries.dart';
import 'companion_log_rows.dart';

class CompanionVeilLine extends StatelessWidget {
  const CompanionVeilLine({
    super.key,
    required this.row,
    required this.name,
    required this.herTone,
    required this.youTone,
    this.scope,
  });

  final CompanionLogRow row;
  final String name;
  final Color herTone;
  final Color youTone;
  final CompanionLogRichScope? scope;

  @override
  Widget build(BuildContext context) {
    final entry = row.entry!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final her = entry.speaker == CompanionLogSpeaker.her;
    if (!her && entry.speaker != CompanionLogSpeaker.you) return CompanionNarration(entry: entry, scope: scope);
    final who = her ? entry.who ?? name : context.l10n.companionLogYou;
    Widget words;
    if (entry.rich) {
      words = MarkdownBody(text: entry.text, selectable: false, repairBareViews: true, replyTypography: true);
      words = scope?.call(entry, words) ?? words;
    } else {
      words = SelectableText(
        entry.text,
        style: theme.textTheme.bodyLarge?.copyWith(
          height: 1.58,
          color: her ? scheme.onSurface : scheme.onSurface.withValues(alpha: 0.78),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: row.gap == 0 ? 0 : (row.named ? 18 : 8)),
      child: Semantics(
        label: '$who：${entry.text}',
        excludeSemantics: !entry.rich,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (row.named)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  who,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: her ? entry.tone ?? herTone : youTone,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            words,
          ],
        ),
      ),
    );
  }
}
