import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/extension_dock_state.dart';

/// Minimal in-conversation panel for the two independent extension domains.
/// Progress is a read-only session snapshot; taskboard cards are host cards.
/// Actions still go through the existing host routes (the panel is read-only).
class ExtensionDockSlot extends ConsumerWidget {
  const ExtensionDockSlot({super.key, required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(extensionDockProvider(sessionId)).value;
    if (snapshot == null || snapshot.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final showProgress = snapshot.progressTotal > 0 || snapshot.progressRows.isNotEmpty;
    return Container(
      key: const ValueKey('extension-dock'),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showProgress) ...[
            Row(
              children: [
                Expanded(
                  child: LinearProgressIndicator(
                    value: snapshot.progressPercent / 100,
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${snapshot.progressDone}/${snapshot.progressTotal}',
                  style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            if (snapshot.progressRows.isNotEmpty) ...[
              const SizedBox(height: 6),
              for (final row in snapshot.progressRows)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '${row.status == 'doing' ? '▸' : '·'} ${row.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall,
                  ),
                ),
            ],
          ],
          if (snapshot.taskboardCards.isNotEmpty) ...[
            if (showProgress) const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final card in snapshot.taskboardCards)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Text(
                      card.stage.isEmpty ? card.title : '${card.title} · ${card.stage}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelSmall,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
