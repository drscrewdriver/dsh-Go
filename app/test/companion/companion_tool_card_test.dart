// Widget & unit tests for Companion tool semantics (`tool_glyph.dart`,
// `tool_view.dart`) and rich glass tool components (`CompanionToolCard`,
// `CompanionToolGroupCard`, `CompanionLiveToolBadge`).

import 'dart:convert';

import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/themes/semantic_colors.dart';
import 'package:dsh_app/ui/chat/tool_view.dart';
import 'package:dsh_app/ui/chat/widgets/tool_row.dart' show ToolDetail;
import 'package:dsh_app/ui/common/fluid_bits.dart' show DrawnCheck, QuietArc;
import 'package:dsh_app/ui/common/tool_glyph.dart';
import 'package:dsh_app/ui/companion/companion_tool_card.dart';
import 'package:dsh_app/ui/fx/orbs/thinking_orb.dart' show ThinkingOrb;
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_app/ui/theme/motion.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ToolChatItem _chatTool(
  String id,
  String name,
  Map<String, Object?> args, {
  ToolStatus status = ToolStatus.succeeded,
  Object? result,
  ToolFailure? failure,
}) => ToolChatItem(
  callId: id,
  name: name,
  arguments: jsonEncode(args),
  status: status,
  resultParts: [
    if (result is String) TextPart(result) else if (result != null) TextPart(jsonEncode(result)),
  ],
  failure: failure,
);

Widget _wrap(Widget child, {bool dark = true, bool fluid = false, bool disableAnimations = false}) {
  final theme = dark ? buildDarkTheme(fluid: fluid) : buildLightTheme(fluid: fluid);
  return AppMotionScope(
    fluid: fluid,
    child: MaterialApp(
      theme: theme,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      home: MediaQuery(
        data: MediaQueryData(size: const Size(400, 800), disableAnimations: disableAnimations),
        child: Scaffold(
          body: SingleChildScrollView(padding: const EdgeInsets.all(14), child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('ToolGlyphs & ToolView semantics', () {
    test('strips optional companion_ prefix and maps icons, tones, and localized labels', () {
      const expected = <(String, IconData, ToolTone, String)>[
        ('hive_look', AppIcons.hive, ToolTone.agent, '查看蜂巢'),
        ('hive_start', AppIcons.newGroupChat, ToolTone.agent, '拉蜂巢群'),
        ('hive_say', AppIcons.conversations, ToolTone.agent, '群内发言'),
        ('hive_answer', AppIcons.toConfirm, ToolTone.plan, '转达决定'),
        ('hive_stop', AppIcons.stop, ToolTone.terminal, '停止群任务'),
        ('hive_invite', AppIcons.addMember, ToolTone.agent, '邀请入群'),
        ('hive_kick', AppIcons.removeMember, ToolTone.terminal, '移出成员'),
        ('hive_member_config', AppIcons.configure, ToolTone.agent, '调整成员配置'),
        ('hive_task', AppIcons.todo, ToolTone.plan, '管理群任务'),
        ('hive_delete', AppIcons.delete, ToolTone.terminal, '删除蜂巢群'),
        ('remember', AppIcons.bookmark, ToolTone.plan, '记住这件事'),
        ('recall', AppIcons.bookmark, ToolTone.search, '翻看记忆'),
        ('forget', AppIcons.bookmark, ToolTone.terminal, '忘掉记录'),
        ('reminder', AppIcons.reminder, ToolTone.plan, '设个提醒'),
        ('photos_recent', AppIcons.gallery, ToolTone.read, '查看相册'),
        ('photo_view', AppIcons.gallery, ToolTone.read, '查看相册'),
        ('map_open', AppIcons.plan, ToolTone.web, '打开地图'),
      ];

      for (final (bare, icon, tone, label) in expected) {
        for (final name in [bare, 'companion_$bare']) {
          expect(ToolGlyphs.canonicalName(name), bare, reason: name);
          expect(ToolGlyphs.iconFor(name), icon, reason: name);
          expect(ToolGlyphs.toneFor(name), tone, reason: name);
          expect(ToolGlyphs.labelFor(name), label, reason: name);
          expect(ToolGlyphs.labelFor(name), isNot(contains('companion_')), reason: name);
        }
      }
    });

    test('ToolView._summary builds structured Hive summaries and never leaks raw room UUIDs', () {
      const uuid = 'room-uuid-9a2f7e4b';

      final lookOverview = ToolView.of(
        _chatTool(
          'c1',
          'companion_hive_look',
          const {},
          result: {
            'devices': [
              {'name': '书房电脑'},
              {'name': '这台手机'},
            ],
            'rooms': [
              {'room': uuid, 'title': '登录重构'},
            ],
            'totalRooms': 3,
          },
        ),
      );
      expect(lookOverview.verb, '查看蜂巢');
      expect(lookOverview.summary, '2 台设备 · 3 个群');

      // While still running (no result yet), must NOT fall back to raw room UUID.
      final lookRunning = ToolView.of(
        _chatTool('c2', 'companion_hive_look', {'room': uuid}, status: ToolStatus.running),
      );
      expect(lookRunning.summary, isEmpty);
      expect(lookRunning.summary, isNot(contains(uuid)));

      final invite = ToolView.of(
        _chatTool(
          'c3',
          'companion_hive_invite',
          {
            'room': uuid,
            'members': [
              {'agent': 'codex', 'name': 'Codex审查', 'model': 'openai/o3', 'effort': 'high'},
            ],
          },
          result: {
            'ok': true,
            'room': uuid,
            'title': '登录重构',
            'added': [
              {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查', 'model': 'openai/o3', 'effort': 'high'},
            ],
          },
        ),
      );
      expect(invite.verb, '邀请入群');
      expect(invite.summary, '登录重构 · Codex审查 (o3 · 高)');
      expect(invite.summary, isNot(contains(uuid)));

      final config = ToolView.of(
        _chatTool(
          'c4',
          'companion_hive_member_config',
          {'room': uuid, 'member': 'Codex审查', 'model': 'o3', 'effort': 'high', 'cwd': '/work/api', 'reset': true},
          result: {
            'ok': true,
            'room': uuid,
            'title': '登录重构',
            'seat': 'codex-2',
            'member': 'Codex审查',
            'agent': 'codex',
            'reset': true,
            'changes': {'model': 'o3', 'effort': 'high', 'cwd': '/work/api', 'reset': true},
            'current': {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查'},
          },
        ),
      );
      expect(config.verb, '调整成员配置');
      expect(config.summary, 'Codex审查 · o3 · 高 · api · 重开会话');
      expect(config.summary, isNot(contains(uuid)));

      final kick = ToolView.of(
        _chatTool(
          'c5',
          'companion_hive_kick',
          {'room': uuid, 'member': 'Codex审查'},
          result: {
            'ok': true,
            'room': uuid,
            'title': '登录重构',
            'removed': {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查'},
          },
        ),
      );
      expect(kick.summary, '登录重构 · Codex审查');
      expect(kick.summary, isNot(contains(uuid)));

      final task = ToolView.of(
        _chatTool(
          'c6',
          'companion_hive_task',
          {'room': uuid, 'action': 'assign', 'title': '补边界测试', 'to': 'Claude'},
          result: {
            'ok': true,
            'action': 'assign',
            'room': uuid,
            'title': '登录重构',
            'taskTitle': '补边界测试',
            'to': 'Claude',
          },
        ),
      );
      expect(task.summary, '补边界测试 · → Claude');
      expect(task.summary, isNot(contains(uuid)));

      final deleteRunning = ToolView.of(
        _chatTool('c7', 'companion_hive_delete', {'room': uuid}, status: ToolStatus.running),
      );
      expect(deleteRunning.summary, isEmpty);
      expect(deleteRunning.summary, isNot(contains(uuid)));

      final deleteDone = ToolView.of(
        _chatTool(
          'c8',
          'companion_hive_delete',
          {'room': uuid},
          result: {'ok': true, 'room': uuid, 'title': '临时群', 'deleted': true},
        ),
      );
      expect(deleteDone.summary, '临时群');
      expect(deleteDone.summary, isNot(contains(uuid)));
    });
  });

  group('CompanionToolCard', () {
    testWidgets('renders hive_invite with joined badge, member/config chips, clickable room pill, and expand details', (
      tester,
    ) async {
      String? openedRoom;
      final item = _chatTool(
        'inv-1',
        'companion_hive_invite',
        {
          'room': 'r1',
          'members': [
            {
              'agent': 'codex',
              'name': 'Codex审查',
              'model': 'o3',
              'effort': 'high',
              'cwd': '/work/backend',
              'mode': 'bypassPermissions',
            },
          ],
        },
        result: {
          'ok': true,
          'room': 'r1',
          'title': '登录重构',
          'added': [
            {
              'seat': 'codex-2',
              'agent': 'codex',
              'name': 'Codex审查',
              'model': 'o3',
              'effort': 'high',
              'cwd': '/work/backend',
              'mode': 'bypassPermissions',
            },
          ],
        },
      );
      final span = TraceSpan(
        kind: TraceKind.tool,
        step: 1,
        seq: 1,
        start: DateTime(2026, 12, 20, 10, 0, 0),
        end: DateTime(2026, 12, 20, 10, 0, 1, 400),
      );
      final entry = CompanionToolEntry.fromChatItem(item, span: span);

      await tester.pumpWidget(_wrap(CompanionToolCard(entry: entry, onOpenRoom: (id) => openedRoom = id)));
      await tester.pumpAndSettle();

      expect(find.text('邀请入群'), findsOneWidget);
      expect(find.text('登录重构'), findsOneWidget);
      expect(find.text('+ 入群'), findsOneWidget);
      expect(find.text('Codex审查'), findsOneWidget);
      expect(find.text('o3'), findsOneWidget);
      expect(find.text('高'), findsOneWidget);
      expect(find.text('backend'), findsOneWidget);
      expect(find.text('全部放行'), findsOneWidget);
      expect(find.text('1.4 秒'), findsOneWidget);
      expect(find.byType(DrawnCheck), findsOneWidget);

      // Tapping target room pill opens room directly without expanding.
      await tester.tap(find.byKey(const ValueKey('companion-tool-room-pill-inv-1')));
      await tester.pump();
      expect(openedRoom, 'r1');
      expect(find.byKey(const ValueKey('companion-tool-open-room-inv-1')), findsNothing);

      // Tapping row header expands concise non-redundant key-value facts & inline Open Room link.
      await tester.tap(find.byKey(const ValueKey('companion-tool-header-inv-1')));
      await tester.pumpAndSettle();
      expect(find.text('工作目录'), findsOneWidget);
      expect(find.text('/work/backend'), findsOneWidget);
      expect(find.text('权限'), findsOneWidget);
      expect(find.text('成员'), findsNothing);
      expect(find.byKey(const ValueKey('companion-tool-open-room-inv-1')), findsOneWidget);

      openedRoom = null;
      await tester.tap(find.byKey(const ValueKey('companion-tool-open-room-inv-1')));
      await tester.pump();
      expect(openedRoom, 'r1');
    });

    testWidgets('renders hive_kick and hive_member_config change chips cleanly (Light Mode)', (tester) async {
      final kick = CompanionToolEntry.fromLight(
        id: 'kick-1',
        name: 'hive_kick',
        status: CompanionToolStatus.succeeded,
        args: {'room': 'r1', 'member': '旧助手'},
        resultJson: {
          'ok': true,
          'room': 'r1',
          'title': '登录重构',
          'removed': {'seat': 'codex-2', 'agent': 'codex', 'name': '旧助手'},
        },
        duration: const Duration(milliseconds: 300),
      );

      final config = CompanionToolEntry.fromLight(
        id: 'cfg-1',
        name: 'hive_member_config',
        status: CompanionToolStatus.succeeded,
        args: {'room': 'r1', 'member': 'Claude', 'model': 'claude-opus-4-6', 'effort': 'max', 'cwd': '', 'reset': true},
        resultJson: {
          'ok': true,
          'room': 'r1',
          'title': '登录重构',
          'seat': 'claude',
          'member': 'Claude',
          'agent': 'claude',
          'reset': true,
          'changes': {'model': 'claude-opus-4-6', 'effort': 'max', 'cwd': '', 'reset': true},
          'current': {'seat': 'claude', 'agent': 'claude', 'name': 'Claude', 'model': 'claude-opus-4-6', 'effort': 'max'},
        },
      );

      await tester.pumpWidget(
        _wrap(
          Column(
            spacing: 10,
            children: [
              CompanionToolCard(entry: kick),
              CompanionToolCard(entry: config),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('移出成员'), findsOneWidget);
      expect(find.text('- 移出'), findsOneWidget);
      expect(find.text('旧助手'), findsOneWidget);

      expect(find.text('调整成员配置'), findsOneWidget);
      expect(find.text('Claude'), findsOneWidget);
      expect(find.text('最高'), findsOneWidget);
      expect(find.text('跟随群目录'), findsOneWidget);
      expect(find.text('重开会话'), findsOneWidget);
    });

    testWidgets('renders running, failed (with ambiguous candidates), denied, and deleted room states', (tester) async {
      final running = CompanionToolEntry.fromLight(
        id: 'run-1',
        name: 'hive_look',
        status: CompanionToolStatus.running,
      );
      final failed = CompanionToolEntry.fromLight(
        id: 'fail-1',
        name: 'hive_kick',
        status: CompanionToolStatus.failed,
        args: {'room': 'r1', 'member': 'Codex'},
        resultJson: {
          'ok': false,
          'code': 'ambiguous_member',
          'message': '群里有多个叫 Codex 的成员，请指定席位。',
          'candidates': [
            {'seat': 'codex-1', 'name': 'Codex #1', 'agent': 'codex'},
            {'seat': 'codex-2', 'name': 'Codex #2', 'agent': 'codex'},
          ],
        },
      );
      final denied = CompanionToolEntry.fromChatItem(
        _chatTool(
          'deny-1',
          'companion_hive_delete',
          {'room': 'r2'},
          status: ToolStatus.failed,
          result: {
            'ok': false,
            'code': 'user_denied',
            'denied': true,
            'room': 'r2',
            'title': '核心发布群',
            'message': '你拒绝了删除该群聊。',
          },
        ),
      );
      final deleted = CompanionToolEntry.fromLight(
        id: 'del-1',
        name: 'hive_delete',
        status: CompanionToolStatus.succeeded,
        args: {'room': 'r3'},
        resultJson: {'ok': true, 'room': 'r3', 'title': '临时测试群', 'deleted': true},
      );

      final needsApproval = CompanionToolEntry.fromLight(
        id: 'ask-1',
        name: 'hive_member_config',
        status: CompanionToolStatus.failed,
        args: {'room': 'r1', 'member': 'Codex', 'mode': 'bypassPermissions'},
        resultJson: {
          'ok': false,
          'code': 'needs_approval',
          'needs_approval': true,
          'reason': 'elevate_bypass',
          'room': 'r1',
          'title': '登录重构',
          'summary': '将 Codex 的权限切换为全部放行',
          'message': '该操作需要你确认',
        },
      );

      expect(denied.status, CompanionToolStatus.denied);
      expect(needsApproval.isNeedsApproval, isTrue);
      expect(deleted.canOpenRoom, isFalse);

      await tester.pumpWidget(
        _wrap(
          Column(
            spacing: 10,
            children: [
              CompanionToolCard(entry: running),
              CompanionToolCard(entry: failed),
              CompanionToolCard(entry: denied),
              CompanionToolCard(entry: needsApproval),
              CompanionToolCard(entry: deleted, initiallyExpanded: true, onOpenRoom: (_) {}),
            ],
          ),
          fluid: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byType(QuietArc), findsOneWidget);
      expect(find.text('群里有多个叫 Codex 的成员，请指定席位。'), findsOneWidget);
      expect(find.text('Codex #1'), findsOneWidget);
      expect(find.text('Codex #2'), findsOneWidget);
      expect(find.byIcon(AppIcons.failed), findsOneWidget);
      expect(find.byIcon(AppIcons.approval), findsWidgets);
      expect(find.text('已拒绝'), findsOneWidget);
      expect(find.text('你拒绝了删除该群聊。'), findsOneWidget);
      expect(find.text('等待你的确认'), findsOneWidget);
      expect(find.text('将 Codex 的权限切换为全部放行'), findsOneWidget);
      expect(find.text('已删除群聊'), findsNWidgets(2));
      // Deleted room does NOT show Open Room button.
      expect(find.byKey(const ValueKey('companion-tool-open-room-del-1')), findsNothing);
    });

    testWidgets('reuses ToolDetail when expanding a host tool like bash', (tester) async {
      final bashItem = _chatTool(
        'bash-1',
        'bash',
        {'command': 'flutter test test/companion/'},
        result: 'All tests passed!',
      );
      final entry = CompanionToolEntry.fromChatItem(bashItem);

      await tester.pumpWidget(_wrap(CompanionToolCard(entry: entry, initiallyExpanded: true)));
      await tester.pumpAndSettle();

      expect(find.text('运行'), findsOneWidget);
      expect(find.byType(ToolDetail), findsOneWidget);
      expect(find.textContaining('All tests passed!'), findsOneWidget);
    });

    testWidgets('reduced motion replaces animated DrawnCheck with static done icon', (tester) async {
      final entry = CompanionToolEntry.fromLight(
        id: 'done-1',
        name: 'remember',
        status: CompanionToolStatus.succeeded,
        args: {'content': '偏好使用 Riverpod'},
      );
      await tester.pumpWidget(_wrap(CompanionToolCard(entry: entry), disableAnimations: true));
      await tester.pump();
      expect(find.byType(DrawnCheck), findsNothing);
      expect(find.byIcon(AppIcons.done), findsOneWidget);
    });
  });

  group('CompanionToolGroupCard & CompanionLiveToolBadge', () {
    testWidgets('shows categorized summary, failed badge, running progress, and expands into StreamThread', (
      tester,
    ) async {
      final entries = [
        CompanionToolEntry.fromLight(
          id: 'g1',
          name: 'hive_look',
          status: CompanionToolStatus.succeeded,
          resultJson: {
            'devices': [
              {'name': '书房电脑'},
            ],
            'rooms': [
              {'room': 'r1', 'title': '登录重构'},
            ],
          },
          duration: const Duration(milliseconds: 200),
        ),
        CompanionToolEntry.fromLight(
          id: 'g2',
          name: 'hive_invite',
          status: CompanionToolStatus.succeeded,
          resultJson: {
            'ok': true,
            'room': 'r1',
            'title': '登录重构',
            'added': [
              {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex审查'},
            ],
          },
          duration: const Duration(milliseconds: 500),
        ),
        CompanionToolEntry.fromLight(
          id: 'g3',
          name: 'remember',
          status: CompanionToolStatus.failed,
          args: {'content': '记住默认分支'},
          errorText: '记忆库忙碌',
        ),
        CompanionToolEntry.fromLight(
          id: 'g4',
          name: 'hive_member_config',
          status: CompanionToolStatus.running,
          args: {'room': 'r1', 'member': 'Codex审查', 'effort': 'high'},
          resolvedRoomTitle: '登录重构',
        ),
      ];

      await tester.pumpWidget(_wrap(CompanionToolGroupCard(entries: entries)));
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('蜂巢管理 3 项 · 记忆 1 项'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-failed')), findsOneWidget);
      expect(find.text('1 项失败'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-progress')), findsOneWidget);
      expect(find.text('4/4'), findsOneWidget);
      // While collapsed, active running item is shown inline below header.
      expect(find.byKey(const ValueKey('companion-tool-group-live-g4')), findsOneWidget);

      // Expand into CompanionProcessRail with all 4 items.
      await tester.tap(find.byKey(const ValueKey('companion-tool-group-header')));
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byType(CompanionProcessRail), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-item-g1')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-item-g2')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-item-g3')), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-tool-group-item-g4')), findsOneWidget);
    });

    testWidgets('CompanionLiveToolBadge hides elapsed under 2s and reveals it at >= 2s', (tester) async {
      await tester.pumpWidget(
        _wrap(
          const CompanionLiveToolBadge(
            name: 'companion_hive_member_config',
            target: 'Codex审查',
            elapsed: Duration(milliseconds: 1200),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('调整成员配置 · Codex审查'), findsOneWidget);
      expect(find.byKey(const ValueKey('companion-live-tool-elapsed')), findsNothing);
      expect(find.byType(ThinkingOrb), findsNothing);

      await tester.pumpWidget(
        _wrap(
          const CompanionLiveToolBadge(
            name: 'companion_hive_member_config',
            target: 'Codex审查',
            elapsed: Duration(seconds: 4),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byKey(const ValueKey('companion-live-tool-elapsed')), findsOneWidget);
      expect(find.text('4 秒'), findsOneWidget);
      expect(find.byType(ThinkingOrb), findsOneWidget);
    });

    testWidgets('ToolGlyphs.labelFor strips companion_ prefix on unknown companion tools', (tester) async {
      await tester.pumpWidget(_wrap(const SizedBox.shrink()));
      expect(ToolGlyphs.labelFor('companion_revise'), 'revise');
      expect(ToolGlyphs.labelFor('companion_notify_user'), 'notify_user');
    });

    testWidgets('cancelled and running hive_invite/hive_kick never show premature completion badges', (tester) async {
      final cancelledInvite = CompanionToolEntry.fromLight(
        id: 'cancel-inv',
        name: 'hive_invite',
        status: CompanionToolStatus.cancelled,
        args: {
          'room': 'r1',
          'members': [
            {'agent': 'codex', 'name': 'Codex审查'},
          ],
        },
        resolvedRoomTitle: '登录重构',
      );
      final runningKick = CompanionToolEntry.fromLight(
        id: 'run-kick',
        name: 'hive_kick',
        status: CompanionToolStatus.running,
        args: {'room': 'r1', 'member': '旧审查员'},
        resolvedRoomTitle: '登录重构',
      );
      final runningInvite = CompanionToolEntry.fromLight(
        id: 'run-inv',
        name: 'hive_invite',
        status: CompanionToolStatus.running,
        args: {
          'room': 'r1',
          'members': [
            {'agent': 'codex', 'name': '新成员'},
          ],
        },
        resolvedRoomTitle: '登录重构',
      );

      await tester.pumpWidget(
        _wrap(
          SingleChildScrollView(
            child: Column(
              spacing: 8,
              children: [
                CompanionToolCard(entry: cancelledInvite, initiallyExpanded: true),
                CompanionToolCard(entry: runningKick),
                CompanionToolCard(entry: runningInvite),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.text('+ 入群'), findsNothing);
      expect(find.text('- 移出'), findsNothing);
      // Cancelled card renders stopped icon and 已取消 in both collapsed subtitle & expanded status.
      expect(find.text('已取消'), findsNWidgets(2));
      expect(find.byIcon(AppIcons.stopped), findsAtLeastNWidgets(2));
      // Running cards still preview target member pills without completion tags.
      expect(find.text('旧审查员'), findsOneWidget);
      expect(find.text('新成员'), findsOneWidget);
    });

    testWidgets('ambiguous_member disambiguates duplicate candidate names with seat ids', (tester) async {
      final entry = CompanionToolEntry.fromLight(
        id: 'ambig-dup',
        name: 'hive_member_config',
        status: CompanionToolStatus.failed,
        args: {'room': 'r1', 'member': 'Codex', 'effort': 'high'},
        resultJson: {
          'error': '找到多位叫 Codex 的成员',
          'code': 'ambiguous_member',
          'candidates': [
            {'seat': 'codex', 'agent': 'codex', 'name': 'Codex'},
            {'seat': 'codex-2', 'agent': 'codex', 'name': 'Codex'},
          ],
        },
      );

      await tester.pumpWidget(_wrap(CompanionToolCard(entry: entry)));
      await tester.pump();

      expect(find.text('Codex (codex)'), findsOneWidget);
      expect(find.text('Codex (codex-2)'), findsOneWidget);
    });

    testWidgets('unverified room title in args does not enable room navigation on failed call', (tester) async {
      final failedChat = CompanionToolEntry.fromChatItem(
        _chatTool(
          'fail-room-1',
          'companion_hive_say',
          {'room': '不存在的群', 'text': '喂'},
          status: ToolStatus.failed,
          result: {'ok': false, 'code': 'no_such_room', 'message': '没有这个群。'},
        ),
      );
      final failedLight = CompanionToolEntry.fromLight(
        id: 'fail-room-2',
        name: 'hive_kick',
        status: CompanionToolStatus.failed,
        args: {'room': '未验证群名', 'member': 'Codex'},
        resultJson: {'ok': false, 'code': 'no_such_room', 'message': '没有这个群。'},
      );

      expect(failedChat.resolvedRoomId, isNull);
      expect(failedChat.canOpenRoom, isFalse);
      expect(failedLight.resolvedRoomId, isNull);
      expect(failedLight.canOpenRoom, isFalse);

      await tester.pumpWidget(
        _wrap(
          Column(
            spacing: 8,
            children: [
              CompanionToolCard(entry: failedChat, initiallyExpanded: true, onOpenRoom: (_) {}),
              CompanionToolCard(entry: failedLight, initiallyExpanded: true, onOpenRoom: (_) {}),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('companion-tool-open-room-fail-room-1')), findsNothing);
      expect(find.byKey(const ValueKey('companion-tool-open-room-fail-room-2')), findsNothing);
    });

    testWidgets('expanded result renders photo_view description and safe sanitized JSON fallback without room UUIDs', (
      tester,
    ) async {
      final photo = CompanionToolEntry.fromLight(
        id: 'photo-1',
        name: 'photo_view',
        status: CompanionToolStatus.succeeded,
        args: {'id': 'img-7', 'question': '拍的是什么？'},
        resultJson: {'id': 'img-7', 'description': '一只橘猫趴在窗台晒太阳'},
        resultText: '{"id":"img-7","description":"一只橘猫趴在窗台晒太阳"}',
      );
      final rawJsonFallback = CompanionToolEntry.fromLight(
        id: 'photos-1',
        name: 'photos_recent',
        status: CompanionToolStatus.succeeded,
        resultJson: {
          'ok': true,
          'room': 'secret-room-uuid-1234',
          'count': 2,
          'album': '旅行相册',
        },
        resultText: '{"ok":true,"room":"secret-room-uuid-1234","count":2,"album":"旅行相册"}',
      );

      await tester.pumpWidget(
        _wrap(
          Column(
            spacing: 10,
            children: [
              CompanionToolCard(entry: photo, initiallyExpanded: true),
              CompanionToolCard(entry: rawJsonFallback, initiallyExpanded: true),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('拍的是什么？'), findsOneWidget);
      expect(find.text('一只橘猫趴在窗台晒太阳'), findsOneWidget);
      expect(find.textContaining('旅行相册'), findsOneWidget);
      expect(find.textContaining('secret-room-uuid-1234'), findsNothing);
    });

    testWidgets('CompanionToolCard & CompanionToolGroupCard invoke expandedImagesBuilder lazily on expand', (
      tester,
    ) async {
      final img1 = CompanionToolEntry.fromChatItem(
        const ToolChatItem(
          callId: 'gen-1',
          name: 'generate_image',
          arguments: '{"prompt":"starlight"}',
          status: ToolStatus.succeeded,
          resultParts: [ImagePart(ImageAttachment(attachmentId: 'a1', mediaType: 'image/png', bytes: 10, name: '1.png'))],
        ),
      );
      final img2 = CompanionToolEntry.fromChatItem(
        const ToolChatItem(
          callId: 'gen-2',
          name: 'generate_image',
          arguments: '{"prompt":"aurora"}',
          status: ToolStatus.running,
        ),
      );
      final built = <String>[];

      await tester.pumpWidget(
        _wrap(
          CompanionToolGroupCard(
            entries: [img1, img2],
            expandedImagesBuilder: (entry) {
              built.add(entry.id);
              return SizedBox(key: ValueKey('lazy-img-${entry.id}'), height: 24);
            },
          ),
        ),
      );
      await tester.pump();
      // Collapsed group + collapsed live row must not build preview images prematurely.
      expect(built, isEmpty);
      expect(find.byKey(const ValueKey('lazy-img-gen-1')), findsNothing);
      expect(find.byKey(const ValueKey('lazy-img-gen-2')), findsNothing);

      // Expanding the group reveals collapsed child rows without invoking expandedImagesBuilder yet.
      await tester.tap(find.byKey(const ValueKey('companion-tool-group-header')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(built, isEmpty);

      // Expanding gen-1 invokes expandedImagesBuilder only for gen-1.
      await tester.tap(find.byKey(const ValueKey('companion-tool-header-gen-1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('lazy-img-gen-1')), findsOneWidget);
      expect(built.toSet(), {'gen-1'});
    });

    testWidgets(
      'expanded recall keeps sanitized result fallback alongside query arg without duplicating represented results',
      (tester) async {
        final recall = CompanionToolEntry.fromLight(
          id: 'recall-1',
          name: 'recall',
          status: CompanionToolStatus.succeeded,
          args: const {'query': '周末想去哪里'},
          resultJson: const {
            'ok': true,
            'room': 'secret-room-uuid-9999',
            'selection': {
              'items': [
                {'id': 'card-1', 'text': '去西湖划船'},
              ],
            },
            'control': {'topic': 'outing', 'state': 'quiet'},
          },
          resultText:
              '{"ok":true,"room":"secret-room-uuid-9999","selection":{"items":[{"id":"card-1","text":"去西湖划船"}]},"control":{"topic":"outing","state":"quiet"}}',
        );
        final photo = CompanionToolEntry.fromLight(
          id: 'photo-rep-1',
          name: 'photo_view',
          status: CompanionToolStatus.succeeded,
          args: const {'id': 'img-7', 'question': '拍的是什么？'},
          resultJson: const {'id': 'img-7', 'description': '一只橘猫趴在窗台晒太阳'},
          resultText: '{"id":"img-7","description":"一只橘猫趴在窗台晒太阳"}',
        );
        final hiveKick = CompanionToolEntry.fromLight(
          id: 'kick-rep-1',
          name: 'hive_kick',
          status: CompanionToolStatus.succeeded,
          args: const {'room': 'r1', 'member': '旧助手'},
          resultJson: const {
            'ok': true,
            'room': 'r1',
            'title': '登录重构',
            'removed': {'seat': 'codex-2', 'agent': 'codex', 'name': '旧助手'},
          },
          resultText:
              '{"ok":true,"room":"r1","title":"登录重构","removed":{"seat":"codex-2","agent":"codex","name":"旧助手"}}',
        );

        await tester.pumpWidget(
          _wrap(
            Column(
              spacing: 10,
              children: [
                CompanionToolCard(entry: recall, initiallyExpanded: true),
                CompanionToolCard(entry: photo, initiallyExpanded: true),
                CompanionToolCard(entry: hiveKick, initiallyExpanded: true),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // recall renders BOTH the query arg row (in addition to subtitle) AND the sanitized {selection, control} result fallback.
        expect(find.text('周末想去哪里'), findsNWidgets(2));
        expect(find.textContaining('去西湖划船'), findsOneWidget);
        expect(find.textContaining('outing'), findsOneWidget);
        expect(find.textContaining('secret-room-uuid-9999'), findsNothing);

        // photo_view represents description in KV rows and does not duplicate raw JSON.
        expect(find.text('拍的是什么？'), findsOneWidget);
        expect(find.text('一只橘猫趴在窗台晒太阳'), findsOneWidget);
        expect(find.textContaining('"description"'), findsNothing);
        expect(find.textContaining('"img-7"'), findsNothing);

        // Handled Hive results do not dump raw JSON alongside structured rows.
        expect(find.textContaining('"removed"'), findsNothing);
      },
    );
  });
}
