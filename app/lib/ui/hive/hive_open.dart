import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../desktop/platform.dart';
import '../../desktop/ui/desktop_layout_state.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agents_state.dart' show selectConversation;
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import 'hive_key.dart' show hiveConversationRoute;

/// Shows the conversation [cell] works in, or a new one with it when it has none: its Host
/// becomes the App's, its agent the chat's. It is laid over the page it was asked from
/// ([from], as that page is called), which stays as it was to come back to; a computer's
/// window shows it in its own part.
Future<void> openHiveSession(
  WidgetRef ref,
  NavigatorState navigator,
  HiveModel model,
  HiveCell cell, {
  required String from,
}) async {
  void show() {
    if (!navigator.mounted) return;
    if (isDesktop) {
      final desktopSection = ref.context.mounted ? ref.read(desktopSectionProvider.notifier) : null;
      navigator.popUntil((route) => route.isFirst);
      // 对话 is another part of a computer's window.
      desktopSection?.show(DesktopSection.chat);
    } else {
      unawaited(navigator.push(hiveConversationRoute(from)));
    }
  }

  final session = cell.session, host = model.devices[cell.device];
  if (cell.agent == 'dsh-desktop') {
    final context = ref.context;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.hiveDesktopChat)));
    return;
  }
  if (!host.direct) return;
  if (ref.read(activeHostProvider) != host.host) ref.read(activeHostProvider.notifier).select(host.host);
  final choice = ref.read(agentBackendChoiceProvider.notifier);
  final dsh = cell.agent == 'dsh';
  if (session == null) {
    await choice.select(dsh ? null : cell.agent);
    if (!ref.context.mounted) return;
    if (dsh) {
      ref.read(currentSessionProvider.notifier).select(null);
    } else {
      unawaited(ref.read(agentChatProvider.notifier).newChat());
    }
    show();
    return;
  }
  final id = session.substring(session.indexOf('/') + 1);
  final summary = host.view.sessions.where((each) => each.key == session).firstOrNull;
  if (dsh) {
    await choice.select(null);
    if (!ref.context.mounted) return;
    selectConversation(ref, id);
  } else {
    await choice.select(cell.agent);
    if (!ref.context.mounted) return;
    unawaited(
      ref
          .read(agentChatProvider.notifier)
          .resume(AgentSessionSummary(id: id, title: summary?.title ?? '', cwd: summary?.cwd ?? '')),
    );
  }
  show();
}
