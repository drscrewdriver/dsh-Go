// Widget tests for unified Companion Thinking + Tool Process UI:
// `CompanionProcessCard`, `CompanionLiveProcess`,
// `CompanionProcessToggleButton`, and `CompanionToolCard(embedded: true)`.

import 'package:dsh_app/companion/companion_appearance.dart';
import 'package:dsh_app/companion/companion_tool_state.dart' show CompanionLiveTool;
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart' show ThinkingTicker;
import 'package:dsh_app/ui/common/think_glyph.dart';
import 'package:dsh_app/ui/companion/companion_backdrop.dart';
import 'package:dsh_app/ui/companion/companion_live_process.dart';
import 'package:dsh_app/ui/companion/companion_process_card.dart';
import 'package:dsh_app/ui/companion/companion_tool_card.dart';
import 'package:dsh_app/ui/fx/orbs/thinking_orb.dart' show OrbFrozenTime, OrbState, ThinkingOrb;
import 'package:dsh_app/ui/theme/accent.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/glass.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(
  Widget child, {
  bool dark = true,
  bool fluid = false,
  bool disableAnimations = false,
  Locale locale = const Locale('zh'),
  CompanionScenePreset scene = CompanionScenePreset.aurora,
}) {
  final appearance = CompanionAppearance(
    brightness: dark ? CompanionBrightness.dark : CompanionBrightness.light,
    backdrop: CompanionBackdropKind.scene,
    scene: scene,
  );
  final theme = companionRoomTheme(
    appearance: appearance,
    appAccent: dark ? AppAccent.mist : AppAccent.dusk,
    platformBrightness: dark ? Brightness.dark : Brightness.light,
    blur: false,
    fluid: fluid,
  );
  return AppMotionScope(
    fluid: fluid,
    textShimmer: !disableAnimations,
    child: OrbFrozenTime(
      t: 0.6,
      child: MaterialApp(
        theme: theme,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: locale,
        home: MediaQuery(
          data: MediaQueryData(size: const Size(400, 820), disableAnimations: disableAnimations),
          child: Scaffold(
            body: CompanionRoomBackdrop(
              appearance: appearance,
              child: SingleChildScrollView(padding: const EdgeInsets.all(14), child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

CompanionToolEntry _inviteTool({String id = 't-invite', CompanionToolStatus status = CompanionToolStatus.succeeded}) =>
    CompanionToolEntry.fromLight(
      id: id,
      name: 'hive_invite',
      status: status,
      args: {
        'room': 'r1',
        'members': [
          {'agent': 'codex', 'name': 'Codex审查', 'model': 'o3', 'effort': 'high'},
        ],
      },
      resultJson: status == CompanionToolStatus.succeeded
          ? {
              'ok': true,
              'room': 'r1',
              'title': '登录重构',
              'added': [
                {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查', 'model': 'o3', 'effort': 'high'},
              ],
            }
          : null,
      resolvedRoomId: 'r1',
      resolvedRoomTitle: '登录重构',
      duration: status == CompanionToolStatus.running ? null : const Duration(milliseconds: 900),
    );

CompanionToolEntry _configTool({String id = 't-cfg', CompanionToolStatus status = CompanionToolStatus.succeeded}) =>
    CompanionToolEntry.fromLight(
      id: id,
      name: 'hive_member_config',
      status: status,
      args: {'room': 'r1', 'member': 'Claude', 'model': 'claude-opus-4-6', 'effort': 'high', 'reset': true},
      resultJson: status == CompanionToolStatus.succeeded
          ? {
              'ok': true,
              'room': 'r1',
              'title': '登录重构',
              'member': 'Claude',
              'agent': 'claude',
              'reset': true,
              'changes': {'model': 'claude-opus-4-6', 'effort': 'high', 'reset': true},
              'current': {'seat': 'claude', 'agent': 'claude', 'name': 'Claude', 'model': 'claude-opus-4-6'},
            }
          : null,
      resolvedRoomId: 'r1',
      resolvedRoomTitle: '登录重构',
      duration: status == CompanionToolStatus.running ? null : const Duration(milliseconds: 800),
    );

void main() {
  group('CompanionProcessCard', () {
    testWidgets('renders SizedBox.shrink when neither thinking nor tools are present', (tester) async {
      await tester.pumpWidget(_wrap(const CompanionProcessCard()));
      await tester.pump();
      expect(find.byKey(const ValueKey('companion-process-card')), findsNothing);
    });

    testWidgets('settled thinking-only shows preview, duration, and expands into thinking well', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const CompanionProcessCard(
            thinkingText: '**先核对一下群聊状态**\n再决定要不要邀请 Codex 帮忙审查边界条件。',
            thinkingDuration: Duration(milliseconds: 2400),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ThinkGlyph), findsOneWidget);
      expect(find.text('思考'), findsOneWidget);
      expect(find.text('先核对一下群聊状态'), findsOneWidget);
      expect(find.text('2.4 秒'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsNothing);

      // Tap header to expand.
      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsOneWidget);
      expect(find.byType(CompanionProcessRail), findsOneWidget);
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(find.byType(GlassSurface), findsNothing);
      expect(find.byKey(const ValueKey('companion-process-tools-rail')), findsNothing);

      // Tap again to collapse cleanly.
      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsNothing);
    });

    testWidgets('settled tools-only renders single tool verb + room badge and multi-tool category summary', (
      tester,
    ) async {
      String? openedRoom;
      final single = _inviteTool();
      await tester.pumpWidget(
        _wrap(
          CompanionProcessCard(
            tools: [single],
            onOpenRoom: (id) => openedRoom = id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(AppIcons.addMember), findsOneWidget);
      expect(find.text('邀请入群'), findsOneWidget);
      expect(find.text('登录重构'), findsOneWidget);
      expect(find.text('0.9 秒'), findsOneWidget);
      // Zero outer GlassSurface box — pure borderless editorial layout.
      expect(find.byType(GlassSurface), findsNothing);

      // Expand unified row, then expand embedded tool row and tap inline Open Room link.
      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();
      expect(find.byType(CompanionProcessRail), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-process-tool-t-invite')), findsOneWidget);
      expect(find.byType(GlassSurface), findsNothing);

      await tester.tap(find.byKey(const ValueKey('companion-tool-header-t-invite')));
      await tester.pumpAndSettle();
      expect(find.text('成员'), findsOneWidget);
      expect(find.text('Codex审查 · o3 · 高'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-tool-open-room-t-invite')));
      await tester.pump();
      expect(openedRoom, 'r1');
    });

    testWidgets('unified thinking + tools combines summary, divider, thinking well, and nested StreamThread tools', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          CompanionProcessCard(
            thinkingText: '用户想把 Codex 邀进「登录重构」群，同时把 Claude 调到高推理深度并重开会话。',
            thinkingDuration: const Duration(milliseconds: 2400),
            tools: [_inviteTool(), _configTool()],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('思考 2.4 秒 · 蜂巢管理 2 项'), findsOneWidget);
      // Total duration: 2.4s + 0.9s + 0.8s = 4.1s
      expect(find.text('4.1 秒'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsOneWidget);
      expect(find.byType(CompanionProcessRail), findsOneWidget);
      expect(find.text('+ 入群'), findsOneWidget);
      expect(find.text('Codex审查'), findsOneWidget);
      expect(find.text('重开会话'), findsOneWidget);
      // Borderless editorial layout: zero nested GlassSurface boxes.
      expect(find.byType(GlassSurface), findsNothing);

      // Strict 3-axis alignment check: header summary left == thinking prose left == tool row left;
      // header chevron right == embedded tool chevron right.
      final headerSummaryLeft = tester.getTopLeft(find.text('思考 2.4 秒 · 蜂巢管理 2 项')).dx;
      final thinkingLeft = tester.getTopLeft(find.byKey(const ValueKey('companion-process-thinking-well'))).dx;
      final toolLeft = tester.getTopLeft(find.byKey(const ValueKey('companion-process-tool-t-invite'))).dx;
      expect(thinkingLeft, moreOrLessEquals(headerSummaryLeft, epsilon: 0.5));
      expect(toolLeft, moreOrLessEquals(headerSummaryLeft, epsilon: 0.5));

      final chevrons = find.byIcon(AppIcons.expand);
      expect(chevrons, findsNWidgets(3));
      final headerChevronRight = tester.getRect(chevrons.at(0)).right;
      final tool1ChevronRight = tester.getRect(chevrons.at(1)).right;
      final tool2ChevronRight = tester.getRect(chevrons.at(2)).right;
      expect(tool1ChevronRight, moreOrLessEquals(headerChevronRight, epsilon: 0.5));
      expect(tool2ChevronRight, moreOrLessEquals(headerChevronRight, epsilon: 0.5));
    });

    testWidgets('active streaming thinking displays ThinkingOrb + ThinkingTicker when collapsed and MarkdownBody when expanded', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          const CompanionProcessCard(
            thinkingText: '正在梳理各个群的进展，先看看哪些成员空闲，再决定如何分工…',
            thinkingStreaming: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ThinkingOrb), findsOneWidget);
      expect(tester.widget<ThinkingOrb>(find.byType(ThinkingOrb)).state, OrbState.weaving);
      expect(find.text('正在思考…'), findsOneWidget);
      expect(find.byType(ThinkingTicker), findsOneWidget);

      // Expanding switches to full MarkdownBody without duplicating the ticker.
      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ThinkingTicker), findsNothing);
      expect(find.byType(MarkdownBody), findsOneWidget);
    });

    testWidgets('active running tool displays verb + target, orb, and progress pill', (tester) async {
      await tester.pumpWidget(
        _wrap(
          CompanionProcessCard(
            thinkingText: '准备调整配置',
            tools: [
              _inviteTool(),
              _configTool(status: CompanionToolStatus.running),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ThinkingOrb), findsOneWidget);
      expect(find.text('调整成员配置 · 登录重构'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-process-progress')), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);
    });

    testWidgets('failed tool surfaces warm error dot and failed count pill', (tester) async {
      final failed = CompanionToolEntry.fromLight(
        id: 'fail-kick',
        name: 'hive_kick',
        status: CompanionToolStatus.failed,
        args: {'room': 'r1', 'member': 'Codex'},
        errorText: '群里有多个同名成员，请指定席位。',
        duration: const Duration(milliseconds: 400),
      );
      await tester.pumpWidget(
        _wrap(
          CompanionProcessCard(
            thinkingText: '尝试清理冗余席位。',
            thinkingDuration: const Duration(seconds: 1),
            tools: [_inviteTool(), failed],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('companion-process-error-dot')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-process-failed-pill')), findsOneWidget);
      expect(find.text('1 项失败'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-process-header')));
      await tester.pumpAndSettle();
      expect(find.text('群里有多个同名成员，请指定席位。'), findsOneWidget);
    });

    testWidgets('renders cleanly across Dark Aurora and Light Sakura Companion backdrops', (tester) async {
      for (final (dark, scene) in [
        (true, CompanionScenePreset.aurora),
        (false, CompanionScenePreset.sakura),
      ]) {
        await tester.pumpWidget(
          _wrap(
            CompanionProcessCard(
              thinkingText: '检查一下今天的待办与群聊进度。',
              thinkingDuration: const Duration(milliseconds: 1800),
              tools: [_inviteTool(), _configTool()],
              initiallyExpanded: true,
            ),
            dark: dark,
            scene: scene,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('companion-process-thinking-well')), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-process-tools-rail')), findsOneWidget);
        expect(find.byType(GlassSurface), findsNothing);
      }
    });
  });

  group('CompanionLiveProcess', () {
    testWidgets('says what she is doing, for how long once it is a wait, and opens the log', (tester) async {
      var tapped = false;
      Widget live(Duration since) => _wrap(
        CompanionLiveProcess(
          tool: CompanionLiveTool(
            name: 'companion_hive_member_config',
            target: 'Codex审查',
            startedAt: DateTime.now().subtract(since),
          ),
          onTap: () => tapped = true,
        ),
      );
      await tester.pumpWidget(live(const Duration(milliseconds: 900)));
      await tester.pump();
      expect(find.byIcon(AppIcons.configure), findsOneWidget);
      expect(find.text('调整成员配置 · Codex审查'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-live-process-elapsed')), findsNothing);

      await tester.pumpWidget(live(const Duration(milliseconds: 4200)));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.text('4 秒'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('companion-live-process')));
      await tester.pump();
      expect(tapped, isTrue);
    });

    testWidgets('shows the end of a thought on two lines, and none of it while a tool is at work', (tester) async {
      const thought = '先对比一下两个分支的改动范围，再看看登录那块的重试，最后给主人一个清晰的结论，还要记得把测试补上，顺便看看文档要不要改…';
      for (final reduced in [false, true]) {
        await tester.pumpWidget(_wrap(const CompanionLiveProcess(thinking: thought), disableAnimations: reduced));
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.text('正在思考…'), findsOneWidget);
        expect(tester.getSize(find.byKey(const ValueKey('companion-live-thinking'))).height, lessThan(44));

        await tester.pumpWidget(
          _wrap(
            CompanionLiveProcess(
              tool: CompanionLiveTool(name: 'hive_look', target: '登录重构', startedAt: DateTime.now()),
              thinking: thought,
            ),
            disableAnimations: reduced,
          ),
        );
        await tester.pump(const Duration(milliseconds: 220));
        expect(find.text('查看蜂巢 · 登录重构'), findsOneWidget);
        expect(find.byKey(const ValueKey('companion-live-thinking')), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });
  });
}
