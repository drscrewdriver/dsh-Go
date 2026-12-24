import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../feel/feel.dart';
import '../../../l10n/l10n.dart';
import '../../../performance/refresh_rate.dart';
import '../../../state/phone_overlay_prefs.dart';
import '../../../state/phone_state.dart';
import '../../../state/skydive_state.dart';
import '../../common/app_sheet.dart';
import '../../common/brief_notice.dart';
import '../../common/capsule_chip.dart';
import '../../common/edge_fade.dart';
import '../../common/expand_reveal.dart';
import '../../common/fade_in.dart';
import '../../common/fluid_bits.dart';
import '../../common/list_page_row.dart';
import '../../common/pressable.dart';
import '../../common/scroll_edge_fade.dart';
import '../../common/segmented_pill.dart';
import '../../common/smooth_size.dart';
import '../../common/status_chip.dart';
import '../../common/text_shimmer.dart';
import '../../shell/page_frame.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../dnd_mode_page.dart';
import '../phone_widgets.dart';

part 'skydive_background.dart';
part 'skydive_feedback_card.dart';
part 'skydive_more_sheet.dart';
part 'skydive_permissions.dart';
part 'skydive_screen_sketch.dart';
part 'skydive_session_card.dart';
part 'skydive_session_keys.dart';
part 'skydive_settings_rows.dart';
part 'skydive_sheets.dart';
part 'skydive_transcript.dart';

/// Skydive: hand ChatGPT a screen, say what to do, and watch it work.
///
/// One card does the job (say it, start it, follow it, stop it); how it behaves and what it
/// shows on screen sit below, and what is rarely touched is behind 高级选项.
class SkydiveLabPage extends ConsumerStatefulWidget {
  const SkydiveLabPage({super.key});

  @override
  ConsumerState<SkydiveLabPage> createState() => _SkydiveLabPageState();
}

class _SkydiveLabPageState extends ConsumerState<SkydiveLabPage> {
  final _task = TextEditingController();
  final _taskFocus = FocusNode();
  MapEntry<String, String>? _firstApp;
  final _followUp = TextEditingController();
  final _mainKey = GlobalKey();
  late final AppLifecycleListener _lifecycle;

  bool _stopping = false;

  /// The card's own stop key has scrolled under the bar, which then carries one.
  bool _mainKeyGone = false;

  SkydiveController get _ctrl => ref.read(skydiveStateProvider.notifier);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refreshAll);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_refreshAll()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _task.dispose();
    _taskFocus.dispose();
    _followUp.dispose();
    super.dispose();
  }

  Future<void> _refreshAll() async {
    if (!mounted) return;
    await Future.wait([_ctrl.refreshStatus(), ref.read(phoneProvider.notifier).refreshStatus()]);
  }

  // ── Account ──

  Future<void> _signIn() async {
    final login = await _ctrl.startBrowserLogin();
    // Nothing opened: hand over the link to open by hand.
    if (mounted && !login.browserLaunched) await _pasteCallback();
  }

  Future<void> _pasteCallback() async {
    final session = _ctrl.ensurePendingSession();
    final url = await showAppSheet<String>(
      context,
      isScrollControlled: true,
      builder: (_) => _PasteCallbackSheet(authorizeUrl: session.authorizeUrl),
    );
    if (url == null || !mounted) return;
    final ok = await _ctrl.completeManualCallback(url);
    if (mounted && !ok) {
      showBriefNotice(context, ref.read(skydiveStateProvider).authNotice ?? context.l10n.skydiveLoginFailed);
    }
  }

  Future<void> _manageAccount() async {
    final action = await showAppSheet<_AccountAction>(context, builder: (_) => const _AccountSheet());
    if (!mounted || action == null) return;
    switch (action) {
      case _AccountAction.signIn:
        await _signIn();
      case _AccountAction.paste:
        await _pasteCallback();
      case _AccountAction.copy:
        await Clipboard.setData(ClipboardData(text: _ctrl.ensurePendingSession().authorizeUrl));
        if (mounted) showBriefNotice(context, context.l10n.skydiveCopySuccess);
      case _AccountAction.signOut:
        await _ctrl.logout();
        if (mounted) showBriefNotice(context, context.l10n.skydiveLoggedOut);
    }
  }

  // ── Session ──

  Future<void> _pickMode() async {
    final mode = await showAppSheet<SkydiveCaptureMode>(context, builder: (_) => const _ModeSheet());
    if (mode != null) await _ctrl.setCaptureMode(mode);
  }

  Future<void> _toggleVoice(bool on) async {
    final permission = await _ctrl.setVoiceEnabled(on);
    // A blocked microphone gets a line on the card, with the way to fix it.
    if (mounted && on && permission == VoicePermission.denied) {
      showBriefNotice(context, context.l10n.skydiveMicDenied);
    }
  }

  Future<void> _pickFirstApp() async {
    final selected = await showAppSheet<MapEntry<String, String>>(
      context,
      isScrollControlled: true,
      builder: (_) => const _BackgroundAppSheet(),
    );
    if (mounted && selected != null) setState(() => _firstApp = selected);
  }

  Future<void> _start() async {
    final s = ref.read(skydiveStateProvider);
    if (_task.text.trim().isEmpty && !s.voiceEnabled) return _taskFocus.requestFocus();
    _taskFocus.unfocus();
    if (s.captureMode == SkydiveCaptureMode.backgroundVirtual && _firstApp == null) {
      await _pickFirstApp();
      if (!mounted || _firstApp == null) return;
    }
    // Default voice is a preference, not permission to record when the page opens.
    if (s.voiceEnabled && !s.nativeStatus.micPermissionGranted) {
      await _toggleVoice(true);
      if (!mounted || !ref.read(skydiveStateProvider).voiceEnabled) return;
    }
    _followUp.clear();
    await _ctrl.startSession(
      prompt: _task.text,
      initialPackage: ref.read(skydiveStateProvider).captureMode == SkydiveCaptureMode.backgroundVirtual
          ? _firstApp?.key
          : null,
    );
  }

  Future<void> _stop() async {
    setState(() => _stopping = true);
    try {
      final stopped = await _ctrl.stopSession();
      if (mounted && !stopped) {
        showBriefNotice(
          context,
          _sessionError(context.l10n, ref.read(skydiveStateProvider).lastError ?? 'skydive_stop_failed'),
        );
      }
    } finally {
      if (mounted) setState(() => _stopping = false);
    }
  }

  bool _onScroll(ScrollUpdateNotification event) {
    if (event.metrics.axis == Axis.vertical) WidgetsBinding.instance.addPostFrameCallback((_) => _findMainKey());
    return false;
  }

  /// Once the scroll is laid out: is the card's key still below the bar?
  void _findMainKey() {
    if (!mounted) return;
    final box = _mainKey.currentContext?.findRenderObject() as RenderBox?;
    final bar = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final gone = box == null || box.localToGlobal(box.size.bottomCenter(Offset.zero)).dy < bar;
    if (gone != _mainKeyGone) setState(() => _mainKeyGone = gone);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final active = ref.watch(skydiveStateProvider.select((s) => s.sessionActive));
    if (!active) ref.watch(phoneSettingsObservingProvider);
    ref.listen(skydiveStateProvider.select((s) => s.loaded && s.credentials != null), (before, signedIn) {
      if (before == false && signedIn && ref.read(skydiveStateProvider).authNotice != null) {
        showBriefNotice(context, l10n.skydiveLoginOk);
      }
    });

    final sections = [
      _SessionCard(
        task: _task,
        taskFocus: _taskFocus,
        followUp: _followUp,
        mainKey: _mainKey,
        stopping: _stopping,
        onSignIn: _signIn,
        onPasteCallback: _pasteCallback,
        onPickMode: _pickMode,
        firstApp: _firstApp?.value,
        onPickFirstApp: _pickFirstApp,
        onVoice: _toggleVoice,
        onStart: _start,
        onStop: _stop,
      ),
      const _PermissionsCard(),
      const _PaceCard(),
      const _FeedbackCard(),
      _SettingsRows(
        onAccount: _manageAccount,
        onMore: () => unawaited(
          showAppSheet<void>(context, isScrollControlled: true, builder: (_) => const _MoreSheet()),
        ),
      ),
    ];
    final pinned = active && _mainKeyGone;
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: _onScroll,
      child: AppPage(
        title: l10n.skydiveTitle,
        showLargeTitle: false,
        actions: [
          AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.standard),
            reverseDuration: AppMotion.of(context, AppMotion.quick),
            switchInCurve: AppMotion.enter,
            switchOutCurve: AppMotion.exit,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(scale: Tween(begin: 0.94, end: 1.0).animate(animation), child: child),
            ),
            child: pinned
                ? _MainKey(
                    key: const ValueKey('skydive-stop-pinned'),
                    action: _stopping ? _MainAction.stopping : _MainAction.stop,
                    onTap: _stop,
                  )
                : const SizedBox.shrink(),
          ),
        ],
        slivers: [
          SliverList.list(
            children: [
              const SizedBox(height: 4),
              for (final (i, section) in sections.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: FadeSlideIn(index: i, child: section),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String _sessionError(L10n l10n, String error) => switch (error.split(':').first) {
  'appNotFound' => l10n.skydiveAppMissing,
  'launchNotVisible' || 'launchDenied' || 'launchCancelled' => l10n.skydiveAppLaunchFailed,
  'forbidden' => l10n.skydiveHintForbidden,
  'skydive_send_failed' => l10n.skydiveSendFailed,
  'skydive_stop_failed' => l10n.skydiveStopFailed,
  'skydive_handoff_failed' => l10n.skydiveHandoffFailed,
  // 'webrtc_failed: …' — the code is for the diagnostics.
  _ => error.replaceFirst(RegExp(r'^[a-z0-9_]+: (?=.)'), ''),
};

String _modeName(L10n l10n, SkydiveCaptureMode mode) => switch (mode) {
  SkydiveCaptureMode.backgroundVirtual => l10n.skydiveBackground,
  SkydiveCaptureMode.mainPrivileged => l10n.skydivePrivileged,
  SkydiveCaptureMode.mainA11y => l10n.skydiveAccessibility,
};

/// Whether the way in that [mode] needs is there.
bool _modeReady(SkydiveCaptureMode mode, SkydiveNativeStatus native, PhoneStatus phone) => switch (mode) {
  SkydiveCaptureMode.mainA11y => phone.ready ? phone.a11y.serviceConnected : native.a11yConnected,
  _ => phone.ready ? phone.background.effectiveReady : native.privilegedReady,
};

/// A few words giving way to others in the same place: the old are gone before the new are
/// legible, so two sentences that share a beginning never blur into each other.
class _WordSwap extends StatelessWidget {
  const _WordSwap({required this.value, required this.child, this.alignment = AlignmentDirectional.centerStart});

  final Object value;
  final AlignmentGeometry alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: AppMotion.of(context, AppMotion.standard),
    reverseDuration: AppMotion.of(context, AppMotion.press),
    switchInCurve: const Interval(0.3, 1, curve: Curves.easeOut),
    // The old words stay where they stood; only the new ones set the size.
    layoutBuilder: (current, previous) => Stack(
      clipBehavior: Clip.none,
      children: [
        for (final old in previous)
          Positioned.fill(
            child: OverflowBox(
              alignment: alignment,
              minWidth: 0,
              minHeight: 0,
              maxHeight: double.infinity,
              child: ExcludeSemantics(child: old),
            ),
          ),
        ?current,
      ],
    ),
    child: KeyedSubtree(key: ValueKey(value), child: child),
  );
}

/// Shows [builder]'s last value while it closes, so what leaves is still readable as it goes.
class _Reveal<T extends Object> extends StatefulWidget {
  const _Reveal({required this.value, required this.builder});

  final T? value;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<_Reveal<T>> createState() => _RevealState<T>();
}

class _RevealState<T extends Object> extends State<_Reveal<T>> {
  late T? _last = widget.value;

  @override
  void didUpdateWidget(_Reveal<T> old) {
    super.didUpdateWidget(old);
    _last = widget.value ?? _last;
  }

  @override
  Widget build(BuildContext context) => ExpandReveal(
    open: widget.value != null,
    child: IgnorePointer(
      ignoring: widget.value == null,
      child: _last == null ? const SizedBox.shrink() : widget.builder(context, _last!),
    ),
  );
}
