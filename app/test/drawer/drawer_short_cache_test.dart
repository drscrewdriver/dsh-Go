import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/image_snapshots.dart';
import 'package:dsh_app/state/read_list_cache.dart';
import 'package:dsh_app/state/read_list_identity.dart';
import 'package:dsh_app/state/hosts_state.dart' show HostRef;
import 'package:dsh_app/state/session_attention_state.dart';
import 'package:dsh_app/state/session_short_cache.dart';
import 'package:dsh_app/state/session_deletion_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/common/read_list_status.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import '../workspace/support.dart';
import 'support.dart' show storedView;

class _NoSnapshots extends ImageSnapshots {
  @override
  Future<void> removeSession(String host, String sessionId) async {}
}

class _ShadowDeletionBackend implements SessionDeletionBackend {
  bool available = true;
  final calls = <String>[];

  @override
  Future<bool> supported(DshClient client) async => available;

  @override
  Future<void> delete(DshClient client, String sessionId) async {
    calls.add(sessionId);
  }
}

class _LoadingSessions extends SessionsController {
  @override
  Future<List<SessionSummary>> build() => Completer<List<SessionSummary>>().future;

  @override
  Future<void> refresh() async {}
}

class _FailedSessions extends SessionsController {
  @override
  Future<List<SessionSummary>> build() async => throw StateError('weak network refresh failed');

  @override
  Future<void> refresh() async {}
}

class _ReadyWorkspaces extends WorkspacesController {
  @override
  WorkspacesState build() => const WorkspacesState(status: WorkspacesStatus.ready);
}

SessionSummary _row(int i, {bool running = false, bool blank = false}) => SessionSummary(
  sessionId: 's$i',
  updatedAt: sampleNow.subtract(Duration(seconds: i)),
  running: running,
  blank: blank,
  agentAvailable: true,
  projections: SessionProjections(1, {'title': 'Conversation $i'}),
);

Future<({ProviderContainer container, bool Function() closed})> _pump(
  WidgetTester tester,
  FakeWorkspaceHost host, {
  _ShadowDeletionBackend? deletionBackend,
  bool failedSessions = false,
}) async {
  var closed = false;
  final backend = deletionBackend ?? _ShadowDeletionBackend();
  await tester.pumpWidget(
    goldenApp(
      brightness: Brightness.light,
      overrides: [
        ...workspaceOverrides(host, prefs: const WorkspacePrefs(loaded: true)),
        drawerScopeProvider.overrideWithValue(null),
        sessionsProvider.overrideWith(failedSessions ? _FailedSessions.new : _LoadingSessions.new),
        workspacesProvider.overrideWith(_ReadyWorkspaces.new),
        sessionDeletionBackendProvider.overrideWithValue(backend),
        imageSnapshotsProvider.overrideWithValue(_NoSnapshots()),
      ],
      home: Scaffold(
        body: SizedBox(
          width: 320,
          height: 600,
          child: DrawerSessionList(onClose: () => closed = true, now: sampleNow),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  final container = ProviderScope.containerOf(tester.element(find.byType(DrawerSessionList)));
  await container.read(readListLiveConnectionProvider)!.client.mux.start();
  await tester.pump();
  return (container: container, closed: () => closed);
}

void main() {
  testWidgets('connected cold sync shows persisted first-screen rows while list is still loading', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [for (var i = 0; i < 60; i++) _row(i)]);
    final host = FakeWorkspaceHost();
    await _pump(tester, host);
    expect(find.text(readListStatusText(ReadListStatus.updating)), findsOneWidget);
    expect(find.text('Conversation 0'), findsOneWidget);
    expect(find.text('Conversation 24'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a cached shadow row attempts to open that conversation while sync continues', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [for (var i = 0; i < 4; i++) _row(i)]);
    final host = FakeWorkspaceHost();
    final result = await _pump(tester, host);
    final before = result.container.read(currentSessionProvider);
    await tester.tap(find.text('Conversation 0'));
    await tester.pump();
    expect(result.container.read(currentSessionProvider), 's0');
    expect(result.container.read(currentSessionProvider), isNot(before));
    expect(result.closed(), isTrue);
    expect(find.text('Conversation 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed weak-network refresh keeps the cached shadow with not-updated status', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [_row(0), _row(1)]);
    final host = FakeWorkspaceHost();
    await _pump(tester, host, failedSessions: true);
    expect(find.text(readListStatusText(ReadListStatus.failed)), findsOneWidget);
    expect(find.text('Conversation 0'), findsOneWidget);
    expect(find.text('Conversation 1'), findsOneWidget);
    await tester.tap(find.text('Conversation 0'));
    await tester.pump();
    expect(find.byType(DrawerSessionList), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached shadow long-press opens actions and delete is enabled when host supports it', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [for (var i = 0; i < 4; i++) _row(i)]);
    final host = FakeWorkspaceHost();
    final backend = _ShadowDeletionBackend();
    await _pump(tester, host, deletionBackend: backend);
    expect(find.text('Conversation 0'), findsOneWidget);
    await tester.longPress(find.text('Conversation 0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final deleteAction = find.byKey(const ValueKey('session-delete-action'));
    expect(deleteAction, findsOneWidget);
    final tile = tester.widget<ListTile>(deleteAction);
    expect(tile.enabled, isTrue);
    expect(tile.onTap, isNotNull);
    await tester.ensureVisible(deleteAction);
    await tester.tap(deleteAction);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.byKey(const ValueKey('session-delete-confirmation')), findsOneWidget);
    expect(backend.calls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('session-delete-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 450));
    expect(backend.calls, ['s0']);
    expect(find.text('已永久删除 1 个对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached shadow delete stays disabled when host reports no capability', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [_row(0)]);
    final host = FakeWorkspaceHost();
    final backend = _ShadowDeletionBackend()..available = false;
    await _pump(tester, host, deletionBackend: backend);
    await tester.longPress(find.text('Conversation 0'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final deleteAction = find.byKey(const ValueKey('session-delete-action'));
    expect(deleteAction, findsOneWidget);
    final tile = tester.widget<ListTile>(deleteAction);
    expect(tile.enabled, isFalse);
    expect(tile.onTap, isNull);
    expect(backend.calls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no cache or corrupt cache keeps a compact loading placeholder', (tester) async {
    SharedPreferences.setMockInitialValues({
      ...storedView(const DrawerView(loaded: true)),
      sessionShortCacheKey: '{corrupt',
    });
    final host = FakeWorkspaceHost();
    await _pump(tester, host);
    expect(find.textContaining('Conversation'), findsNothing);
    expect(find.text(readListStatusText(ReadListStatus.updating)), findsNothing);
    expect(find.bySemanticsLabel('正在加载对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('weak-network shadow puts running, unread completed and new sessions first', (tester) async {
    final nowMs = sampleNow.millisecondsSinceEpoch;
    SharedPreferences.setMockInitialValues({
      ...storedView(const DrawerView(loaded: true)),
      DrawerSeenController.keyFor(HostRef.local): jsonEncode({
        'baseline': nowMs - 600000,
        'seen': {'s0': nowMs, 's2': nowMs},
      }),
    });
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(
      hostKey: 'local:local',
      workspaceKey: 'all',
      sessions: [_row(0), _row(2, blank: true), _row(1, running: true), _row(3)],
    );
    final host = FakeWorkspaceHost();
    await _pump(tester, host);
    double y(String title) => tester.getTopLeft(find.text(title)).dy;
    expect(find.text(readListStatusText(ReadListStatus.updating)), findsOneWidget);
    expect(y('Conversation 1'), lessThan(y('Conversation 3')));
    expect(y('Conversation 3'), lessThan(y('Conversation 2')));
    expect(y('Conversation 2'), lessThan(y('Conversation 0')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached rows stay isolated from a selected workspace mismatch', (tester) async {
    SharedPreferences.setMockInitialValues(storedView(const DrawerView(loaded: true)));
    final prefs = await SharedPreferences.getInstance();
    final store = SessionShortCacheStore(prefs);
    await store.write(hostKey: 'local:local', workspaceKey: 'all', sessions: [_row(1)]);
    final host = FakeWorkspaceHost();
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        overrides: [
          ...workspaceOverrides(host, prefs: const WorkspacePrefs(loaded: true, selected: 'ws-missing')),
          drawerScopeProvider.overrideWithValue(null),
          sessionsProvider.overrideWith(_LoadingSessions.new),
          workspacesProvider.overrideWith(_ReadyWorkspaces.new),
        ],
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 600,
            child: DrawerSessionList(onClose: () {}, now: sampleNow),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Conversation 1'), findsNothing);
    expect(find.bySemanticsLabel('正在加载对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
