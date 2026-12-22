// Integration & widget tests for Companion Hive wiring:
// - CompanionLog rendering CompanionToolCard & CompanionToolGroupCard (Full Mode + Light Mode)
// - CompanionLogFilter.hive ("蜂巢") filtering & RoomPage navigation from tool room pills
// - CompanionHiveApprovalCard across all 4 reasons & 3 decisions (+ reduced motion)
// - CompanionSpeech liveTool -> CompanionLiveToolBadge wiring
// - CompanionHiveBadgeButton -> showCompanionHiveSheet + companionHiveAutoApproveProvider toggle
// - CompanionPage stage/top-bar/dock/"Her" panel/approval banner/Light Mode log integration

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_keeper.dart';
import 'package:dsh_app/companion/companion_memory_worker.dart' show CompanionLightMemoryTransport;
import 'package:dsh_app/companion/companion_mind.dart';
import 'package:dsh_app/companion/companion_pack.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/state/companion_agent_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/companion/companion_chrome.dart';
import 'package:dsh_app/ui/companion/companion_hive_approval_card.dart';
import 'package:dsh_app/ui/companion/companion_hive_card.dart';
import 'package:dsh_app/ui/companion/companion_hive_dock.dart';
import 'package:dsh_app/ui/companion/companion_hive_sheet.dart';
import 'package:dsh_app/ui/companion/companion_live_process.dart';
import 'package:dsh_app/ui/companion/companion_log.dart';
import 'package:dsh_app/ui/companion/companion_page.dart';
import 'package:dsh_app/ui/companion/companion_process_card.dart';
import 'package:dsh_app/ui/companion/companion_stage.dart';
import 'package:dsh_app/ui/hive/hive_page.dart' show hiveClockProvider;
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../hive/hive_sample.dart';
import 'companion_hive_support.dart';
import 'phone_keeper_fake.dart';

class _FixedSettings extends SettingsController {
  @override
  AppSettings build() => const AppSettings(loaded: true, hiveAcross: true);
}

class _FixedHost extends ActiveHostController {
  @override
  HostRef build() => testPc;
}

class _StaticHive extends CompanionHive {
  _StaticHive(this._initial, {this.initialCard});
  final List<CompanionHiveRoom> _initial;
  final ({String room, int at})? initialCard;
  var _cardAt = 1;

  @override
  CompanionHiveState build() => CompanionHiveState(rooms: _initial, card: initialCard);

  void showCard(String room) => state = CompanionHiveState(rooms: state.rooms, card: (room: room, at: ++_cardAt));

  void addRoom(CompanionHiveRoom room) =>
      state = CompanionHiveState(rooms: [...state.rooms, room], card: state.card);
}

CompanionHiveRoom _keptRoom(String id, String title, {bool watched = true, bool finished = false}) =>
    CompanionHiveRoom(
      id: id,
      host: testPc,
      device: '书房电脑',
      title: title,
      agents: const [(agent: 'claude', name: '架构师'), (agent: 'codex', name: 'Codex前端')],
      last: hiveNow,
      watched: watched,
      finished: finished,
    );

RoomLog _sampleRoomLog(String title, {bool each = false}) {
  final log = RoomLog();
  var clock = 0;
  void put(Map<String, Object?> body, {int minutesAgo = 4}) {
    final id = '${++clock}.pc.$clock';
    log.know(
      RoomRecord.fromJson({
        'id': id,
        'at': [clock, 'pc'],
        'time': hiveNow - minutesAgo * 60000,
        ...body,
      }, host: () => 'pc')!,
    );
  }

  put({'by': 'you', 'open': {'title': title, 'cwd': '/work/dsh-app', if (each) 'each': true}}, minutesAgo: 10);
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
    },
  });
  put({'by': 'you', 'say': '一起把认证模块修完'});
  put({'by': 'claude', 'add': {'id': 't1', 'title': '梳理接口'}});
  put({'by': 'codex', 'add': {'id': 't2', 'title': '补测试'}});
  return log;
}

class _FakeWatch extends HiveWatch {
  _FakeWatch(HiveHostView initial) : super(AgentChannel(() => throw const DshClosedException('test'))) {
    view = initial;
  }
}

class _LightModeSetting extends CompanionModeSetting {
  @override
  CompanionMode? build() => CompanionMode.light;
}

http.Response _sseReply({
  String? text,
  List<({String id, String name, Map<String, Object?> input})> toolUses = const [],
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
  if (text != null && text.isNotEmpty) {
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
      'delta': {'stop_reason': toolUses.isNotEmpty ? 'tool_use' : 'end_turn'},
      'usage': {'input_tokens': 1, 'cache_read_input_tokens': 0, 'cache_creation_input_tokens': 0, 'output_tokens': 1},
    },
    {'type': 'message_stop'},
  ]);
  return http.Response.bytes(
    utf8.encode([for (final event in events) 'event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n'].join()),
    200,
    headers: const {'content-type': 'text/event-stream; charset=utf-8'},
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'companion_touch_hint_done': true,
      'companion_home_hint_done': true,
    });
  });

  group('CompanionLog tool cards, Light Mode projection & Hive filter', () {
    test('CompanionLogEntry.did equality tracks toolEntry status, duration, and room title', () {
      final t0 = DateTime.utc(2026, 12, 20, 10, 0, 0);
      final running = CompanionLogEntry.fromLightTool(
        CompanionLightToolCall(
          id: 'call-1',
          name: 'hive_invite',
          args: const {'room': 'r1'},
          status: CompanionLightToolStatus.running,
          startedAt: t0,
        ),
        resolvedRoomTitle: '登录重构',
      );
      final runningCopy = CompanionLogEntry.fromLightTool(
        CompanionLightToolCall(
          id: 'call-1',
          name: 'hive_invite',
          args: const {'room': 'r1'},
          status: CompanionLightToolStatus.running,
          startedAt: t0,
        ),
        resolvedRoomTitle: '登录重构',
      );
      final finished = CompanionLogEntry.fromLightTool(
        CompanionLightToolCall(
          id: 'call-1',
          name: 'hive_invite',
          args: const {'room': 'r1'},
          status: CompanionLightToolStatus.succeeded,
          startedAt: t0,
          finishedAt: t0.add(const Duration(seconds: 2)),
          resolvedRoomId: 'r1',
          resolvedRoomTitle: '登录重构',
        ),
      );
      expect(running, equals(runningCopy));
      expect(running.hashCode, equals(runningCopy.hashCode));
      expect(running, isNot(equals(finished)));
      expect(running.isHive, isTrue);
      expect(finished.toolEntry?.duration, const Duration(seconds: 2));
    });

    testWidgets('Full Mode CompanionLog renders ToolCard, ToolGroupCard, HiveCard, Hive filter & RoomPage nav', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final t0 = DateTime.utc(2026, 12, 20, 12, 0, 0);
      final log1 = _sampleRoomLog('登录重构');
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude'), (id: 'codex', label: 'Codex')],
        sessions: [hiveSession('claude/1', room: 'r1', seat: 'claude', busy: true)],
        rooms: {'r1': log1},
        talk: const [],
      );
      final watch = _FakeWatch(view);
      final sources = [
        HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
        HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
      ];

      final turns = [
        TurnTrace(
          turn: 1,
          startSeq: 1,
          start: t0,
          endSeq: 6,
          end: t0.add(const Duration(seconds: 4)),
          spans: [
            TraceSpan(
              kind: TraceKind.tool,
              step: 1,
              seq: 2,
              start: t0,
              end: t0.add(const Duration(milliseconds: 900)),
              callId: 'c-look',
              toolName: 'companion_hive_look',
            ),
            TraceSpan(
              kind: TraceKind.tool,
              step: 1,
              seq: 3,
              start: t0.add(const Duration(seconds: 1)),
              end: t0.add(const Duration(milliseconds: 2400)),
              callId: 'c-invite',
              toolName: 'companion_hive_invite',
            ),
            TraceSpan(
              kind: TraceKind.tool,
              step: 2,
              seq: 5,
              start: t0.add(const Duration(seconds: 3)),
              end: t0.add(const Duration(milliseconds: 3500)),
              callId: 'c-rem',
              toolName: 'companion_remember',
            ),
          ],
        ),
      ];

      final entries = companionLogFromChat(
        [
          UserChatItem(seq: 1, time: t0, text: '把 Codex 拉进登录重构群', images: const [], files: const []),
          ToolChatItem(
            callId: 'c-look',
            seq: 2,
            name: 'companion_hive_look',
            arguments: '{}',
            status: ToolStatus.succeeded,
            resultParts: [
              TextPart(
                jsonEncode({
                  'ok': true,
                  'devices': [
                    {
                      'name': '书房电脑',
                      'agents': ['claude', 'codex'],
                    },
                  ],
                  'rooms': [
                    {'room': 'r1', 'title': '登录重构'},
                  ],
                  'totalRooms': 1,
                }),
              ),
            ],
          ),
          ToolChatItem(
            callId: 'c-invite',
            seq: 3,
            name: 'companion_hive_invite',
            arguments: jsonEncode({
              'room': 'r1',
              'members': [
                {'agent': 'codex', 'name': 'Codex前端', 'model': 'openai/o3'},
              ],
            }),
            status: ToolStatus.succeeded,
            resultParts: [
              TextPart(
                jsonEncode({
                  'ok': true,
                  'room': 'r1',
                  'added': [
                    {'id': 'codex', 'agent': 'codex', 'name': 'Codex前端', 'model': 'openai/o3'},
                  ],
                }),
              ),
            ],
          ),
          const AssistantChatItem(id: 'a1', seq: 4, text: '好啦，已经把 Codex前端 拉进群里了。', reasoning: ''),
          ToolChatItem(
            callId: 'c-rem',
            seq: 5,
            name: 'companion_remember',
            arguments: jsonEncode({'content': '喜欢用 o3 写前端'}),
            status: ToolStatus.succeeded,
            resultParts: [TextPart(jsonEncode({'ok': true}))],
          ),
          ToolChatItem(
            callId: 'c-start',
            seq: 6,
            name: 'companion_hive_start',
            arguments: jsonEncode({'title': '登录重构'}),
            status: ToolStatus.succeeded,
            resultParts: [TextPart(jsonEncode({'ok': true, 'room': 'r1', 'title': '登录重构'}))],
          ),
          const AssistantChatItem(id: 'a2', seq: 7, text: '顺便把群卡片也放这儿啦。', reasoning: ''),
        ],
        turns: turns,
        roomTitleFor: (id) => id == 'r1' ? '登录重构' : null,
      );

      String? askedPrompt;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
            activeHostProvider.overrideWith(_FixedHost.new),
            settingsProvider.overrideWith(_FixedSettings.new),
            companionHiveProvider.overrideWith(() => _StaticHive([_keptRoom('r1', '登录重构')])),
            hiveSourcesProvider.overrideWithValue(sources),
            hiveClockProvider.overrideWithValue(() => hiveNow),
          ],
          child: MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: Scaffold(
              body: CompanionLog(
                entries: entries,
                name: '小鲸',
                layout: CompanionLogLayout.full,
                showProcess: true,
                onClose: () {},
                onAskCompanion: (prompt) => askedPrompt = prompt,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Consecutive c-look + c-invite collapse into one CompanionProcessCard; single c-rem renders as another CompanionProcessCard.
      expect(find.byType(CompanionProcessCard), findsNWidgets(2));
      expect(find.text('蜂巢管理 2 项'), findsOneWidget);
      expect(find.text('记住这件事'), findsOneWidget);
      expect(find.byType(CompanionHiveCard), findsOneWidget);

      // Quick action on upgraded CompanionHiveCard fires onAskCompanion.
      await tester.tap(find.byKey(const ValueKey('companion-hive-line-r1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.ensureVisible(find.byKey(const ValueKey('companion-hive-action-report-r1')));
      await tester.tap(find.byKey(const ValueKey('companion-hive-action-report-r1')));
      await tester.pump();
      expect(askedPrompt, '帮我看看「登录重构」现在进展怎么样');

      // Tap "蜂巢" filter chip: keeps Hive tools + Hive room card, hides non-Hive remember card and chat bubbles.
      await tester.tap(find.bySemanticsLabel('搜索聊天记录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('companion-log-filter-hive')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(CompanionProcessCard), findsOneWidget);
      expect(find.text('蜂巢管理 2 项'), findsOneWidget);
      expect(find.byType(CompanionHiveCard), findsOneWidget);
      expect(find.text('记住这件事'), findsNothing);
      expect(find.text('好啦，已经把 Codex前端 拉进群里了。'), findsNothing);

      // Expand the Hive process card and tap the room pill on embedded c-invite -> pushes RoomPage.
      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('companion-tool-room-pill-c-invite')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('companion-tool-room-pill-c-invite')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(RoomPage), findsOneWidget);
    });

    testWidgets('Light Mode CompanionLightToolCall entries render identical CompanionToolGroupCard & ToolCard', (
      tester,
    ) async {
      final t0 = DateTime.utc(2026, 12, 20, 12, 5, 0);
      final lightEntries = [
        const CompanionLogEntry.you('把 Codex前端 改成 high 思考深度'),
        CompanionLogEntry.fromLightTool(
          CompanionLightToolCall(
            id: 'lt-1',
            name: 'hive_look',
            args: const {'room': 'r1'},
            status: CompanionLightToolStatus.succeeded,
            resultJson: const {'ok': true, 'room': 'r1', 'title': '登录重构', 'done': '1/2', 'memberCount': 2},
            startedAt: t0,
            finishedAt: t0.add(const Duration(milliseconds: 400)),
            resolvedRoomId: 'r1',
            resolvedRoomTitle: '登录重构',
          ),
        ),
        CompanionLogEntry.fromLightTool(
          CompanionLightToolCall(
            id: 'lt-2',
            name: 'hive_member_config',
            args: const {'room': 'r1', 'member': 'Codex前端', 'effort': 'high', 'reset': true},
            status: CompanionLightToolStatus.succeeded,
            resultJson: const {
              'ok': true,
              'room': 'r1',
              'title': '登录重构',
              'member': 'Codex前端',
              'agent': 'codex',
              'changes': {'effort': 'high'},
              'reset': true,
            },
            startedAt: t0.add(const Duration(milliseconds: 500)),
            finishedAt: t0.add(const Duration(seconds: 2)),
            resolvedRoomId: 'r1',
            resolvedRoomTitle: '登录重构',
          ),
        ),
        const CompanionLogEntry.her('调好啦，已经切到高思考深度并重开会话。'),
      ];

      String? openedRoom;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: Scaffold(
            body: CompanionLog(
              entries: lightEntries,
              name: '小鲸',
              layout: CompanionLogLayout.half,
              showProcess: true,
              onClose: () {},
              onOpenRoom: (roomId) => openedRoom = roomId,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CompanionProcessCard), findsOneWidget);
      expect(find.text('蜂巢管理 2 项'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();
      expect(find.text('调整成员配置'), findsOneWidget);
      expect(find.text('重开会话'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-tool-room-pill-lt-2')));
      await tester.pump();
      expect(openedRoom, 'r1');
    });
  });

  group('CompanionHiveApprovalCard', () {
    testWidgets('renders kick/delete/elevate-bypass/unsolicited requests and fires all 3 decisions', (tester) async {
      final decisions = <(String, CompanionHiveApprovalDecision)>[];
      final cases = [
        (
          req: CompanionHiveApprovalRequest(
            id: 'req-kick',
            toolName: 'hive_kick',
            reason: CompanionHiveApprovalReason.kickMember,
            roomId: 'r1',
            roomTitle: '登录重构',
            memberSeat: 'codex-2',
            memberName: 'Codex测试',
            summary: '从「登录重构」移出成员 Codex测试',
            args: const {'room': 'r1', 'member': 'Codex测试'},
            createdAt: DateTime.utc(2026, 12, 20, 12),
          ),
          decisionKey: const ValueKey('companion-hive-approval-allow-once'),
          expectedDecision: CompanionHiveApprovalDecision.allowOnce,
        ),
        (
          req: CompanionHiveApprovalRequest(
            id: 'req-delete',
            toolName: 'hive_delete',
            reason: CompanionHiveApprovalReason.deleteRoom,
            roomId: 'r2',
            roomTitle: '旧版迁移',
            summary: '永久删除蜂巢群「旧版迁移」及其会话',
            args: const {'room': 'r2'},
            createdAt: DateTime.utc(2026, 12, 20, 12, 1),
          ),
          decisionKey: const ValueKey('companion-hive-approval-deny'),
          expectedDecision: CompanionHiveApprovalDecision.deny,
        ),
        (
          req: CompanionHiveApprovalRequest(
            id: 'req-bypass',
            toolName: 'hive_member_config',
            reason: CompanionHiveApprovalReason.elevateBypass,
            roomId: 'r1',
            roomTitle: '登录重构',
            memberSeat: 'codex',
            memberName: 'Codex前端',
            targetMode: 'bypassPermissions',
            summary: '将 Codex前端 权限提升为全部放行',
            args: const {'room': 'r1', 'member': 'Codex前端', 'mode': 'bypassPermissions'},
            createdAt: DateTime.utc(2026, 12, 20, 12, 2),
          ),
          decisionKey: const ValueKey('companion-hive-approval-auto-approve'),
          expectedDecision: CompanionHiveApprovalDecision.enableAutoApprove,
        ),
        (
          req: CompanionHiveApprovalRequest(
            id: 'req-unsolicited',
            toolName: 'hive_say',
            reason: CompanionHiveApprovalReason.unsolicitedTurn,
            roomId: 'r1',
            roomTitle: '登录重构',
            summary: '主动在「登录重构」群内催促成员汇报进展',
            args: const {'room': 'r1', 'text': '进展如何？'},
            createdAt: DateTime.utc(2026, 12, 20, 12, 3),
          ),
          decisionKey: const ValueKey('companion-hive-approval-allow-once'),
          expectedDecision: CompanionHiveApprovalDecision.allowOnce,
        ),
      ];

      for (final c in cases) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: CompanionHiveApprovalCard(
                    request: c.req,
                    onDecide: (id, d) => decisions.add((id, d)),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsOneWidget);
        expect(find.text(c.req.summary), findsOneWidget);
        expect(find.text('允许本次'), findsOneWidget);
        expect(find.text('开启免审批模式'), findsOneWidget);
        expect(find.text('拒绝'), findsOneWidget);
        // Where it is and whom it is about, on one line.
        final where = tester.widget<Text>(find.byKey(const ValueKey('companion-hive-approval-where'))).data;
        expect(where, contains(c.req.roomTitle));
        if (c.req.memberName case final name?) expect(where, contains(name));

        await tester.tap(find.byKey(c.decisionKey));
        await tester.pump();
        expect(decisions.last, (c.req.id, c.expectedDecision));
      }

      // Null request & disableAnimations=true collapse cleanly with zero assertions.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 844), disableAnimations: true),
            child: Scaffold(
              body: CompanionHiveApprovalCard(
                request: null,
                onDecide: (_, _) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsNothing);
    });

    testWidgets('elevateBypass renders bypass mode aliases as 全部放行 and never 询问', (tester) async {
      for (final alias in const ['full_access', 'yolo', 'BYPASS_PERMISSIONS', 'dangerouslySkipPermissions']) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: CompanionHiveApprovalCard(
                    request: CompanionHiveApprovalRequest(
                      id: 'req-alias-$alias',
                      toolName: 'hive_member_config',
                      reason: CompanionHiveApprovalReason.elevateBypass,
                      roomId: 'r1',
                      roomTitle: '登录重构',
                      memberName: 'Codex前端',
                      targetMode: alias,
                      summary: '将 Codex前端 权限提升为全部放行',
                      args: {'room': 'r1', 'member': 'Codex前端', 'mode': alias},
                      createdAt: DateTime.utc(2026, 12, 20, 12, 5),
                    ),
                    onDecide: (_, _) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final where = tester.widget<Text>(find.byKey(const ValueKey('companion-hive-approval-where'))).data;
        expect(where, '登录重构 · Codex前端 · 全部放行', reason: 'alias=$alias');
      }
    });
  });

  group('CompanionSpeech liveTool wiring', () {
    testWidgets('renders CompanionLiveProcess when showProcess is enabled (without requiring L10n delegates)', (
      tester,
    ) async {
      var tapped = 0;
      final live = CompanionLiveTool(
        name: 'companion_hive_invite',
        target: 'Codex前端',
        startedAt: DateTime.now().subtract(const Duration(seconds: 3)),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildDarkTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: CompanionSpeech(
                thinking: true,
                showProcess: true,
                liveTool: live,
                onTapLiveTool: () => tapped++,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CompanionLiveProcess), findsOneWidget);
      expect(find.text('邀请入群 · Codex前端'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('companion-live-process')));
      await tester.pump();
      expect(tapped, 1);

      // While words are also streaming, both live process pill and speech words stay visible together.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildDarkTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: CompanionSpeech(
                text: '稍等一下，我把 Codex 拉进群。',
                showProcess: true,
                liveTool: live,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CompanionLiveProcess), findsOneWidget);
      expect(find.text('稍等一下，我把 Codex 拉进群。'), findsOneWidget);
    });
  });

  group('CompanionHiveBadgeButton -> showCompanionHiveSheet + auto-approve provider & CompanionPage', () {
    testWidgets('CompanionLog full top bar badge opens CompanionHiveSheet and toggles companionHiveAutoApproveProvider', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final log1 = _sampleRoomLog('登录重构');
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude'), (id: 'codex', label: 'Codex')],
        sessions: [hiveSession('claude/1', room: 'r1', seat: 'claude', waiting: true, asks: const [hiveSampleAsk])],
        rooms: {'r1': log1},
        talk: const [],
      );
      final watch = _FakeWatch(view);
      final sources = [
        HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
        HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
            activeHostProvider.overrideWith(_FixedHost.new),
            settingsProvider.overrideWith(_FixedSettings.new),
            companionHiveProvider.overrideWith(() => _StaticHive([_keptRoom('r1', '登录重构')])),
            hiveSourcesProvider.overrideWithValue(sources),
            hiveClockProvider.overrideWithValue(() => hiveNow),
          ],
          child: MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: Consumer(
              builder: (context, ref, _) {
                final autoApprove = ref.watch(companionHiveAutoApproveProvider);
                return Scaffold(
                  body: CompanionLog(
                    entries: const [CompanionLogEntry.her('我来帮你盯紧这个群。'), CompanionLogEntry.room('r1')],
                    name: '小鲸',
                    layout: CompanionLogLayout.full,
                    onClose: () {},
                    hiveAutoApprove: autoApprove,
                    onOpenHive: () => unawaited(
                      showCompanionHiveSheet(
                        context,
                        autoApprove: ref.read(companionHiveAutoApproveProvider),
                        onToggleAutoApprove: (next) =>
                            unawaited(ref.read(companionHiveAutoApproveProvider.notifier).set(next)),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(tester.element(find.byType(CompanionLog)));
      expect(container.read(companionHiveAutoApproveProvider), isFalse);
      expect(find.byKey(const ValueKey('companion-hive-badge-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-badge-auto-approve')), findsNothing);

      // Tap badge button -> opens CompanionHiveSheet.
      await tester.tap(find.byKey(const ValueKey('companion-hive-badge-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(CompanionHiveSheet), findsOneWidget);

      // Toggle auto-approve -> persists in companionHiveAutoApproveProvider & updates badge.
      await tester.tap(find.byKey(const ValueKey('companion-hive-auto-approve-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(container.read(companionHiveAutoApproveProvider), isTrue);

      Navigator.of(tester.element(find.byType(CompanionHiveSheet))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('companion-hive-badge-auto-approve')), findsOneWidget);
    });

    testWidgets('CompanionPage wires top-bar badge, multi-room dock, Her panel tile & auto-approve sheet', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final root = Directory.systemTemp.createTempSync('companion-hive-wiring');
      addTearDown(() {
        try {
          root.deleteSync(recursive: true);
        } on FileSystemException {
          // Windows SQLite handle may close on GC after test teardown.
        }
      });
      for (final (path, text) in [
        ('pack/runtime/live2dcubismcore.min.js', 'core'),
        ('pack/character/index.json', '[]'),
        ('pack/character/character.json', '{"name":"小鲸"}'),
      ]) {
        File('${root.path}/$path')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }

      final log1 = _sampleRoomLog('登录重构');
      final log2 = _sampleRoomLog('发版检查', each: true);
      final view = HiveHostView(
        id: 'pc',
        name: '书房电脑',
        agents: const [(id: 'claude', label: 'Claude'), (id: 'codex', label: 'Codex')],
        sessions: [hiveSession('claude/1', room: 'r1', seat: 'claude', busy: true)],
        rooms: {'r1': log1, 'r2': log2},
        talk: const [],
      );
      final watch = _FakeWatch(view);
      final sources = [
        HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
        HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
      ];
      final hiveNotifier = _StaticHive(
        [_keptRoom('r1', '登录重构'), _keptRoom('r2', '发版检查')],
        initialCard: (room: 'r1', at: 1),
      );

      CompanionStageEvents? events;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
            activeHostProvider.overrideWith(_FixedHost.new),
            settingsProvider.overrideWith(_FixedSettings.new),
            companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
            companionHiveProvider.overrideWith(() => hiveNotifier),
            hiveSourcesProvider.overrideWithValue(sources),
            hiveClockProvider.overrideWithValue(() => hiveNow),
          ],
          child: MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: CompanionPage(
              storeOverride: CompanionPackStore(root),
              stageBuilder: (_, e) {
                events = e;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      Future<void> settle([int rounds = 10]) async {
        for (var i = 0; i < rounds; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      for (var i = 0; i < 40 && events == null; i++) {
        await settle(4);
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      events!.onReady();
      await settle();
      hiveNotifier.showCard('r1');
      await settle();

      // 1. Top-bar CompanionHiveBadgeButton is visible alongside history button.
      expect(find.byKey(const ValueKey('companion-hive-badge-button')), findsOneWidget);

      // 2. Multi-room CompanionHiveDock exposes both active rooms with pager dots & '+1 个群' chip.
      expect(find.byType(CompanionHiveDock), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-dock-dot-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-dock-dot-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-hive-dock-more')), findsOneWidget);

      // 3. Tapping '+1 个群' opens CompanionHiveSheet wired to companionHiveAutoApproveProvider.
      await tester.tap(find.byKey(const ValueKey('companion-hive-dock-more')));
      await settle(6);
      expect(find.byType(CompanionHiveSheet), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('companion-hive-auto-approve-toggle')));
      await settle(4);
      final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
      expect(container.read(companionHiveAutoApproveProvider), isTrue);
      Navigator.of(tester.element(find.byType(CompanionHiveSheet))).pop();
      await settle(6);

      // 4. More menu ("Her" panel tiles) includes '蜂巢指挥台' opening CompanionHiveSheet.
      await tester.tap(find.byIcon(AppIcons.more));
      await settle(6);
      expect(find.text('蜂巢指挥台'), findsOneWidget);
      await tester.tap(find.text('蜂巢指挥台'));
      await settle(6);
      expect(find.byType(CompanionHiveSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(CompanionHiveSheet))).pop();
      await settle(6);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets(
      'CompanionPage Light Mode turn renders live tool badge, 1-tap approval banner on stage & log, and Light Mode tool cards',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final root = Directory.systemTemp.createTempSync('companion-hive-light-e2e');
        addTearDown(() {
          try {
            root.deleteSync(recursive: true);
          } on FileSystemException {
            // Windows SQLite handle may close on GC after test teardown.
          }
        });
        for (final (path, text) in [
          ('pack/runtime/live2dcubismcore.min.js', 'core'),
          ('pack/character/index.json', '[]'),
          ('pack/character/character.json', '{"name":"小鲸"}'),
        ]) {
          File('${root.path}/$path')
            ..createSync(recursive: true)
            ..writeAsStringSync(text);
        }

        final pcWatch = TestWatch();
        final room = TestRoom('r1', '登录重构', const [], () => testMorning)
          ..addSeatRecord(id: 'claude', agent: 'claude', label: 'Claude', name: '架构师')
          ..addSeatRecord(id: 'codex', agent: 'codex', label: 'Codex', name: 'Codex前端');
        final sources = [
          testDevice(HostRef.local, '这台手机', const ['dsh']),
          testDevice(testPc, '书房电脑', const ['claude', 'codex'], watch: pcWatch, rooms: [room]),
        ];

        final replies = [
          _sseReply(
            toolUses: const [
              (id: 'lt-inv', name: 'hive_invite', input: {'room': 'r1', 'agents': ['Claude']}),
              (id: 'lt-kick', name: 'hive_kick', input: {'room': 'r1', 'member': 'Codex前端'}),
            ],
          ),
          _sseReply(text: '已经按你的要求调整好群成员啦。'),
        ];
        var reqCount = 0;

        CompanionStageEvents? events;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              companionModeProvider.overrideWith(_LightModeSetting.new),
              activeHostProvider.overrideWith(_FixedHost.new),
              settingsProvider.overrideWith(_FixedSettings.new),
              activeConnectionProvider.overrideWithValue(
                AsyncData(
                  HostConnection(client: DshClient(DshConnection(Uri.parse('http://127.0.0.1:9'))), isLocal: false),
                ),
              ),
              companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
              hiveSourcesProvider.overrideWithValue(sources),
              hiveClockProvider.overrideWithValue(() => hiveNow),
              companionAgentProvider.overrideWith((ref) {
                final agent = CompanionAgent(
                  ref: ref,
                  memoryTransport: () => CompanionLightMemoryTransport(mind: const CompanionMind.deepseek()),
                  host: () => null,
                  mind: () => const CompanionMind.deepseek(apiKey: 'test-key'),
                  client: () => MockClient((_) async {
                    reqCount++;
                    return reqCount > replies.length ? http.Response('', 503) : replies[reqCount - 1];
                  }),
                );
                ref.onDispose(agent.dispose);
                return agent;
              }),
            ],
            child: MaterialApp(
              theme: buildDarkTheme(),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              locale: const Locale('zh'),
              home: CompanionPage(
                storeOverride: CompanionPackStore(root),
                stageBuilder: (_, e) {
                  events = e;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );

        Future<void> settle([int rounds = 10]) async {
          for (var i = 0; i < rounds; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        for (var i = 0; i < 40 && events == null; i++) {
          await settle(4);
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        events!.onReady();
        await settle();

        // Send a Light Mode message that triggers hive_invite + gated hive_kick.
        await tester.enterText(find.byType(TextField), '再拉个 Claude 进群，把 Codex前端 移出去');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const ValueKey('send')));

        // Wait until hive_kick pauses on pendingHiveApproval.
        for (var i = 0; i < 40; i++) {
          await settle(2);
          if (find.byKey(const ValueKey('companion-hive-approval-card')).evaluate().isNotEmpty) break;
        }

        // 1. Default showProcess=false hides live process pill, while CompanionHiveApprovalCard stays visible!
        expect(find.byType(CompanionLiveProcess), findsNothing);
        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsOneWidget);
        expect(find.text('允许本次'), findsOneWidget);
        expect(find.text('开启免审批模式'), findsOneWidget);
        expect(find.text('拒绝'), findsOneWidget);

        // Enabling showProcess reveals CompanionLiveProcess on stage immediately alongside approval card.
        final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
        await tester.runAsync(() => container.read(companionShowProcessProvider.notifier).set(true));
        await settle(4);
        expect(find.byType(CompanionLiveProcess), findsOneWidget);

        // 2. Opening the full log keeps CompanionHiveApprovalCard reachable over the log!
        await tester.tap(find.byIcon(AppIcons.history).first);
        await settle(6);
        expect(find.byType(CompanionLog), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsOneWidget);

        // 3. Tapping "允许本次" resolves the pending approval, runs removeSeat, and completes the turn!
        await tester.tap(find.byKey(const ValueKey('companion-hive-approval-allow-once')));
        for (var i = 0; i < 40; i++) {
          await settle(2);
          if (find.text('已经按你的要求调整好群成员啦。').evaluate().isNotEmpty) break;
        }
        await settle(5);

        expect(pcWatch.asked.any((call) => call.first == 'removeSeat' && call[1] == 'r1'), isTrue);
        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsNothing);

        // 4. Light Mode CompanionLog projects BOTH Light Mode tools into unified CompanionProcessCard!
        expect(find.byType(CompanionProcessCard), findsOneWidget);
        expect(find.text('蜂巢管理 2 项'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 20));
      },
    );

    testWidgets(
      'CompanionPage dock persists non-primary dismissal across log open/close, surfaces new active rooms, and updates open HiveSheet reactively',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final root = Directory.systemTemp.createTempSync('companion-hive-dock-reactive');
        addTearDown(() {
          try {
            root.deleteSync(recursive: true);
          } on FileSystemException {
            // Windows SQLite handle may close on GC after test teardown.
          }
        });
        for (final (path, text) in [
          ('pack/runtime/live2dcubismcore.min.js', 'core'),
          ('pack/character/index.json', '[]'),
          ('pack/character/character.json', '{"name":"小鲸"}'),
        ]) {
          File('${root.path}/$path')
            ..createSync(recursive: true)
            ..writeAsStringSync(text);
        }

        final log1 = _sampleRoomLog('登录重构');
        final log2 = _sampleRoomLog('发版检查', each: true);
        final log3 = _sampleRoomLog('灰度监控');
        final view = HiveHostView(
          id: 'pc',
          name: '书房电脑',
          agents: const [(id: 'claude', label: 'Claude'), (id: 'codex', label: 'Codex')],
          sessions: const [],
          rooms: {'r1': log1, 'r2': log2, 'r3': log3},
          talk: const [],
        );
        final watch = _FakeWatch(view);
        final sources = [
          HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
          HiveSource(host: testPc, name: '书房电脑', phone: false, watch: watch, view: view),
        ];
        final hiveNotifier = _StaticHive(
          [_keptRoom('r1', '登录重构'), _keptRoom('r2', '发版检查')],
          initialCard: (room: 'r1', at: 1),
        );

        CompanionStageEvents? events;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
              activeHostProvider.overrideWith(_FixedHost.new),
              settingsProvider.overrideWith(_FixedSettings.new),
              companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
              companionHiveProvider.overrideWith(() => hiveNotifier),
              hiveSourcesProvider.overrideWithValue(sources),
              hiveClockProvider.overrideWithValue(() => hiveNow),
            ],
            child: MaterialApp(
              theme: buildDarkTheme(),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              locale: const Locale('zh'),
              home: CompanionPage(
                storeOverride: CompanionPackStore(root),
                stageBuilder: (_, e) {
                  events = e;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );

        Future<void> settle([int rounds = 10]) async {
          for (var i = 0; i < rounds; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        for (var i = 0; i < 40 && events == null; i++) {
          await settle(4);
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        events!.onReady();
        await settle();
        hiveNotifier.showCard('r1');
        await settle();

        // 1. Switch to non-primary room r2 and swipe-dismiss it.
        expect(find.text('登录重构'), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-hive-dock-dot-1')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('companion-hive-dock-dot-1')));
        await settle(5);
        expect(find.text('发版检查'), findsOneWidget);

        await tester.drag(find.byKey(const ValueKey('hive-r2')), const Offset(-420, 0));
        await settle(10);
        expect(find.text('发版检查'), findsNothing);
        expect(find.text('登录重构'), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-hive-dock-dot-1')), findsNothing);

        // 2. Open and close the log: CompanionHiveDock remounts, yet r2 stays dismissed!
        await tester.tap(find.byIcon(AppIcons.history).first);
        await settle(8);
        expect(find.byType(CompanionLog), findsOneWidget);
        await tester.tap(find.byIcon(AppIcons.keyDown));
        await settle(8);
        await tester.tap(find.byIcon(AppIcons.history).first);
        await settle(9);
        expect(find.byType(CompanionLog), findsNothing);
        expect(find.text('登录重构'), findsOneWidget);
        expect(find.text('发版检查'), findsNothing);
        expect(find.byKey(const ValueKey('companion-hive-dock-dot-1')), findsNothing);

        // 3. Swipe-dismiss remaining primary room r1, then add new active room r3 without a card push -> r3 appears!
        await tester.drag(find.byKey(const ValueKey('hive-r1')), const Offset(-420, 0));
        await settle(10);
        expect(find.byType(CompanionHiveCard), findsNothing);

        hiveNotifier.addRoom(_keptRoom('r3', '灰度监控'));
        await settle(6);
        expect(find.text('灰度监控'), findsOneWidget);
        expect(find.text('发版检查'), findsNothing);
        expect(find.text('登录重构'), findsNothing);

        // 4. Open CompanionHiveSheet from top bar; external auto-approve provider change updates sheet immediately!
        final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
        expect(container.read(companionHiveAutoApproveProvider), isFalse);
        await tester.tap(find.byKey(const ValueKey('companion-hive-badge-button')));
        await settle(6);
        expect(find.byType(CompanionHiveSheet), findsOneWidget);
        expect(find.text('移出成员、删群或开启全部放行前，会先请你确认'), findsOneWidget);

        await tester.runAsync(() => container.read(companionHiveAutoApproveProvider.notifier).set(true));
        await settle(5);
        expect(find.text('已开启：伙伴执行增删成员、改权限和删群不再逐次确认'), findsOneWidget);

        Navigator.of(tester.element(find.byType(CompanionHiveSheet))).pop();
        await settle(6);
        expect(find.byKey(const ValueKey('companion-hive-badge-auto-approve')), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 20));
      },
    );
  });
}
