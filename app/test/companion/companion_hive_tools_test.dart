// Tests Companion Super Agent Hive tools, two-tier approval/bypass gate,
// capability backward-compat gating, CompanionHive._refresh() member sync,
// and Light Mode tool observability + interactive approval flow.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_hive_tools.dart';
import 'package:dsh_app/companion/companion_light.dart';
import 'package:dsh_app/companion/companion_local.dart';
import 'package:dsh_app/companion/companion_memory.dart';
import 'package:dsh_app/companion/companion_session_tools.dart';
import 'package:dsh_app/companion/companion_tool_state.dart';
import 'package:dsh_app/state/agent_known_state.dart';
import 'package:dsh_app/state/agent_settings_state.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

import 'companion_hive_support.dart';

class _FakeSessionToolsConnection extends DshConnection {
  _FakeSessionToolsConnection() : super(Uri.parse('http://127.0.0.1:9'));

  final postedResults = <Map<String, Object?>>[];
  StreamController<Uint8List>? stream;
  String? token;

  @override
  Future<DshHttpStreamResponse> postJsonStream(
    String path,
    Object? body, {
    required DshHttpAbort abort,
    Duration? headerTimeout,
    Duration? idleTimeout = const Duration(seconds: 20),
  }) async {
    token = 'tok-1';
    final controller = stream = StreamController<Uint8List>();
    controller.add(Uint8List.fromList(utf8.encode('${jsonEncode({'type': 'ready', 'token': token})}\n')));
    return DshHttpStreamResponse(200, 'application/x-ndjson', controller.stream, () async {
      if (!controller.isClosed) await controller.close();
    });
  }

  @override
  Future<DshHttpResponse> postJson(String path, Object? body, {Duration? timeout}) async {
    postedResults.add(Map<String, Object?>.from(body! as Map));
    return DshHttpResponse(200, 'application/json', Uint8List.fromList(utf8.encode('{}')));
  }

  void sendFrame(Map<String, Object?> frame) {
    stream!.add(Uint8List.fromList(utf8.encode('${jsonEncode(frame)}\n')));
  }

  Future<void> closeStream() async {
    if (stream != null && !stream!.isClosed) await stream!.close();
  }
}

http.Response _sseMessage({
  String? text,
  List<({String id, String name, Map<String, Object?> input})> toolUses = const [],
  String? stopReason,
}) {
  final events = <Map<String, Object?>>[
    {
      'type': 'message_start',
      'message': {
        'id': 'm',
        'role': 'assistant',
        'content': <Object?>[],
        'usage': {'input_tokens': 1, 'output_tokens': 0},
      },
    },
  ];
  var index = 0;
  if (text != null) {
    events.addAll([
      {
        'type': 'content_block_start',
        'index': index,
        'content_block': {'type': 'text', 'text': ''},
      },
      {
        'type': 'content_block_delta',
        'index': index,
        'delta': {'type': 'text_delta', 'text': text},
      },
      {'type': 'content_block_stop', 'index': index},
    ]);
    index++;
  }
  for (final tool in toolUses) {
    events.addAll([
      {
        'type': 'content_block_start',
        'index': index,
        'content_block': {'type': 'tool_use', 'id': tool.id, 'name': tool.name, 'input': <String, Object?>{}},
      },
      {
        'type': 'content_block_delta',
        'index': index,
        'delta': {'type': 'input_json_delta', 'partial_json': jsonEncode(tool.input)},
      },
      {'type': 'content_block_stop', 'index': index},
    ]);
    index++;
  }
  events.addAll([
    {
      'type': 'message_delta',
      'delta': {'stop_reason': stopReason ?? (toolUses.isNotEmpty ? 'tool_use' : 'end_turn')},
      'usage': {'input_tokens': 1, 'cache_read_input_tokens': 0, 'cache_creation_input_tokens': 0, 'output_tokens': 1},
    },
    {'type': 'message_stop'},
  ]);
  return http.Response.bytes(
    utf8.encode([for (final event in events) 'event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n'].join()),
    200,
    headers: {'content-type': 'text/event-stream; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestRoom room;
  late TestWatch pcWatch;
  late TestWatch phoneWatch;
  late List<HiveSession> sessions;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestCompanion.now = testMorning;
    pcWatch = TestWatch();
    phoneWatch = TestWatch();
    room = TestRoom('r1', '架构重构', const [], () => TestCompanion.now)
      ..addSeatRecord(
        id: 'claude',
        agent: 'claude',
        name: '前端',
        model: 'claude-sonnet-4-6',
        effort: 'medium',
        cwd: '/work/app/web',
        mode: 'default',
      )
      ..addSeatRecord(
        id: 'claude-2',
        agent: 'claude',
        name: '后端',
        model: 'claude-opus-4-6',
        effort: 'high',
        cwd: '/work/app/server',
        mode: 'acceptEdits',
      )
      ..addSeatRecord(id: 'codex', agent: 'codex', name: '测试')
      ..say('you', '一起把登录模块重做');
    sessions = [
      testSession(
        'claude/s1',
        room: 'r1',
        seat: 'claude',
        cwd: '/work/app/web',
        busy: true,
        model: 'claude-sonnet-4-6',
        effort: 'medium',
        mode: 'default',
        doing: (name: 'bash', args: {'command': 'npm test'}, title: 'Run tests'),
      ),
      testSession(
        'claude/s2',
        room: 'r1',
        seat: 'claude-2',
        cwd: '/work/app/server',
        waiting: true,
        model: 'claude-opus-4-6',
        effort: 'high',
        mode: 'acceptEdits',
        asks: const [
          (
            id: 'ask-1',
            kind: 'permission',
            title: 'bash',
            text: 'rm -rf build/',
            options: [
              (id: 'allow', label: 'Allow once', kind: 'allow-once'),
              (id: 'deny', label: 'Deny', kind: 'reject'),
            ],
            free: false,
          ),
        ],
      ),
    ];
  });

  List<HiveSource> devices({List<TestRoom>? extraRooms}) => [
    testDevice(HostRef.local, '这台手机', ['dsh'], watch: phoneWatch),
    testDevice(
      testPc,
      '书房电脑',
      ['claude', 'codex'],
      watch: pcWatch,
      rooms: [room, ...?extraRooms],
      sessions: sessions,
    ),
  ];

  CompanionHiveTools buildTools(
    TestCompanion her, {
    String role = 'user',
    bool Function()? autoApprove,
    Future<CompanionHiveApprovalDecision?> Function(CompanionHiveApprovalRequest)? requestApproval,
    Future<bool> Function(CompanionHiveApprovalRequest)? confirmApproval,
    Future<void> Function()? onEnableAutoApprove,
    FutureOr<AgentChatDefaults?> Function(HiveSource, String)? agentDefaults,
    bool Function()? isCurrent,
    bool Function(String callId)? isCallCurrent,
  }) => CompanionHiveTools(
    hive: her.hive,
    source: {'id': 'line-1', 'role': role},
    helpers: null,
    known: const [KnownAgent(id: 'claude', label: 'Claude Code'), KnownAgent(id: 'codex', label: 'Codex')],
    folder: (device) => device.phone ? '/phone/work' : '/work/app',
    agentDefaults: agentDefaults,
    autoApprove: autoApprove,
    requestApproval: requestApproval,
    confirmApproval: confirmApproval,
    onEnableAutoApprove: onEnableAutoApprove,
    now: () => TestCompanion.now,
    isCurrent: isCurrent ?? () => true,
    isCallCurrent: isCallCurrent,
  );

  Future<(Map<String, Object?>, CompanionAgentToolResult)> invoke(
    CompanionHiveTools tools,
    String name,
    Map<String, Object?> input, {
    String id = 'call-1',
  }) async {
    final result = await tools.execute(CompanionAgentToolCall(id: id, name: name, input: input));
    return (jsonDecode(result.content) as Map<String, Object?>, result);
  }

  group('upgraded hive_look', () {
    test('overview includes all devices, cached models/efforts, busy counts, and never drops active rooms past 12', () async {
      final her = await TestCompanion.open();
      final extra = <TestRoom>[];
      final extraSessions = <HiveSession>[];
      for (var i = 2; i <= 16; i++) {
        final r = TestRoom('r$i', '活跃群$i', ['codex'], () => TestCompanion.now)..say('you', '干活');
        extra.add(r);
        extraSessions.add(testSession('codex/s$i', room: 'r$i', seat: 'codex', busy: true));
      }
      sessions = [...sessions, ...extraSessions];
      her.devices(devices(extraRooms: extra));

      final tools = buildTools(
        her,
        agentDefaults: (device, backend) {
          if (backend == 'claude') {
            return const AgentChatDefaults(
              loaded: true,
              learned: true,
              model: 'claude-sonnet-4-6',
              effort: 'high',
              models: [
                AgentOption(id: 'claude-sonnet-4-6', label: 'Sonnet 4.6'),
                AgentOption(id: 'claude-opus-4-6', label: 'Opus 4.6'),
              ],
              efforts: [
                AgentOption(id: 'low', label: 'Low'),
                AgentOption(id: 'high', label: 'High'),
              ],
            );
          }
          return const AgentChatDefaults(loaded: true);
        },
      );

      final (data, res) = await invoke(tools, 'hive_look', {});
      expect(res.isError, isFalse);
      expect(res.externalWebContent, isTrue);
      expect(data['hiveAutoApprove'], isFalse);
      expect(data['totalRooms'], 16);
      // All 16 active rooms must be included, never dropped at 12.
      expect((data['rooms']! as List).length, 16);

      final devList = (data['devices']! as List).cast<Map<String, Object?>>();
      expect(devList, hasLength(2));
      final pc = devList.last;
      expect(pc['name'], '书房电脑');
      expect(pc['connected'], isTrue);
      expect(pc['defaultCwd'], '/work/app');
      expect(pc['busyCount'], 16);
      final claude = (pc['agents']! as List).cast<Map<String, Object?>>().firstWhere((a) => a['id'] == 'claude');
      expect(claude['defaultModel'], 'claude-sonnet-4-6');
      expect(claude['defaultEffort'], 'high');
      expect((claude['models']! as List).map((m) => (m as Map)['id']), ['claude-sonnet-4-6', 'claude-opus-4-6']);
      expect((claude['efforts']! as List).map((e) => (e as Map)['id']), ['low', 'high']);
    });

    test('room detail returns structured members, full tasks, pending asks, and limit/fullText messages', () async {
      final her = await TestCompanion.open();
      room
        ..add(
          't1',
          '迁移 API',
          details: '第一行详情\n第二行详细规格',
          steps: ['读代码', '改路由'],
          needs: ['t0'],
          forSeat: 'claude-2',
        )
        ..take('claude', 't1')
        ..change('claude', 't1', {
          'state': 'done',
          'result': '结果摘要\n完整修改清单',
          'made': [
            {'path': 'lib/api.dart', 'size': 512, 'host': 'pc'},
          ],
        });
      for (var i = 1; i <= 25; i++) {
        room.say('claude', '消息 $i 第一行\n消息 $i 第二行');
      }
      her.devices(devices());

      final tools = buildTools(her);
      final (detailDefault, _) = await invoke(tools, 'hive_look', {'room': 'r1'});
      expect(detailDefault['each'], isFalse);
      expect(detailDefault['paused'], isFalse);
      expect(detailDefault['state'], 'waits_for_permission');
      expect(detailDefault['pendingAsks'], 1);

      final members = (detailDefault['members']! as List).cast<Map<String, Object?>>();
      expect(members, hasLength(3));
      final front = members.firstWhere((m) => m['seat'] == 'claude');
      expect(front['name'], '前端');
      expect(front['model'], 'claude-sonnet-4-6');
      expect(front['effort'], 'medium');
      expect(front['cwd'], '/work/app/web');
      expect(front['mode'], 'default');
      expect(front['busy'], isTrue);
      expect((front['doing']! as Map)['name'], 'bash');

      final back = members.firstWhere((m) => m['seat'] == 'claude-2');
      expect(back['waiting'], isTrue);
      expect((back['heldUpAsk']! as Map)['id'], 'ask-1');

      final asks = (detailDefault['asks']! as List).cast<Map<String, Object?>>();
      expect(asks, hasLength(1));
      expect(asks.single['member'], '后端');
      expect(asks.single['text'], 'rm -rf build/');

      final tasks = (detailDefault['tasks']! as List).cast<Map<String, Object?>>();
      expect(tasks.single['id'], 't1');
      expect(tasks.single['for'], '后端');
      expect(tasks.single['needs'], ['t0']);
      expect(tasks.single['steps'], ['读代码', '改路由']);
      expect(((tasks.single['made']! as List).single as Map)['path'], 'lib/api.dart');
      expect(tasks.single['details'], '第一行详情');

      // Default limit is 20 and truncated to headline.
      final recentDefault = (detailDefault['recent']! as List).cast<Map<String, Object?>>();
      expect(recentDefault, hasLength(20));
      expect(recentDefault.last['text'], '消息 25 第一行');

      // fullText: true + custom limit returns full multi-line text and details.
      final (detailFull, _) = await invoke(tools, 'hive_look', {'room': 'r1', 'limit': 3, 'fullText': true});
      final recentFull = (detailFull['recent']! as List).cast<Map<String, Object?>>();
      expect(recentFull, hasLength(3));
      expect(recentFull.last['text'], '消息 25 第一行\n消息 25 第二行');
      final fullTask = (detailFull['tasks']! as List).single as Map<String, Object?>;
      expect(fullTask['details'], '第一行详情\n第二行详细规格');
      expect(fullTask['result'], '结果摘要\n完整修改清单');
    });
  });

  group('multi-instance hive_start & hive_invite', () {
    test('hive_start supports multi-instance same backend via both agents[] and structured members[]', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her);

      // 1. Duplicate agents[] shorthand preserves both instances.
      final (dupOut, dupRes) = await invoke(tools, 'hive_start', {
        'job': '双 Claude 互审',
        'agents': ['Claude', 'Claude'],
        'each': true,
      });
      expect(dupRes.isError, isFalse);
      expect(dupOut['each'], isTrue);
      expect(dupOut['agents'], ['Claude', 'Claude']);
      final firstCall = pcWatch.openCalls.last;
      expect(firstCall['each'], isTrue);
      final firstSpecs = firstCall['members']! as List<RoomMemberSpec>;
      expect(firstSpecs.map((m) => m.agent), ['claude', 'claude']);

      // 2. Structured members[] with custom names/models/efforts/cwd/first + cross-device member.
      final (structOut, structRes) = await invoke(tools, 'hive_start', {
        'job': '全栈重构',
        'title': '全栈组',
        'members': [
          {
            'agent': 'Claude',
            'name': '架构师',
            'model': 'claude-opus-4-6',
            'effort': 'high',
            'cwd': '/work/app/core',
            'first': true,
          },
          {
            'agent': 'Claude',
            'name': '实现者',
            'model': 'claude-sonnet-4-6',
            'effort': 'low',
          },
          {'agent': 'DSH', 'device': '这台手机', 'name': '移动端'},
        ],
      });
      expect(structRes.isError, isFalse);
      expect(structOut['agents'], ['架构师', '实现者', '移动端']);
      final specs = pcWatch.openCalls.last['members']! as List<RoomMemberSpec>;
      expect(specs, hasLength(3));
      expect((specs[0].agent, specs[0].name, specs[0].model, specs[0].effort, specs[0].cwd, specs[0].first), (
        'claude',
        '架构师',
        'claude-opus-4-6',
        'high',
        '/work/app/core',
        true,
      ));
      expect((specs[1].agent, specs[1].name, specs[1].model, specs[1].effort), (
        'claude',
        '实现者',
        'claude-sonnet-4-6',
        'low',
      ));
      expect((specs[2].agent, specs[2].name), ('dsh@local', '移动端'));
    });

    test('hive_invite adds multi-instance configured seats via watch.addSeat and enforces 16-seat cap', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her);

      final (out, res) = await invoke(tools, 'hive_invite', {
        'room': 'r1',
        'members': [
          {'agent': 'Claude', 'name': '审稿员', 'model': 'claude-opus-4-6', 'effort': 'high', 'cwd': '/work/app/docs'},
          {'agent': 'DSH', 'device': '这台手机', 'name': '手机端'},
        ],
      });
      expect(res.isError, isFalse);
      expect(pcWatch.inviteCalls, hasLength(1));
      final invited = pcWatch.inviteCalls.single.members;
      expect(invited.map((m) => (m.agent, m.name, m.model, m.effort, m.cwd)), [
        ('claude', '审稿员', 'claude-opus-4-6', 'high', '/work/app/docs'),
        ('dsh@local', '手机端', null, null, null),
      ]);
      expect((out['added']! as List), hasLength(2));

      // Exceeding 16 seats is rejected before calling watch.addSeat.
      final (tooMany, err) = await invoke(tools, 'hive_invite', {
        'room': 'r1',
        'agents': List.filled(14, 'Codex'),
      });
      expect(err.isError, isTrue);
      expect(tooMany['code'], 'seat_limit_reached');
      expect(pcWatch.inviteCalls, hasLength(1));
    });
  });

  group('hive_kick, hive_member_config, hive_task, hive_delete', () {
    test('hive_kick disambiguates duplicate backends and kicks exact seat/name when approved', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her, autoApprove: () => true);

      // Ambiguous agent name 'Claude' matches both '前端' (claude) and '后端' (claude-2).
      final (ambig, ambigRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': 'Claude'});
      expect(ambigRes.isError, isTrue);
      expect(ambig['code'], 'ambiguous_member');
      expect((ambig['candidates']! as List).map((c) => (c as Map)['seat']), ['claude', 'claude-2']);
      expect(pcWatch.asked, isEmpty);

      // Exact custom name removes unambiguous seat.
      final (ok, res) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(res.isError, isFalse);
      expect((ok['removed']! as Map)['seat'], 'claude-2');
      expect(pcWatch.asked.single, ['removeSeat', 'r1', 'claude-2']);
    });

    test('hive_member_config supports model/effort/cwd/mode/reset and explicit clear via empty/null/default', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her, autoApprove: () => true);

      final (cfg, res) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'name': 'UI专家',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'cwd': '/work/app/ui',
        'mode': 'bypassPermissions',
        'reset': true,
      });
      expect(res.isError, isFalse);
      expect(cfg['reset'], isTrue);
      expect((cfg['before']! as Map)['model'], 'claude-sonnet-4-6');
      expect((cfg['changes']! as Map)['mode'], 'bypassPermissions');
      expect(pcWatch.configCalls.last, containsPair('seat', 'claude'));
      expect(pcWatch.configCalls.last, containsPair('model', 'claude-opus-4-6'));
      expect(pcWatch.configCalls.last, containsPair('effort', 'high'));
      expect(pcWatch.configCalls.last, containsPair('cwd', '/work/app/ui'));
      expect(pcWatch.configCalls.last, containsPair('mode', 'bypassPermissions'));
      expect(pcWatch.configCalls.last, containsPair('reset', true));

      // Clear-to-default using "", null, and "default".
      final (cleared, clearRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': 'claude-2',
        'name': '',
        'model': null,
        'effort': 'default',
        'cwd': '',
        'mode': 'default',
      });
      expect(clearRes.isError, isFalse);
      expect(cleared['changes'], {
        'name': null,
        'model': null,
        'effort': null,
        'cwd': null,
        'mode': null,
      });
      final lastCall = pcWatch.configCalls.last;
      expect(lastCall['clearName'], isTrue);
      expect(lastCall['clearModel'], isTrue);
      expect(lastCall['clearEffort'], isTrue);
      expect(lastCall['clearCwd'], isTrue);
      expect(lastCall['clearMode'], isTrue);
      // Clearing cwd already triggered reset, so no deferred model-clear note is emitted.
      expect(cleared.containsKey('note'), isFalse);

      // Clearing model on a live session without reset notes that the active session keeps its current model until reset.
      final (deferred, deferredRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'model': null,
      });
      expect(deferredRes.isError, isFalse);
      expect(deferred['reset'], isFalse);
      expect(deferred['note'], allOf(contains('claude-sonnet-4-6'), contains('reset: true')));

      // Clearing model with explicit reset: true emits no deferred note.
      final (withReset, withResetRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'model': null,
        'reset': true,
      });
      expect(withResetRes.isError, isFalse);
      expect(withReset['reset'], isTrue);
      expect(withReset.containsKey('note'), isFalse);
    });

    test('hive_task creates and assigns tasks with member disambiguation', () async {
      final her = await TestCompanion.open();
      room.add('t1', '补测试');
      her.devices(devices());
      final tools = buildTools(her);

      final (created, createRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'title': '检查性能',
        'to': '测试',
      });
      expect(createRes.isError, isFalse);
      expect(created['action'], 'create');
      expect(created['toSeat'], 'codex');
      expect(pcWatch.asked.last, ['addTask', 'r1', '检查性能', 'codex']);

      final (assigned, assignRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'action': 'assign',
        'task': 't1',
        'to': '后端',
      });
      expect(assignRes.isError, isFalse);
      expect(assigned['action'], 'assign');
      expect(assigned['task'], 't1');
      expect(assigned['toSeat'], 'claude-2');
      expect(pcWatch.asked.last, ['assign', 'r1', 't1', 'claude-2']);

      final (missing, missingRes) = await invoke(tools, 'hive_task', {
        'room': 'r1',
        'task': 'no-such',
        'to': '测试',
      });
      expect(missingRes.isError, isTrue);
      expect(missing['code'], 'no_such_task');
    });

    test('hive_delete deletes room and removes it from CompanionHive state and card', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      // Watch r1 first so it's in CompanionHiveState and active card.
      await invoke(buildTools(her), 'hive_look', {'room': 'r1', 'watch': true});
      expect(her.state.room('r1'), isNotNull);
      expect(her.state.card?.room, 'r1');

      final (deleted, res) = await invoke(buildTools(her, autoApprove: () => true), 'hive_delete', {'room': 'r1'});
      expect(res.isError, isFalse);
      expect(deleted['deleted'], isTrue);
      expect(pcWatch.asked.single, ['deleteRoom', 'r1']);
      expect(her.state.room('r1'), isNull);
      expect(her.state.card, isNull);
    });
  });

  group('two-tier highest-privilege permission gate', () {
    test('autoApprove == false blocks high-impact and unsolicited actions, allows standard user-requested ops', () async {
      final her = await TestCompanion.open();
      her.devices(devices());

      // Standard user-requested non-destructive config executes directly without prompting.
      var promptCount = 0;
      final standardTools = buildTools(
        her,
        autoApprove: () => false,
        requestApproval: (_) async {
          promptCount++;
          return CompanionHiveApprovalDecision.deny;
        },
      );
      final (_, nonBypass) = await invoke(standardTools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'model': 'claude-opus-4-6',
        'effort': 'high',
        'mode': 'acceptEdits',
      });
      expect(nonBypass.isError, isFalse);
      expect(promptCount, 0);

      // Headless (no approval callback): kick, delete, bypass elevation, and unsolicited turn return needs_approval.
      final headless = buildTools(her, autoApprove: () => false);
      final (kickNeed, kickRes) = await invoke(headless, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(kickRes.isError, isTrue);
      expect(kickNeed['code'], 'needs_approval');
      expect(kickNeed['needs_approval'], isTrue);
      expect(kickNeed['reason'], 'kick_member');

      final (delNeed, delRes) = await invoke(headless, 'hive_delete', {'room': 'r1'});
      expect(delRes.isError, isTrue);
      expect(delNeed['code'], 'needs_approval');
      expect(delNeed['reason'], 'delete_room');

      final (bypassNeed, bypassRes) = await invoke(headless, 'hive_member_config', {
        'room': 'r1',
        'member': '测试',
        'mode': 'full-access',
      });
      expect(bypassRes.isError, isTrue);
      expect(bypassNeed['code'], 'needs_approval');
      expect(bypassNeed['reason'], 'elevate_bypass');
      expect(bypassNeed['targetMode'], 'full-access');

      final (startBypassNeed, startBypassRes) = await invoke(headless, 'hive_start', {
        'job': '直接跑',
        'members': [
          {'agent': 'Claude', 'mode': 'bypassPermissions'},
        ],
      });
      expect(startBypassRes.isError, isTrue);
      expect(startBypassNeed['code'], 'needs_approval');
      expect(startBypassNeed['reason'], 'elevate_bypass');

      final unsolicited = buildTools(her, role: 'assistant', autoApprove: () => false);
      final (unsolNeed, unsolRes) = await invoke(unsolicited, 'hive_task', {'room': 'r1', 'title': '自动加任务'});
      expect(unsolRes.isError, isTrue);
      expect(unsolNeed['code'], 'needs_approval');
      expect(unsolNeed['reason'], 'unsolicited_turn');
      expect(pcWatch.asked.where((call) => call.first != 'configureSeat'), isEmpty);
    });

    test('interactive approval supports deny, allowOnce, enableAutoApprove, and confirmApproval bool callback', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      var autoApprove = false;
      final seenRequests = <CompanionHiveApprovalRequest>[];
      late CompanionHiveApprovalDecision nextDecision;

      final tools = buildTools(
        her,
        autoApprove: () => autoApprove,
        requestApproval: (req) async {
          seenRequests.add(req);
          return nextDecision;
        },
        onEnableAutoApprove: () async => autoApprove = true,
      );

      // 1. Deny blocks execution.
      nextDecision = CompanionHiveApprovalDecision.deny;
      final (denied, deniedRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(deniedRes.isError, isTrue);
      expect(denied['code'], 'user_denied');
      expect(denied['denied'], isTrue);
      expect(pcWatch.asked, isEmpty);

      // 2. allowOnce executes once, next call prompts again.
      nextDecision = CompanionHiveApprovalDecision.allowOnce;
      final (_, allowedRes) = await invoke(tools, 'hive_kick', {'room': 'r1', 'member': '后端'});
      expect(allowedRes.isError, isFalse);
      expect(seenRequests, hasLength(2));
      expect(autoApprove, isFalse);

      // 3. enableAutoApprove enables bypass and executes; subsequent high-impact call skips prompt completely.
      nextDecision = CompanionHiveApprovalDecision.enableAutoApprove;
      final (_, enabledRes) = await invoke(tools, 'hive_member_config', {
        'room': 'r1',
        'member': '前端',
        'mode': 'bypassPermissions',
      });
      expect(enabledRes.isError, isFalse);
      expect(autoApprove, isTrue);
      expect(seenRequests, hasLength(3));

      // Now autoApprove is true -> hive_delete runs directly without prompting!
      final (_, deletedRes) = await invoke(tools, 'hive_delete', {'room': 'r1'});
      expect(deletedRes.isError, isFalse);
      expect(seenRequests, hasLength(3));

      // Also verify 2-way bool confirmApproval callback.
      var confirmedCalls = 0;
      final boolTools = buildTools(
        her,
        autoApprove: () => false,
        confirmApproval: (_) async {
          confirmedCalls++;
          return true;
        },
      );
      final (_, boolRes) = await invoke(boolTools, 'hive_kick', {'room': 'r1', 'member': '测试'});
      expect(boolRes.isError, isFalse);
      expect(confirmedCalls, 1);
    });

    test('companionHiveAutoApproveProvider defaults false and persists across reload', () async {
      final her = await TestCompanion.open();
      final notifier = her.container.read(companionHiveAutoApproveProvider.notifier);
      await notifier.ready;
      expect(her.container.read(companionHiveAutoApproveProvider), isFalse);
      await notifier.set(true);
      expect(her.container.read(companionHiveAutoApproveProvider), isTrue);
      await her.close();

      // Reopen a fresh container reading the same SharedPreferences.
      final her2 = await TestCompanion.open();
      final notifier2 = her2.container.read(companionHiveAutoApproveProvider.notifier);
      await notifier2.ready;
      expect(her2.container.read(companionHiveAutoApproveProvider), isTrue);
      await notifier2.toggle();
      expect(her2.container.read(companionHiveAutoApproveProvider), isFalse);
    });
  });

  group('capability gating & CompanionHive._refresh() agent sync', () {
    test('companionHiveToolAllowedForBridge gates admin tools on cap.hiveAdmin', () {
      for (final name in companionHiveBasicTools) {
        expect(companionHiveToolAllowedForBridge(name, hive: false, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: false), isTrue);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: true), isTrue);
      }
      for (final name in companionHiveAdminTools) {
        expect(companionHiveToolAllowedForBridge(name, hive: false, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: false), isFalse);
        expect(companionHiveToolAllowedForBridge(name, hive: true, hiveAdmin: true), isTrue);
      }
      expect(companionHiveToolAllowedForBridge('reminder', hive: false, hiveAdmin: false), isTrue);
    });

    test('CompanionHive._refresh() dynamically syncs agents when members are added, renamed, or kicked', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      await invoke(buildTools(her), 'hive_look', {'room': 'r1', 'watch': true});
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: '前端'),
        (agent: 'claude', name: '后端'),
        (agent: 'codex', name: '测试'),
      ]);

      // Add a seat and rename an existing seat.
      room
        ..addSeatRecord(id: 'claude-3', agent: 'claude', name: '审稿')
        ..rebindSeatRecord('claude', {'name': 'UI'});
      her.devices(devices());
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: 'UI'),
        (agent: 'claude', name: '后端'),
        (agent: 'codex', name: '测试'),
        (agent: 'claude', name: '审稿'),
      ]);

      // Kick a seat.
      room.removeSeatRecord('claude-2');
      her.devices(devices());
      await her.look();
      expect(her.state.room('r1')!.agents, [
        (agent: 'claude', name: 'UI'),
        (agent: 'codex', name: '测试'),
        (agent: 'claude', name: '审稿'),
      ]);
    });
  });

  group('Light Mode tool observability & interactive Hive approval', () {
    test('records CompanionLiveTool while running and CompanionLightToolCall with resolved room & approval gate', () async {
      final her = await TestCompanion.open(
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-1', name: 'hive_invite', input: {'room': 'r1', 'agents': ['Codex']}),
              (id: 'tc-2', name: 'hive_kick', input: {'room': 'r1', 'member': '后端'}),
            ],
          ),
          _sseMessage(text: '都处理好啦。'),
        ],
      );
      her.devices(devices());

      final agent = her.container.read(companionAgentProvider);
      final observedLiveTools = <CompanionLiveTool>[];
      CompanionHiveApprovalRequest? observedApproval;
      agent.addListener(() {
        if (agent.liveTool case final live?) {
          if (observedLiveTools.isEmpty || observedLiveTools.last != live) {
            observedLiveTools.add(live);
          }
        }
        if (agent.pendingHiveApproval case final req? when observedApproval == null) {
          observedApproval = req;
          // User taps "开启免审批" on the confirmation card!
          scheduleMicrotask(() {
            her.attachment.resolveHiveApproval(req.id, CompanionHiveApprovalDecision.enableAutoApprove);
          });
        }
      });

      await her.attachment.submit('拉个 Codex 顺便把后端移出去');

      expect(observedLiveTools.map((t) => t.name), containsAll(['hive_invite', 'hive_kick']));
      expect(observedApproval, isNotNull);
      expect(observedApproval!.toolName, 'hive_kick');
      expect(observedApproval!.reason, CompanionHiveApprovalReason.kickMember);
      expect(her.container.read(companionHiveAutoApproveProvider), isTrue);

      // After run finishes, liveTool and pendingHiveApproval are cleared, while lightToolCalls are retained.
      expect(her.attachment.liveTool, isNull);
      expect(her.attachment.pendingHiveApproval, isNull);

      final calls = her.attachment.lightToolCalls;
      expect(calls, hasLength(2));
      expect(calls[0].id, 'tc-1');
      expect(calls[0].name, 'hive_invite');
      expect(calls[0].status, CompanionLightToolStatus.succeeded);
      expect(calls[0].resolvedRoomId, 'r1');
      expect(calls[0].resolvedRoomTitle, '架构重构');
      expect(calls[0].duration, isNotNull);

      expect(calls[1].id, 'tc-2');
      expect(calls[1].name, 'hive_kick');
      expect(calls[1].status, CompanionLightToolStatus.succeeded);
      expect((calls[1].resultJson!['removed']! as Map)['seat'], 'claude-2');
      expect(her.attachment.lightToolCallsBySource.values.single, hasLength(2));
    });

    test('denied interactive approval records CompanionLightToolStatus.denied without mutating Hive', () async {
      final her = await TestCompanion.open(
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-del', name: 'hive_delete', input: {'room': 'r1'}),
            ],
          ),
          _sseMessage(text: '好，那我不删了。'),
        ],
      );
      her.devices(devices());

      final agent = her.container.read(companionAgentProvider);
      agent.addListener(() {
        if (agent.pendingHiveApproval case final req?) {
          scheduleMicrotask(() {
            her.attachment.resolveHiveApproval(req.id, CompanionHiveApprovalDecision.deny);
          });
        }
      });

      await her.attachment.submit('删掉架构重构群');

      expect(pcWatch.asked, isEmpty);
      final call = her.attachment.lightToolCalls.single;
      expect(call.name, 'hive_delete');
      expect(call.status, CompanionLightToolStatus.denied);
      expect(call.resultJson?['code'], 'user_denied');
      expect(call.error, isNotEmpty);
    });
  });

  group('approval lifecycle, cancel revocation, bypass aliases, light tool errors & mesh routing regressions', () {
    test('headless Always-On resident returns needs_approval without hanging when window is absent', () async {
      final her = await TestCompanion.open(
        attachWindow: false,
        retainResident: true,
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-headless', name: 'hive_kick', input: {'room': 'r1', 'member': '后端'}),
            ],
          ),
          _sseMessage(text: '需要你进界面确认一下。'),
        ],
      );
      her.devices(devices());

      await her.resident!.submit('把后端移出群').timeout(const Duration(seconds: 5));

      final agent = her.container.read(companionAgentProvider);
      expect(agent.pendingHiveApproval, isNull);
      expect(pcWatch.asked, isEmpty);
      expect(her.requests, hasLength(2));
      expect(her.requests[1], contains('needs_approval'));
      final call = agent.lightToolCalls.single;
      expect(call.name, 'hive_kick');
      expect(call.status, CompanionLightToolStatus.denied);
      expect(call.resultJson?['code'], 'needs_approval');
      expect(call.resultJson?['needs_approval'], isTrue);
    });

    test('detachWindow while resident stays alive cancels pendingHiveApproval instead of wedging turn', () async {
      final her = await TestCompanion.open(
        attachWindow: true,
        retainResident: true,
        replies: [
          _sseMessage(
            toolUses: [
              (id: 'tc-detach', name: 'hive_delete', input: {'room': 'r1'}),
            ],
          ),
          _sseMessage(text: '界面关闭，已取消删除。'),
        ],
      );
      her.devices(devices());

      final agent = her.container.read(companionAgentProvider);
      var detached = false;
      agent.addListener(() {
        if (!detached && agent.pendingHiveApproval != null) {
          detached = true;
          scheduleMicrotask(() => her.attachment.detach());
        }
      });

      await her.attachment.submit('把架构重构群删掉').timeout(const Duration(seconds: 5));

      expect(detached, isTrue);
      expect(agent.pendingHiveApproval, isNull);
      expect(pcWatch.asked, isEmpty);
      final call = agent.lightToolCalls.single;
      expect(call.name, 'hive_delete');
      expect(call.status, CompanionLightToolStatus.denied);
      expect(call.resultJson?['code'], 'user_denied');
    });

    test('CompanionSessionTools cancel frame and stream close revoke pending approval and block late tap', () async {
      final her = await TestCompanion.open();
      her.devices(devices());

      // Sub-case A: cancel frame arrives while waiting on user approval.
      final connA = _FakeSessionToolsConnection();
      final cancelledA = <String>{};
      var autoApproveA = false;
      Completer<CompanionHiveApprovalDecision?>? pendingA;
      final approvalEnteredA = Completer<CompanionHiveApprovalRequest>();
      final toolsA = buildTools(
        her,
        autoApprove: () => autoApproveA,
        isCallCurrent: (callId) => !cancelledA.contains(callId),
        requestApproval: (req) {
          pendingA = Completer<CompanionHiveApprovalDecision?>();
          approvalEnteredA.complete(req);
          return pendingA!.future;
        },
        onEnableAutoApprove: () async => autoApproveA = true,
      );
      final sessionToolsA = await CompanionSessionTools.open(
        DshClient(connA),
        sessionId: 's1',
        requestId: 'req-a',
        tools: toolsA.bindings,
        isCurrent: () => true,
        onCancelCall: (callId) {
          cancelledA.add(callId);
          if (pendingA != null && !pendingA!.isCompleted) {
            pendingA!.complete(CompanionHiveApprovalDecision.deny);
          }
        },
      );
      expect(sessionToolsA, isNotNull);
      addTearDown(sessionToolsA!.close);

      connA.sendFrame({
        'type': 'call',
        'callId': 'full-del-1',
        'name': 'hive_delete',
        'input': {'room': 'r1'},
      });
      final reqA = await approvalEnteredA.future.timeout(const Duration(seconds: 5));
      expect(reqA.id, 'full-del-1');

      connA.sendFrame({'type': 'cancel', 'callId': 'full-del-1'});
      await until(() => cancelledA.contains('full-del-1'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pcWatch.asked, isEmpty);
      expect(autoApproveA, isFalse);
      expect(connA.postedResults, isEmpty);

      // Sub-case B: stream closes abruptly while waiting on user approval.
      final connB = _FakeSessionToolsConnection();
      final cancelledB = <String>{};
      var autoApproveB = false;
      Completer<CompanionHiveApprovalDecision?>? pendingB;
      final approvalEnteredB = Completer<CompanionHiveApprovalRequest>();
      final toolsB = buildTools(
        her,
        autoApprove: () => autoApproveB,
        isCallCurrent: (callId) => !cancelledB.contains(callId),
        requestApproval: (req) {
          pendingB = Completer<CompanionHiveApprovalDecision?>();
          approvalEnteredB.complete(req);
          return pendingB!.future;
        },
        onEnableAutoApprove: () async => autoApproveB = true,
      );
      final sessionToolsB = await CompanionSessionTools.open(
        DshClient(connB),
        sessionId: 's1',
        requestId: 'req-b',
        tools: toolsB.bindings,
        isCurrent: () => true,
        onCancelCall: (callId) {
          cancelledB.add(callId);
          if (pendingB != null && !pendingB!.isCompleted) {
            pendingB!.complete(CompanionHiveApprovalDecision.deny);
          }
        },
      );
      expect(sessionToolsB, isNotNull);
      addTearDown(sessionToolsB!.close);

      connB.sendFrame({
        'type': 'call',
        'callId': 'full-kick-1',
        'name': 'hive_kick',
        'input': {'room': 'r1', 'member': '后端'},
      });
      await approvalEnteredB.future.timeout(const Duration(seconds: 5));
      await connB.closeStream();
      await until(() => cancelledB.contains('full-kick-1'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pcWatch.asked, isEmpty);
      expect(autoApproveB, isFalse);
      expect(connB.postedResults, isEmpty);

      // Sub-case C: cancel arrives during await onEnableAutoApprove -> must not mutate Hive after await.
      final cancelledC = <String>{};
      final enableGate = Completer<void>();
      final enableEntered = Completer<void>();
      final toolsC = buildTools(
        her,
        autoApprove: () => false,
        isCallCurrent: (callId) => !cancelledC.contains(callId),
        requestApproval: (_) async => CompanionHiveApprovalDecision.enableAutoApprove,
        onEnableAutoApprove: () {
          enableEntered.complete();
          return enableGate.future;
        },
      );
      final futureC = invoke(toolsC, 'hive_delete', {'room': 'r1'}, id: 'call-race');
      await enableEntered.future.timeout(const Duration(seconds: 5));
      cancelledC.add('call-race');
      enableGate.complete();
      final (dataC, resC) = await futureC;
      expect(resC.isError, isTrue);
      expect(dataC['code'], 'turn_not_current');
      expect(pcWatch.asked, isEmpty);
    });

    test('bypass mode case variants and aliases trigger elevate_bypass gate without false-matching normal modes', () async {
      final her = await TestCompanion.open();
      her.devices(devices());
      final tools = buildTools(her, autoApprove: () => false);

      const bypassVariants = [
        'bypass',
        'bypasspermissions',
        'BYPASS_PERMISSIONS',
        'bypass-permissions',
        'full_access',
        'fullAccess',
        'danger_full_access',
        'dangerFullAccess',
        'dangerouslySkipPermissions',
        'dangerously-skip-permissions',
        'yolo',
        'auto-approve',
        'unrestricted',
      ];
      for (final mode in bypassVariants) {
        final (startData, startRes) = await invoke(tools, 'hive_start', {
          'job': '测试',
          'members': [
            {'agent': 'Claude', 'mode': mode},
          ],
        });
        expect(startRes.isError, isTrue, reason: 'hive_start should gate mode=$mode');
        expect(startData['code'], 'needs_approval', reason: 'hive_start mode=$mode');
        expect(startData['reason'], 'elevate_bypass', reason: 'hive_start mode=$mode');

        final (invData, invRes) = await invoke(tools, 'hive_invite', {
          'room': 'r1',
          'members': [
            {'agent': 'Codex', 'mode': mode},
          ],
        });
        expect(invRes.isError, isTrue, reason: 'hive_invite should gate mode=$mode');
        expect(invData['code'], 'needs_approval', reason: 'hive_invite mode=$mode');
        expect(invData['reason'], 'elevate_bypass', reason: 'hive_invite mode=$mode');

        final (cfgData, cfgRes) = await invoke(tools, 'hive_member_config', {
          'room': 'r1',
          'member': '前端',
          'mode': mode,
        });
        expect(cfgRes.isError, isTrue, reason: 'hive_member_config should gate mode=$mode');
        expect(cfgData['code'], 'needs_approval', reason: 'hive_member_config mode=$mode');
        expect(cfgData['reason'], 'elevate_bypass', reason: 'hive_member_config mode=$mode');
      }
      expect(pcWatch.asked, isEmpty);

      // Normal non-bypass modes (including Codex/agy 'auto') execute directly when user asked.
      for (final mode in const ['default', 'acceptEdits', 'accept-edits', 'plan', 'read-only', 'auto']) {
        final (cfgData, cfgRes) = await invoke(tools, 'hive_member_config', {
          'room': 'r1',
          'member': '前端',
          'mode': mode,
        });
        expect(cfgRes.isError, isFalse, reason: 'normal mode=$mode should not be gated');
        expect(cfgData['ok'], isTrue);
      }
    });

    test('companionFinishLightToolCall handles non-string code and Light Mode never strands running tools on error or stop', () async {
      final started = CompanionLightToolCall(
        id: 't1',
        name: 'custom_tool',
        args: const {},
        status: CompanionLightToolStatus.running,
        startedAt: testMorning,
      );
      for (final payload in const [
        '{"code":404,"message":"not found"}',
        '{"code":true}',
        '{"code":["bad"]}',
      ]) {
        final finished = companionFinishLightToolCall(
          started,
          CompanionAgentToolResult(content: payload, isError: true),
          finishedAt: testMorning.add(const Duration(milliseconds: 50)),
        );
        expect(finished.status, CompanionLightToolStatus.failed);
        expect(finished.finishedAt, isNotNull);
      }

      // Failed hive call with an unverified room title in args must NOT set resolvedRoomId.
      final failedHive = companionFinishLightToolCall(
        CompanionLightToolCall(
          id: 'h-fail',
          name: 'hive_say',
          args: const {'room': '不存在的群', 'text': '喂'},
          status: CompanionLightToolStatus.running,
          startedAt: testMorning,
        ),
        const CompanionAgentToolResult(
          content: '{"ok":false,"code":"no_such_room","message":"没有这个群。"}',
          isError: true,
        ),
        finishedAt: testMorning.add(const Duration(milliseconds: 20)),
      );
      expect(failedHive.resolvedRoomId, isNull);

      // CompanionLiveTool == and hashCode strictly agree regardless of map insertion order.
      final liveA = CompanionLiveTool(
        name: 'hive_member_config',
        target: 'Codex',
        args: const {'room': 'r1', 'member': 'Codex', 'effort': 'high'},
        startedAt: testMorning,
      );
      final liveB = CompanionLiveTool(
        name: 'hive_member_config',
        target: 'Codex',
        args: const {'effort': 'high', 'room': 'r1', 'member': 'Codex'},
        startedAt: testMorning,
      );
      final liveDifferent = CompanionLiveTool(
        name: 'hive_member_config',
        target: 'Codex',
        args: const {'room': 'r1', 'member': 'Codex', 'effort': 'low'},
        startedAt: testMorning,
      );
      expect(liveA, equals(liveB));
      expect(liveA.hashCode, equals(liveB.hashCode));
      expect(liveA, isNot(equals(liveDifferent)));

      // End-to-end CompanionAgent Light Mode lifecycle: non-string code, thrown exception, and stop() mid-tool.
      final root = await Directory.systemTemp.createTemp('companion-light-tools-');
      final memory = CompanionMemoryOwner(
        CompanionMemoryStore(sqlite3.openInMemory(), nowMilliseconds: () => DateTime.now().millisecondsSinceEpoch),
        CompanionLocal.at(root),
        nowMilliseconds: () => DateTime.now().millisecondsSinceEpoch,
      );
      addTearDown(() async {
        memory.dispose();
        await root.delete(recursive: true);
      });

      var replyIdx = 0;
      final replies = [
        _sseMessage(
          toolUses: [
            (id: 'c-num', name: 'num_code', input: const {}),
            (id: 'c-boom', name: 'boom', input: const {}),
          ],
        ),
        _sseMessage(text: '收到错误了。'),
      ];
      final agent = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
        client: () => MockClient((_) async => replies[replyIdx++]),
      );
      addTearDown(agent.dispose);
      var notifications = 0;
      agent.addListener(() => notifications++);

      final source1 = memory.store.submitMessage(
        id: 'u1',
        sessionId: memory.store.lightSessionId,
        text: '跑一下工具',
        saidAtUtc: testMorning.millisecondsSinceEpoch,
        offsetMinutes: 480,
      );
      await agent.say(
        memory: memory,
        source: source1,
        system: 'test',
        tools: [
          (
            definition: const CompanionAgentTool(name: 'num_code', description: 'num', inputSchema: {'type': 'object'}),
            execute: (_) async => const CompanionAgentToolResult(content: '{"code":404,"message":"missing"}', isError: true),
          ),
          (
            definition: const CompanionAgentTool(name: 'boom', description: 'boom', inputSchema: {'type': 'object'}),
            execute: (_) async => throw StateError('tool exploded'),
          ),
        ],
        isCurrent: () => true,
      );
      expect(notifications, greaterThan(0));
      expect(agent.lightToolCalls, hasLength(2));
      expect(agent.lightToolCalls[0].status, CompanionLightToolStatus.failed);
      expect(agent.lightToolCalls[0].error, 'missing');
      expect(agent.lightToolCalls[0].finishedAt, isNotNull);
      expect(agent.lightToolCalls[1].status, CompanionLightToolStatus.failed);
      expect(agent.lightToolCalls[1].error, contains('tool exploded'));
      expect(agent.lightToolCalls[1].finishedAt, isNotNull);

      // stop() mid-tool marks running call cancelled and keeps it cancelled after the tool resolves.
      final hold = Completer<CompanionAgentToolResult>();
      final entered = Completer<void>();
      final stopReplies = [
        _sseMessage(toolUses: [(id: 'c-hang', name: 'hang', input: const {})]),
      ];
      var stopIdx = 0;
      final agent2 = CompanionAgent(
        mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
        client: () => MockClient((_) async => stopReplies[stopIdx++]),
      );
      addTearDown(agent2.dispose);
      final source2 = memory.store.submitMessage(
        id: 'u2',
        sessionId: memory.store.lightSessionId,
        text: '停掉工具',
        saidAtUtc: testMorning.millisecondsSinceEpoch + 1000,
        offsetMinutes: 480,
      );
      final runFuture = agent2.say(
        memory: memory,
        source: source2,
        system: 'test',
        tools: [
          (
            definition: const CompanionAgentTool(name: 'hang', description: 'hang', inputSchema: {'type': 'object'}),
            execute: (_) {
              entered.complete();
              return hold.future;
            },
          ),
        ],
        isCurrent: () => true,
      );
      await entered.future.timeout(const Duration(seconds: 5));
      expect(agent2.lightToolCalls.single.status, CompanionLightToolStatus.running);
      agent2.stop();
      expect(agent2.lightToolCalls.single.status, CompanionLightToolStatus.cancelled);
      expect(agent2.lightToolCalls.single.finishedAt, isNotNull);
      hold.complete(const CompanionAgentToolResult(content: '{"ok":true}'));
      await runFuture.timeout(const Duration(seconds: 5));
      expect(agent2.lightToolCalls.single.status, CompanionLightToolStatus.cancelled);
    });

    test('mesh-neighbour and empty-view.id routing, legacy members compat, and cross-room waiting isolation', () async {
      final her = await TestCompanion.open();
      final relayView = const HiveHostView(
        id: 'relay-pc',
        name: '主电脑',
        agents: [(id: 'claude', label: 'claude'), (id: 'codex', label: 'codex')],
        sessions: [],
        rooms: {},
        talk: [],
      );
      final relayWatch = TestWatch(view: relayView);
      final meshRoom = TestRoom('r-nb', '邻机群', const ['claude'], () => TestCompanion.now);
      final readOnlyNeighbourRoom = TestRoom('r-nb-ro', '只读邻机群', const ['claude'], () => TestCompanion.now);
      final relaySource = testDevice(
        const HostRef.ssh('relay-pc'),
        '主电脑',
        ['claude', 'codex'],
        watch: relayWatch,
        direct: true,
        viewId: 'relay-pc',
        rooms: [meshRoom],
      );
      final neighbourSource = testDevice(
        const HostRef.computer('nb-mac'),
        '邻机Mac',
        ['claude'],
        watch: relayWatch,
        direct: false,
        viewId: 'nb-mac',
        rooms: [meshRoom, readOnlyNeighbourRoom],
      );
      her.devices([relaySource, neighbourSource]);

      final meshTools = CompanionHiveTools(
        hive: her.hive,
        source: const {'id': 'line-mesh', 'role': 'user'},
        helpers: null,
        known: const [KnownAgent(id: 'claude', label: 'Claude Code'), KnownAgent(id: 'codex', label: 'Codex')],
        folder: (d) => d.view.id == 'nb-mac' ? '/nb/work' : '/relay/work',
        now: () => TestCompanion.now,
        isCurrent: () => true,
      );

      // 1. Opening a room whose first member is a mesh neighbour must address neighbour as claude@nb-mac
      //    and relay-parent member as bare codex (sameHost as watch.view.id == 'relay-pc').
      final (_, openRes) = await invoke(meshTools, 'hive_start', {
        'job': '跨邻机协作',
        'title': '邻机协作',
        'members': [
          {'agent': 'Claude', 'device': '邻机Mac'},
          {'agent': 'Codex', 'device': '主电脑'},
        ],
      });
      expect(openRes.isError, isFalse, reason: openRes.content);
      final openCall = relayWatch.openCalls.last;
      expect(openCall['members'], isNull); // plain members without custom fields stays legacy-compatible!
      expect(openCall['agents'], ['claude@nb-mac', 'codex']);
      expect(openCall['folders'], {'nb-mac': '/nb/work'});

      // 2. Inviting mesh neighbour and relay-parent members into a mirrored room routes @nb-mac vs bare codex.
      final (_, invRes) = await invoke(meshTools, 'hive_invite', {
        'room': 'r-nb',
        'members': [
          {'agent': 'Claude', 'device': '邻机Mac', 'name': '远端'},
          {'agent': 'Codex', 'device': '主电脑', 'name': '主控'},
        ],
      });
      expect(invRes.isError, isFalse, reason: invRes.content);
      final invited = relayWatch.inviteCalls.last.members;
      expect(invited.map((m) => m.agent), ['claude@nb-mac', 'codex']);

      // A room seen only on a remote mesh neighbour stays read-only (device_away), never misrouted.
      final (roData, roRes) = await invoke(meshTools, 'hive_invite', {
        'room': 'r-nb-ro',
        'agents': ['Claude'],
      });
      expect(roRes.isError, isTrue);
      expect(roData['code'], 'device_away');

      // 3. Empty view.id hosts do not collide with each other when selecting home device or computing @hostId.
      final watchA = TestWatch();
      final watchB = TestWatch();
      final watchC = TestWatch();
      final roomA = TestRoom('r-empty', '旧版主机群', const ['claude'], () => TestCompanion.now);
      final hostA = testDevice(const HostRef.ssh('a'), '主机A', ['claude'], watch: watchA, viewId: '', rooms: [roomA]);
      final hostB = testDevice(const HostRef.ssh('b'), '主机B', ['claude', 'codex'], watch: watchB, viewId: '');
      final hostC = testDevice(const HostRef.ssh('c'), '主机C', ['codex'], watch: watchC, viewId: 'host-c');
      her.devices([hostB, hostA, hostC]);

      final emptyTools = buildTools(her);
      final (_, invEmptyRes) = await invoke(emptyTools, 'hive_invite', {
        'room': 'r-empty',
        'members': [
          {'agent': 'Claude'},
          {'agent': 'Codex', 'device': '主机C'},
        ],
      });
      expect(invEmptyRes.isError, isFalse);
      expect(watchA.inviteCalls.last.members.map((m) => m.agent), ['claude', 'codex@host-c']);

      // 4. Plain members: [{agent: 'Claude'}] downgrades to legacy agents path (members == null).
      final (_, legacyRes) = await invoke(emptyTools, 'hive_start', {
        'job': '简单任务',
        'device': '主机A',
        'members': [
          {'agent': 'Claude'},
        ],
      });
      expect(legacyRes.isError, isFalse);
      expect(watchA.openCalls.last['members'], isNull);
      expect(watchA.openCalls.last['agents'], ['claude']);

      // 5. Cross-room waiting leak: claude is waiting with an ask in r2, NOT in r1 -> r1 detail shows waiting: false.
      final room1 = TestRoom('r-iso-1', '一号群', const ['claude'], () => TestCompanion.now);
      final room2 = TestRoom('r-iso-2', '二号群', const ['claude'], () => TestCompanion.now);
      final isoWatch = TestWatch();
      her.devices([
        testDevice(
          testPc,
          '书房电脑',
          ['claude'],
          watch: isoWatch,
          rooms: [room1, room2],
          sessions: [
            testSession(
              'claude/other',
              room: 'r-iso-2',
              seat: 'claude',
              busy: true,
              waiting: true,
              asks: const [
                (
                  id: 'ask-other',
                  kind: 'permission',
                  title: 'bash',
                  text: 'echo hi',
                  options: [(id: 'allow', label: 'Allow', kind: 'allow-once')],
                  free: false,
                ),
              ],
            ),
          ],
        ),
      ]);
      final (detailData, detailRes) = await invoke(buildTools(her), 'hive_look', {'room': 'r-iso-1'});
      expect(detailRes.isError, isFalse);
      final member = (detailData['members']! as List).single as Map;
      expect(member['busy'], isFalse);
      expect(member['waiting'], isFalse);
      expect(member.containsKey('heldUpAsk'), isFalse);
      expect(detailData['asks'], isEmpty);
    });
  });
}
