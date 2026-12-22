part of 'skydive_lab_page.dart';

/// What has been said: the latest line in full, with the request it answers above it, and the
/// rest a tap away.
class _SessionMessages extends ConsumerStatefulWidget {
  const _SessionMessages();

  @override
  ConsumerState<_SessionMessages> createState() => _SessionMessagesState();
}

class _SessionMessagesState extends ConsumerState<_SessionMessages> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _expanded = false;
  bool _readingHistory = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _latest() {
    if (!_scroll.hasClients) return;
    if (_readingHistory) setState(() => _readingHistory = false);
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  @override
  Widget build(BuildContext context) {
    final (messages, listening) = ref.watch(
      // Started by voice with nothing typed: the floor is theirs.
      skydiveStateProvider.select(
        (s) => (s.messages, s.messages.isEmpty && s.activeVoiceEnabled && s.phase == 'streaming'),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Reveal(
          value: listening ? context.l10n.skydiveListening : null,
          builder: (context, text) => Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 14),
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ),
        ),
        _Reveal(value: messages.isEmpty ? null : messages, builder: _said),
      ],
    );
  }

  Widget _said(BuildContext context, List<SkydiveMessage> messages) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final last = messages.last;
    // While it asks something, the question is what counts.
    final asking = ref.watch(skydiveStateProvider.select((s) => s.pendingConfirm != null || s.safetyAlert != null));
    final prompt = last.role == 'assistant' ? messages.where((m) => m.role == 'user').lastOrNull : null;
    final expanded = _expanded && messages.length > 1;
    return Padding(
      key: const ValueKey('skydive-messages-box'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExpandReveal(
            open: messages.length > 1,
            child: GestureDetector(
              key: const ValueKey('skydive-history-toggle'),
              behavior: HitTestBehavior.opaque,
              onTap: feelTap(
                () => setState(() {
                  _expanded = !expanded;
                  _readingHistory = false;
                }),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        expanded || prompt == null ? context.l10n.skydiveTranscript : prompt.text,
                        style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      expanded ? context.l10n.commonCollapse : context.l10n.skydiveHistory(messages.length),
                      style: AppType.tabular(text.labelMedium!.copyWith(color: scheme.primary)),
                    ),
                    const SizedBox(width: 3),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: AppMotion.of(context, AppMotion.quick),
                      curve: AppMotion.std,
                      child: Icon(AppIcons.expand, size: 15, color: scheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ExpandReveal(
            open: expanded,
            duration: AppMotion.standard,
            child: Builder(builder: (context) => _history(context, messages)),
          ),
          if (!expanded)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: SmoothSize(
                duration: AppMotion.of(context, AppMotion.standard),
                curve: AppMotion.std,
                alignment: AlignmentDirectional.topStart,
                child: _WordSwap(
                  alignment: AlignmentDirectional.topStart,
                  value: last.id,
                  child: Container(
                    width: double.infinity,
                    // Spoken lines run to one row or two in turn. Two are kept
                    // so the page under them does not bob along with the talk.
                    constraints: BoxConstraints(
                      minHeight: messages.length > 1 ? MediaQuery.textScalerOf(context).scale(15) * 3 : 0,
                    ),
                    child: AnimatedDefaultTextStyle(
                      duration: AppMotion.of(context, AppMotion.standard),
                      style: text.bodyLarge!.copyWith(
                        fontSize: 15,
                        height: 1.5,
                        color: asking ? scheme.onSurfaceVariant : scheme.onSurface,
                      ),
                      maxLines: messages.length > 1 ? 4 : null,
                      overflow: messages.length > 1 ? TextOverflow.ellipsis : TextOverflow.clip,
                      child: Text(last.text),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _history(BuildContext context, List<SkydiveMessage> messages) {
    final groups = <List<SkydiveMessage>>[];
    for (final entry in messages) {
      final previous = groups.lastOrNull?.last;
      if (entry != messages.last &&
          entry.role == 'assistant' &&
          previous != null &&
          previous.role == entry.role &&
          previous.at.millisecondsSinceEpoch ~/ 60000 == entry.at.millisecondsSinceEpoch ~/ 60000) {
        groups.last.add(entry);
      } else {
        groups.add([entry]);
      }
    }
    return Column(
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (_) {
            // A longer caption may change the scroll extent without a new message.
            if (!_readingHistory) _latest();
            return false;
          },
          child: NotificationListener<ScrollUpdateNotification>(
            onNotification: (event) {
              final reading = event.metrics.extentAfter > 12;
              if (_readingHistory != reading) setState(() => _readingHistory = reading);
              return false;
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 210),
              child: ScrollEdgeFade(
                child: ListView.separated(
                  key: const ValueKey('skydive-history'),
                  controller: _scroll,
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: groups.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) => _TranscriptLine(group: groups[i], latest: i == groups.length - 1),
                ),
              ),
            ),
          ),
        ),
        ExpandReveal(
          open: _readingHistory,
          duration: AppMotion.quick,
          child: TextButton.icon(
            onPressed: _latest,
            icon: const Icon(AppIcons.scrollToBottom, size: 16),
            label: Text(context.l10n.skydiveLatest),
          ),
        ),
      ],
    );
  }
}

class _TranscriptLine extends StatelessWidget {
  const _TranscriptLine({required this.group, required this.latest});

  final List<SkydiveMessage> group;
  final bool latest;

  @override
  Widget build(BuildContext context) {
    final user = group.first.role == 'user';
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = latest
        ? scheme.onSurface
        : user
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            group.map((m) => m.text).join(' · '),
            style: (latest ? theme.textTheme.bodyMedium : theme.textTheme.bodySmall)?.copyWith(
              color: color,
              height: 1.45,
            ),
          ),
        ),
        if (!latest) ...[
          const SizedBox(width: 10),
          Text(
            TimeOfDay.fromDateTime(group.first.at).format(context),
            style: theme.textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary),
          ),
        ],
      ],
    );
  }
}
