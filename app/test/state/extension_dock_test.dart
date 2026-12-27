import 'package:dsh_app/state/extension_dock_state.dart';
import 'package:dsh_app/ui/chat/dock/extension_dock.dart';
import 'package:dsh_app/ui/companion/companion_drawer_row.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/workspace/workspace_switcher.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../workspace/support.dart';

import 'package:dsh_app/ui/taskboard/taskboard_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart';

void main() {
  test('progress snapshot keeps human rows and derives summary progress', () {
    final snapshot = parseProgressSnapshot('s1', {
      'ok': true,
      'summary': {'done': 2, 'total': 4, 'percent': 50},
      'items': [
        {'title': 'finished', 'status': 'done'},
        {'title': 'running task', 'status': 'doing'},
        {'title': 'queued task', 'status': 'todo'},
      ],
    });
    expect(snapshot.progressDone, 2);
    expect(snapshot.progressTotal, 4);
    expect(snapshot.progressPercent, 50);
    expect(snapshot.progressRows.map((row) => row.title), ['running task', 'queued task']);
  });

  test('taskboard state projects cards and tolerates missing fields', () {
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [
        {'title': 'First card', 'stage': 'doing'},
        {'name': 'Second card', 'status': 'done'},
        {'stage': 'todo'},
      ],
    });
    expect(cards.map((card) => card.title), ['First card', 'Second card']);
    expect(cards.first.stage, 'doing');
  });

  test('session progress and host taskboard have independent requests and cursors', () async {
    final requests = <({String extension, String endpoint, Map<String, Object?> query})>[];
    ExtensionDockFetch fetch = (extension, endpoint, query) async {
      requests.add((extension: extension, endpoint: endpoint, query: Map.of(query)));
      if (extension == 'taskboard') {
        final next = requests.where((r) => r.extension == 'taskboard').length;
        return {
          'ok': true,
          'cursor': next == 1 ? 7 : 11,
          'tasks': [
            {'title': 'Board $next', 'stage': 'doing'},
          ],
        };
      }
      return {
        'ok': true,
        'summary': {'done': 1, 'total': 3},
        'items': [
          {'title': 'Ship panel', 'status': 'doing'},
        ],
      };
    };
    final progressReader = ExtensionDockReader(fetch: fetch);
    final boardReader = TaskboardReader(fetch: fetch);
    final first = await progressReader.read('s1');
    expect(first!.progressDone, 1);
    expect(first.progressTotal, 3);
    expect(first.progressRows.single.title, 'Ship panel');
    expect(requests.map((r) => r.extension), ['progress']);
    expect(requests.single.query, {'sessionId': 's1'});

    final firstBoard = await boardReader.read();
    expect(firstBoard!.single.title, 'Board 1');
    expect(boardReader.cursor, 7);
    expect(requests.last.query, {'limit': 50});
    final secondBoard = await boardReader.read();
    expect(secondBoard!.single.title, 'Board 2');
    expect(boardReader.cursor, 11);
    expect(requests.last.query, {'limit': 50, 'cursor': 7});
    expect(requests.where((r) => r.extension == 'progress'), hasLength(1));
  });

  test('missing domains are independent; empty taskboard remains available', () async {
    final noProgress = ExtensionDockReader(
      fetch: (extension, endpoint, query) async {
        throw StateError('progress route absent');
      },
    );
    expect(await noProgress.read('s1'), isNull);

    Object? boardReply = {'ok': true, 'cursor': 3, 'tasks': []};
    final board = TaskboardReader(fetch: (extension, endpoint, query) async => boardReply);
    expect(await board.read(), isEmpty);
    expect(board.cursor, 3);
    boardReply = null;
    expect(await board.read(), isNull);
    final absent = TaskboardReader(
      fetch: (extension, endpoint, query) async {
        throw StateError('HTTP 404');
      },
    );
    expect(await absent.read(), isNull);
    expect(absent.cursor, isNull);
  });

  testWidgets('session dock renders progress only, not host task cards', (tester) async {
    const snapshot = ExtensionDockSnapshot(
      sessionId: 's1',
      progressDone: 1,
      progressTotal: 2,
      progressPercent: 50,
      progressRows: [ProgressPanelRow(title: 'ship panel', status: 'doing')],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [extensionDockProvider('s1').overrideWith((ref) => Stream.value(snapshot))],
        child: const MaterialApp(
          home: Scaffold(body: ExtensionDockSlot(sessionId: 's1')),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('ship panel'), findsOneWidget);
    expect(find.textContaining('Card A'), findsNothing);
  });

  testWidgets('host taskboard entry and page show cards without a session', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(
          body: TaskboardDrawerRow(
            cards: const [TaskboardPanelCard(title: 'Card A', stage: 'doing')],
            onTap: () => opened++,
          ),
        ),
      ),
    );
    expect(find.text('任务看板'), findsOneWidget);
    expect(find.textContaining('Card A'), findsOneWidget);
    await tester.tap(find.byType(InkWell));
    expect(opened, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              const TaskboardHostState(
                status: TaskboardHostStatus.available,
                cards: [
                  TaskboardPanelCard(title: 'Host card', stage: 'review'),
                  TaskboardPanelCard(title: 'Second card', stage: 'done'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Host card'), findsOneWidget);
    expect(find.text('Second card'), findsOneWidget);
    expect(find.text('需求准备'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('parked zone truncates like the long queues: five first, expand and collapse', (tester) async {
    tester.view.physicalSize = const Size(900, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              TaskboardHostState(
                status: TaskboardHostStatus.available,
                cards: [
                  for (var i = 0; i < 8; i++) TaskboardPanelCard(title: 'Parked $i', stage: 'parked'),
                  for (var i = 0; i < 6; i++) TaskboardPanelCard(title: 'Running $i', stage: 'execution'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Parked starts at the first screen of five; the running zone stays full.
    expect(find.text('Parked 0'), findsOneWidget);
    expect(find.text('Parked 4'), findsOneWidget);
    expect(find.text('Parked 5'), findsNothing);
    expect(find.text('Running 5'), findsOneWidget, reason: 'execution never truncates');

    // Expand one page, then collapse back to the first screen.
    await tester.tap(find.byKey(const ValueKey('taskboard-more-parked')));
    await tester.pump();
    expect(find.text('Parked 5'), findsOneWidget);
    expect(find.text('Parked 7'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('taskboard-less-parked')));
    await tester.pump();
    expect(find.text('Parked 5'), findsNothing);
    expect(find.text('Parked 4'), findsOneWidget);
  });

  test('taskboard projection keeps the whole ledger and maps five stages', () {
    final tasks = [
      for (var i = 0; i < 7; i++) {'id': 'p$i', 'title': 'Plan $i', 'stage': 'plan'},
      for (var i = 0; i < 6; i++) {'id': 'd$i', 'title': 'Done $i', 'stage': 'done'},
      {'id': 'x1', 'title': 'Run A', 'stage': 'execution'},
      {'id': 'x2', 'title': 'Parked A', 'stage': 'parked'},
    ];
    final cards = parseTaskboardState({'ok': true, 'tasks': tasks});
    expect(cards, hasLength(15));
    expect(cards.where((c) => taskboardStageOf(c) == TaskboardStage.plan), hasLength(7));
    expect(cards.where((c) => taskboardStageOf(c) == TaskboardStage.done), hasLength(6));
    expect(cards.firstWhere((c) => c.title == 'Run A').stage, 'execution');
  });

  test('taskboard ledger cards carry the host progress for parked and running work', () {
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [
        {
          'id': 'run',
          'title': 'Running card',
          'stage': 'execution',
          'sessionPercent': 73,
          'plan': {'tasksDone': 3, 'tasksTotal': 10},
        },
        {
          'id': 'park',
          'title': 'Parked card',
          'stage': 'parked',
          'sessionPercent': null,
          'plan': {'tasksDone': 4, 'tasksTotal': 10},
        },
        {
          'id': 'noplan',
          'title': 'No progress',
          'stage': 'parked',
          'plan': {'tasksDone': 0, 'tasksTotal': 0},
        },
      ],
    });
    expect(cards.firstWhere((c) => c.id == 'run').percent, 73);
    expect(cards.firstWhere((c) => c.id == 'park').percent, 40);
    expect(cards.firstWhere((c) => c.id == 'noplan').percent, isNull);
  });

  test('lane rows without a host percent stay unknown instead of zero', () {
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [],
      'parked': {
        'stalled': [
          {'sessionId': 's-none', 'state': 'offline', 'objective': 'No reading'},
        ],
      },
    });
    expect(cards.single.percent, isNull);
  });

  testWidgets('taskboard rows show progress on parked and running ledger cards', (tester) async {
    tester.view.physicalSize = const Size(900, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const cards = [
      TaskboardPanelCard(
        id: 'run',
        title: 'Running ledger',
        stage: 'execution',
        objective: 'Live work',
        percent: 73,
      ),
      TaskboardPanelCard(
        id: 'park',
        title: 'Parked ledger',
        stage: 'parked',
        objective: 'Paused work',
        percent: 40,
      ),
      TaskboardPanelCard(
        id: 'plan',
        title: 'Planned ledger',
        stage: 'plan',
        objective: 'Later',
        percent: 15,
      ),
    ];
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              TaskboardHostState(status: TaskboardHostStatus.available, cards: cards),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Live work · 73%'), findsOneWidget);
    expect(find.text('Paused work · 40%'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    expect(find.text('Later · 15%'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('taskboard snapshot cache stores only display fields per host', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = TaskboardSnapshotStore(prefs, now: () => DateTime(2026, 12, 25, 10));
    await store.write('local:local', const [
      TaskboardPanelCard(id: 'p1', title: 'Plan A', stage: 'plan', objective: 'Ship it', percent: 65),
    ]);
    final cached = store.read('local:local');
    expect(cached!.status, TaskboardHostStatus.available);
    expect(cached.cards.single.title, 'Plan A');
    expect(cached.cards.single.percent, 65);
    expect(cached.stale, isTrue);
    expect(cached.refreshing, isTrue);
    expect(store.read('other:host'), isNull);
    await store.write('local:lanes', const [
      TaskboardPanelCard(
        id: 's1',
        sessionId: 's1',
        title: 'Stalled A',
        stage: 'parked',
        percent: 55,
        laneState: 'offline',
        staleMin: 12,
        planTitle: 'Plan Y',
        planSlug: 'plan-y',
      ),
    ]);
    final lane = store.read('local:lanes')!.cards.single;
    expect(lane.isLaneRow, isTrue);
    expect(lane.sessionId, 's1');
    expect(lane.percent, 55);
    expect(lane.laneState, 'offline');
    expect(lane.staleMin, 12);
    expect(lane.planTitle, 'Plan Y');
    expect(lane.planSlug, 'plan-y');
    await prefs.setString(taskboardSnapshotKey, '{corrupt');
    expect(store.read('local:local'), isNull);
  });

  testWidgets('taskboard page shows five slots and truncates only plan/requirements/done', (tester) async {
    tester.view.physicalSize = const Size(900, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cards = [
      for (var i = 1; i <= 6; i++) TaskboardPanelCard(id: 'r$i', title: 'Req $i', stage: 'requirements'),
      for (var i = 1; i <= 7; i++) TaskboardPanelCard(id: 'p$i', title: 'Plan $i', stage: 'plan'),
      for (var i = 1; i <= 8; i++) TaskboardPanelCard(id: 'x$i', title: 'Run $i', stage: 'execution'),
      for (var i = 1; i <= 3; i++) TaskboardPanelCard(id: 'k$i', title: 'Parked $i', stage: 'parked'),
      for (var i = 1; i <= 6; i++) TaskboardPanelCard(id: 'd$i', title: 'Done $i', stage: 'done'),
    ];
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(TaskboardHostState(status: TaskboardHostStatus.available, cards: cards)),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    for (final label in ['需求准备', '计划', '进行中', '搁置', '已完成']) {
      expect(find.text(label), findsWidgets);
    }
    expect(find.text('Req 1'), findsOneWidget);
    expect(find.text('Req 6'), findsNothing);
    expect(find.text('Plan 5'), findsOneWidget);
    expect(find.text('Plan 6'), findsNothing);
    expect(find.byKey(const ValueKey('taskboard-more-plan')), findsOneWidget);
    expect(find.text('再显示 2 项'), findsOneWidget);
    expect(find.text('Run 8'), findsOneWidget);
    expect(find.byKey(const ValueKey('taskboard-more-execution')), findsNothing);
    expect(find.text('Parked 3'), findsOneWidget);
    expect(find.byKey(const ValueKey('taskboard-more-parked')), findsNothing);
    expect(find.text('Done 5'), findsOneWidget);
    expect(find.text('Done 6'), findsNothing);
    expect(find.text('再显示 1 项'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('taskboard-more-plan')));
    await tester.pump();
    expect(find.text('Plan 6'), findsOneWidget);
    expect(find.text('Plan 7'), findsOneWidget);
    expect(find.byKey(const ValueKey('taskboard-more-plan')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('taskboard page distinguishes loading, stale cached and unavailable states', (tester) async {
    Future<void> pump(TaskboardHostState state) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        goldenApp(
          brightness: Brightness.light,
          home: const TaskboardPage(),
          overrides: [taskboardHostProvider.overrideWith((ref) => Stream.value(state))],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    await pump(const TaskboardHostState(status: TaskboardHostStatus.loading));
    expect(find.text('正在读取任务看板…'), findsOneWidget);
    expect(find.text('任务看板暂时不可用'), findsNothing);

    await pump(
      const TaskboardHostState(
        status: TaskboardHostStatus.available,
        stale: true,
        refreshing: true,
        cards: [TaskboardPanelCard(id: 'c1', title: 'Cached card', stage: 'plan')],
      ),
    );
    expect(find.text('Cached card'), findsOneWidget);
    expect(find.text('更新中 · 上次结果'), findsOneWidget);

    await pump(const TaskboardHostState(status: TaskboardHostStatus.unavailable));
    expect(find.text('任务看板暂时不可用'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('taskboard entry sits beside companion and above workspace switcher, then opens the host page', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final host = FakeWorkspaceHost();
    host.seedWorkspace('/root/workspace', title: 'default-workspace');
    host.seedSession('s1', 'one chat', DateTime(2026, 10, 28, 10));
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: HomeShell(chatBuilder: (_) => const SizedBox.expand(), initiallyOpen: true),
        overrides: [
          ...workspaceOverrides(host, prefs: const WorkspacePrefs(loaded: true), current: 's1'),
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              const TaskboardHostState(
                status: TaskboardHostStatus.available,
                cards: [TaskboardPanelCard(title: 'Host card', stage: 'doing')],
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(CompanionDrawerRow), findsOneWidget);
    expect(find.byType(TaskboardDrawerRow), findsOneWidget);
    expect(find.byType(WorkspaceSwitcher), findsOneWidget);
    final companionY = tester.getTopLeft(find.byType(CompanionDrawerRow)).dy;
    final boardY = tester.getTopLeft(find.byType(TaskboardDrawerRow)).dy;
    final workspaceY = tester.getTopLeft(find.byType(WorkspaceSwitcher)).dy;
    expect(boardY, greaterThan(companionY));
    expect(boardY, lessThan(workspaceY));
    await tester.tap(find.byType(TaskboardDrawerRow));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(TaskboardPage), findsOneWidget);
    expect(find.text('Host card'), findsOneWidget);
  });

  test('host execution and stalled lane rows stay visible and host buckets relocate parked cards', () {
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [
        {'id': 'p1', 'title': 'Parked card running', 'stage': 'parked'},
        {'id': 'p2', 'title': 'Plan card', 'stage': 'plan'},
      ],
      'stages': {
        'byStage': {
          'requirements': [],
          'plan': [{'id': 'p2', 'title': 'Plan card', 'stage': 'plan'}],
          'execution': [{'id': 'p1', 'title': 'Parked card running', 'stage': 'parked'}],
          'parked': [],
          'done': [],
        },
        'relocated': ['p1'],
      },
      'execution': {
        'sessions': [
          {
            'sessionId': 'sess-run',
            'percent': 42,
            'state': 'running',
            'objective': 'Live objective',
            'planTitle': 'Plan card',
            'planSlug': 'plan-card-slug',
          },
        ],
        'stalled': [],
      },
      'parked': {
        'stalled': [
          {
            'sessionId': 'sess-dead-1',
            'percent': 10,
            'state': 'offline',
            'objective': 'Stalled A',
            'planTitle': 'Old plan',
            'planSlug': 'old-plan-slug',
            'staleMin': 30,
          },
          {
            'sessionId': 'sess-dead-2',
            'percent': 55,
            'state': 'stale',
            'objective': 'Stalled B',
            'planTitle': '',
            'planSlug': 'older-plan-slug',
            'staleMin': 12,
          },
          {
            'sessionId': 'sess-dead-3',
            'percent': 0,
            'state': 'offline',
            'objective': 'Goal-only fallback',
            'planTitle': '',
            'planSlug': '',
            'staleMin': 20,
          },
        ],
      },
    });
    expect(cards.where((c) => c.isLaneRow), hasLength(4));
    final runningRow = cards.firstWhere((c) => c.id == 'sess-run');
    expect(runningRow.stage, 'execution');
    expect(runningRow.percent, 42);
    expect(runningRow.title, 'Plan card');
    expect(runningRow.planTitle, 'Plan card');
    expect(runningRow.planSlug, 'plan-card-slug');
    final stalledRows = cards.where((c) => c.stage == 'parked' && c.isLaneRow).toList();
    expect(stalledRows.map((c) => c.title), ['Old plan', 'older-plan-slug', 'Goal-only fallback']);
    expect(stalledRows.first.percent, 10);
    expect(cards.firstWhere((c) => c.id == 'p1').stage, 'execution');
    expect(cards.firstWhere((c) => c.id == 'p2').stage, 'plan');
  });

  testWidgets('taskboard page renders running lane rows and many stalled rows', (tester) async {
    tester.view.physicalSize = const Size(900, 4200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cards = parseTaskboardState({
      'ok': true,
      'tasks': [],
      'execution': {
        'sessions': [
          {
            'sessionId': 'sess-run',
            'percent': 42,
            'state': 'running',
            'objective': 'Running objective',
            'planTitle': 'Plan X',
            'planSlug': 'plan-x-slug',
          },
        ],
      },
      'parked': {
        'stalled': [
          for (var i = 1; i <= 40; i++)
            {
              'sessionId': 'sess-$i',
              'percent': 10,
              'state': 'offline',
              'objective': 'Stalled $i',
              'planTitle': 'Plan Y',
              'planSlug': 'plan-y-slug',
              'staleMin': 20,
            },
        ],
      },
    });
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              TaskboardHostState(status: TaskboardHostStatus.available, cards: cards),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Plan X'), findsOneWidget);
    expect(find.text('Running objective'), findsNothing);
    // Parked truncates like the other long queues: the first screen of five
    // stalled rows plus a "show more" button; the running lane stays full.
    expect(find.text('Plan Y'), findsNWidgets(5));
    expect(find.text('Stalled 1'), findsNothing);
    expect(find.textContaining('Objective'), findsNothing);
    expect(find.textContaining('停滞'), findsNWidgets(5));
    expect(find.byKey(const ValueKey('taskboard-more-parked')), findsOneWidget);
    expect(find.byKey(const ValueKey('taskboard-less-parked')), findsNothing);
    expect(find.byKey(const ValueKey('taskboard-more-execution')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('taskboard long queues expand and collapse in steps of twenty five', (tester) async {
    tester.view.physicalSize = const Size(900, 6200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final cards = [
      for (var i = 1; i <= 60; i++)
        TaskboardPanelCard(id: 'p$i', title: 'Plan $i', stage: 'plan'),
    ];
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: const TaskboardPage(),
        overrides: [
          taskboardHostProvider.overrideWith(
            (ref) => Stream.value(
              TaskboardHostState(status: TaskboardHostStatus.available, cards: cards),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Plan 5'), findsOneWidget);
    expect(find.text('Plan 6'), findsNothing);
    expect(find.byKey(const ValueKey('taskboard-less-plan')), findsNothing);
    expect(find.text('再显示 25 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('taskboard-more-plan')));
    await tester.pump();
    expect(find.text('Plan 30'), findsOneWidget);
    expect(find.text('Plan 31'), findsNothing);
    expect(find.text('再显示 25 项'), findsOneWidget);
    expect(find.text('收起 25 项'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('taskboard-less-plan')));
    await tester.pump();
    expect(find.text('Plan 5'), findsOneWidget);
    expect(find.text('Plan 6'), findsNothing);
    expect(find.byKey(const ValueKey('taskboard-less-plan')), findsNothing);
    expect(find.text('再显示 25 项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
