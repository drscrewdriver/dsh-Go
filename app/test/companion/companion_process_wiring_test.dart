// End-to-end & widget tests for PR 4 Companion process visibility wiring:
// - Default showProcess == false hides thinking & tool process in Full Mode log,
//   Light Mode log, and stage view while preserving CompanionHiveCard,
//   CompanionHiveDock, CompanionHiveBadgeButton, CompanionHiveApprovalCard,
//   and image-bearing tool outputs.
// - Consecutive [thinking?, tool1, tool2] collapses into a SINGLE unified
//   CompanionProcessCard (never stacked boxes).
// - CompanionProcessToggleButton in full-screen log top bar and SettingsSwitchTile
//   in "Her" panel (both modal sheet and sections tab) toggle
//   companionShowProcessProvider and immediately reveal/hide process UI.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/companion/companion_hive.dart';
import 'package:dsh_app/companion/companion_keeper.dart';
import 'package:dsh_app/companion/companion_memory.dart';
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
import 'package:dsh_app/ui/chat/tool_view.dart';
import 'package:dsh_app/ui/companion/companion_chrome.dart';
import 'package:dsh_app/ui/companion/companion_hive_card.dart';
import 'package:dsh_app/ui/companion/companion_hive_dock.dart';
import 'package:dsh_app/ui/companion/companion_live_process.dart';
import 'package:dsh_app/ui/companion/companion_log.dart';
import 'package:dsh_app/ui/companion/companion_page.dart';
import 'package:dsh_app/ui/companion/companion_process_card.dart';
import 'package:dsh_app/ui/companion/companion_stage.dart';
import 'package:dsh_app/ui/companion/companion_tool_card.dart';
import 'package:dsh_app/ui/companion/companion_water.dart' show CompanionPondering;
import 'package:dsh_app/ui/hive/hive_page.dart' show hiveClockProvider;
import 'package:dsh_app/ui/settings/settings_widgets.dart' show SettingsSwitchTile;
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

class _LightModeSetting extends CompanionModeSetting {
  @override
  CompanionMode? build() => CompanionMode.light;
}

class _StaticHive extends CompanionHive {
  _StaticHive(this._initial);
  final List<CompanionHiveRoom> _initial;

  @override
  CompanionHiveState build() => CompanionHiveState(rooms: _initial);
}

class _FakeWatch extends HiveWatch {
  _FakeWatch(HiveHostView initial) : super(AgentChannel(() => throw const DshClosedException('test'))) {
    view = initial;
  }
}

CompanionHiveRoom _keptRoom(String id, String title) => CompanionHiveRoom(
  id: id,
  host: testPc,
  device: '书房电脑',
  title: title,
  agents: const [(agent: 'claude', name: '架构师'), (agent: 'codex', name: 'Codex前端')],
  last: hiveNow,
  watched: true,
);

RoomLog _sampleRoomLog(String title) {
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

  put({'by': 'you', 'open': {'title': title, 'cwd': '/work/dsh-app'}}, minutesAgo: 10);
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
  return log;
}

http.Response _sseReply({
  String? thinking,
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
  if (thinking != null && thinking.isNotEmpty) {
    events.addAll([
      {
        'type': 'content_block_start',
        'index': index,
        'content_block': {'type': 'thinking', 'thinking': ''},
      },
      {
        'type': 'content_block_delta',
        'index': index,
        'delta': {'type': 'thinking_delta', 'thinking': thinking},
      },
      {'type': 'content_block_stop', 'index': index},
    ]);
    index++;
  }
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

Directory _makeTempPackRoot(String prefix) {
  final root = Directory.systemTemp.createTempSync(prefix);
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
  return root;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'companion_touch_hint_done': true,
      'companion_home_hint_done': true,
    });
  });

  group('CompanionLogEntry.thinking & companionLogFromChat reasoning projection', () {
    test('thinking entry equality tracks streaming & duration and never classifies as rich/media', () {
      final t0 = DateTime.utc(2026, 12, 21, 10, 0);
      final live = CompanionLogEntry.fromLightThinking(
        CompanionLightThinking(id: 'th-1', text: '看看 ![图](a.png)', streaming: true, startedAt: t0),
      );
      final liveSame = CompanionLogEntry.thinking(
        '看看 ![图](a.png)',
        streaming: true,
        at: t0,
        messageId: 'th-1',
      );
      final done = CompanionLogEntry.fromLightThinking(
        CompanionLightThinking(
          id: 'th-1',
          text: '看看 ![图](a.png)',
          streaming: false,
          startedAt: t0,
          finishedAt: t0.add(const Duration(milliseconds: 1800)),
        ),
      );

      expect(live.speaker, CompanionLogSpeaker.thinking);
      expect(live.rich, isFalse);
      expect(live.media, isFalse);
      expect(live, equals(liveSame));
      expect(live.hashCode, equals(liveSame.hashCode));
      expect(live, isNot(equals(done)));
      expect(done.duration, const Duration(milliseconds: 1800));
    });

    test('companionLogFromChat emits thinking before her reply with TraceKind.model duration and accurate streaming', () {
      final t0 = DateTime.utc(2026, 12, 21, 10, 0, 0);
      final turns = [
        TurnTrace(
          turn: 1,
          startSeq: 1,
          start: t0,
          endSeq: 6,
          end: t0.add(const Duration(seconds: 5)),
          spans: [
            TraceSpan(
              kind: TraceKind.model,
              step: 1,
              seq: 2,
              start: t0,
              end: t0.add(const Duration(milliseconds: 2200)),
              hasReasoning: true,
              toolCalls: 1,
            ),
            TraceSpan(
              kind: TraceKind.tool,
              step: 1,
              seq: 3,
              start: t0.add(const Duration(milliseconds: 2300)),
              end: t0.add(const Duration(milliseconds: 3100)),
              callId: 'c1',
              toolName: 'companion_hive_look',
            ),
            TraceSpan(
              kind: TraceKind.model,
              step: 2,
              seq: 5,
              start: t0.add(const Duration(milliseconds: 3200)),
              end: t0.add(const Duration(milliseconds: 4600)),
              hasReasoning: true,
              hasText: true,
            ),
          ],
        ),
      ];

      // 1. Settled multi-step turn: thinking1 -> tool1 -> thinking2 -> her reply.
      final settled = companionLogFromChat(
        [
          UserChatItem(seq: 1, time: t0, text: '帮我查一下蜂巢', images: const [], files: const []),
          AssistantChatItem(id: 'a2', seq: 2, rowKey: 'm1.1', time: t0.add(const Duration(seconds: 2)), text: '', reasoning: '先看看在线设备和群聊'),
          ToolChatItem(
            callId: 'c1',
            seq: 3,
            name: 'companion_hive_look',
            arguments: '{}',
            status: ToolStatus.succeeded,
            resultParts: [TextPart(jsonEncode({'ok': true, 'devices': [], 'rooms': [], 'totalRooms': 0}))],
          ),
          AssistantChatItem(
            id: 'a5',
            seq: 5,
            rowKey: 'm1.2',
            time: t0.add(const Duration(seconds: 5)),
            text: '看好了，目前一切正常。',
            reasoning: '汇总结果回复给主人',
          ),
        ],
        turns: turns,
      );

      expect(settled.map((e) => e.speaker), [
        CompanionLogSpeaker.you,
        CompanionLogSpeaker.thinking,
        CompanionLogSpeaker.narration,
        CompanionLogSpeaker.thinking,
        CompanionLogSpeaker.her,
      ]);
      expect(settled[1].text, '先看看在线设备和群聊');
      expect(settled[1].streaming, isFalse);
      expect(settled[1].duration, const Duration(milliseconds: 2200));
      expect(settled[3].text, '汇总结果回复给主人');
      expect(settled[3].streaming, isFalse);
      expect(settled[3].duration, const Duration(milliseconds: 1400));
      expect(settled[4].text, '看好了，目前一切正常。');

      // 2. Active streaming thinking (text empty, no trailing tool) stays streaming=true;
      //    once spoken text begins or a tool follows, streaming immediately flips false.
      final streamingThinkingOnly = companionLogFromChat(const [
        AssistantChatItem(id: 'd1', text: '', reasoning: '正在思考…', streaming: true),
      ]);
      expect(streamingThinkingOnly.single.speaker, CompanionLogSpeaker.thinking);
      expect(streamingThinkingOnly.single.streaming, isTrue);

      final streamingWithText = companionLogFromChat(const [
        AssistantChatItem(id: 'd1', text: '我想好了', reasoning: '正在思考…', streaming: true),
      ]);
      expect(streamingWithText.map((e) => e.speaker), [CompanionLogSpeaker.thinking, CompanionLogSpeaker.her]);
      expect(streamingWithText.first.streaming, isFalse);

      final streamingFollowedByTool = companionLogFromChat(const [
        AssistantChatItem(id: 'd1', text: '', reasoning: '准备调用工具', streaming: true),
        ToolChatItem(callId: 'c-run', name: 'companion_hive_look', arguments: '{}', status: ToolStatus.running),
      ]);
      expect(streamingFollowedByTool.first.speaker, CompanionLogSpeaker.thinking);
      expect(streamingFollowedByTool.first.streaming, isFalse);

      // 3. includeThinking: false omits thinking entries while preserving spoken text and tools.
      final withoutThinking = companionLogFromChat(
        [
          UserChatItem(seq: 1, time: t0, text: '帮我查一下蜂巢', images: const [], files: const []),
          AssistantChatItem(id: 'a2', seq: 2, rowKey: 'm1.1', time: t0.add(const Duration(seconds: 2)), text: '', reasoning: '先看看在线设备和群聊'),
          ToolChatItem(
            callId: 'c1',
            seq: 3,
            name: 'companion_hive_look',
            arguments: '{}',
            status: ToolStatus.succeeded,
            resultParts: [TextPart(jsonEncode({'ok': true, 'devices': [], 'rooms': [], 'totalRooms': 0}))],
          ),
          AssistantChatItem(
            id: 'a5',
            seq: 5,
            rowKey: 'm1.2',
            time: t0.add(const Duration(seconds: 5)),
            text: '看好了，目前一切正常。',
            reasoning: '汇总结果回复给主人',
          ),
        ],
        turns: turns,
        includeThinking: false,
      );
      expect(withoutThinking.map((e) => e.speaker), [
        CompanionLogSpeaker.you,
        CompanionLogSpeaker.narration,
        CompanionLogSpeaker.her,
      ]);
      expect(withoutThinking.where((e) => e.speaker == CompanionLogSpeaker.thinking), isEmpty);
    });
  });

  group('CompanionLog default-hidden, unified CompanionProcessCard grouping & top-bar toggle', () {
    testWidgets(
      'default showProcess=false hides thinking & tools while preserving HiveCard and image-bearing tool output; '
      'tapping top-bar toggle collapses consecutive [thinking, tool1, tool2] into ONE CompanionProcessCard',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final t0 = DateTime.utc(2026, 12, 21, 10, 30);
        final log1 = _sampleRoomLog('登录重构');
        final view = HiveHostView(
          id: 'pc',
          name: '书房电脑',
          agents: const [(id: 'claude', label: 'Claude'), (id: 'codex', label: 'Codex')],
          sessions: [hiveSession('claude/1', room: 'r1', seat: 'claude', busy: true)],
          rooms: {'r1': log1},
          talk: const [],
        );
        final sources = [
          HiveSource(host: HostRef.local, name: '这台手机', phone: true, view: HiveHostView.empty),
          HiveSource(host: testPc, name: '书房电脑', phone: false, watch: _FakeWatch(view), view: view),
        ];

        final shotView = ToolView.of(
          const ToolChatItem(
            callId: 'c-shot',
            name: 'phone_screenshot',
            arguments: '{}',
            status: ToolStatus.succeeded,
            seq: 10,
            resultParts: [
              ImagePart(ImageAttachment(attachmentId: 'img-1', mediaType: 'image/png', bytes: 64, name: 'shot.png')),
            ],
          ),
        );

        final entries = [
          CompanionLogEntry.you('帮我把 Codex 拉进登录重构群并调成高思考深度', at: t0),
          CompanionLogEntry.thinking(
            '先核对「登录重构」群成员列表。',
            duration: const Duration(milliseconds: 1200),
            at: t0.add(const Duration(seconds: 1)),
            messageId: 'a1',
          ),
          CompanionLogEntry.fromLightTool(
            CompanionLightToolCall(
              id: 't1',
              name: 'hive_invite',
              args: const {
                'room': 'r1',
                'members': [
                  {'agent': 'codex', 'name': 'Codex审查', 'model': 'o3', 'effort': 'high'},
                ],
              },
              status: CompanionLightToolStatus.succeeded,
              resultJson: const {
                'ok': true,
                'room': 'r1',
                'title': '登录重构',
                'added': [
                  {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查', 'model': 'o3', 'effort': 'high'},
                ],
              },
              startedAt: t0.add(const Duration(seconds: 2)),
              finishedAt: t0.add(const Duration(milliseconds: 2900)),
              resolvedRoomId: 'r1',
              resolvedRoomTitle: '登录重构',
            ),
          ),
          CompanionLogEntry.thinking(
            '再把 Claude 的思考深度同步调高。',
            duration: const Duration(milliseconds: 900),
            at: t0.add(const Duration(seconds: 3)),
            messageId: 'a2',
          ),
          CompanionLogEntry.fromLightTool(
            CompanionLightToolCall(
              id: 't2',
              name: 'hive_member_config',
              args: const {'room': 'r1', 'member': '架构师', 'effort': 'high', 'reset': true},
              status: CompanionLightToolStatus.succeeded,
              resultJson: const {
                'ok': true,
                'room': 'r1',
                'title': '登录重构',
                'member': '架构师',
                'agent': 'claude',
                'reset': true,
                'changes': {'effort': 'high', 'reset': true},
              },
              startedAt: t0.add(const Duration(seconds: 4)),
              finishedAt: t0.add(const Duration(milliseconds: 4800)),
              resolvedRoomId: 'r1',
              resolvedRoomTitle: '登录重构',
            ),
          ),
          CompanionLogEntry.her('好啦，已经把 Codex审查 邀进群里，并把架构师调到高思考深度啦。', at: t0.add(const Duration(seconds: 5))),
          const CompanionLogEntry.room('r1'),
          CompanionLogEntry.did(
            '截了  屏幕',
            tool: shotView,
            toolEntry: CompanionToolEntry.fromChatItem(shotView.item),
            at: t0.add(const Duration(seconds: 6)),
          ),
        ];

        final renderedImageScopes = <String>[];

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
                  final showProcess = ref.watch(companionShowProcessProvider);
                  return Scaffold(
                    body: CompanionLog(
                      entries: entries,
                      name: '小鲸',
                      layout: CompanionLogLayout.full,
                      showProcess: showProcess,
                      onToggleShowProcess: () => unawaited(ref.read(companionShowProcessProvider.notifier).toggle()),
                      onClose: () {},
                      richScope: (entry, child) {
                        if (entry.tool != null) {
                          renderedImageScopes.add('tool:${entry.tool!.item.callId}');
                          return const SizedBox(key: ValueKey('image-output-preserved'), height: 36);
                        }
                        return child;
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        );
        Future<void> pumpFrame() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
        }

        await pumpFrame();

        final container = ProviderScope.containerOf(tester.element(find.byType(CompanionLog)));
        expect(container.read(companionShowProcessProvider), isFalse);

        // 1. Default OFF: ZERO CompanionProcessCard, yet chat lines, CompanionHiveCard, and image output stay visible!
        expect(find.byType(CompanionProcessCard), findsNothing);
        expect(find.text('好啦，已经把 Codex审查 邀进群里，并把架构师调到高思考深度啦。'), findsOneWidget);
        expect(find.byType(CompanionHiveCard), findsOneWidget);
        expect(find.byKey(const ValueKey('image-output-preserved')), findsOneWidget);
        expect(renderedImageScopes, contains('tool:c-shot'));

        // Hive filter with showProcess=false still shows CompanionHiveCard cleanly!
        await tester.tap(find.bySemanticsLabel('搜索聊天记录'));
        await pumpFrame();
        await tester.tap(find.byKey(const ValueKey('companion-log-filter-hive')));
        await pumpFrame();
        expect(find.byType(CompanionHiveCard), findsOneWidget);
        expect(find.byType(CompanionProcessCard), findsNothing);
        await tester.tap(find.byKey(const ValueKey('companion-log-filter-all')));
        await pumpFrame();

        // 2. The process is a tap beside the filters: it shows at once.
        final toggleFinder = find.byKey(const ValueKey('companion-process-toggle-button'));
        await tester.tap(toggleFinder);
        await pumpFrame();
        expect(container.read(companionShowProcessProvider), isTrue);

        // Consecutive [thinking1, t1, thinking2, t2] collapsed into ONE unified CompanionProcessCard!
        // Plus one separate CompanionProcessCard for trailing c-shot after the room card -> total 2 (not 5!).
        expect(find.byType(CompanionProcessCard), findsNWidgets(2));
        // Combined thinking duration: 1.2s + 0.9s = 2.1s; 2 Hive tools -> '思考 2.1 秒 · 蜂巢管理 2 项'
        expect(find.text('思考 2.1 秒 · 蜂巢管理 2 项'), findsOneWidget);

        // Expand unified process row -> shows borderless thinking prose + CompanionProcessRail with both embedded tool rows.
        await tester.tap(find.text('思考 2.1 秒 · 蜂巢管理 2 项'));
        await pumpFrame();
        expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsOneWidget);
        expect(find.byType(CompanionProcessRail), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-process-tool-t1')), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-process-tool-t2')), findsOneWidget);
        expect(find.byType(CompanionHiveCard), findsOneWidget);
        // Collapsed image-bearing tool stays inside its fold until expanded (#3613 / #4148).
        expect(find.byKey(const ValueKey('image-output-preserved')), findsNothing);

        final shotProcessCard = find.byKey(const ValueKey('companion-log-process-c-shot'));
        await tester.ensureVisible(shotProcessCard);
        await tester.tap(
          find.descendant(of: shotProcessCard, matching: find.byKey(const ValueKey('companion-process-header'))),
        );
        await pumpFrame();
        expect(find.byKey(const ValueKey('image-output-preserved')), findsNothing);

        final shotToolHeader = find.byKey(const ValueKey('companion-tool-header-c-shot'));
        await tester.ensureVisible(shotToolHeader);
        await tester.tap(shotToolHeader);
        await pumpFrame();
        expect(find.byKey(const ValueKey('image-output-preserved')), findsOneWidget);

        // 3. Tap toggle OFF again -> process cards vanish, chat, HiveCard & direct image output stay intact.
        await tester.tap(toggleFinder);
        await pumpFrame();
        expect(container.read(companionShowProcessProvider), isFalse);
        expect(find.byType(CompanionProcessCard), findsNothing);
        expect(find.byType(CompanionHiveCard), findsOneWidget);
        expect(find.byKey(const ValueKey('image-output-preserved')), findsOneWidget);
      },
    );
  });

  group('CompanionSpeech stage process visibility', () {
    testWidgets(
      'default showProcess=false shows only CompanionPondering; showProcess=true shows CompanionLiveProcess '
      '(L10n-free standalone safe & reduced-motion safe)',
      (tester) async {
        var tapped = 0;
        final liveTool = CompanionLiveTool(
          name: 'companion_hive_invite',
          target: 'Codex审查',
          startedAt: DateTime.now().subtract(const Duration(seconds: 3)),
        );
        final liveThinking = CompanionLiveThinking(
          text: '让我先确认一下群里有哪些成员正在忙…',
          startedAt: DateTime.now().subtract(const Duration(seconds: 3)),
        );

        Widget buildSpeech({
          bool showProcess = false,
          CompanionLiveTool? tool,
          CompanionLiveThinking? thought,
          bool disableAnimations = false,
        }) => MaterialApp(
          theme: buildDarkTheme(),
          home: MediaQuery(
            data: MediaQueryData(size: const Size(390, 844), disableAnimations: disableAnimations),
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: CompanionSpeech(
                  thinking: true,
                  showProcess: showProcess,
                  liveTool: tool,
                  liveThinking: thought,
                  onTapLiveTool: () => tapped++,
                ),
              ),
            ),
          ),
        );

        // 1. Default showProcess=false: zero live pills even when liveTool & liveThinking are passed; only CompanionPondering.
        await tester.pumpWidget(buildSpeech(showProcess: false, tool: liveTool, thought: liveThinking));
        await tester.pump();
        expect(find.byType(CompanionPondering), findsOneWidget);
        expect(find.byType(CompanionLiveProcess), findsNothing);
        expect(find.byKey(const ValueKey('companion-live-thinking')), findsNothing);

        // 2. showProcess=true with liveThinking (no tool yet): renders live thinking pill, hides CompanionPondering.
        await tester.pumpWidget(buildSpeech(showProcess: true, thought: liveThinking));
        await tester.pump(const Duration(milliseconds: 260));
        expect(find.byType(CompanionLiveProcess), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-live-thinking')), findsOneWidget);
        expect(find.byType(CompanionPondering), findsNothing);

        // 3. showProcess=true with liveTool: switches to live tool pill and fires onTapLiveTool.
        await tester.pumpWidget(buildSpeech(showProcess: true, tool: liveTool, thought: liveThinking));
        await tester.pump(const Duration(milliseconds: 260));
        expect(find.byType(CompanionLiveProcess), findsOneWidget);
        expect(find.text('邀请入群 · Codex审查'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('companion-live-process')));
        await tester.pump();
        expect(tapped, 1);

        // 4. Reduced motion toggle back OFF collapses cleanly with zero ghosting or assertion.
        await tester.pumpWidget(
          buildSpeech(showProcess: false, tool: liveTool, thought: liveThinking, disableAnimations: true),
        );
        await tester.pump();
        expect(find.byType(CompanionLiveProcess), findsNothing);
        expect(find.byType(CompanionPondering), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('CompanionPage end-to-end process switch & Light Mode projection', () {
    testWidgets(
      'Her panel SettingsSwitchTile & full-screen log toggle drive stage live pill, Light Mode unified '
      'CompanionProcessCard (thinking + 2 tools), while Hive dock/badge/approval remain always visible',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final root = _makeTempPackRoot('companion-process-wiring-e2e');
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
            thinking: '先核对登录重构群的成员，再邀请 Claude 并移出旧席位。',
            toolUses: const [
              (id: 'lt-inv', name: 'hive_invite', input: {'room': 'r1', 'agents': ['Claude']}),
              (id: 'lt-kick', name: 'hive_kick', input: {'room': 'r1', 'member': 'Codex前端'}),
            ],
          ),
          _sseReply(
            thinking: '确认所有改动已生效，可以向主人汇报。',
            text: '已经按你的要求调整好群成员啦。',
          ),
        ];
        var reqCount = 0;

        SharedPreferences.setMockInitialValues({
          'companion_touch_hint_done': true,
          'companion_home_hint_done': true,
          'companion_hive_rooms': jsonEncode([_keptRoom('r1', '登录重构').toJson()]),
        });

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

        Future<void> settle([int rounds = 8]) async {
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

        final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
        expect(container.read(companionShowProcessProvider), isFalse);

        // Hive dock & badge stay visible even when showProcess is OFF.
        expect(find.byKey(const ValueKey('companion-hive-badge-button')), findsOneWidget);
        expect(find.byType(CompanionHiveDock), findsOneWidget);

        // Send Light Mode message triggering thinking + hive_invite + gated hive_kick.
        await tester.enterText(find.byType(TextField), '再拉个 Claude 进群，把 Codex前端 移出去');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const ValueKey('send')));

        for (var i = 0; i < 40; i++) {
          await settle(2);
          if (find.byKey(const ValueKey('companion-hive-approval-card')).evaluate().isNotEmpty) break;
        }

        // 1. Stage with showProcess=false: approval card stays visible, ZERO live process pill!
        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsOneWidget);
        expect(find.byType(CompanionLiveProcess), findsNothing);

        // 2. Open "Her" panel (⋯ menu sheet) and toggle SettingsSwitchTile ON!
        await tester.tap(find.byIcon(AppIcons.more));
        await settle(6);
        final switchFinder = find.byKey(const ValueKey('companion-show-process-switch'));
        await tester.scrollUntilVisible(switchFinder, 250, scrollable: find.byType(Scrollable).last);
        await settle(3);
        expect(switchFinder, findsOneWidget);
        expect(find.text('显示思考与工具过程'), findsOneWidget);
        expect(tester.widget<SettingsSwitchTile>(switchFinder).value, isFalse);

        await tester.tap(switchFinder);
        await settle(4);
        expect(container.read(companionShowProcessProvider), isTrue);
        expect(tester.widget<SettingsSwitchTile>(switchFinder).value, isTrue);

        // Close sheet -> stage immediately shows CompanionLiveProcess alongside approval card!
        Navigator.of(tester.element(switchFinder)).pop();
        await settle(6);
        expect(find.byType(CompanionLiveProcess), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-hive-approval-card')), findsOneWidget);

        // 3. Approve hive_kick -> turn finishes cleanly.
        await tester.tap(find.byKey(const ValueKey('companion-hive-approval-allow-once')));
        for (var i = 0; i < 40; i++) {
          await settle(2);
          if (find.text('已经按你的要求调整好群成员啦。').evaluate().isNotEmpty) break;
        }
        await settle(5);

        // 4. Open full-screen Light Mode log -> SINGLE unified CompanionProcessCard combining thinking + 2 Hive tools!
        await tester.tap(find.byIcon(AppIcons.history).first);
        await settle();
        expect(find.byType(CompanionLog), findsOneWidget);
        expect(find.byType(CompanionProcessCard), findsOneWidget);
        expect(find.text('已经按你的要求调整好群成员啦。'), findsOneWidget);

        // Expand unified CompanionProcessCard -> verifies Light Mode thinking AND both Hive tools are inside the borderless rail!
        await tester.tap(find.byKey(const ValueKey('companion-process-header')));
        await settle(6);
        expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsOneWidget);
        expect(find.byType(CompanionProcessRail), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-process-tool-lt-inv')), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-process-tool-lt-kick')), findsOneWidget);

        // 5. Off again beside the filters: it goes at once, and her reply stays.
        await tester.tap(find.bySemanticsLabel('搜索聊天记录'));
      await settle(6);
      await tester.tap(find.byKey(const ValueKey('companion-process-toggle-button')));
        await settle(4);
        expect(container.read(companionShowProcessProvider), isFalse);
        expect(find.byType(CompanionProcessCard), findsNothing);
        expect(find.text('已经按你的要求调整好群成员啦。'), findsOneWidget);
        expect(
          tester.widget<CompanionLog>(find.byType(CompanionLog)).entries.where(
            (e) => e.speaker == CompanionLogSpeaker.thinking,
          ),
          isEmpty,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 20));
      },
    );

    testWidgets('erased Light Mode chat sources do not reappear in process log when showProcess is enabled', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final root = _makeTempPackRoot('companion-process-erased-source');
      final pcWatch = TestWatch();
      final room = TestRoom('r1', '登录重构', const [], () => testMorning)
        ..addSeatRecord(id: 'claude', agent: 'claude', label: 'Claude', name: '架构师');
      final sources = [
        testDevice(HostRef.local, '这台手机', const ['dsh']),
        testDevice(testPc, '书房电脑', const ['claude'], watch: pcWatch, rooms: [room]),
      ];

      final replies = [
        _sseReply(
          thinking: '保留的内部推理',
          toolUses: const [(id: 'lt-keep', name: 'hive_look', input: <String, Object?>{})],
        ),
        _sseReply(text: '这条普通记录会保留。'),
        _sseReply(
          thinking: '需要抹除的私密推理',
          toolUses: const [(id: 'lt-erase', name: 'hive_look', input: <String, Object?>{})],
        ),
        _sseReply(text: '这条私密记录稍后会抹除。'),
      ];
      var reqCount = 0;

      SharedPreferences.setMockInitialValues({
        'companion_touch_hint_done': true,
        'companion_home_hint_done': true,
        'companion.show_process': true,
        'companion_hive_rooms': jsonEncode([_keptRoom('r1', '登录重构').toJson()]),
      });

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

      Future<void> settle([int rounds = 8]) async {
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

      final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
      expect(container.read(companionShowProcessProvider), isTrue);

      Future<void> sendAndWait(String text, String expectedReply) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const ValueKey('send')));
        for (var i = 0; i < 40; i++) {
          await settle(2);
          if (find.text(expectedReply).evaluate().isNotEmpty) break;
        }
        await settle(4);
      }

      await sendAndWait('保留这条对话', '这条普通记录会保留。');
      await sendAndWait('抹除这条秘密', '这条私密记录稍后会抹除。');

      // Open full-screen Light Mode log with showProcess == true -> both turns' thinking and tools are visible.
      await tester.tap(find.byIcon(AppIcons.history).first);
      await settle(6);
      final beforeEntries = tester.widget<CompanionLog>(find.byType(CompanionLog)).entries;
      expect(beforeEntries.any((e) => e.text == '保留的内部推理'), isTrue);
      expect(beforeEntries.any((e) => e.toolEntry?.id == 'lt-keep'), isTrue);
      expect(beforeEntries.any((e) => e.text == '需要抹除的私密推理'), isTrue);
      expect(beforeEntries.any((e) => e.toolEntry?.id == 'lt-erase'), isTrue);

      final memory = await container.read(companionMemoryOwnerProvider(root.absolute.path).future);
      final agent = container.read(companionAgentProvider);
      final userRows = memory.store.messages().where((row) => row['role'] == 'user').toList();
      final keepRow = userRows.singleWhere((row) => row['text'] == '保留这条对话');
      final eraseRow = userRows.singleWhere((row) => row['text'] == '抹除这条秘密');

      // 1. Erase Turn 2 with memory.changed() -> pruned from agent/visit caches AND removed from CompanionLog.
      memory.store.deleteMessage(id: eraseRow['id']! as String, expectedSourceRev: eraseRow['source_rev']! as int);
      memory.changed();
      await settle(6);

      expect(agent.lightThinkingsBySource.containsKey(eraseRow['id']), isFalse);
      expect(agent.lightThinkingsBySource.containsKey(keepRow['id']), isTrue);
      expect(agent.lightThinkings, isEmpty);
      expect(agent.lightToolCalls, isEmpty);

      final afterFirstErase = tester.widget<CompanionLog>(find.byType(CompanionLog)).entries;
      expect(afterFirstErase.any((e) => e.text == '需要抹除的私密推理'), isFalse);
      expect(afterFirstErase.any((e) => e.toolEntry?.id == 'lt-erase'), isFalse);
      expect(afterFirstErase.any((e) => e.text == '保留的内部推理'), isTrue);
      expect(afterFirstErase.any((e) => e.toolEntry?.id == 'lt-keep'), isTrue);

      // 2. Erase Turn 1 directly in SQLite without memory.changed(), then toggle showProcess OFF -> ON:
      //    project() row-filtering still guarantees erased sources never reappear.
      memory.store.deleteMessage(id: keepRow['id']! as String, expectedSourceRev: keepRow['source_rev']! as int);
      await tester.tap(find.bySemanticsLabel('搜索聊天记录'));
      await settle(6);
      await tester.tap(find.byKey(const ValueKey('companion-process-toggle-button')));
      await settle(4);
      expect(container.read(companionShowProcessProvider), isFalse);
      await tester.tap(find.byKey(const ValueKey('companion-process-toggle-button')));
      await settle(4);
      expect(container.read(companionShowProcessProvider), isTrue);

      final afterSecondErase = tester.widget<CompanionLog>(find.byType(CompanionLog)).entries;
      expect(afterSecondErase.any((e) => e.text == '保留的内部推理'), isFalse);
      expect(afterSecondErase.any((e) => e.toolEntry?.id == 'lt-keep'), isFalse);
      expect(afterSecondErase.any((e) => e.text == '需要抹除的私密推理'), isFalse);
      expect(afterSecondErase.any((e) => e.toolEntry?.id == 'lt-erase'), isFalse);
      expect(find.byType(CompanionProcessCard), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets('sections=true "Her" tab renders SettingsSwitchTile and toggles companionShowProcessProvider', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final root = _makeTempPackRoot('companion-process-sections-her');
      CompanionStageEvents? events;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeConnectionProvider.overrideWithValue(const AsyncData<HostConnection?>(null)),
            activeHostProvider.overrideWith(_FixedHost.new),
            settingsProvider.overrideWith(_FixedSettings.new),
            companionPhoneKeeperProvider.overrideWithValue((_) => FakePhoneKeeper()),
          ],
          child: MaterialApp(
            theme: buildDarkTheme(),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: CompanionPage(
              sections: true,
              storeOverride: CompanionPackStore(root),
              stageBuilder: (_, e) {
                events = e;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      Future<void> settle([int rounds = 8]) async {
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

      // Switch to "她" tab in bottom nav.
      await tester.tap(find.byIcon(AppIcons.postLike));
      await settle(6);

      final switchFinder = find.byKey(const ValueKey('companion-show-process-switch'));
      await tester.scrollUntilVisible(switchFinder, 300, scrollable: find.byType(Scrollable).last);
      await settle(3);
      expect(switchFinder, findsOneWidget);
      expect(find.text('显示思考与工具过程'), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(find.byType(CompanionPage)));
      expect(container.read(companionShowProcessProvider), isFalse);
      await tester.tap(switchFinder);
      await settle(4);
      expect(container.read(companionShowProcessProvider), isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });
  });
}
