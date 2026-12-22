part of 'skydive_lab_page.dart';

/// 高级选项: what is set once and forgotten, and what is only looked at when something is off.
class _MoreSheet extends ConsumerWidget {
  const _MoreSheet({required this.firstApp});

  final TextEditingController firstApp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (active: s.sessionActive, settings: s.allowSettings, context: s.uiContext, mode: s.captureMode),
      ),
    );
    final ctrl = ref.read(skydiveStateProvider.notifier);
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.82),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(l10n.skydiveOptions),
            Flexible(
              child: ScrollEdgeFade(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.only(bottom: 12 + MediaQuery.viewInsetsOf(context).bottom),
                  children: [
                    SheetGroup(
                      children: [
                        _SwitchRow(
                          switchKey: const ValueKey('skydive-allow-settings-switch'),
                          title: l10n.skydiveSettings,
                          subtitle: l10n.skydiveSettingsHint,
                          value: s.settings,
                          onChanged: ctrl.setAllowSettings,
                        ),
                        _SwitchRow(
                          switchKey: const ValueKey('skydive-ui-context-switch'),
                          title: l10n.skydiveContext,
                          subtitle: s.active ? l10n.skydiveLocked : l10n.skydiveContextHint,
                          value: s.context,
                          onChanged: s.active ? null : ctrl.setUiContext,
                        ),
                        if (s.mode == SkydiveCaptureMode.backgroundVirtual)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  l10n.skydiveInitialApp,
                                  style: text.bodyLarge?.copyWith(fontSize: 15, height: 1.4),
                                ),
                                TextField(
                                  controller: firstApp,
                                  style: text.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurface),
                                  decoration: _bareInput(
                                    context,
                                    l10n.skydiveInitialAppHint,
                                    const EdgeInsets.symmetric(vertical: 4),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SheetGroup(children: [_ProbeRow()]),
                    const _RecentActions(),
                    const _Telemetry(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProbeRow extends ConsumerWidget {
  const _ProbeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(skydiveStateProvider.select((s) => (probing: s.probing, result: s.probeResult)));
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListPageRow(
          title: l10n.skydiveTest,
          trailing: s.probing
              ? StatusChip(tone: StatusTone.busy, label: l10n.skydiveTesting)
              : FixButton(label: l10n.skydiveCheck, onPressed: ref.read(skydiveStateProvider.notifier).runProbe),
        ),
        _Reveal(
          value: s.result,
          builder: (context, result) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                StatusChip(
                  tone: result.ok ? StatusTone.ok : StatusTone.error,
                  label: result.ok ? l10n.skydivePassed : l10n.skydiveFailed,
                ),
                const SizedBox(height: 6),
                Text(
                  _detail(l10n, result),
                  style: AppType.tabular(
                    text.bodySmall!.copyWith(color: result.ok ? colors.textTertiary : colors.danger),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  static String _detail(L10n l10n, SkydiveProbeResult r) {
    if (r.ok) {
      final times = [
        if (r.handshakeMs case final ms?) l10n.skydiveHandshake(ms),
        if (r.iceMs case final ms?) 'ICE $ms ms',
        if (r.sessionCreatedMs case final ms?) l10n.skydiveReady(ms),
        if (r.rttMs case final ms?) 'RTT ${ms.toStringAsFixed(0)} ms',
      ].join(' · ');
      return [if (times.isNotEmpty) times, if (r.sessionId case final id?) 'Session $id'].join('\n');
    }
    final said = '${r.errorCode ?? ''} ${r.errorMessage ?? ''}'.toLowerCase();
    bool about(List<String> words) => words.any(said.contains);
    final hint = about(['403', 'forbidden'])
        ? l10n.skydiveHintPlan
        : about(['401', 'unauthorized'])
        ? l10n.skydiveHintAuth
        : about(['ice', 'timeout', 'udp', 'webrtc'])
        ? l10n.skydiveHintRtc
        : null;
    return ['${r.errorCode ?? 'error'} · ${r.errorMessage ?? l10n.skydiveUnknownError}', ?hint].join('\n');
  }
}

/// What it did on the phone, newest first.
class _RecentActions extends ConsumerWidget {
  const _RecentActions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.watch(skydiveStateProvider.select((s) => s.actions));
    if (actions.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final colors = DshColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kSheetGutter + 8, 12, kSheetGutter + 8, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(l10n.skydiveActions, style: groupTitleStyle(context)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${actions.length}',
                  style: AppType.tabular(text.labelLarge!.copyWith(color: colors.textDisabled)),
                ),
              ),
              TextButton(
                onPressed: feelTap(ref.read(skydiveStateProvider.notifier).clearActionLog),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, textStyle: text.labelMedium),
                child: Text(l10n.skydiveClearActions),
              ),
            ],
          ),
          for (final entry in actions)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Text(
                    [entry.at.hour, entry.at.minute, entry.at.second].map((n) => '$n'.padLeft(2, '0')).join(':'),
                    style: AppType.tabular(text.bodySmall!.copyWith(color: colors.textTertiary)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      [
                        entry.commandType,
                        if (entry.summary.isNotEmpty) entry.summary,
                        if (entry.status != 'succeeded') entry.code ?? entry.status,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall?.copyWith(
                        color: entry.status == 'succeeded'
                            ? Theme.of(context).colorScheme.onSurfaceVariant
                            : colors.danger,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The numbers behind the picture, for whoever is chasing a stutter.
class _Telemetry extends ConsumerWidget {
  const _Telemetry();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (active: s.sessionActive, t: s.telemetry, native: s.nativeStatus, error: s.lastError),
      ),
    );
    final l10n = context.l10n;
    final t = s.t;
    final sized = t.width > 0 && t.height > 0;
    final facts = [
      if (s.active && t.fps > 0) '${t.fps.toStringAsFixed(1)} fps',
      if (sized)
        '${t.width}×${t.height}'
      else if (s.native.recommendedStreamWidth > 0)
        '${s.native.recommendedStreamWidth}×${s.native.recommendedStreamHeight}',
      if (t.framesSent > 0) l10n.skydiveFrames(t.framesSent),
      if (t.rttMs case final ms?) 'RTT ${ms.toStringAsFixed(0)} ms',
      if (t.topPackage case final name? when name.isNotEmpty) l10n.skydiveForeground(name),
      if (s.error case final error? when error.isNotEmpty) error,
    ];
    if (facts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(kSheetGutter + 8, 14, kSheetGutter + 8, 0),
      child: Text(
        facts.join(' · '),
        style: AppType.tabular(
          Theme.of(context).textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary),
        ),
      ),
    );
  }
}
