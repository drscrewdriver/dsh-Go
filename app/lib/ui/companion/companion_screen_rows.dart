// 陪你看屏幕 in her settings: whether she is watching, and what of it she keeps.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../companion/companion_memory.dart';
import '../../companion/companion_screen_observer.dart' show CompanionScreenObserver;
import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart';
import '../theme/app_icons.dart';

/// When a 先别吵 still running ends, from the native mirror.
DateTime? companionScreenMutedUntil(Map<String, Object?> state) {
  final until = (state['muted_until_ms'] as num? ?? 0).toInt();
  return until > DateTime.now().millisecondsSinceEpoch ? DateTime.fromMillisecondsSinceEpoch(until) : null;
}

String companionClockText(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';

/// The room's 陪你看屏幕 row: whether she's watching right now, and if not, why.
class CompanionScreenRow extends StatefulWidget {
  const CompanionScreenRow({super.key, required this.screen, required this.around, required this.onTap});

  final CompanionScreenObserver screen;

  /// 她一直在 is on and running; she watches only then.
  final bool around;
  final VoidCallback onTap;

  @override
  State<CompanionScreenRow> createState() => _CompanionScreenRowState();
}

class _CompanionScreenRowState extends State<CompanionScreenRow> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.screen.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ValueListenableBuilder<Map<String, Object?>>(
      valueListenable: widget.screen.state,
      builder: (context, state, _) {
        final mutedUntil = companionScreenMutedUntil(state);
        final String status;
        if (state['enabled'] != true) {
          status = l10n.companionScreenStatusOff;
        } else if (!widget.around) {
          status = l10n.companionScreenStatusAway;
        } else if (mutedUntil != null) {
          status = l10n.companionScreenMuted(companionClockText(mutedUntil));
        } else if (state['accessibility'] != true && state['projection_active'] != true) {
          status = l10n.companionScreenStatusBlind;
        } else {
          status = l10n.companionScreenStatusWatching(switch (state['frequency']) {
            'quiet' => l10n.companionScreenQuiet,
            'chatty' => l10n.companionScreenChatty,
            'live' => l10n.companionScreenLive,
            _ => l10n.companionScreenNormal,
          });
        }
        return SettingsTile(
          tinted: false,
          icon: AppIcons.preview,
          title: l10n.companionScreen,
          subtitle: status,
          onTap: widget.onTap,
        );
      },
    );
  }
}

/// 看屏时的事也记住. A choice that could not be saved is said here, in the
/// sheet (a page snackbar would sit under it), and only the latest change
/// decides what it says. The choice itself already holds for this run.
class CompanionScreenMemorySwitch extends StatefulWidget {
  const CompanionScreenMemorySwitch(this.owner, {super.key});

  final CompanionMemoryOwner owner;

  @override
  State<CompanionScreenMemorySwitch> createState() => _CompanionScreenMemorySwitchState();
}

class _CompanionScreenMemorySwitchState extends State<CompanionScreenMemorySwitch> {
  bool _notSaved = false;
  int _attempt = 0;

  Future<void> _change(bool on) async {
    final attempt = ++_attempt;
    var saved = true;
    try {
      await widget.owner.setScreenMemoryEnabled(on);
    } on Object {
      saved = false;
    }
    if (mounted && attempt == _attempt) setState(() => _notSaved = !saved);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.owner,
    builder: (context, _) => SettingsSwitchTile(
      tinted: false,
      title: context.l10n.companionScreenMemory,
      subtitle: _notSaved ? context.l10n.companionScreenMemoryNotSaved : context.l10n.companionScreenMemoryHint,
      value: widget.owner.screenMemoryEnabled,
      onChanged: (on) => unawaited(_change(on)),
    ),
  );
}
