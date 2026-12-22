part of 'skydive_lab_page.dart';

/// How fast and how hard it thinks, on one line where it fits.
class _PaceCard extends ConsumerWidget {
  const _PaceCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select((s) => (speed: s.speed, reasoning: s.reasoning, active: s.sessionActive)),
    );
    final ctrl = ref.read(skydiveStateProvider.notifier);
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final speeds = [
      PillSegment(SkydiveSpeed.standard, l10n.skydiveStandard),
      PillSegment(SkydiveSpeed.ultrafast, l10n.skydiveFast),
    ];
    final depths = [
      PillSegment(SkydiveReasoning.low, l10n.skydiveLow),
      PillSegment(SkydiveReasoning.medium, l10n.skydiveMedium),
      PillSegment(SkydiveReasoning.high, l10n.skydiveHigh),
    ];
    return ListPageCard(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final style = text.bodyMedium;
                  double widest(String label) {
                    final painter = TextPainter(
                      text: TextSpan(text: label, style: style),
                      textDirection: TextDirection.ltr,
                      textScaler: MediaQuery.textScalerOf(context),
                    )..layout();
                    final width = painter.width;
                    painter.dispose();
                    return width;
                  }

                  // Each segment may sit a little closer to its neighbour than in a pill on its own.
                  double pill(List<String> labels) => SegmentedPill.naturalWidth(context, labels) - labels.length * 12;
                  final speed = widest(l10n.skydiveSpeed);
                  final depth = widest(l10n.skydiveReasoning);
                  final speedPill = pill([for (final s in speeds) s.label]);
                  final depthPill = pill([for (final s in depths) s.label]);
                  final fast = SegmentedPill<SkydiveSpeed>(
                    key: const ValueKey('skydive-speed-pill'),
                    segments: speeds,
                    selected: s.speed,
                    onChanged: s.active ? null : ctrl.setSpeed,
                  );
                  final deep = SegmentedPill<SkydiveReasoning>(
                    key: const ValueKey('skydive-reasoning-pill'),
                    segments: depths,
                    selected: s.reasoning,
                    onChanged: s.active ? null : ctrl.setReasoning,
                  );
                  if (speed + speedPill + depth + depthPill + 2 * 8 + 16 <= constraints.maxWidth) {
                    return Row(
                      children: [
                        Text(l10n.skydiveSpeed, style: style),
                        const SizedBox(width: 8),
                        Expanded(flex: speedPill.round(), child: fast),
                        const SizedBox(width: 16),
                        Text(l10n.skydiveReasoning, style: style),
                        const SizedBox(width: 8),
                        Expanded(flex: depthPill.round(), child: deep),
                      ],
                    );
                  }
                  final label = math.max(speed, depth) + 1;
                  return Column(
                    children: [
                      for (final (title, control) in [
                        (l10n.skydiveSpeed, fast as Widget),
                        (l10n.skydiveReasoning, deep),
                      ])
                        Padding(
                          padding: EdgeInsets.only(top: identical(control, deep) ? 8 : 0),
                          child: Row(
                            children: [
                              SizedBox(
                                width: label,
                                child: Text(title, style: style),
                              ),
                              const SizedBox(width: 12),
                              Expanded(child: control),
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
              ExpandReveal(
                open: s.speed == SkydiveSpeed.ultrafast,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    l10n.skydiveCost,
                    style: text.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The rest of it: one row each, with whose account it runs on.
class _SettingsRows extends ConsumerWidget {
  const _SettingsRows({required this.onAccount, required this.onMore});

  final VoidCallback onAccount;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          prefer: s.useAsExperimentalChannel,
          active: s.sessionActive,
          voice: s.voiceEnabled || s.activeVoiceEnabled,
          playback: s.voicePlayback,
          account: s.credentials,
          authBusy: s.authBusy,
          // Only while a sign-in is under way: what it is waiting for, or what went wrong.
          login: s.pendingSession == null ? null : s.authNotice,
        ),
      ),
    );
    final ctrl = ref.read(skydiveStateProvider.notifier);
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final account = s.account;
    final free = account != null && !account.isPaidPlan;
    return ListPageCard(
      children: [
        ExpandReveal(
          open: s.voice,
          child: _SwitchRow(
            switchKey: const ValueKey('skydive-voice-playback-switch'),
            title: l10n.skydivePlayback,
            value: s.playback,
            onChanged: s.active ? null : ctrl.setVoicePlayback,
          ),
        ),
        _SwitchRow(
          switchKey: const ValueKey('skydive-experimental-switch'),
          title: l10n.skydiveExperiment,
          value: s.prefer,
          onChanged: ctrl.setUseAsExperimentalChannel,
        ),
        if (account != null)
          ListPageRow(
            key: const ValueKey('skydive-account-row'),
            title: account.email ?? l10n.skydiveAccountId(account.accountId),
            subtitle: s.login ?? (free ? l10n.skydiveFree : null),
            subtitleColor: free && s.login == null ? colors.warning : null,
            subtitleMaxLines: 2,
            meta: account.isExpired() ? l10n.skydiveExpiring : _planName(account.planLabel),
            metaColor: account.isExpired() ? colors.warning : null,
            onTap: s.authBusy ? null : onAccount,
          ),
        ListPageRow(key: const ValueKey('skydive-more-row'), title: l10n.skydiveOptions, onTap: onMore),
      ],
    );
  }
}

/// 'plus' is how the token has it; Plus is how it is sold.
String _planName(String plan) => plan.isEmpty ? plan : '${plan[0].toUpperCase()}${plan.substring(1)}';

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.switchKey,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final Key switchKey;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: ListPageRow(
      title: title,
      subtitle: subtitle,
      subtitleMaxLines: 4,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      trailing: Switch(key: switchKey, value: value, onChanged: feelToggle(onChanged)),
    ),
  );
}
