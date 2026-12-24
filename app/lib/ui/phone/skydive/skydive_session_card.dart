part of 'skydive_lab_page.dart';

/// The whole of a session: what to do, the key that starts and stops it, and everything it says
/// or asks along the way. Starting grows this card from where it is; nothing is swapped out.
class _SessionCard extends ConsumerWidget {
  const _SessionCard({
    required this.task,
    required this.taskFocus,
    required this.followUp,
    required this.mainKey,
    required this.stopping,
    required this.onSignIn,
    required this.onPasteCallback,
    required this.onPickMode,
    required this.firstApp,
    required this.onPickFirstApp,
    required this.onVoice,
    required this.onStart,
    required this.onStop,
  });

  final TextEditingController task;
  final FocusNode taskFocus;
  final TextEditingController followUp;
  final GlobalKey mainKey;
  final bool stopping;
  final VoidCallback onSignIn;
  final VoidCallback onPasteCallback;
  final VoidCallback onPickMode;
  final String? firstApp;
  final VoidCallback onPickFirstApp;
  final ValueChanged<bool> onVoice;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          active: s.sessionActive,
          signedIn: s.credentials != null,
          authBusy: s.authBusy,
          voice: s.voiceEnabled,
          mode: s.captureMode,
          native: s.nativeStatus,
          micBlocked: s.micPermissionBlocked,
          error: s.lastError,
          stop: s.lastStopReason,
        ),
      ),
    );
    final phone = ref.watch(phoneProvider.select((s) => s.status));
    final l10n = context.l10n;
    final ready = _modeReady(s.mode, s.native, phone);
    final idle = !s.active;

    final setup = Row(
      key: const ValueKey('setup'),
      children: [
        Flexible(
          child: _ModeKey(mode: s.mode, onTap: onPickMode),
        ),
        const SizedBox(width: 2),
        _RoundToggle(
          key: const ValueKey('skydive-voice-switch'),
          icon: AppIcons.voice,
          label: l10n.skydiveVoice,
          on: s.voice,
          onChanged: onVoice,
        ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListPageCard(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ExpandReveal(open: s.active, child: const _SessionHeader()),
                  if (s.active && s.mode == SkydiveCaptureMode.backgroundVirtual) const _BackgroundPreview(),
                  const _SessionMessages(),
                  const _Attention(),
                  _Reveal(
                    value: s.error == null || s.error!.isEmpty ? null : _sessionError(l10n, s.error!),
                    builder: (context, error) => _Remark(error, color: DshColors.of(context).danger),
                  ),
                  _Reveal(
                    value: idle && (s.error ?? '').isEmpty ? _oddStop(s.stop) : null,
                    builder: (context, reason) => _Remark(l10n.skydiveLastStop(reason)),
                  ),
                  ExpandReveal(
                    open: idle,
                    child: _Composer(controller: task, focus: taskFocus, voice: s.voice),
                  ),
                  if (idle && s.mode == SkydiveCaptureMode.backgroundVirtual)
                    ListPageRow(
                      key: const ValueKey('skydive-first-app'),
                      title: l10n.skydiveInitialApp,
                      subtitle: firstApp ?? l10n.skydivePickApp,
                      onTap: onPickFirstApp,
                    ),
                  _Reveal(
                    value: idle && !ready ? s.mode : null,
                    builder: (context, mode) => mode == SkydiveCaptureMode.mainA11y
                        ? _FixLine(
                            text: phone.a11y.enabled ? l10n.skydiveAccessDisconnected : l10n.skydiveNeedsAccess,
                            action: l10n.skydiveEnable,
                            onTap: () => unawaited(ref.read(phoneProvider.notifier).openAccessibilitySettings()),
                          )
                        : _FixLine(
                            text: l10n.skydiveNeedsChannel,
                            action: l10n.skydiveConnect,
                            onTap: () => unawaited(
                              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PhoneDndPage())),
                            ),
                          ),
                  ),
                  _Reveal(
                    value: idle && s.micBlocked ? l10n.skydiveMicBlocked : null,
                    builder: (context, text) => _FixLine(
                      text: text,
                      action: l10n.skydiveOpenSettings,
                      onTap: ref.read(skydiveStateProvider.notifier).openVoiceSettings,
                    ),
                  ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: AnimatedSwitcher(
                          duration: AppMotion.of(context, AppMotion.standard),
                          reverseDuration: AppMotion.of(context, AppMotion.quick),
                          switchInCurve: AppMotion.enter,
                          switchOutCurve: AppMotion.exit,
                          layoutBuilder: (current, previous) => Stack(
                            alignment: AlignmentDirectional.bottomStart,
                            children: [
                              for (final old in previous) ExcludeSemantics(child: IgnorePointer(child: old)),
                              ?current,
                            ],
                          ),
                          child: s.active ? _FollowUp(controller: followUp) : setup,
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder(
                        valueListenable: task,
                        builder: (context, value, _) => _MainKey(
                          key: mainKey,
                          voice: s.voice,
                          action: s.active
                              ? (stopping ? _MainAction.stopping : _MainAction.stop)
                              : s.signedIn
                              ? _MainAction.start
                              : s.authBusy
                              ? _MainAction.signingIn
                              : _MainAction.signIn,
                          ready: s.voice || value.text.trim().isNotEmpty,
                          onTap: s.active
                              ? onStop
                              : s.signedIn
                              ? onStart
                              : onSignIn,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        _Footnote(onPasteCallback: onPasteCallback),
      ],
    );
  }

  /// Why it stopped, unless that was the person's own doing.
  static String? _oddStop(String? reason) => switch (reason) {
    null || '' || 'user_stopped' || 'hangup' || 'computer_stop' || 'stopped' || 'handoff_to_main' => null,
    _ => reason,
  };
}

/// What it is doing, where, and whether it hears and is heard.
class _SessionHeader extends ConsumerWidget {
  const _SessionHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          phase: s.phase,
          asking: s.pendingConfirm != null,
          mode: s.captureMode,
          voice: s.activeVoiceEnabled,
          mic: s.micMuted,
          speaker: s.speakerMuted,
        ),
      ),
    );
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final (tone, label) = switch (s.phase) {
      'starting' || 'connecting' => (StatusTone.busy, l10n.skydiveConnecting),
      'reconnecting' => (StatusTone.warn, l10n.skydiveReconnecting),
      'paused_safety' => (StatusTone.warn, l10n.skydivePaused),
      'stopping' => (StatusTone.busy, l10n.commonStopping),
      'streaming' when s.asking => (StatusTone.warn, l10n.skydiveApproval),
      'streaming' => (StatusTone.ok, l10n.commonRunning),
      _ => (StatusTone.idle, l10n.commonStopped),
    };
    final waiting = s.phase == 'starting' || s.phase == 'connecting' || s.phase == 'reconnecting';
    final ctrl = ref.read(skydiveStateProvider.notifier);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _keyHeight),
      child: Row(
        children: [
          AnimatedStatusDot(tone: tone, size: 8),
          const SizedBox(width: 8),
          _WordSwap(
            value: label,
            child: TextShimmer(label, active: waiting, exclusive: true, style: theme.textTheme.titleSmall),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _modeName(l10n, s.mode),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ),
          if (s.voice) ...[
            _RoundToggle(
              key: const ValueKey('skydive-mic-mute-button'),
              icon: AppIcons.voice,
              label: l10n.skydiveMic,
              strike: true,
              on: !s.mic,
              onChanged: (on) => unawaited(ctrl.setMicMuted(!on)),
            ),
            const SizedBox(width: 6),
            _RoundToggle(
              key: const ValueKey('skydive-speaker-mute-button'),
              icon: AppIcons.readAloud,
              label: l10n.skydiveSpeaker,
              strike: true,
              on: !s.speaker,
              onChanged: (on) => unawaited(ctrl.setSpeakerMuted(!on)),
            ),
          ],
        ],
      ),
    );
  }
}

/// What it stopped for: an answer it needs, something it was kept from, the line dropping, and
/// the small things there are to do meanwhile.
class _Attention extends ConsumerWidget {
  const _Attention();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          active: s.sessionActive,
          confirm: s.pendingConfirm,
          safety: s.safetyAlert,
          reconnect: s.reconnectNotice,
          speaking: s.sessionActive && s.activeVoiceEnabled,
          marks: s.drawingCount,
        ),
      ),
    );
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    final colors = DshColors.of(context);
    final ctrl = ref.read(skydiveStateProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Reveal(
          value: s.reconnect == null || s.reconnect!.isEmpty ? null : s.reconnect,
          builder: (context, notice) => _Remark(notice),
        ),
        _Reveal(
          value: s.safety,
          builder: (context, alert) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!alert.paused) Text(l10n.skydiveBlocked, style: text.labelMedium?.copyWith(color: colors.warning)),
                Text(alert.reason.isEmpty ? alert.code : alert.reason, style: text.bodyMedium),
                if (alert.packageName case final name? when name.isNotEmpty)
                  Text(name, style: text.bodySmall?.copyWith(color: colors.textTertiary)),
                if (s.active && alert.canHandoff) ...[
                  const SizedBox(height: 10),
                  _WideKey(label: l10n.skydiveHandoff, filled: true, onTap: () => unawaited(ctrl.handoffToMain())),
                ],
              ],
            ),
          ),
        ),
        _Reveal(
          value: s.confirm,
          builder: (context, confirm) => Semantics(
            key: const ValueKey('skydive-confirm-card'),
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(confirm.prompt, style: text.bodyLarge?.copyWith(fontSize: 15, height: 1.5)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        flex: 10,
                        child: _WideKey(
                          key: const ValueKey('skydive-confirm-deny'),
                          label: l10n.skydiveDeny,
                          onTap: () => unawaited(ctrl.resolveConfirm(false, commandId: confirm.commandId)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 17,
                        child: _WideKey(
                          key: const ValueKey('skydive-confirm-allow'),
                          label: l10n.skydiveApprove,
                          filled: true,
                          onTap: () => unawaited(ctrl.resolveConfirm(true, commandId: confirm.commandId)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        ExpandReveal(
          open: s.speaking || s.marks > 0,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (s.speaking)
                  CapsuleChoiceChip(
                    key: const ValueKey('skydive-audio-clear-button'),
                    label: l10n.skydiveInterrupt,
                    selected: false,
                    onSelected: () => unawaited(ctrl.sendAudioClear()),
                  ),
                if (s.marks > 0)
                  FluidFadeIn(
                    child: CapsuleChoiceChip(
                      key: const ValueKey('skydive-clear-annotations-button'),
                      label: l10n.skydiveClearDrawings(s.marks),
                      selected: false,
                      onSelected: () => unawaited(ctrl.clearAnnotations()),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Half of an answer, or all of one.
class _WideKey extends StatelessWidget {
  const _WideKey({super.key, required this.label, required this.onTap, this.filled = false});

  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Pressable(
      child: FilledButton(
        onPressed: feelTap(onTap),
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          elevation: 0,
          minimumSize: const Size(0, _keyHeight),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: filled ? null : _keyFill(context),
          foregroundColor: filled ? null : scheme.onSurface,
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

class _Remark extends StatelessWidget {
  const _Remark(this.text, {this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color ?? DshColors.of(context).textTertiary),
    ),
  );
}

InputDecoration _bareInput(BuildContext context, String hint, EdgeInsets padding) => InputDecoration(
  filled: false,
  hintText: hint,
  hintMaxLines: 1,
  hintStyle: TextStyle(color: DshColors.of(context).textTertiary),
  border: InputBorder.none,
  enabledBorder: InputBorder.none,
  focusedBorder: InputBorder.none,
  isDense: true,
  contentPadding: padding,
);

/// The card is the text field; three things to try sit under it.
class _Composer extends StatelessWidget {
  const _Composer({required this.controller, required this.focus, required this.voice});

  final TextEditingController controller;
  final FocusNode focus;
  final bool voice;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prompts = [
      (l10n.skydivePromptBattery, l10n.skydivePromptBattery),
      (l10n.skydiveBrowser, l10n.skydivePromptBrowser),
      (l10n.skydiveVersion, l10n.skydivePromptVersion),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: controller,
          focusNode: focus,
          minLines: 2,
          maxLines: 5,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.5),
          decoration: _bareInput(
            context,
            voice ? l10n.skydiveVoiceHintText : l10n.skydiveTaskHint,
            const EdgeInsets.only(top: 6, bottom: 8),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: controller,
          builder: (context, value, _) => HorizontalEdgeFade(
            child: SingleChildScrollView(
              key: const ValueKey('skydive-prompt-strip'),
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final (i, (label, prompt)) in prompts.indexed) ...[
                    if (i > 0) const SizedBox(width: 6),
                    CapsuleChoiceChip(
                      label: label,
                      selected: value.text == prompt,
                      onSelected: () => controller.value = TextEditingValue(
                        text: prompt,
                        selection: TextSelection.collapsed(offset: prompt.length),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// Says one more thing while it works. The draft waits for the connection, and survives a send
/// that didn't go through.
class _FollowUp extends ConsumerStatefulWidget {
  const _FollowUp({required this.controller});

  final TextEditingController controller;

  @override
  ConsumerState<_FollowUp> createState() => _FollowUpState();
}

class _FollowUpState extends ConsumerState<_FollowUp> {
  bool _sending = false;

  Future<void> _send() async {
    final draft = widget.controller.text;
    setState(() => _sending = true);
    try {
      final sent = await ref.read(skydiveStateProvider.notifier).sendInstruction(draft.trim());
      if (sent && mounted && widget.controller.text == draft) widget.controller.clear();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final phase = ref.watch(skydiveStateProvider.select((s) => s.phase));
    final paused = phase == 'paused_safety';
    final ready = paused || phase == 'streaming';
    return ValueListenableBuilder(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        final send = ready && !_sending && value.text.trim().isNotEmpty ? () => unawaited(_send()) : null;
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: _keyFill(context),
            shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(_keyHeight / 2))),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => send?.call(),
                  style: Theme.of(context).textTheme.bodyMedium,
                  decoration: _bareInput(
                    context,
                    paused
                        ? l10n.skydiveResume
                        : ready
                        ? l10n.skydiveFollowUp
                        : l10n.skydiveDraft,
                    const EdgeInsets.fromLTRB(16, 11, 4, 11),
                  ),
                ),
              ),
              // Nothing to send, no key: it grows out of the end of the field with the first letter.
              AnimatedScale(
                scale: value.text.trim().isEmpty ? 0.6 : 1,
                duration: AppMotion.of(context, AppMotion.standard),
                curve: AppMotion.enter,
                child: AnimatedOpacity(
                  opacity: value.text.trim().isEmpty ? 0 : 1,
                  duration: AppMotion.of(context, AppMotion.quick),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Pressable(
                      enabled: send != null,
                      child: IconButton.filled(
                        key: const ValueKey('skydive-send'),
                        tooltip: l10n.commonSend,
                        onPressed: feelTap(send, Haptic.send),
                        style: IconButton.styleFrom(
                          fixedSize: const Size.square(_keyHeight - 8),
                          minimumSize: Size.zero,
                          padding: EdgeInsets.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          disabledBackgroundColor: scheme.onSurface.withValues(alpha: 0.08),
                        ),
                        icon: const Icon(AppIcons.send, size: 18),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Under the card, the one thing that has to be known: what is shared, and with whom.
class _Footnote extends ConsumerWidget {
  const _Footnote({required this.onPasteCallback});

  final VoidCallback onPasteCallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(
      skydiveStateProvider.select(
        (s) => (
          active: s.sessionActive,
          signedIn: s.credentials != null,
          voice: s.voiceEnabled,
          live: s.activeVoiceEnabled && !s.micMuted,
          listening: s.callbackListening,
          notice: s.pendingSession == null ? null : s.authNotice,
        ),
      ),
    );
    final l10n = context.l10n;
    final signsIn = !s.signedIn && !s.active;
    final text = s.active
        ? (s.live ? l10n.skydiveVoiceSharing : l10n.skydiveSharing)
        : signsIn
        ? (s.listening ? l10n.skydiveLoginWaiting : s.notice ?? l10n.skydiveLoginHint)
        : (s.voice ? l10n.skydiveVoiceSubtitle : l10n.skydiveSubtitle);
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary);
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 0),
      child: Column(
        children: [
          Semantics(
            liveRegion: true,
            child: _WordSwap(
              value: text,
              child: SizedBox(
                width: double.infinity,
                child: TextShimmer(
                  text,
                  active: signsIn && s.listening,
                  exclusive: true,
                  textAlign: TextAlign.center,
                  style: style,
                ),
              ),
            ),
          ),
          ExpandReveal(
            open: signsIn,
            child: Center(
              child: TextButton(
                onPressed: feelTap(onPasteCallback),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  textStyle: Theme.of(context).textTheme.labelMedium,
                ),
                child: Text(l10n.skydivePasteCallback),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
