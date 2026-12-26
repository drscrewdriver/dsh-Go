import 'dart:convert';

import 'package:dsh_app/state/bots_state.dart';
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/pseudo_workspace.dart';
import 'package:dsh_app/state/session_attention_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SessionSummary _row(String id, {required DateTime updated, bool running = false}) => SessionSummary(
  sessionId: id,
  updatedAt: updated,
  running: running,
  blank: false,
  agentAvailable: true,
  projections: SessionProjections(1, {'title': id}),
);

class _ReadyWorkspaces extends WorkspacesController {
  @override
  WorkspacesState build() => const WorkspacesState(status: WorkspacesStatus.ready);
}

class _FixedWorkspacePrefs extends WorkspacePrefsController {
  _FixedWorkspacePrefs(this.initial);
  final WorkspacePrefs initial;
  @override
  WorkspacePrefs build() => initial;
}

class _FixedPending extends PendingInteractionsController {
  _FixedPending(this.value);
  final Map<String, PendingKind> value;
  @override
  Map<String, PendingKind> build() => value;
}

class _FixedSessions extends SessionsController {
  _FixedSessions(this.value);
  final List<SessionSummary> value;
  @override
  Future<List<SessionSummary>> build() async => value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 23, 12);
  final inside = now.subtract(const Duration(minutes: 30));
  final boundary = now.subtract(const Duration(hours: 1));
  final old = boundary.subtract(const Duration(milliseconds: 1));

  test('pseudo ids are reserved and unknown ids are not quick views', () {
    expect(PseudoWorkspace.values.map((v) => v.id).toSet(), {'@active', '@recent-unanswered'});
    expect(pseudoWorkspaceFromId('@active'), PseudoWorkspace.active);
    expect(pseudoWorkspaceFromId('@recent-unanswered'), PseudoWorkspace.recentUnanswered);
    expect(pseudoWorkspaceFromId('ws-1'), isNull);
    expect(pseudoWorkspaceFromId(null), isNull);
    expect(isPseudoWorkspaceId('workspace'), isFalse);
  });

  test('active predicate is only running and recent predicate honors the one-hour boundary', () {
    final running = _row('running', updated: old, running: true);
    final recent = _row('recent', updated: inside);
    final exact = _row('exact', updated: boundary);
    final tooOld = _row('old', updated: old);
    final pending = _row('pending', updated: inside, running: true);
    expect(PseudoWorkspace.active.matches(running, now: now), isTrue);
    expect(PseudoWorkspace.active.matches(recent, now: now), isFalse);
    expect(PseudoWorkspace.recentUnanswered.matches(recent, now: now, unread: {'recent'}), isTrue);
    expect(PseudoWorkspace.recentUnanswered.matches(exact, now: now, unread: {'exact'}), isTrue);
    expect(PseudoWorkspace.recentUnanswered.matches(tooOld, now: now, unread: {'old'}), isFalse);
    expect(PseudoWorkspace.recentUnanswered.matches(recent, now: now), isFalse);
    expect(PseudoWorkspace.recentUnanswered.matches(pending, now: now, pendingIds: {'pending'}), isTrue);
  });

  test('pseudo selection round-trips without touching real pins or groups', () async {
    final key = WorkspacePrefsController.keyFor(HostRef.local);
    SharedPreferences.setMockInitialValues({
      key: jsonEncode({'selected': 'ws-real', 'pinned': ['ws-real'], 'groups': {'ws-real': 'Work'}, 'recent': ['/repo']}),
    });
    final view = WorkspacePrefs.fromJson(jsonDecode((await SharedPreferences.getInstance()).getString(key)!));
    expect(view.selected, 'ws-real');
    final pseudo = view.copyWith(selected: () => PseudoWorkspace.active.id);
    expect(pseudo.selected, '@active');
    expect(pseudo.pinned, ['ws-real']);
    expect(pseudo.groups, {'ws-real': 'Work'});
    expect(pseudo.toJson()['selected'], '@active');
    final restored = WorkspacePrefs.fromJson(pseudo.toJson());
    expect(restored.selected, '@active');
    expect(restored.pinned, ['ws-real']);
    expect(restored.groups, {'ws-real': 'Work'});
  });

  test('drawer scope filters active and recent views independently of real workspace ids', () async {
    final rows = [
      _row('running', updated: inside, running: true),
      _row('unread', updated: inside),
      _row('pending', updated: inside),
      _row('old', updated: old),
      _row('quiet', updated: inside),
    ];
    ProviderContainer containerFor(String selected) {
      final c = ProviderContainer(
        overrides: [
          workspacePrefsProvider.overrideWith(() => _FixedWorkspacePrefs(WorkspacePrefs(loaded: true, selected: selected))),
          sessionsProvider.overrideWith(() => _FixedSessions(rows)),
          workspacesProvider.overrideWith(_ReadyWorkspaces.new),
          drawerClockProvider.overrideWithValue(() => now),
          unreadSessionIdsProvider.overrideWithValue({'unread', 'old'}),
          pendingInteractionsProvider.overrideWith(() => _FixedPending({'pending': PendingKind.approval})),
          dsBotOwnedSessionsProvider.overrideWithValue(const <String>{}),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    final activeContainer = containerFor('@active');
    await activeContainer.read(sessionsProvider.future);
    final active = activeContainer.read(drawerScopeProvider)!;
    expect(active.quickView, isTrue);
    expect(active.sessions.map((s) => s.sessionId), ['running']);

    final recentContainer = containerFor('@recent-unanswered');
    await recentContainer.read(sessionsProvider.future);
    final recent = recentContainer.read(drawerScopeProvider)!;
    expect(recent.quickView, isTrue);
    expect(recent.sessions.map((s) => s.sessionId).toSet(), {'unread', 'pending'});
    expect(recent.sessions.any((s) => s.sessionId == 'old'), isFalse);
    expect(recent.sessions.any((s) => s.sessionId == 'quiet'), isFalse);
    expect(recent.sessions.any((s) => s.sessionId == 'running'), isFalse);
  });

  test('pseudo selection never becomes a new-conversation workspace id', () async {
    final key = WorkspacePrefsController.keyFor(HostRef.local);
    SharedPreferences.setMockInitialValues({key: jsonEncode({'selected': '@active'})});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(workspacePrefsProvider, (_, _) {});
    await container.read(workspacePrefsProvider.notifier).selection();
    expect(container.read(workspacePrefsProvider).selected, '@active');
    final provider = Provider<Future<String?>>((ref) => workspaceForNewSession(ref));
    final target = await container.read(provider);
    expect(target, isNull);
  });
}
