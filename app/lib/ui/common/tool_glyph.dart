// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../theme/app_icons.dart';
import '../theme/semantic_colors.dart';

/// DSH 工具名 → 视觉类别 / 图标 / 默认中文动词。
///
/// 名字来自 `@deepseek-ai/dsh` 0.2.0-rc.2 内置工具包:
/// dsh-tool-bash、-pwsh、-jobs、-fs、-fs-search、-str-replace-editor、-web、
/// -todo、-goal、-ask-user、-subagent、-subagent-control、-workflow、-skill、
/// -present、-ralph。MCP 工具形如 `mcp__server__tool`；伙伴工具在完整模式下
/// 带 `companion_` 前缀，映射前统一去掉前缀。
abstract final class ToolGlyphs {
  /// 去掉完整模式伙伴工具的 `companion_` 前缀，统一工具身份。
  static String canonicalName(String name) =>
      name.startsWith('companion_') ? name.substring('companion_'.length) : name;

  static ToolTone toneFor(String name) {
    final canonical = canonicalName(name);
    return switch (canonical) {
      'bash' ||
      'pwsh' ||
      'job_output' ||
      'job_list' ||
      'job_kill' ||
      'hive_stop' ||
      'hive_kick' ||
      'hive_delete' ||
      'forget' => ToolTone.terminal,
      'read' || 'read_image' || 'present' || 'photo_view' => ToolTone.read,
      _ when canonical.startsWith('photos_') => ToolTone.read,
      'write' || 'edit' || 'str_replace_editor' => ToolTone.edit,
      'grep' || 'glob' || 'recall' => ToolTone.search,
      'web_fetch' || 'web_search' || 'map_open' => ToolTone.web,
      'subagent' ||
      'send_message' ||
      'interrupt_agent' ||
      'list_subagent_models' ||
      'workflow' ||
      'ralph' ||
      'skill' ||
      'peers' ||
      'peers_send' ||
      'peers_wait' ||
      'peers_read' ||
      'peers_work' ||
      'hive_look' ||
      'hive_start' ||
      'hive_say' ||
      'hive_invite' ||
      'hive_member_config' => ToolTone.agent,
      'todo_write' ||
      'create_goal' ||
      'get_goal' ||
      'update_goal' ||
      'ask_user_question' ||
      'hive_answer' ||
      'hive_task' ||
      'remember' ||
      'reminder' => ToolTone.plan,
      _ => ToolTone.neutral,
    };
  }

  static IconData iconFor(String name) {
    final canonical = canonicalName(name);
    return switch (canonical) {
      'bash' || 'pwsh' => AppIcons.terminal,
      'job_output' || 'job_list' || 'job_kill' => AppIcons.jobs,
      'read' => AppIcons.document,
      'read_image' => AppIcons.image,
      'present' => AppIcons.artifacts,
      'write' || 'edit' || 'str_replace_editor' => AppIcons.edit,
      'grep' => AppIcons.search,
      'glob' => AppIcons.folderOpen,
      'web_fetch' => AppIcons.web,
      'web_search' => AppIcons.webSearch,
      'subagent' ||
      'send_message' ||
      'interrupt_agent' ||
      'peers' ||
      'peers_send' ||
      'peers_wait' ||
      'peers_read' ||
      'peers_work' => AppIcons.subagents,
      'workflow' || 'ralph' => AppIcons.workflow,
      'skill' => AppIcons.skill,
      'todo_write' => AppIcons.todo,
      'create_goal' || 'get_goal' || 'update_goal' => AppIcons.goal,
      'ask_user_question' => AppIcons.question,
      'hive_look' => AppIcons.hive,
      'hive_start' => AppIcons.newGroupChat,
      'hive_say' => AppIcons.conversations,
      'hive_answer' => AppIcons.toConfirm,
      'hive_stop' => AppIcons.stop,
      'hive_invite' => AppIcons.addMember,
      'hive_kick' => AppIcons.removeMember,
      'hive_member_config' => AppIcons.configure,
      'hive_task' => AppIcons.todo,
      'hive_delete' => AppIcons.delete,
      'remember' || 'recall' || 'forget' => AppIcons.bookmark,
      'reminder' => AppIcons.reminder,
      'photo_view' => AppIcons.gallery,
      _ when canonical.startsWith('photos_') => AppIcons.gallery,
      'map_open' => AppIcons.plan,
      _ when name.startsWith('mcp__') => AppIcons.plugin,
      _ => AppIcons.tool,
    };
  }

  /// 工具行标题的默认动词。业务层有更具体的摘要时可以覆盖。
  static String labelFor(String name) {
    final canonical = canonicalName(name);
    return switch (canonical) {
      'bash' || 'pwsh' => appL10n.botsGlyphRun,
      'job_output' => appL10n.botsGlyphJobOutput,
      'job_list' => appL10n.botsGlyphJobs,
      'job_kill' => appL10n.botsGlyphStopJob,
      'read' => appL10n.botsGlyphRead,
      'read_image' => appL10n.botsGlyphImage,
      'present' => appL10n.botsGlyphDeliver,
      'write' => appL10n.botsGlyphWrite,
      'edit' || 'str_replace_editor' => appL10n.commonEdit,
      'grep' => appL10n.botsGlyphSearch,
      'glob' => appL10n.botsGlyphFindFiles,
      'web_fetch' => appL10n.botsGlyphOpenWeb,
      'web_search' => appL10n.botsGlyphWebSearch,
      'subagent' => appL10n.botsGlyphSubagent,
      'send_message' => appL10n.botsGlyphMessageAgent,
      'interrupt_agent' => appL10n.botsGlyphInterruptAgent,
      'list_subagent_models' => appL10n.botsGlyphListModels,
      'workflow' => appL10n.botsGlyphWorkflow,
      'ralph' => appL10n.botsGlyphLoop,
      'skill' => appL10n.botsGlyphSkill,
      'todo_write' => appL10n.botsGlyphTodo,
      'create_goal' => appL10n.botsGlyphSetGoal,
      'get_goal' => appL10n.botsGlyphViewGoal,
      'update_goal' => appL10n.botsGlyphUpdateGoal,
      'ask_user_question' => appL10n.botsGlyphAsk,
      'peers' => appL10n.peersToolList,
      'peers_send' => appL10n.peersToolSend,
      'peers_wait' => appL10n.peersToolWait,
      'peers_read' => appL10n.peersToolRead,
      'peers_work' => appL10n.peersWorkLook,
      'hive_look' => appL10n.companionToolHiveLook,
      'hive_start' => appL10n.companionToolHiveStart,
      'hive_say' => appL10n.companionToolHiveSay,
      'hive_answer' => appL10n.companionToolHiveAnswer,
      'hive_stop' => appL10n.companionToolHiveStop,
      'hive_invite' => appL10n.companionToolHiveInvite,
      'hive_kick' => appL10n.companionToolHiveKick,
      'hive_member_config' => appL10n.companionToolHiveConfig,
      'hive_task' => appL10n.companionToolHiveTask,
      'hive_delete' => appL10n.companionToolHiveDelete,
      'remember' => appL10n.companionToolRemember,
      'recall' => appL10n.companionToolRecall,
      'forget' => appL10n.companionToolForget,
      'reminder' => appL10n.companionToolReminder,
      'photo_view' => appL10n.companionToolPhotos,
      _ when canonical.startsWith('photos_') => appL10n.companionToolPhotos,
      'map_open' => appL10n.companionToolMapOpen,
      _ when name.startsWith('mcp__') => name.split('__').last,
      _ => canonical,
    };
  }
}

/// 工具类别小图标块:连续圆角方块 + 类别色。
///
/// 方块而不是圆:圆形头像是"人"的语言,工具是"操作"。
/// 尺寸默认 22,对齐 DSH 官方 24px 单行工具行;卡片头可以用 32。
class ToolGlyph extends StatelessWidget {
  const ToolGlyph({super.key, required this.name, this.size = 22});

  /// DSH 工具名(如 `bash`、`str_replace_editor`、`mcp__github__search`)。
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (background, foreground) = DshColors.of(context).tool(ToolGlyphs.toneFor(name));
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: background,
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(size * 0.32))),
        ),
        child: Icon(ToolGlyphs.iconFor(name), size: size * 0.6, color: foreground),
      ),
    );
  }
}
