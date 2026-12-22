// Widget tests for upgraded CompanionHiveCard, multi-room CompanionHiveDock,
// CompanionHiveKey, and CompanionHiveSheet (Command Center).

import 'dart:async';

import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/companion/companion_hive_card.dart';
import 'package:dsh_app/ui/companion/companion_hive_dock.dart';
import 'package:dsh_app/ui/companion/companion_hive_helpers.dart';
import 'package:dsh_app/ui/companion/companion_hive_sheet.dart';
import 'package:dsh_app/ui/companion/companion_keys.dart';
import 'package:dsh_app/ui/hive/hive_ask.dart';
import 'package:dsh_app/ui/hive/hive_bits.dart' show HiveKey;
import 'package:dsh_app/ui/hive/hive_page.dart' show HivePage, hiveClockProvider;
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../hive/hive_sample.dart';
import 'companion_hive_support.dart';

class _RecordingHiveWatch extends HiveWatch {
  _RecordingHiveWatch(HiveHostView initial) : super(AgentChannel(() => throw const DshClosedException('test'))) {
    view = initial;
  }

  final calls = <List<Object?>>[];

  @override
  Future<void> answer(String room, String task, String text) async {
    calls.add(['answer', room, task, text]);
  }

  @override
  Future<void> answerAsk(String session, String id, {String? option, String? text}) async {
    calls.add(['answerAsk', session, id, option, text]);
  }

  @override
  Future<void> stopRoom(String room) async {
    calls.add(['stopRoom', room]);
  }

  @override
  Future<void> say(String room, String text, {String? to, List<HiveAttachment> attachments = const []}) async {
    calls.add(['say', room, text, to]);
  }

  @override
  Future<List<RoomSeat>> addSeat(String room, List<RoomMemberSpec> members) async {
    calls.add(['addSeat', room, members.length]);
    return [
      for (final (i, m) in members.indexed)
        (
          id: '${m.agent}-new-$i',
          agent: m.agent,
          node: view.id,
          label: m.agent,
          name: m.name ?? '',
          cwd: m.cwd,
          mode: m.mode,
          model: m.model,
          effort: m.effort,
        ),
    ];
  }

  @override
  Future<HiveSeatConfigResult> configureSeat(
    String room,
    String seat, {
    String? name,
    bool clearName = false,
    String? model,
    bool clearModel = false,
    String? effort,
    bool clearEffort = false,
    String? cwd,
    bool clearCwd = false,
    String? mode,
    bool clearMode = false,
    String? agent,
    String? session,
    bool? reset,
  }) async {
    calls.add(['configureSeat', room, seat, name, model, effort, cwd, mode, reset]);
    return (
      seat: (
        id: seat,
        agent: agent ?? 'codex',
        node: view.id,
        label: agent ?? 'codex',
        name: name ?? '',
        cwd: cwd,
        mode: mode,
        model: model,
        effort: effort,
      ),
      reset: reset ?? false,
    );
  }
}

class _FixedSettings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(loaded: true, hiveAcross: true);
}

class _FixedHost extends ActiveHostController {
  @override
  HostRef build() => testPc;
}

class _DelayedBackendChoice extends AgentBackendChoiceController {
  _DelayedBackendChoice(this.gate);
  final Completer<void> gate;
  final selected = <String?>[];

  @override
  String? build() => null;

  @override
  Future<void> select(String? backendId) async {
    selected.add(backendId);
    await gate.future;
    state = backendId;
  }
}

class _RecordingAgentChat extends AgentChatController {
  final resumed = <String>[];

  @override
  AgentChatView build() => AgentChatView(backendId: 'claude');

  @override
  Future<void> resume(AgentSessionSummary summary) async {
    resumed.add(summary.id);
  }
}

class _StaticCompanionHive extends CompanionHive {
  _StaticCompanionHive(this._initial);
  final List<CompanionHiveRoom> _initial;
  final watchCalls = <(String, bool)>[];

  @override
  CompanionHiveState build() => CompanionHiveState(rooms: _initial);

  @override
  void watch(HiveRoom room, HiveModel model, {required bool on}) {
    watchCalls.add((room.id, on));
    final exists = state.room(room.id) != null;
    state = CompanionHiveState(
      rooms: [
        if (exists)
          for (final each in state.rooms) each.id == room.id ? each.copyWith(watched: on) : each
        else ...[
          ...state.rooms,
          CompanionHiveRoom(
            id: room.id,
            host: room.source.host,
            device: room.source.name,
            title: room.view.title,
            agents: const [],
            last: hiveNow,
            watched: on,
          ),
        ],
      ],
      card: state.card,
    );
  }
}

RoomLog _multiSeatRoomLog({
  required String title,
  bool each = false,
  bool paused = false,
  int seatCount = 3,
  bool withQuestion = false,
}) {
  final log = RoomLog();
  var clock = 0;
  String put(Map<String, Object?> body, {int minutesAgo = 5}) {
    final id = '${++clock}.pc.$clock';
    log.know(
      RoomRecord.fromJson({
        'id': id,
        'at': [clock, 'pc'],
        'time': hiveNow - minutesAgo * 60000,
        ...body,
      }, host: () => 'pc')!,
    );
    return id;
  }

  put({
    'by': 'you',
    'open': {'title': title, 'cwd': '/work/dsh-app', if (each) 'each': true},
  }, minutesAgo: 15);

  if (seatCount == 3) {
    put({
      'by': 'you',
      'seat': {
        'id': 'claude',
        'agent': 'claude',
        'node': 'pc',
        'label': 'Claude',
        'name': '架构师',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'mode': 'acceptEdits',
      },
    });
    put({
      'by': 'you',
      'seat': {
        'id': 'codex',
        'agent': 'codex',
        'node': 'pc',
        'label': 'Codex',
        'name': 'Codex前端',
        'model': 'openai/o3',
        'effort': 'medium',
        'mode': 'bypassPermissions',
      },
    });
    put({
      'by': 'you',
      'seat': {
        'id': 'codex-2',
        'agent': 'codex',
        'node': 'pc',
        'label': 'Codex',
        'name': 'Codex测试',
        'model': 'gpt-5.4',
        'effort': 'high',
      },
    });
  } else {
    for (var i = 0; i < seatCount; i++) {
      put({
        'by': 'you',
        'seat': {
          'id': 'codex-${i + 1}',
          'agent': 'codex',
          'node': 'pc',
          'label': 'Codex',
          'name': '成员${i + 1}',
        },
      });
    }
  }

  put({'by': 'you', 'say': '开始重构登录模块'}, minutesAgo: 14);
  final t1 = put({
    'by': 'claude',
    'add': {'id': 't1', 'title': '拆解接口'},
  }, minutesAgo: 12);
  final t2 = put({
    'by': 'claude',
    'add': {'id': 't2', 'title': '补边界测试'},
  }, minutesAgo: 12);
  put({
    'by': 'claude',
    'task': 't1',
    'on': t1,
    'change': {'state': 'done', 'who': 'claude', 'result': '已完成'},
  }, minutesAgo: 6);
  if (withQuestion) {
    put({
      'by': 'codex',
      'task': 't2',
      'on': t2,
      'change': {
        'state': 'need',
        'who': 'codex',
        'question': '是否保留旧版兼容路由？',
        'options': ['保留', '移除'],
      },
    }, minutesAgo: 2);
  } else {
    put({
      'by': 'codex',
      'task': 't2',
      'on': t2,
      'change': {'state': 'doing', 'who': 'codex'},
    }, minutesAgo: 2);
  }
  if (paused) {
    put({'by': 'you', 'paused': true}, minutesAgo: 1);
  }
  return log;
}

const _permAsk2 = (
  id: 'p2',
  kind: 'permission',
  title: '修改文件',
  text: 'lib/auth/session.dart',
  options: [
    (id: 'a2', label: 'Allow', kind: 'allow-once'),
    (id: 'c2', label: 'Reject', kind: 'reject-once'),
  ],
  free: false,
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<({ProviderContainer container, _StaticCompanionHive hive})> mount(
    WidgetTester tester,
    Widget home, {
    required List<HiveSource> sources,
    List<CompanionHiveRoom> kept = const [],
    bool disableAnimations = false,
    List<Override> extraOverrides = const [],
  }) async {
    final hiveNotifier = _StaticCompanionHive(kept);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
          activeHostProvider.overrideWith(_FixedHost.new),
          settingsProvider.overrideWith(_FixedSettings.new),
          companionHiveProvider.overrideWith(() => hiveNotifier),
          hiveSourcesProvider.overrideWithValue(sources),
          hiveClockProvider.overrideWithValue(() => hiveNow),
          ...extraOverrides,
        ],
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
            child: child ?? const SizedBox.shrink(),
          ),
          home: home,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    return (container: ProviderScope.containerOf(tester.element(find.byWidget(home))), hive: hiveNotifier);
  }

  Future<void> openLine(WidgetTester tester, String room) async {
    await tester.tap(find.byKey(ValueKey('companion-hive-line-$room')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  group('Upgraded CompanionHiveCard & CompanionHiveDock', () {
    testWidgets('shows member config pills, opens config & add sheets, inline HiveAskCard, and quick actions', (
      tester,
    ) async {
      final log = _multiSeatRoomLog(title: '登录重构', withQuestion: true);
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [
          (id: 'claude', label: 'Claude'),
          (id: 'codex', label: 'Codex'),
        ],
        sessions: [
          hiveSession(
            'claude/1',
            room: 'r1',
            seat: 'claude',
            waiting: true,
            asks: const [hiveSampleAsk],
            model: 'claude-opus-4-6',
            effort: 'high',
            mode: 'acceptEdits',
          ),
          hiveSession(
            'codex/1',
            room: 'r1',
            seat: 'codex',
            busy: true,
            model: 'openai/o3',
            effort: 'medium',
            mode: 'bypassPermissions',
          ),
        ],
        rooms: {'r1': log},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      final sources = [
        HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
        HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
      ];
      final kept = [
        CompanionHiveRoom(
          id: 'r1',
          host: testPc,
          device: '书房电脑',
          title: '登录重构',
          agents: const [(agent: 'claude', name: '架构师')],
          last: hiveNow,
          watched: true,
        ),
      ];

      String? askedRoomId;
      final res = await mount(
        tester,
        Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(14),
            child: CompanionHiveCard(room: 'r1', onAskCompanion: (room) => askedRoomId = room.id),
          ),
        ),
        sources: sources,
        kept: kept,
      );

      // One line: title, how it stands, progress. Its question is under it, the rest a tap away.
      expect(find.text('登录重构'), findsOneWidget);
      expect(find.text('等你决定'), findsOneWidget);
      expect(find.text('1/2'), findsOneWidget);

      expect(find.text('是否保留旧版兼容路由？'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-member-claude')), findsNothing);
      await openLine(tester, 'r1');
      expect(find.textContaining('分工'), findsOneWidget);

      // Multi-instance member pills + config micro-tags + trailing '+' button.
      expect(find.byKey(const ValueKey('companion-hive-member-claude')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-member-codex')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-member-codex-2')), findsOneWidget);
      expect(find.text('架构师'), findsWidgets);
      expect(find.text('Codex前端'), findsOneWidget);
      expect(find.text('Codex测试'), findsOneWidget);
      expect(find.text('全部放行'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-add-member-r1')), findsOneWidget);

      // Inline task decision options AND inline HiveAskCard tool permission approval.
      expect(find.text('是否保留旧版兼容路由？'), findsOneWidget);
      expect(find.byType(HiveAskCard), findsOneWidget);
      expect(find.text('运行命令'), findsOneWidget);

      // Approving inline HiveAskCard sends answerAsk directly.
      await tester.ensureVisible(find.text('允许'));
      await tester.tap(find.text('允许'));
      await tester.pump();
      expect(watch.calls.any((c) => c[0] == 'answerAsk' && c[1] == 'claude/1' && c[2] == 'p1' && c[3] == 'a'), isTrue);

      // Quick actions: stop, watch toggle, ask companion report.
      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-action-stop-r1')));
      await tester.tap(find.byKey(const ValueKey('companion-hive-action-stop-r1')));
      await tester.pump();
      expect(watch.calls.any((c) => c[0] == 'stopRoom' && c[1] == 'r1'), isTrue);

      await tester.tap(find.byKey(const ValueKey('companion-hive-action-watch-r1')));
      await tester.pump();
      expect(res.hive.watchCalls, [('r1', false)]);

      await tester.tap(find.byKey(const ValueKey('companion-hive-action-report-r1')));
      await tester.pump();
      expect(askedRoomId, 'r1');

      // Tapping a member pill opens PR 2's showConfigureHiveMemberSheet.
      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-member-codex')));
      await tester.tap(find.byKey(const ValueKey('companion-hive-member-codex')));
      await tester.pumpAndSettle();
      expect(find.text('配置 Codex前端'), findsOneWidget);
      Navigator.of(tester.element(find.text('配置 Codex前端'))).pop();
      await tester.pumpAndSettle();

      // Tapping trailing '+' pill opens PR 2's showAddHiveMemberSheet.
      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-add-member-r1')));
      await tester.tap(find.byKey(const ValueKey('companion-hive-add-member-r1')));
      await tester.pumpAndSettle();
      expect(find.text('添加成员'), findsOneWidget);
    });

    testWidgets('hides add-member pill when room reaches 16-seat limit and shows resume when paused', (tester) async {
      final log = _multiSeatRoomLog(title: '满员群', seatCount: hiveMaxRoomSeats, paused: true);
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: {'r-full': log},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      await mount(
        tester,
        const Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(14),
            child: CompanionHiveCard(room: 'r-full'),
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
      );

      expect(find.text('已暂停'), findsOneWidget);
      await openLine(tester, 'r-full');
      expect(find.byKey(const ValueKey('companion-hive-add-member-r-full')), findsNothing);
      expect(find.byKey(const ValueKey('companion-hive-action-resume-r-full')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-hive-action-resume-r-full')));
      await tester.pump();
      expect(watch.calls.any((c) => c[0] == 'say' && c[1] == 'r-full'), isTrue);
    });

    testWidgets('CompanionHiveDock renders pager dots and +N more chip when multiple active rooms exist', (
      tester,
    ) async {
      final log1 = _multiSeatRoomLog(title: '登录重构');
      final log2 = _multiSeatRoomLog(title: '发版检查', each: true);
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [
          (id: 'claude', label: 'Claude'),
          (id: 'codex', label: 'Codex'),
        ],
        sessions: const [],
        rooms: {'r1': log1, 'r2': log2},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      final keptRooms = [
        CompanionHiveRoom(
          id: 'r1',
          host: testPc,
          device: '书房电脑',
          title: '登录重构',
          agents: const [],
          last: hiveNow,
        ),
        CompanionHiveRoom(
          id: 'r2',
          host: testPc,
          device: '书房电脑',
          title: '发版检查',
          agents: const [],
          last: hiveNow - 60000,
        ),
      ];

      var hubOpened = false;
      await mount(
        tester,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: CompanionHiveDock(
                room: 'r1',
                speaking: true,
                allActiveRooms: keptRooms,
                onDismissed: () {},
                onOpenHub: () => hubOpened = true,
              ),
            ),
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
        kept: keptRooms,
      );

      expect(find.text('登录重构'), findsOneWidget);
      expect(find.text('+1 个群'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-dock-dot-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-dock-dot-1')), findsOneWidget);

      // Tap second dot switches active dock card to room 2.
      await tester.tap(find.byKey(const ValueKey('companion-hive-dock-dot-1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('发版检查'), findsOneWidget);
      expect(find.text('登录重构'), findsNothing);

      // Tap +1 more chip invokes onOpenHub.
      await tester.tap(find.byKey(const ValueKey('companion-hive-dock-more')));
      await tester.pump();
      expect(hubOpened, isTrue);
    });
  });

  group('CompanionHiveKey & CompanionHiveSheet', () {
    testWidgets('badge button shows active room count, attention dot, and auto-approve mark', (tester) async {
      final log = _multiSeatRoomLog(title: '登录重构');
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude')],
        sessions: [hiveSession('claude/1', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk])],
        rooms: {'r1': log},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      var tapped = false;

      await mount(
        tester,
        Scaffold(
          body: Center(
            child: CompanionHiveKey(onTap: () => tapped = true, autoApprove: true),
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
      );

      expect(find.byKey(const ValueKey('companion-hive-badge-count')), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-badge-attention-dot')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-badge-auto-approve')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-hive-badge-button')));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('CompanionHiveSheet renders auto-approve toggle, batch HiveAsks, device load, rooms, and footer', (
      tester,
    ) async {
      final log1 = _multiSeatRoomLog(title: '登录重构');
      final log2 = _multiSeatRoomLog(title: '发版检查', each: true);
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [
          (id: 'claude', label: 'Claude'),
          (id: 'codex', label: 'Codex'),
        ],
        sessions: [
          hiveSession('claude/1', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk]),
          hiveSession('codex/1', room: 'r2', seat: 'codex', busy: true, waiting: true, asks: const [_permAsk2]),
        ],
        rooms: {'r1': log1, 'r2': log2},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      final phoneView = HiveHostView(
        id: 'phone',
        name: '这台手机',
        agents: const [(id: 'dsh', label: 'DSH')],
        sessions: const [],
        rooms: const {},
        talk: const [],
      );
      final sources = [
        HiveSource(host: HostRef.local, name: '这台手机', phone: true, watch: _RecordingHiveWatch(phoneView), view: phoneView),
        HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
      ];

      bool? toggledValue;
      String? companionPrompt;

      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showCompanionHiveSheet(
                  context,
                  autoApprove: false,
                  onToggleAutoApprove: (next) => toggledValue = next,
                  onAskCompanion: (prompt) => companionPrompt = prompt,
                ),
                child: const Text('OpenHub'),
              ),
            ),
          ),
        ),
        sources: sources,
      );

      await tester.tap(find.text('OpenHub'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // 1. Header & Auto-Approve pill toggle.
      expect(find.text('蜂巢指挥台'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-auto-approve-toggle')), findsOneWidget);
      expect(find.text('免审批模式'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-hive-auto-approve-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(toggledValue, isTrue);

      // 2. Pinned cross-room HiveAsks with batch Approve All Once (2).
      expect(find.byType(HiveAsks), findsOneWidget);
      expect(find.byKey(const ValueKey('hive-asks-approve-all')), findsOneWidget);
      expect(find.text('全部允许本次 (2)'), findsOneWidget);

      // 3. Connected devices & online load strip + New Room CTA.
      expect(find.byKey(const ValueKey('companion-hive-devices-strip')), findsOneWidget);
      expect(find.text('这台手机'), findsOneWidget);
      expect(find.text('书房电脑'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-new-room')), findsOneWidget);

      // 4. Active rooms list.
      expect(find.byKey(const ValueKey('companion-hive-hub-room-r1')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-hub-room-r2')), findsOneWidget);

      // 5. Footer: Default Helpers opens CompanionHelpersSheet.
      final sheetScroll = find.descendant(of: find.byType(CompanionHiveSheet), matching: find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('companion-hive-open-helpers')),
        200,
        scrollable: sheetScroll,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('companion-hive-open-map')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-open-helpers')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-hive-open-helpers')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHelpersSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(CompanionHelpersSheet))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Quick-prompt "让伙伴汇报" closes sheet and delivers prompt.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('companion-hive-line-r1')),
        -200,
        scrollable: sheetScroll,
      );
      await openLine(tester, 'r1');
      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-action-report-r1')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('companion-hive-action-report-r1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(companionPrompt, '帮我看看「登录重构」现在进展怎么样');
      expect(find.byType(CompanionHiveSheet), findsNothing);
    });

    testWidgets('CompanionHiveSheet open full map pushes HivePage and renders empty state when no rooms', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final emptyView = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: const {},
        talk: const [],
      );
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showCompanionHiveSheet(context),
                child: const Text('OpenEmptyHub'),
              ),
            ),
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: _RecordingHiveWatch(emptyView), view: emptyView)],
      );

      await tester.tap(find.text('OpenEmptyHub'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('companion-hive-hub-empty')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-open-map')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('companion-hive-open-map')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(HivePage), findsOneWidget);
    });

    testWidgets('CompanionHiveDock dismisses cleanly with allActiveRooms, supports disableAnimations, and keeps card state across extraCount changes', (
      tester,
    ) async {
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: {
          'r1': _multiSeatRoomLog(title: '登录重构', seatCount: 2),
          'r2': _multiSeatRoomLog(title: '支付对账', seatCount: 2),
          'r3': _multiSeatRoomLog(title: '消息推送', seatCount: 2),
        },
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      final sources = [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)];

      CompanionHiveRoom mkKept(String id, String title) => CompanionHiveRoom(
        id: id,
        host: testPc,
        device: '书房电脑',
        title: title,
        agents: const [(agent: 'codex', name: 'Codex')],
        last: hiveNow,
        watched: true,
      );

      final r1 = mkKept('r1', '登录重构');
      final r2 = mkKept('r2', '支付对账');
      final r3 = mkKept('r3', '消息推送');

      var primary = ValueNotifier<String?>('r1');
      var extras = ValueNotifier<List<CompanionHiveRoom>>([r1, r2]);
      var dismissedCalls = 0;

      await mount(
        tester,
        Scaffold(
          body: ValueListenableBuilder<String?>(
            valueListenable: primary,
            builder: (_, currentPrimary, _) => ValueListenableBuilder<List<CompanionHiveRoom>>(
              valueListenable: extras,
              builder: (_, currentExtras, _) => CompanionHiveDock(
                room: currentPrimary,
                speaking: true,
                allActiveRooms: currentExtras,
                onDismissed: () {
                  dismissedCalls++;
                  // Realistic parent clears primary while allActiveRooms still retains r1.
                  primary.value = null;
                },
                onOpenHub: () {},
              ),
            ),
          ),
        ),
        sources: sources,
        kept: [r1, r2, r3],
        disableAnimations: true,
      );

      // 1. Adding an unrelated room changes extraCount without remounting CompanionHiveCard.
      final cardElementBefore = tester.element(find.byType(CompanionHiveCard));
      extras.value = [r1, r2, r3];
      await tester.pump();
      expect(tester.element(find.byType(CompanionHiveCard)), same(cardElementBefore));
      expect(find.text('+2 个群'), findsOneWidget);

      // 2. Switching dock dot under disableAnimations: true must not assert RenderAnimatedSize.
      await tester.tap(find.byKey(const ValueKey('companion-hive-dock-dot-1')));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('支付对账'), findsOneWidget);

      Future<void> swipeAway(String roomId) async {
        await tester.drag(find.byKey(ValueKey('hive-$roomId')), const Offset(500, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();
      }

      // 3. Swiping away secondary dot #1 (r2) removes only r2 without crashing or calling parent onDismissed;
      // the next remaining card (r3) slides into slot 1.
      await swipeAway('r2');
      expect(tester.takeException(), isNull);
      expect(dismissedCalls, 0);
      expect(find.text('消息推送'), findsOneWidget);

      // 4. Switch back to primary (r1) and swipe it away while allActiveRooms still holds r1:
      // must call parent onDismissed once and never crash Dismissible.
      await tester.tap(find.byKey(const ValueKey('companion-hive-dock-dot-0')));
      await tester.pump();
      expect(find.text('登录重构'), findsOneWidget);
      await swipeAway('r1');
      expect(tester.takeException(), isNull);
      expect(dismissedCalls, 1);
      expect(find.text('消息推送'), findsOneWidget);

      // 5. Swiping away the final visible room (r3) collapses the dock cleanly and notifies parent.
      await swipeAway('r3');
      expect(tester.takeException(), isNull);
      expect(dismissedCalls, 2);
      expect(find.byType(CompanionHiveCard), findsNothing);
    });

    testWidgets('CompanionHiveCard hides decision options on read-only mesh-neighbour room (watch == null)', (
      tester,
    ) async {
      final view = HiveHostView(
        id: 'mesh-node',
        name: '邻机',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: {'r1': _multiSeatRoomLog(title: '邻机协作', withQuestion: true)},
        talk: const [],
      );
      await mount(
        tester,
        const Scaffold(body: CompanionHiveCard(room: 'r1')),
        sources: [HiveSource(host: testPc, name: '邻机', phone: false, direct: false, watch: null, view: view)],
      );

      expect(find.text('邻机协作'), findsOneWidget);
      // Decision buttons are hidden because watch is null on a read-only mesh neighbour.
      expect(find.byType(HiveKey), findsNothing);
    });

    testWidgets('CompanionHiveKey ignores quiet 0-task and paused rooms', (tester) async {
      RoomLog quietLog() {
        final log = RoomLog();
        log.know(
          RoomRecord.fromJson({
            'id': '1.pc.1',
            'at': [1, 'pc'],
            'time': hiveNow - 60000,
            'by': 'you',
            'open': {'title': '空房间'},
          }, host: () => 'pc')!,
        );
        return log;
      }

      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: {
          'quiet': quietLog(),
          'paused': _multiSeatRoomLog(title: '已暂停任务', paused: true),
        },
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);
      await mount(
        tester,
        Scaffold(body: CompanionHiveKey(onTap: () {})),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
      );

      expect(find.byKey(const ValueKey('companion-hive-badge-count')), findsNothing);
      expect(find.byKey(const ValueKey('companion-hive-badge-attention-dot')), findsNothing);
    });

    testWidgets('CompanionHiveKey lights attention dot for held-up member with empty asks without double-counting', (
      tester,
    ) async {
      final heldOnlyView = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude')],
        sessions: [hiveSession('claude/sess-held', room: 'r1', seat: 'claude', waiting: true, asks: const [])],
        rooms: {'r1': _multiSeatRoomLog(title: '登录重构')},
        talk: const [],
      );
      await mount(
        tester,
        Scaffold(body: CompanionHiveKey(onTap: () {})),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: _RecordingHiveWatch(heldOnlyView), view: heldOnlyView)],
      );

      expect(find.byKey(const ValueKey('companion-hive-badge-attention-dot')), findsOneWidget);
      expect(find.bySemanticsLabel('蜂巢，1 项待处理'), findsOneWidget);

      // Same held-up cell also carrying a structured ask counts once, not twice.
      final withAskView = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude')],
        sessions: [hiveSession('claude/sess-held', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk])],
        rooms: {'r1': _multiSeatRoomLog(title: '登录重构')},
        talk: const [],
      );
      await mount(
        tester,
        Scaffold(body: CompanionHiveKey(onTap: () {})),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: _RecordingHiveWatch(withAskView), view: withAskView)],
      );

      expect(find.byKey(const ValueKey('companion-hive-badge-attention-dot')), findsOneWidget);
      expect(find.bySemanticsLabel('蜂巢，1 项待处理'), findsOneWidget);
    });

    testWidgets('CompanionHiveSheet onOpen waits for openHiveSession before removing sheet without disposed ref error', (
      tester,
    ) async {
      final gate = Completer<void>();
      final choice = _DelayedBackendChoice(gate);
      final chat = _RecordingAgentChat();

      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude')],
        sessions: [hiveSession('claude/sess-9', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk])],
        rooms: {'r1': _multiSeatRoomLog(title: '登录重构')},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);

      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showCompanionHiveSheet(context),
                child: const Text('OpenForAsk'),
              ),
            ),
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
        extraOverrides: [
          agentBackendChoiceProvider.overrideWith(() => choice),
          agentChatProvider.overrideWith(() => chat),
        ],
      );

      await tester.tap(find.text('OpenForAsk'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHiveSheet), findsOneWidget);

      final openBtn = find.descendant(of: find.byType(HiveAskCard), matching: find.byType(IconButton)).first;
      await tester.tap(openBtn);
      await tester.pump();
      // Sheet stays alive while choice.select() is still awaiting so ref is never disposed mid-flight.
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHiveSheet), findsOneWidget);
      expect(choice.selected, ['claude']);

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      expect(chat.resumed, ['sess-9']);
      expect(find.byType(CompanionHiveSheet), findsNothing);
    });

    testWidgets('CompanionHiveSheet dismissed while choice.select awaits does not touch disposed ref or resume', (
      tester,
    ) async {
      final gate = Completer<void>();
      final choice = _DelayedBackendChoice(gate);
      final chat = _RecordingAgentChat();

      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude')],
        sessions: [hiveSession('claude/sess-9', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk])],
        rooms: {'r1': _multiSeatRoomLog(title: '登录重构')},
        talk: const [],
      );
      final watch = _RecordingHiveWatch(view);

      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      late NavigatorState nav;
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder: (context) {
              nav = Navigator.of(context);
              return Center(
                child: FilledButton(
                  onPressed: () => showCompanionHiveSheet(context),
                  child: const Text('OpenForDismiss'),
                ),
              );
            },
          ),
        ),
        sources: [HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view)],
        extraOverrides: [
          agentBackendChoiceProvider.overrideWith(() => choice),
          agentChatProvider.overrideWith(() => chat),
        ],
      );

      await tester.tap(find.text('OpenForDismiss'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHiveSheet), findsOneWidget);

      final openBtn = find.descendant(of: find.byType(HiveAskCard), matching: find.byType(IconButton)).first;
      await tester.tap(openBtn);
      await tester.pump();
      expect(choice.selected, ['claude']);

      // Dismiss the sheet while choice.select() is still in flight so its WidgetRef is disposed.
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHiveSheet), findsNothing);

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      expect(chat.resumed, isEmpty);
    });
  });
}
