import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/extension_dock_state.dart';
import '../../state/read_list_cache.dart' show ReadListStatus;
import '../common/empty_view.dart';
import '../common/list_page_row.dart';
import '../common/read_list_status.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Cards initially shown for the long queues; running/parked zones are never
/// truncated because an active or interrupted card must stay easy to find.
const int taskboardFirstScreenCards = 5;
const int taskboardNextPageCards = 25;

/// Host-instance taskboard's fixed place in the drawer, beside 伙伴小屋: it opens
/// the same way whichever conversation, workspace or host list is in front.
class TaskboardDrawerRow extends StatelessWidget {
  const TaskboardDrawerRow({super.key, required this.cards, required this.onTap, this.note});

  final List<TaskboardPanelCard> cards;
  final VoidCallback onTap;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final title = l10n.shellTaskboardTitle;
    final detail =
        note ??
        (cards.isEmpty
            ? l10n.shellTaskboardEmptyNote
            : '${l10n.shellTaskboardCount(cards.length)} · ${cards.first.title}');
    final shape = Squircle.border(AppShape.md);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
      child: Semantics(
        button: true,
        label: [title, detail].join(l10n.shellSemanticsSeparator),
        onTap: onTap,
        excludeSemantics: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontSize: 15,
                          height: 1.4,
                          color: scheme.onSurface,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(AppIcons.todo, size: 14, color: colors.textTertiary),
                    const SizedBox(width: 5),
                    Flexible(
                      flex: 2,
                      child: Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.textTertiary,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _stageLabel(L10n l10n, TaskboardStage stage) => switch (stage) {
  TaskboardStage.requirements => l10n.shellTaskboardStageRequirements,
  TaskboardStage.plan => l10n.shellTaskboardStagePlan,
  TaskboardStage.execution => l10n.shellTaskboardStageExecution,
  TaskboardStage.parked => l10n.shellTaskboardStageParked,
  TaskboardStage.done => l10n.shellTaskboardStageDone,
};

IconData _stageIcon(TaskboardStage stage) => switch (stage) {
  TaskboardStage.requirements => AppIcons.todo,
  TaskboardStage.plan => AppIcons.todo,
  TaskboardStage.execution => AppIcons.play,
  TaskboardStage.parked => AppIcons.pause,
  TaskboardStage.done => AppIcons.selected,
};

bool _stageNeverTruncates(TaskboardStage stage) => stage == TaskboardStage.execution || stage == TaskboardStage.parked;

/// Card rows show their objective; host lane rows show their plan/percent and
/// a stalled marker. Running and parked ledger cards also carry the host's
/// progress, so both sources read the same way in those two lanes.
String? _rowSubtitle(L10n l10n, TaskboardPanelCard card) {
  final parts = <String>[];
  if (card.isLaneRow) {
    if (card.stage == 'parked') parts.add(l10n.shellTaskboardStalled);
    final planTitle = card.planTitle?.trim() ?? '';
    if (planTitle.isNotEmpty) parts.add(planTitle);
  } else {
    final objective = card.objective?.trim() ?? '';
    if (objective.isNotEmpty) parts.add(objective);
  }
  final showProgress = card.isLaneRow || card.stage == 'execution' || card.stage == 'parked';
  if (showProgress && card.percent != null) parts.add('${card.percent}%');
  return parts.isEmpty ? null : parts.join(' · ');
}

/// The host-level taskboard page. Five stage slots stay visible; long Plan/
/// Preparation and Done queues grow a first screen at a time, while running
/// and parked cards are always shown in full.
class TaskboardPage extends ConsumerStatefulWidget {
  const TaskboardPage({super.key});

  @override
  ConsumerState<TaskboardPage> createState() => _TaskboardPageState();
}

class _TaskboardPageState extends ConsumerState<TaskboardPage> {
  final Map<TaskboardStage, int> _visible = {};

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final async = ref.watch(taskboardHostProvider);
    final state = async.value;
    Widget page(List<Widget> children) => AppPage.list(title: l10n.shellTaskboardTitle, children: children);
    if (state == null || state.status == TaskboardHostStatus.loading) {
      return page([const SizedBox(height: 32), EmptyView(icon: AppIcons.todo, title: l10n.shellTaskboardLoading)]);
    }
    if (state.status == TaskboardHostStatus.unavailable || state.status == TaskboardHostStatus.unsupported) {
      return page([
        const SizedBox(height: 32),
        EmptyView(
          icon: AppIcons.todo,
          title: l10n.shellTaskboardUnavailable,
          actionLabel: l10n.commonRetry,
          onAction: () => ref.invalidate(taskboardHostProvider),
        ),
      ]);
    }
    final cards = state.cards;
    if (cards.isEmpty) {
      return page([
        if (state.stale || state.refreshing)
          _StatusLine(text: readListStatusText(state.refreshing ? ReadListStatus.updating : ReadListStatus.failed)),
        const SizedBox(height: 32),
        EmptyView(icon: AppIcons.todo, title: l10n.shellTaskboardEmpty, message: l10n.shellTaskboardEmptyHint),
      ]);
    }
    final grouped = <TaskboardStage, List<TaskboardPanelCard>>{
      for (final stage in TaskboardStage.values) stage: <TaskboardPanelCard>[],
    };
    for (final card in cards) {
      grouped[taskboardStageOf(card)]!.add(card);
    }
    final children = <Widget>[];
    if (state.stale || state.refreshing) {
      children.add(
        _StatusLine(text: readListStatusText(state.refreshing ? ReadListStatus.updating : ReadListStatus.failed)),
      );
    }
    for (final stage in TaskboardStage.values) {
      final stageCards = grouped[stage]!;
      children.add(_StageHeader(stage: stage, count: stageCards.length));
      if (stageCards.isEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              l10n.shellTaskboardEmptyNote,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        );
        continue;
      }
      final configured = _visible[stage] ?? taskboardFirstScreenCards;
      final shown = _stageNeverTruncates(stage) ? stageCards.length : configured.clamp(1, stageCards.length);
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: ListPageCard(
            key: ValueKey('taskboard-stage-${stage.name}'),
            children: [
              for (final card in stageCards.take(shown))
                ListPageRow(
                  key: ValueKey('taskboard-card-${card.id ?? card.title}'),
                  icon: _stageIcon(stage),
                  title: card.title,
                  subtitle: _rowSubtitle(l10n, card),
                ),
              if (!_stageNeverTruncates(stage) &&
                  (shown < stageCards.length || shown > taskboardFirstScreenCards))
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (shown < stageCards.length)
                        TextButton(
                          key: ValueKey('taskboard-more-${stage.name}'),
                          onPressed: () => setState(() {
                            final step = (stageCards.length - shown).clamp(1, taskboardNextPageCards);
                            _visible[stage] = (shown + step).clamp(0, stageCards.length);
                          }),
                          child: Text(
                            l10n.shellTaskboardShowMore(
                              (stageCards.length - shown).clamp(1, taskboardNextPageCards),
                            ),
                          ),
                        ),
                      if (shown > taskboardFirstScreenCards)
                        TextButton(
                          key: ValueKey('taskboard-less-${stage.name}'),
                          onPressed: () => setState(() {
                            final target = (shown - taskboardNextPageCards).clamp(
                              taskboardFirstScreenCards,
                              shown,
                            );
                            if (target <= taskboardFirstScreenCards) {
                              _visible.remove(stage);
                            } else {
                              _visible[stage] = target;
                            }
                          }),
                          child: Text(
                            l10n.shellTaskboardShowLess(
                              shown - (shown - taskboardNextPageCards).clamp(taskboardFirstScreenCards, shown),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return page(children);
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
    child: Text(
      text,
      key: const ValueKey('taskboard-status'),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

class _StageHeader extends StatelessWidget {
  const _StageHeader({required this.stage, required this.count});
  final TaskboardStage stage;
  final int count;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    return Padding(
      key: ValueKey('taskboard-stage-header-${stage.name}'),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        children: [
          Icon(_stageIcon(stage), size: 18, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(child: Text(_stageLabel(l10n, stage), style: theme.textTheme.titleSmall)),
          Text('$count', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}
