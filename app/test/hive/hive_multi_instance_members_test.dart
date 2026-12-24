// Multi-instance Hive room members:
// - Per-seat HiveCell isolation (un-woken, mixed awake/asleep, multi-awake, offline/away)
//   and model/effort/cwd projection
// - NewRoomSheet multi-instance drafting + per-member config -> RoomMemberSpec
// - In-room parity across RoomSide, RoomPage._members, room_actions.dart, and
//   HiveMemberConfigSheet (add duplicate backend, configure, cwd-reset note, reset,
//   kick with confirmation, and 0-active-members empty CTA)

import 'dart:convert';

import 'package:dsh_app/state/agent_backend_state.dart' show activeAgentBackendProvider, agentNewChatCwdProvider;
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/models_state.dart';
import 'package:dsh_app/state/risk_notice_store.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/hive/hive_page.dart' show HivePage, hiveClockProvider;
import 'package:dsh_app/ui/hive/hive_menu.dart';
import 'package:dsh_app/ui/hive/hive_recipient.dart' show HiveDial;
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:dsh_app/ui/hive/room_side.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';
import 'hive_seats.dart';

class _TestRiskStore implements RiskNoticeStore {
  @override
  Future<bool> silenced(String id) async => false;

  @override
  Future<void> silence(String id) async {}
}

class _FixedSettings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(loaded: true, hiveAcross: true);
}

class _FixedHost extends ActiveHostController {
  _FixedHost(this._host);
  final HostRef _host;
  @override
  HostRef build() => _host;
}

class _CurrentDsh extends CurrentSessionController {
  @override
  String? build() => 'active';
}

class _RecordingMultiWatch extends HiveWatch {
  _RecordingMultiWatch(HiveHostView initial) : super(AgentChannel(() => throw const DshClosedException('test'))) {
    view = initial;
  }

  final opened = <({String text, List<RoomMemberSpec>? members, String? cwd, bool each})>[];
  final added = <({String room, List<RoomMemberSpec> members})>[];
  final configured = <({
    String room,
    String seat,
    String? name,
    bool clearName,
    String? model,
    bool clearModel,
    String? effort,
    bool clearEffort,
    String? cwd,
    bool clearCwd,
    String? mode,
    bool clearMode,
    bool? reset,
  })>[];
  final removed = <(String, String)>[];
  Object? configureError;

  @override
  Future<String> openRoom({
    required String text,
    List<String> agents = const [],
    List<RoomMemberSpec>? members,
    String? title,
    String? cwd,
    Map<String, String> folders = const {},
    Map<String, String> modes = const {},
    bool each = false,
    List<String> first = const [],
  }) async {
    opened.add((text: text, members: members, cwd: cwd, each: each));
    return 'r-new';
  }

  @override
  Future<List<RoomSeat>> addSeat(String room, List<RoomMemberSpec> members) async {
    added.add((room: room, members: List.of(members)));
    return [
      for (final (i, m) in members.indexed)
        (
          id: '${m.agent}-added-${i + 1}',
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
    if (configureError case final error?) throw error;
    configured.add((
      room: room,
      seat: seat,
      name: name,
      clearName: clearName,
      model: model,
      clearModel: clearModel,
      effort: effort,
      clearEffort: clearEffort,
      cwd: cwd,
      clearCwd: clearCwd,
      mode: mode,
      clearMode: clearMode,
      reset: reset,
    ));
    return (seat: null, reset: reset == true || cwd != null || clearCwd);
  }

  @override
  Future<void> removeSeat(String room, String seat) async => removed.add((room, seat));
}

RoomLog _multiInstanceLog({bool emptySeats = false}) {
  final log = RoomLog();
  var clock = 0;
  void put(Map<String, Object?> body) {
    final id = '${++clock}.pc.$clock';
    log.know(
      RoomRecord.fromJson({
        'id': id,
        'at': [clock, 'pc'],
        'time': hiveNow - 60_000 + clock * 1000,
        ...body,
      }, host: () => 'pc')!,
    );
  }

  put({
    'by': 'you',
    'open': {'title': '多实例协作', 'cwd': '/work/app'},
  });
  if (!emptySeats) {
    put({
      'by': 'you',
      'seat': {
        'id': 'codex',
        'agent': 'codex',
        'node': 'pc',
        'label': 'Codex',
        'name': '雪松',
        'model': 'gpt-5.4',
        'effort': 'high',
        'cwd': '/work/backend',
        'mode': 'auto',
      },
    });
    put({
      'by': 'you',
      'seat': {
        'id': 'codex-2',
        'agent': 'codex',
        'node': 'pc',
        'label': 'Codex',
        'name': '云杉',
        'model': 'gpt-5.4-mini',
        'effort': 'low',
        'cwd': '/work/frontend',
        'mode': 'read-only',
      },
    });
    put({
      'by': 'codex',
      'say': '我负责后端接口。',
      'to': <String>[],
    });
    put({
      'by': 'codex-2',
      'say': '我负责前端页面。',
      'to': <String>[],
    });
  }
  return log;
}

({HiveSource source, HiveModel model, HiveRoom room, _RecordingMultiWatch watch}) _buildMultiRoom({
  List<HiveSession> sessions = const [],
  bool emptySeats = false,
  bool web = false,
}) {
  final log = _multiInstanceLog(emptySeats: emptySeats);
  final view = HiveHostView(
    id: 'pc',
    name: '书房电脑',
    agents: [
      if (web) (id: 'dsh', label: 'DSH'),
      (id: 'claude', label: 'Claude'),
      (id: 'codex', label: 'Codex'),
      (id: 'acp:agy', label: 'Antigravity'),
    ],
    sessions: sessions,
    rooms: {'r1': log},
    talk: const [],
  );
  final watch = _RecordingMultiWatch(view);
  final source = HiveSource(
    host: const HostRef.ssh('pc'),
    name: '书房电脑',
    phone: false,
    view: view,
    watch: watch,
    defaultModes: const {'claude': 'acceptEdits', 'codex': 'auto', 'acp:agy': 'default'},
  );
  final model = HiveModel.of([source]);
  return (source: source, model: model, room: model.room('r1')!, watch: watch);
}

/// Picks [item] from the menu at the end of the line of [member] in the new room's list.
Future<void> _fromMenu(WidgetTester tester, String member, String item) async {
  final dots = find.byWidgetPredicate((widget) => widget is HiveMenu && widget.label == '$member 更多');
  await tester.ensureVisible(dots);
  await tester.tap(dots);
  await pumpFrames(tester);
  await tester.tap(find.text(item).last);
  await pumpFrames(tester);
}

void main() {
  setUpAll(loadTestFonts);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Multi-instance HiveCell state & helpers', () {
    test('un-woken seats of the same backend get distinct per-seat cell IDs and never collide', () {
      final s = _buildMultiRoom();
      final room = s.room;

      expect(room.cells['codex'], 'ssh:pc/room/r1/codex');
      expect(room.cells['codex-2'], 'ssh:pc/room/r1/codex-2');

      final c1 = s.model.who(room.cells['codex'])!;
      final c2 = s.model.who(room.cells['codex-2'])!;
      expect(c1.id, isNot(c2.id));
      expect((c1.device, c1.name, c1.model, c1.effort, c1.cwd, c1.mode), (
        0,
        '雪松',
        'gpt-5.4',
        'high',
        '/work/backend',
        'auto',
      ));
      expect((c2.device, c2.name, c2.model, c2.effort, c2.cwd, c2.mode), (
        0,
        '云杉',
        'gpt-5.4-mini',
        'low',
        '/work/frontend',
        'read-only',
      ));

      // Honeycomb map stays clean: 1 base cell per agent (plus you).
      expect(s.model.cells.values.where((c) => c.agent == 'codex'), hasLength(1));

      // Events from both un-woken seats remain intact with distinct authors.
      final says = s.model.events.where((e) => e.kind == HiveEventKind.say).toList();
      expect(says.map((e) => e.from), ['ssh:pc/room/r1/codex', 'ssh:pc/room/r1/codex-2']);
    });

    test('mixed awake/asleep and multi-awake sessions merge live model/effort/cwd cleanly without collision', () {
      // 1) codex wakes up with live model/effort/cwd while codex-2 stays asleep.
      final mixed = _buildMultiRoom(
        sessions: [
          hiveSession(
            'codex/s1',
            room: 'r1',
            seat: 'codex',
            cwd: '/work/backend-live',
            busy: true,
            mode: 'full-access',
            model: 'gpt-5.4-pro',
            effort: 'xhigh',
          ),
        ],
      );
      final live1 = mixed.model.who(mixed.room.cells['codex'])!;
      final asleep2 = mixed.model.who(mixed.room.cells['codex-2'])!;
      expect(live1.id, 'ssh:pc/codex');
      expect((live1.session, live1.name, live1.model, live1.effort, live1.cwd, live1.mode), (
        'codex/s1',
        '雪松',
        'gpt-5.4-pro',
        'xhigh',
        '/work/backend-live',
        'full-access',
      ));
      expect(asleep2.id, 'ssh:pc/room/r1/codex-2');
      expect((asleep2.session, asleep2.name, asleep2.model, asleep2.effort, asleep2.cwd, asleep2.mode), (
        null,
        '云杉',
        'gpt-5.4-mini',
        'low',
        '/work/frontend',
        'read-only',
      ));

      // 2) Both codex instances awake simultaneously -> 2 distinct live cells on the map.
      final bothAwake = _buildMultiRoom(
        sessions: [
          hiveSession('codex/s1', room: 'r1', seat: 'codex', cwd: '/work/backend', model: 'gpt-5.4', effort: 'high'),
          hiveSession('codex/s2', room: 'r1', seat: 'codex-2', cwd: '/work/frontend', model: 'gpt-5.4-mini', effort: 'low'),
        ],
      );
      expect(bothAwake.room.cells['codex'], 'ssh:pc/codex');
      expect(bothAwake.room.cells['codex-2'], 'ssh:pc/codex/s2');
      expect(bothAwake.model.cells['ssh:pc/codex']!.name, '雪松');
      expect(bothAwake.model.cells['ssh:pc/codex/s2']!.name, '云杉');
      expect(bothAwake.model.cells['ssh:pc/codex']!.model, 'gpt-5.4');
      expect(bothAwake.model.cells['ssh:pc/codex/s2']!.model, 'gpt-5.4-mini');
    });

    test('offline/away multi-instance seats include roomId/seat.id and never overwrite each other', () {
      final log = _multiInstanceLog();
      // Only phone is online; pc (where both codex seats live) is unreachable.
      final phone = HiveSource(
        host: HostRef.local,
        name: '这台手机',
        phone: true,
        view: HiveHostView(
          id: 'phone',
          name: 'phone',
          agents: const [(id: 'dsh', label: 'DSH')],
          sessions: const [],
          rooms: {'r1': log},
          talk: const [],
        ),
      );
      final model = HiveModel.of([phone]);
      final room = model.room('r1')!;
      expect(room.cells['codex'], 'away:pc/r1/codex');
      expect(room.cells['codex-2'], 'away:pc/r1/codex-2');
      final a1 = model.who(room.cells['codex'])!;
      final a2 = model.who(room.cells['codex-2'])!;
      expect((a1.device, a1.name, a1.model, a1.effort, a1.cwd), (-1, '雪松', 'gpt-5.4', 'high', '/work/backend'));
      expect((a2.device, a2.name, a2.model, a2.effort, a2.cwd), (-1, '云杉', 'gpt-5.4-mini', 'low', '/work/frontend'));
    });

    test('addHiveSeat, configureHiveSeat, and openHiveRoom forward to watch and reject disconnected rooms', () async {
      final s = _buildMultiRoom();
      const spec = RoomMemberSpec(agent: 'codex', name: '探路', model: 'gpt-5.4', effort: 'high', cwd: '/work/qa');
      final seats = await addHiveSeat(s.room, [spec]);
      expect(seats, hasLength(1));
      expect(s.watch.added.single.members, [spec]);

      final res = await configureHiveSeat(s.room, 'codex', model: 'gpt-5.4-pro', clearEffort: true);
      expect(res.reset, isFalse);
      expect(s.watch.configured.single.model, 'gpt-5.4-pro');
      expect(s.watch.configured.single.clearEffort, isTrue);

      final roomId = await openHiveRoom(s.source, text: 'go', members: [spec]);
      expect(roomId, 'r-new');
      expect(s.watch.opened.single.members, [spec]);

      final offline = HiveSource(host: s.source.host, name: 'PC', phone: false, view: s.source.view);
      final offlineRoom = HiveModel.of([offline]).room('r1')!;
      await expectLater(() => addHiveSeat(offlineRoom, [spec]), throwsA(isA<DshClosedException>()));
      await expectLater(() => configureHiveSeat(offlineRoom, 'codex', name: 'x'), throwsA(isA<DshClosedException>()));
    });
  });

  group('NewRoomSheet multi-instance creation & config', () {
    testWidgets('explicitly invites the current DSH conversation without member overrides', (tester) async {
      usePhoneView(tester);
      SharedPreferences.setMockInitialValues({});
      final s = _buildMultiRoom(web: true);
      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            activeAgentBackendProvider.overrideWithValue(null),
            currentSessionProvider.overrideWith(_CurrentDsh.new),
            hiveSourcesProvider.overrideWithValue([s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            agentNewChatCwdProvider.overrideWithValue('/work/app'),
          ],
          const HivePage(),
        ),
      );
      await pumpFrames(tester);
      await tester.tap(find.byTooltip('拉一个群'));
      await pumpFrames(tester);
      await tester.enterText(find.byType(TextField).first, '继续审查');
      await pumpFrames(tester);
      await _fromMenu(tester, 'DSH', '配置成员');
      final toggle = find.byKey(const ValueKey('hive-use-current-dsh'));
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      await tester.tap(toggle);
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('member-config-cwd-input')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      await tester.ensureVisible(find.text('开始'));
      await tester.tap(find.text('开始'));
      await pumpFrames(tester);
      final member = s.watch.opened.single.members!.singleWhere((m) => m.agent == 'dsh');
      expect(member.session, 'dsh/active');
      expect([member.cwd, member.mode, member.model, member.effort], everyElement(isNull));
    });

    testWidgets('adds multiple instances of the same backend, edits per-member config, and submits RoomMemberSpec list', (
      tester,
    ) async {
      usePhoneView(tester);
      SharedPreferences.setMockInitialValues({
        'agent_defaults.ssh.pc.codex': jsonEncode({
          'learned': true,
          'mode': 'auto',
          'models': [
            {'id': 'gpt-5.4', 'label': 'GPT-5.4', 'description': '主力推理'},
            {'id': 'gpt-5.4-mini', 'label': 'GPT-5.4 Mini', 'description': '快速轻量'},
          ],
          'efforts': [
            {'id': 'low', 'label': '低'},
            {'id': 'medium', 'label': '中'},
            {'id': 'high', 'label': '高'},
          ],
        }),
      });
      final s = _buildMultiRoom();

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWith((ref) => [s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            agentNewChatCwdProvider.overrideWithValue('/work/app'),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          const HivePage(),
        ),
      );
      await pumpFrames(tester);

      await tester.tap(find.byTooltip('拉一个群'));
      await pumpFrames(tester);
      await tester.enterText(find.byType(TextField).first, '双 Codex 分工审查');
      await pumpFrames(tester);

      // Remove Antigravity so default picks are [Claude, Codex].
      final who = find.byKey(const ValueKey('new-room-who'));
      await tester.tap(find.descendant(of: who, matching: find.text('Antigravity')));
      await pumpFrames(tester);

      // One more Codex from the menu at the end of its line.
      await _fromMenu(tester, 'Codex', '再加一个 Codex');

      // Each instance has a line of its own.
      expect(find.descendant(of: who, matching: find.text('Codex #1')), findsOneWidget);
      expect(find.descendant(of: who, matching: find.text('Codex #2')), findsOneWidget);

      // Configure name, model, effort, cwd, and mode of the second.
      await _fromMenu(tester, 'Codex #2', '配置成员');

      expect(find.text('配置 Codex'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), '审查员');
      await pumpFrames(tester);

      // Pick GPT-5.4 Mini from ModelCardGrid + high effort from SegmentedPill.
      await tester.ensureVisible(find.byKey(const ValueKey('member-config-model-gpt-5.4-mini')));
      await tester.tap(find.byKey(const ValueKey('member-config-model-gpt-5.4-mini')));
      await pumpFrames(tester);

      final effortPill = find.byKey(const ValueKey('member-config-effort-pill'));
      await tester.ensureVisible(effortPill);
      await tester.tap(find.descendant(of: effortPill, matching: find.text('高')));
      await pumpFrames(tester);

      final cwdInput = find.byKey(const ValueKey('member-config-cwd-input'));
      await tester.ensureVisible(cwdInput);
      await tester.enterText(cwdInput, '/work/review');
      await pumpFrames(tester);

      final readOnlyChip = find.byKey(const ValueKey('member-config-mode-read-only'));
      await tester.ensureVisible(readOnlyChip);
      await tester.tap(readOnlyChip);
      await pumpFrames(tester);

      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);

      // Draft row displays custom name + concise config summary.
      expect(find.text('审查员'), findsWidgets);
      expect(find.textContaining('gpt-5.4-mini'), findsOneWidget);
      expect(find.textContaining('review'), findsOneWidget);

      // Start the room and verify structured RoomMemberSpec payload (and per-instance first flag!).
      await tester.ensureVisible(find.text('开始'));
      await tester.tap(find.text('开始'));
      await pumpFrames(tester);

      expect(s.watch.opened, hasLength(1));
      final members = s.watch.opened.single.members!;
      expect(members, hasLength(3));
      expect((members[0].agent, members[0].first), ('claude', true));
      expect((members[1].agent, members[1].name, members[1].first), ('codex', null, false));
      expect(
        (members[2].agent, members[2].name, members[2].model, members[2].effort, members[2].cwd, members[2].mode, members[2].first),
        ('codex', '审查员', 'gpt-5.4-mini', 'high', '/work/review', 'read-only', false),
      );
    });

    testWidgets('adds a pre-configured instance via + 添加成员 and removes a draft instance cleanly', (tester) async {
      usePhoneView(tester);
      final s = _buildMultiRoom();
      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWith((ref) => [s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            agentNewChatCwdProvider.overrideWithValue('/work/app'),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          const HivePage(),
        ),
      );
      await pumpFrames(tester);

      await tester.tap(find.byTooltip('拉一个群'));
      await pumpFrames(tester);
      await tester.enterText(find.byType(TextField).first, '双 Claude 协同');
      await pumpFrames(tester);

      // Tap '+ 添加成员' in NewRoomSheet to add a 2nd Claude instance directly via sheet.
      final addBtn = find.byKey(const ValueKey('new-room-add-member'));
      await tester.ensureVisible(addBtn);
      await tester.tap(addBtn);
      await pumpFrames(tester);
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), '二号选手');
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(find.text('二号选手'), findsWidgets);

      // Set up '二号选手' from its menu and remove it from the draft list there.
      await _fromMenu(tester, '二号选手', '配置成员');
      final removeDraft = find.byKey(const ValueKey('member-config-draft-remove'));
      await tester.ensureVisible(removeDraft);
      await tester.tap(removeDraft);
      await pumpFrames(tester);
      expect(find.text('二号选手'), findsNothing);
    });
  });

  group('In-room Human UI parity (RoomSide, RoomPage._members, HiveMemberConfigSheet)', () {
    testWidgets('RoomSide renders multi-instance config badges, adds duplicate backend, configures active seat, resets, and kicks', (
      tester,
    ) async {
      usePhoneView(tester);
      final removedSeats = <String>[];
      final s = _buildMultiRoom(
        sessions: [
          hiveSession('codex/s1', room: 'r1', seat: 'codex', cwd: '/work/backend', model: 'gpt-5.4', effort: 'high'),
        ],
      );
      final activeCodexCellId = s.room.cells['codex']!;

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          Scaffold(
            body: RoomSide(
              room: s.room,
              model: s.model,
              now: hiveNow,
              onEnter: (_) {},
              onSayTo: (_) {},
              onSeatRemoved: removedSeats.add,
            ),
          ),
        ),
      );
      await pumpFrames(tester);

      // Both Codex instances are visually distinct with their names & config badges.
      expect(seatText('雪松'), findsOneWidget);
      expect(seatText('云杉'), findsOneWidget);
      expect(find.text('gpt-5.4 · 高'), findsNothing, reason: 'said when asked');
      await unfoldSeats(tester);
      expect(find.text('gpt-5.4 · 高'), findsOneWidget);
      expect(find.text('gpt-5.4-mini · 低'), findsOneWidget);
      expect(find.text('backend'), findsOneWidget);
      expect(find.text('frontend'), findsOneWidget);

      // 1) Add ANOTHER Codex instance from RoomSide '+ 添加成员'.
      await tester.tap(find.byKey(const ValueKey('room-side-add-member')));
      await pumpFrames(tester);
      expect(find.text('Codex ×2'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('member-config-agent-pc/codex')));
      await pumpFrames(tester);
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), '测试员');
      await tester.enterText(find.byKey(const ValueKey('member-config-model-input')), 'gpt-5.4-nano');
      final effortPill = find.byKey(const ValueKey('member-config-effort-pill'));
      await tester.ensureVisible(effortPill);
      await tester.tap(find.descendant(of: effortPill, matching: find.text('中')));
      await tester.enterText(find.byKey(const ValueKey('member-config-cwd-input')), '/work/tests');
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);

      expect(s.watch.added, hasLength(1));
      expect(s.watch.added.single.room, 'r1');
      final added = s.watch.added.single.members.single;
      expect((added.agent, added.name, added.model, added.effort, added.cwd), (
        'codex',
        '测试员',
        'gpt-5.4-nano',
        'medium',
        '/work/tests',
      ));

      // 2) Configure active seat 雪松 via room_actions -> room-seat-configure -> HiveMemberConfigSheet.
      await tester.tap(find.byKey(ValueKey('room-seat-manage-$activeCodexCellId')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('room-seat-configure')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('room-seat-configure')));
      await pumpFrames(tester);

      // Active seat shows subtle workspace-change reset note.
      expect(find.byKey(const ValueKey('member-config-cwd-reset-note')), findsOneWidget);

      // Validation error on '@' stays inline.
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), 'bad@name');
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('member-config-error')), findsOneWidget);

      // Valid update sends only changed fields (name + cwd).
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), '架构师');
      await tester.enterText(find.byKey(const ValueKey('member-config-cwd-input')), '/work/api');
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);

      expect(s.watch.configured, hasLength(1));
      expect((s.watch.configured.single.seat, s.watch.configured.single.name, s.watch.configured.single.cwd), (
        'codex',
        '架构师',
        '/work/api',
      ));

      // 3) Reset session & Kick seat directly inside HiveMemberConfigSheet.
      await tester.tap(find.byKey(ValueKey('room-seat-manage-$activeCodexCellId')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('room-seat-configure')));
      await pumpFrames(tester);
      final resetBtn = find.byKey(const ValueKey('member-config-reset'));
      await tester.ensureVisible(resetBtn);
      await tester.tap(resetBtn);
      await pumpFrames(tester);
      expect(s.watch.configured.last.reset, isTrue);

      await tester.tap(find.byKey(ValueKey('room-seat-manage-$activeCodexCellId')));
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('room-seat-configure')));
      await pumpFrames(tester);
      final removeBtn = find.byKey(const ValueKey('member-config-remove'));
      await tester.ensureVisible(removeBtn);
      await tester.tap(removeBtn);
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('room-seat-remove-confirm')));
      await pumpFrames(tester);
      expect(s.watch.removed, [('r1', 'codex')]);
      expect(removedSeats, ['codex']);
    });

    testWidgets('RoomPage mobile members sheet exposes + 添加成员 and adds a member', (tester) async {
      usePhoneView(tester);
      final s = _buildMultiRoom();

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          const RoomPage(room: 'r1'),
        ),
      );
      await pumpFrames(tester);

      await tester.tap(find.byType(HiveDial));
      await pumpFrames(tester);
      expect(seatText('雪松'), findsOneWidget);
      expect(seatText('云杉'), findsOneWidget);
      await unfoldSeats(tester);
      expect(find.text('gpt-5.4 · 高'), findsOneWidget);

      final addBtn = find.byKey(const ValueKey('room-members-add-member'));
      expect(addBtn, findsOneWidget);
      await tester.tap(addBtn);
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(s.watch.added, hasLength(1));
    });

    testWidgets('0-active-members room shows clean CTA in both RoomPage._members and RoomSide', (tester) async {
      usePhoneView(tester);
      final empty = _buildMultiRoom(emptySeats: true);

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([empty.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          const RoomPage(room: 'r1'),
        ),
      );
      await pumpFrames(tester);

      expect(find.byKey(const ValueKey('room-dial-empty')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(HiveDial));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('room-members-empty')), findsOneWidget);
      expect(find.text('群里还没有成员'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('room-members-empty-add')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('member-config-backends')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(empty.watch.added, hasLength(1));
    });

    testWidgets('HiveMemberConfigSheet sends clear* flags when overrides are cleared, handles DSH modelCatalog, and surfaces RPC errors inline', (
      tester,
    ) async {
      usePhoneView(tester);
      final s = _buildMultiRoom();
      final codexCellId = s.room.cells['codex']!;

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
            modelCatalogProvider.overrideWith((ref) async => testCatalog),
          ],
          Scaffold(
            body: RoomSide(room: s.room, model: s.model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}),
          ),
        ),
      );
      await pumpFrames(tester);

      // Tap config pill directly on 雪松 row to jump into HiveMemberConfigSheet.
      await unfoldSeats(tester);
      await tester.tap(find.text('gpt-5.4 · 高'));
      await pumpFrames(tester);

      // Clear name, model, effort (back to Default), and cwd (back to room default).
      await tester.enterText(find.byKey(const ValueKey('member-config-name')), '');
      await tester.enterText(find.byKey(const ValueKey('member-config-model-input')), '');
      final effortPill = find.byKey(const ValueKey('member-config-effort-pill'));
      await tester.ensureVisible(effortPill);
      await tester.tap(find.descendant(of: effortPill, matching: find.text('默认')));
      final cwdDefault = find.byKey(const ValueKey('member-config-cwd-default'));
      await tester.ensureVisible(cwdDefault);
      await tester.tap(cwdDefault);
      await pumpFrames(tester);

      // Surface RPC error inline first without losing edits.
      s.watch.configureError = const DshRemoteException('bad-request', 'invalid workspace path');
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('member-config-error')), findsOneWidget);
      expect(find.textContaining('invalid workspace path'), findsOneWidget);

      // Succeed on retry and verify all 4 clear* flags are sent.
      s.watch.configureError = null;
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);
      expect(s.watch.configured, hasLength(1));
      final call = s.watch.configured.single;
      expect((call.clearName, call.clearModel, call.clearEffort, call.clearCwd), (true, true, true, true));

      // Verify manage button key is unique for un-woken seat.
      expect(find.byKey(ValueKey('room-seat-manage-$codexCellId')), findsOneWidget);
    });

    testWidgets('DSH backend in HiveMemberConfigSheet renders modelCatalogProvider via ModelCardGrid and submits provider/model', (
      tester,
    ) async {
      usePhoneView(tester);
      final log = _multiInstanceLog();
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [
          (id: 'dsh', label: 'DSH'),
          (id: 'codex', label: 'Codex'),
        ],
        sessions: const [],
        rooms: {'r1': log},
        talk: const [],
      );
      final watch = _RecordingMultiWatch(view);
      final source = HiveSource(
        host: const HostRef.ssh('pc'),
        name: '书房电脑',
        phone: false,
        view: view,
        watch: watch,
      );
      final model = HiveModel.of([source]);
      final room = model.room('r1')!;

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
            modelCatalogProvider.overrideWith((ref) async => testCatalog),
          ],
          Scaffold(
            body: RoomSide(room: room, model: model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}),
          ),
        ),
      );
      await pumpFrames(tester);

      await tester.tap(find.byKey(const ValueKey('room-side-add-member')));
      await pumpFrames(tester);
      // DSH is first agent -> ModelCardGrid shows testCatalog models!
      expect(find.byKey(const ValueKey('member-config-model-grid')), findsOneWidget);
      final v4ProCard = find.byKey(const ValueKey('member-config-model-deepseek-official/deepseek-v4-pro'));
      await tester.ensureVisible(v4ProCard);
      await tester.tap(v4ProCard);
      await pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('member-config-submit')));
      await pumpFrames(tester);

      expect(watch.added, hasLength(1));
      expect(watch.added.single.members.single.agent, 'dsh');
      expect(watch.added.single.members.single.model, 'deepseek-official/deepseek-v4-pro');
    });

    testWidgets('cancelling draft member edit preserves selected starters in NewRoomSheet', (tester) async {
      usePhoneView(tester);
      final s = _buildMultiRoom();

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWith((ref) => [s.source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            agentNewChatCwdProvider.overrideWithValue('/work/app'),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
          ],
          const HivePage(),
        ),
      );
      await pumpFrames(tester);

      await tester.tap(find.byTooltip('拉一个群'));
      await pumpFrames(tester);
      await tester.enterText(find.byType(TextField).first, '保留开场选择');
      await pumpFrames(tester);

      // Select Codex as an extra starter while _drafts is still null (default negative IDs).
      final firstSection = find.byKey(const ValueKey('new-room-first'));
      final codexStarter = find.descendant(of: firstSection, matching: find.text('Codex'));
      await tester.ensureVisible(codexStarter);
      await tester.tap(codexStarter);
      await pumpFrames(tester);

      // Open Codex draft config sheet, then cancel/dismiss it without saving.
      await _fromMenu(tester, 'Codex', '配置成员');
      expect(find.byKey(const ValueKey('member-config-name')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await pumpFrames(tester);
      expect(find.byKey(const ValueKey('member-config-name')), findsNothing);

      // Submit and verify BOTH Claude (default) and Codex (picked before cancel) remain starters.
      final openBtn = find.widgetWithText(FilledButton, '开始');
      await tester.ensureVisible(openBtn);
      await tester.tap(openBtn);
      await pumpFrames(tester);

      expect(s.watch.opened, hasLength(1));
      final members = s.watch.opened.single.members!;
      final claude = members.firstWhere((m) => m.agent == 'claude');
      final codex = members.firstWhere((m) => m.agent == 'codex');
      expect(claude.first, isTrue);
      expect(codex.first, isTrue);
    });

    testWidgets('offline/away seat config sheet shows roomMemberAway and hides room.source catalog/browse', (
      tester,
    ) async {
      usePhoneView(tester);
      SharedPreferences.setMockInitialValues({
        'agent_defaults.local.codex': jsonEncode({
          'learned': true,
          'models': [
            {'id': 'local-only-model', 'label': 'Local Only'},
          ],
        }),
      });
      final log = _multiInstanceLog();
      final phoneView = HiveHostView(
        id: 'phone',
        name: '这台手机',
        agents: const [(id: 'dsh', label: 'DSH')],
        sessions: const [],
        rooms: {'r1': log},
        talk: const [],
      );
      final watch = _RecordingMultiWatch(phoneView);
      final phone = HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: phoneView, watch: watch);
      final model = HiveModel.of([phone]);
      final room = model.room('r1')!;
      expect(model.who(room.cells['codex'])!.device, -1);

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(HostRef.local)),
            hiveSourcesProvider.overrideWithValue([phone]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
            riskNoticeStoreProvider.overrideWithValue(_TestRiskStore()),
            modelCatalogProvider.overrideWith((ref) async => testCatalog),
          ],
          Scaffold(
            body: RoomSide(room: room, model: model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}),
          ),
        ),
      );
      await pumpFrames(tester);

      await unfoldSeats(tester);
      await tester.tap(find.text('gpt-5.4 · 高'));
      await pumpFrames(tester);

      // Header shows roomMemberAway ('没连上'), NOT room.source.name ('这台手机').
      final hostLabel = find.byKey(const ValueKey('member-config-host-label'));
      expect(hostLabel, findsOneWidget);
      expect(tester.widget<Text>(hostLabel).data, '没连上');
      expect(find.text('这台手机'), findsNothing);
      // Must NOT leak room.source's model catalog or local directory browse button.
      expect(find.byKey(const ValueKey('member-config-model-grid')), findsNothing);
      expect(find.byKey(const ValueKey('member-config-cwd-browse')), findsNothing);
      expect(find.byKey(const ValueKey('member-config-model-input')), findsOneWidget);
    });

    testWidgets('room at 16-seat limit shows seat limit note instead of add member button', (tester) async {
      usePhoneView(tester);
      final log = RoomLog();
      var clock = 0;
      void put(Map<String, Object?> body) {
        final id = '${++clock}.pc.$clock';
        log.know(
          RoomRecord.fromJson({
            'id': id,
            'at': [clock, 'pc'],
            'time': hiveNow - 60_000 + clock * 1000,
            ...body,
          }, host: () => 'pc')!,
        );
      }

      put({
        'by': 'you',
        'open': {'title': '满员群'},
      });
      for (var i = 1; i <= hiveMaxRoomSeats; i++) {
        put({
          'by': 'you',
          'seat': {'id': 'codex-$i', 'agent': 'codex', 'node': 'pc', 'label': 'Codex', 'name': '成员$i'},
        });
      }
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'codex', label: 'Codex')],
        sessions: const [],
        rooms: {'r-full': log},
        talk: const [],
      );
      final watch = _RecordingMultiWatch(view);
      final source = HiveSource(host: const HostRef.ssh('pc'), name: '书房电脑', phone: false, view: view, watch: watch);
      final model = HiveModel.of([source]);
      final room = model.room('r-full')!;

      await tester.pumpWidget(
        testApp(
          overrides: [
            activeHostProvider.overrideWith(() => _FixedHost(const HostRef.ssh('pc'))),
            hiveSourcesProvider.overrideWithValue([source]),
            settingsProvider.overrideWith(_FixedSettings.new),
            hiveClockProvider.overrideWithValue(() => hiveNow),
          ],
          Scaffold(
            body: RoomSide(room: room, model: model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}),
          ),
        ),
      );
      await pumpFrames(tester);

      expect(find.byKey(const ValueKey('room-side-add-member')), findsNothing);
      expect(find.byKey(const ValueKey('room-side-seat-limit')), findsOneWidget);
      expect(find.text('每个群最多 16 位成员'), findsOneWidget);
    });
  });
}
