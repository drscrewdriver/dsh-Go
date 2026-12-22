// Borderless editorial tool execution rows for 伙伴小屋 (Full Mode and Light Mode):
// single expandable tool rows, multi-step grouped rails, shared 3-axis grid
// primitives ([CompanionProcessGrid], [CompanionProcessRail]), and the live stage
// execution pill. Zero raw `companion_*` names or internal room UUIDs are exposed.

import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../chat/model_sheet.dart' show effortLabel;
import '../chat/run_info.dart' show formatSpan;
import '../chat/tool_view.dart';
import '../chat/turn_summary.dart' show ToolKind, toolKindOf;
import '../chat/widgets/live_clock.dart';
import '../chat/widgets/tool_row.dart' show ToolDetail;
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../common/text_shimmer.dart';
import '../common/tool_glyph.dart';
import '../fx/orbs/thinking_orb.dart';
import '../hive/hive_bits.dart' show HiveMark;
import '../hive/hive_member_config_sheet.dart' show hiveFolderTail, hiveShortModelLabel;
import '../hive/hive_mode_badge.dart' show hiveModeLabel;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_backdrop.dart' show companionCardGlass;

/// Strict 3-axis editorial grid shared across `CompanionProcessCard`,
/// [CompanionToolCard], and [CompanionToolGroupCard]:
/// 1. Left icon/rail axis (`lead = 16`, vertical `1px` rail centered at `x = 8`).
/// 2. Content start axis (`indent = 22` — header text, thinking prose, tool rows,
///    metadata, and expanded key-value lines stay razor-aligned).
/// 3. Flush-right tabular axis (status, tabular duration, `14px` chevron).
abstract final class CompanionProcessGrid {
  static const double lead = 16.0;
  static const double gap = 8.0;
  static const double indent = lead + gap;
  static const double railX = lead / 2;
  static const double chevronSize = 14.0;
  static const double trailGap = 6.0;
}

/// Delicate `1px` vertical hairline rail aligned cleanly under a `16px` lead icon
/// (`x = 8`), indenting child content by only `22px` total (zero dead gutter).
class CompanionProcessRail extends StatelessWidget {
  const CompanionProcessRail({super.key, required this.child, this.topInset = 2, this.bottomInset = 2});

  final Widget child;
  final double topInset;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final color = theme.colorScheme.outlineVariant.withValues(alpha: dark ? 0.42 : 0.60);
    return CustomPaint(
      painter: _EditorialRailPainter(color: color, topInset: topInset, bottomInset: bottomInset),
      child: Padding(
        padding: const EdgeInsets.only(left: CompanionProcessGrid.indent),
        child: child,
      ),
    );
  }
}

class _EditorialRailPainter extends CustomPainter {
  const _EditorialRailPainter({required this.color, required this.topInset, required this.bottomInset});

  final Color color;
  final double topInset;
  final double bottomInset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.height <= topInset + bottomInset + 2) return;
    canvas.drawLine(
      Offset(CompanionProcessGrid.railX, topInset),
      Offset(CompanionProcessGrid.railX, size.height - bottomInset),
      Paint()
        ..color = color
        ..strokeWidth = 1
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_EditorialRailPainter old) =>
      old.color != color || old.topInset != topInset || old.bottomInset != bottomInset;
}

/// Lifecycle status of a Companion tool call across Full Mode and Light Mode.
enum CompanionToolStatus { running, succeeded, failed, denied, cancelled }

/// Immutable UI snapshot of one Companion tool invocation, buildable from either
/// a Full Mode `(ToolChatItem, TraceSpan?)` or a Light Mode tool call record.
@immutable
class CompanionToolEntry {
  const CompanionToolEntry({
    required this.id,
    required this.name,
    required this.status,
    this.duration,
    this.startedAt,
    this.args = const {},
    this.resultJson,
    this.resultText,
    this.errorText,
    this.resolvedRoomId,
    this.resolvedRoomTitle,
    this.toolView,
  });

  /// Builds a snapshot from a Full Mode [ToolChatItem] and optional [TraceSpan].
  factory CompanionToolEntry.fromChatItem(
    ToolChatItem item, {
    TraceSpan? span,
    String? resolvedRoomId,
    String? resolvedRoomTitle,
  }) {
    final view = ToolView.of(item);
    final args = view.args ?? const <String, Object?>{};
    final resultJson = view.resultJson;
    final canonical = ToolGlyphs.canonicalName(item.name);
    final status = _statusFromChat(item.status, resultJson);
    final error = (status == CompanionToolStatus.failed || status == CompanionToolStatus.denied)
        ? (_str(resultJson, 'message') ?? view.failureText)
        : null;
    final roomId = resolvedRoomId ?? _resolveRoomId(canonical, resultJson);
    final roomTitle = resolvedRoomTitle ?? _resolveRoomTitle(canonical, args, resultJson);
    return CompanionToolEntry(
      id: item.callId,
      name: item.name,
      status: status,
      duration: span?.duration,
      startedAt: span?.start,
      args: args,
      resultJson: resultJson,
      resultText: item.resultText.isEmpty ? null : item.resultText,
      errorText: error,
      resolvedRoomId: roomId,
      resolvedRoomTitle: roomTitle,
      toolView: view,
    );
  }

  /// Builds a snapshot from Light Mode tool call fields (matching `CompanionLightToolCall`).
  factory CompanionToolEntry.fromLight({
    required String id,
    required String name,
    required CompanionToolStatus status,
    Map<String, Object?> args = const {},
    Map<String, Object?>? resultJson,
    String? resultText,
    String? errorText,
    DateTime? startedAt,
    DateTime? finishedAt,
    Duration? duration,
    String? resolvedRoomId,
    String? resolvedRoomTitle,
  }) {
    final decoded = resultJson ?? _decodeMap(resultText);
    final canonical = ToolGlyphs.canonicalName(name);
    final effectiveStatus = status == CompanionToolStatus.failed && _isUserDenied(decoded)
        ? CompanionToolStatus.denied
        : status;
    final effectiveError = (effectiveStatus == CompanionToolStatus.failed ||
            effectiveStatus == CompanionToolStatus.denied)
        ? (errorText?.trim().isNotEmpty == true ? errorText!.trim() : _str(decoded, 'message'))
        : errorText;
    final effectiveDuration =
        duration ??
        (startedAt != null && finishedAt != null && !finishedAt.isBefore(startedAt)
            ? finishedAt.difference(startedAt)
            : null);
    return CompanionToolEntry(
      id: id,
      name: name,
      status: effectiveStatus,
      duration: effectiveDuration,
      startedAt: startedAt,
      args: args,
      resultJson: decoded,
      resultText: resultText,
      errorText: effectiveError,
      resolvedRoomId: resolvedRoomId ?? _resolveRoomId(canonical, decoded),
      resolvedRoomTitle: resolvedRoomTitle ?? _resolveRoomTitle(canonical, args, decoded),
    );
  }

  final String id;
  final String name;
  final CompanionToolStatus status;
  final Duration? duration;
  final DateTime? startedAt;
  final Map<String, Object?> args;
  final Map<String, Object?>? resultJson;
  final String? resultText;
  final String? errorText;
  final String? resolvedRoomId;
  final String? resolvedRoomTitle;
  final ToolView? toolView;

  String get canonicalName => ToolGlyphs.canonicalName(name);
  bool get isRunning => status == CompanionToolStatus.running;
  bool get isFailed => status == CompanionToolStatus.failed;
  bool get isDenied => status == CompanionToolStatus.denied;
  bool get isHiveTool => canonicalName.startsWith('hive_');
  bool get isMemoryTool => const {
    'remember',
    'recall',
    'forget',
    'revise',
    'related',
    'merge',
    'person',
    'diary',
    'relationship',
    'impression',
  }.contains(canonicalName);
  bool get isDeviceTool =>
      canonicalName == 'reminder' ||
      canonicalName == 'map_open' ||
      canonicalName == 'photo_view' ||
      canonicalName.startsWith('photos_') ||
      canonicalName == 'recent_notices' ||
      canonicalName == 'notify_user';
  bool get isHostTool => !isHiveTool && !isMemoryTool && !isDeviceTool;
  bool get isDeletedRoom => canonicalName == 'hive_delete' && status == CompanionToolStatus.succeeded;
  bool get canOpenRoom => !isDeletedRoom && resolvedRoomId != null && resolvedRoomId!.isNotEmpty;
  bool get isNeedsApproval => resultJson?['needs_approval'] == true || resultJson?['code'] == 'needs_approval';
  String get verb => toolView?.verb ?? ToolGlyphs.labelFor(name);

  static bool _isUserDenied(Map<String, Object?>? json) =>
      json?['denied'] == true || json?['code'] == 'user_denied';

  static CompanionToolStatus _statusFromChat(ToolStatus status, Map<String, Object?>? resultJson) {
    if (_isUserDenied(resultJson)) return CompanionToolStatus.denied;
    return switch (status) {
      ToolStatus.streaming || ToolStatus.running || ToolStatus.awaitingApproval => CompanionToolStatus.running,
      ToolStatus.succeeded => CompanionToolStatus.succeeded,
      ToolStatus.failed => CompanionToolStatus.failed,
      ToolStatus.denied => CompanionToolStatus.denied,
      ToolStatus.cancelled => CompanionToolStatus.cancelled,
    };
  }

  static Map<String, Object?>? _decodeMap(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return null;
    try {
      final parsed = jsonDecode(trimmed);
      return parsed is Map ? parsed.map((k, v) => MapEntry('$k', v)) : null;
    } on FormatException {
      return null;
    }
  }

  static String? _resolveRoomId(String canonical, Map<String, Object?>? resultJson) {
    if (!canonical.startsWith('hive_')) return null;
    return _str(resultJson, 'room');
  }

  static String? _resolveRoomTitle(String canonical, Map<String, Object?> args, Map<String, Object?>? resultJson) {
    if (!canonical.startsWith('hive_')) return null;
    return _str(resultJson, 'title') ?? (canonical == 'hive_start' ? _str(args, 'title') : null);
  }
}

/// Borderless, editorial expandable row presenting a single Companion tool
/// execution with calm typographic metadata and zero-box key-value details.
class CompanionToolCard extends StatefulWidget {
  const CompanionToolCard({
    super.key,
    required this.entry,
    this.onOpenRoom,
    this.expandedImagesBuilder,
    this.initiallyExpanded = false,
    this.nested = false,
    this.embedded = false,
  });

  final CompanionToolEntry entry;
  final ValueChanged<String>? onOpenRoom;

  /// Optional lazy builder for tool-output image previews, invoked only when
  /// the expanded body is built so collapsed tool folds never leak images.
  final Widget? Function(BuildContext context)? expandedImagesBuilder;
  final bool initiallyExpanded;

  /// Placed inside [CompanionToolGroupCard]'s vertical rail.
  final bool nested;

  /// Placed inside `CompanionProcessCard`'s vertical rail.
  final bool embedded;

  @override
  State<CompanionToolCard> createState() => _CompanionToolCardState();
}

class _CompanionToolCardState extends State<CompanionToolCard> {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    Feel.tick();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final entry = widget.entry;
    final inRail = widget.embedded || widget.nested;
    final canTapRoom = entry.canOpenRoom && widget.onOpenRoom != null;
    final roomTitle = entry.resolvedRoomTitle;
    final showRoomLink = roomTitle != null && roomTitle.isNotEmpty;
    final subtitle = _buildContextRow(context, entry);
    final (_, toneColor) = dsh.tool(ToolGlyphs.toneFor(entry.name));
    final iconColor = entry.isFailed
        ? dsh.danger
        : (entry.isDenied || entry.isNeedsApproval)
        ? dsh.warning
        : toneColor;

    final detailBody = _ExpandedBody(
      entry: entry,
      inRail: inRail,
      onOpenRoom: canTapRoom ? () => widget.onOpenRoom!(entry.resolvedRoomId!) : null,
      openRoomLabel: l10n.companionToolOpenRoom,
      expandedImagesBuilder: widget.expandedImagesBuilder,
    );

    return Material(
      key: ValueKey('companion-tool-card-${entry.id}'),
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            label: '${entry.verb}${showRoomLink ? ' $roomTitle' : ''}',
            child: InkWell(
              key: ValueKey('companion-tool-header-${entry.id}'),
              onTap: _toggle,
              borderRadius: AppShape.radiusSm,
              splashColor: Colors.transparent,
              focusColor: Colors.transparent,
              hoverColor: scheme.onSurface.withValues(alpha: 0.035),
              highlightColor: scheme.onSurface.withValues(alpha: 0.05),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: inRail ? 4 : 5),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: CompanionProcessGrid.lead,
                          height: 18,
                          child: Center(
                            child: Icon(ToolGlyphs.iconFor(entry.name), size: 15, color: iconColor),
                          ),
                        ),
                        const SizedBox(width: CompanionProcessGrid.gap),
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                child: TextShimmer(
                                  entry.verb,
                                  active: entry.isRunning,
                                  exclusive: true,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: scheme.onSurface.withValues(alpha: 0.92),
                                    height: 1.25,
                                  ),
                                ),
                              ),
                              if (showRoomLink)
                                _RoomLink(
                                  key: ValueKey('companion-tool-room-pill-${entry.id}'),
                                  title: roomTitle,
                                  onTap: canTapRoom ? () => widget.onOpenRoom!(entry.resolvedRoomId!) : null,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: CompanionProcessGrid.trailGap),
                        _StatusTrail(entry: entry),
                        if (entry.duration case final d?) ...[
                          const SizedBox(width: CompanionProcessGrid.trailGap),
                          Text(
                            formatSpan(d),
                            style: AppType.tabular(
                              theme.textTheme.labelSmall!.copyWith(
                                color: dsh.textTertiary,
                                fontSize: 11.5,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: CompanionProcessGrid.trailGap),
                        _ProcessChevron(open: _expanded),
                      ],
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3.5, left: CompanionProcessGrid.indent),
                        child: subtitle,
                      ),
                  ],
                ),
              ),
            ),
          ),
          ExpandReveal(
            open: _expanded,
            duration: AppMotion.collapse,
            curve: AppMotion.collapseCurve,
            child: inRail
                ? Padding(
                    padding: const EdgeInsets.only(left: CompanionProcessGrid.indent, top: 6, bottom: 4),
                    child: detailBody,
                  )
                : CompanionProcessRail(
                    topInset: 4,
                    bottomInset: 6,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 6),
                      child: detailBody,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget? _buildContextRow(BuildContext context, CompanionToolEntry entry) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(fontSize: 12, color: dsh.textTertiary, height: 1.35);

    // 1. Approval / Denied / Failure / Cancelled states take priority.
    if (entry.isNeedsApproval) {
      final summary = _str(entry.resultJson, 'summary') ?? entry.errorText;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          _InlineTag(icon: AppIcons.approval, label: l10n.companionToolNeedsApproval, color: dsh.warning),
          if (summary != null && summary.isNotEmpty)
            Text(
              summary,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: metaStyle?.copyWith(color: dsh.warning.withValues(alpha: 0.90)),
            ),
        ],
      );
    }

    if (entry.isDenied) {
      final msg = entry.errorText;
      return _DotRow(
        items: [
          _InlineTag(icon: AppIcons.blocked, label: l10n.commonDeclined, color: dsh.warning),
          if (msg != null && msg.isNotEmpty)
            Text(
              msg,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: metaStyle?.copyWith(color: dsh.warning.withValues(alpha: 0.90)),
            ),
        ],
      );
    }

    if (entry.isFailed) {
      final msg = entry.errorText ?? l10n.hiveAskFailed;
      final candidates = _extractCandidates(entry.resultJson);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 3,
        children: [
          Text(
            msg,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: metaStyle?.copyWith(color: dsh.danger),
          ),
          if (candidates.isNotEmpty)
            Builder(
              builder: (_) {
                final counts = <String, int>{};
                for (final candidate in candidates) {
                  counts[candidate.name] = (counts[candidate.name] ?? 0) + 1;
                }
                return _DotRow(
                  items: [
                    for (final candidate in candidates)
                      _MemberMeta(
                        agent: candidate.agent,
                        name: (counts[candidate.name] ?? 0) > 1 && candidate.seat.isNotEmpty
                            ? '${candidate.name} (${candidate.seat})'
                            : candidate.name,
                      ),
                  ],
                );
              },
            ),
        ],
      );
    }

    if (entry.status == CompanionToolStatus.cancelled) {
      return _InlineTag(icon: AppIcons.stopped, label: l10n.commonCancelled, color: dsh.textTertiary);
    }

    final succeeded = entry.status == CompanionToolStatus.succeeded;

    // 2. Refined minimal typographic metadata per Hive / Companion tool.
    switch (entry.canonicalName) {
      case 'hive_invite':
        final members = _extractMemberItems(
          entry.resultJson?['added'] ?? entry.args['members'] ?? entry.args['agents'],
        );
        if (members.isEmpty) return null;
        return _DotRow(
          items: [
            if (succeeded) _InlineTag(label: l10n.companionToolBadgeJoined, color: dsh.success),
            for (final member in members) ...[
              _MemberMeta(agent: member.agent, name: member.name),
              if (member.model case final model? when model.isNotEmpty)
                Text(hiveShortModelLabel(model), style: metaStyle),
              if (member.effort case final effort? when effort.isNotEmpty)
                Text(effortLabel(effort), style: metaStyle),
              if (member.cwd case final cwd? when cwd.isNotEmpty)
                Text(hiveFolderTail(cwd), style: metaStyle),
              if (member.mode case final mode? when mode.isNotEmpty)
                _modeInlineText(context, mode),
            ],
          ],
        );

      case 'hive_kick':
        final removed = _asMap(entry.resultJson?['removed']);
        final name = _str(removed, 'name') ?? _str(entry.args, 'member');
        final agent = _str(removed, 'agent') ?? '';
        if (name == null) return null;
        return _DotRow(
          items: [
            if (succeeded) _InlineTag(label: l10n.companionToolBadgeRemoved, color: dsh.danger),
            _MemberMeta(agent: agent, name: name),
          ],
        );

      case 'hive_member_config':
        final current = _asMap(entry.resultJson?['current']);
        final memberName = _str(entry.resultJson, 'member') ?? _str(current, 'name') ?? _str(entry.args, 'member');
        final agent = _str(entry.resultJson, 'agent') ?? _str(current, 'agent') ?? '';
        final changes = _asMap(entry.resultJson?['changes']) ?? entry.args;
        final parts = _configChangeItems(context, changes, resetFlag: entry.resultJson?['reset'] == true);
        if (memberName == null && parts.isEmpty) return null;
        return _DotRow(
          items: [
            if (memberName != null) _MemberMeta(agent: agent, name: memberName),
            ...parts,
          ],
        );

      case 'hive_start':
        final members = _extractMemberItems(
          entry.resultJson?['members'] ?? entry.resultJson?['agents'] ?? entry.args['members'] ?? entry.args['agents'],
        );
        final each = entry.resultJson?['each'] == true || entry.args['each'] == true;
        final folder = _str(entry.resultJson, 'folder') ?? _str(entry.args, 'folder');
        final job = _str(entry.args, 'job');
        if (members.isEmpty && folder == null && job == null) return null;
        if (members.isEmpty && folder == null && job != null) {
          return Text(headlineOf(job), maxLines: 1, overflow: TextOverflow.ellipsis, style: metaStyle);
        }
        return _DotRow(
          items: [
            Text(each ? l10n.companionHiveModeEach : l10n.companionHiveModeSplit, style: metaStyle),
            for (final member in members.take(4)) _MemberMeta(agent: member.agent, name: member.name),
            if (members.length > 4) Text('+${members.length - 4}', style: metaStyle),
            if (folder != null) Text(hiveFolderTail(folder), style: metaStyle),
          ],
        );

      case 'hive_look':
        return _buildHiveLookRow(context, entry);

      case 'hive_say':
        final to = _str(entry.resultJson, 'to') ?? _str(entry.args, 'to');
        final text = _str(entry.args, 'text');
        if (to == null && text == null) return null;
        return _DotRow(
          items: [
            if (to != null)
              Text('@$to', style: metaStyle?.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w500)),
            if (text != null) Text(headlineOf(text), maxLines: 1, overflow: TextOverflow.ellipsis, style: metaStyle),
          ],
        );

      case 'hive_answer':
        final text = _str(entry.args, 'text');
        final taskTitle = _str(entry.resultJson, 'taskTitle');
        if (text == null && taskTitle == null) return null;
        return _DotRow(
          items: [
            if (taskTitle != null) Text(taskTitle, style: metaStyle),
            if (text != null) _InlineTag(label: headlineOf(text), color: scheme.primary),
          ],
        );

      case 'hive_task':
        final action = _str(entry.resultJson, 'action') ?? _str(entry.args, 'action');
        final taskTitle = _str(entry.resultJson, 'taskTitle') ?? _str(entry.args, 'title');
        final to = _str(entry.resultJson, 'to') ?? _str(entry.args, 'to');
        final isAssign = action == 'assign' || (action == null && _str(entry.args, 'task') != null);
        return _DotRow(
          items: [
            if (succeeded)
              _InlineTag(
                label: isAssign ? l10n.companionToolBadgeTaskAssigned : l10n.companionToolBadgeTaskCreated,
                color: dsh.info,
              ),
            if (taskTitle != null)
              Text(
                headlineOf(taskTitle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle?.copyWith(color: scheme.onSurface.withValues(alpha: 0.85)),
              ),
            if (to != null) Text('@$to', style: metaStyle),
          ],
        );

      case 'hive_stop':
        if (entry.status != CompanionToolStatus.succeeded) return null;
        return Text(l10n.companionToolBadgeStopped, style: metaStyle);

      case 'hive_delete':
        if (entry.status != CompanionToolStatus.succeeded) return null;
        return _InlineTag(label: l10n.companionToolBadgeDeleted, color: dsh.danger);

      default:
        final summary = _genericSummary(entry);
        if (summary.isEmpty) return null;
        final isCode = entry.toolView?.summaryIsCode ?? false;
        return Text(
          summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: isCode ? AppType.mono(size: 11.5, color: dsh.textTertiary) : metaStyle,
        );
    }
  }

  Widget _modeInlineText(BuildContext context, String mode) {
    final l10n = context.l10n;
    final dsh = DshColors.of(context);
    final label = hiveModeLabel(l10n, mode);
    final normalized = mode.trim().toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    final isBypass =
        normalized == 'bypasspermissions' ||
        normalized == 'dangerouslyskippermissions' ||
        normalized == 'fullaccess' ||
        normalized == 'yolo';
    return Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        fontSize: 12,
        color: isBypass ? dsh.danger : dsh.textTertiary,
        fontWeight: isBypass ? FontWeight.w500 : FontWeight.w400,
        height: 1.35,
      ),
    );
  }

  Widget? _buildHiveLookRow(BuildContext context, CompanionToolEntry entry) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(fontSize: 12, color: dsh.textTertiary, height: 1.35);
    final res = entry.resultJson;
    if (res == null) return null;

    if (res.containsKey('room')) {
      final done = _str(res, 'done');
      final watchArg = entry.args['watch'];
      final memberCount = res['memberCount'] is int ? res['memberCount']! as int : null;
      final pendingAsks = res['pendingAsks'] is int ? res['pendingAsks']! as int : 0;
      return _DotRow(
        items: [
          if (watchArg is bool)
            _InlineTag(
              label: watchArg ? l10n.companionToolBadgeWatching : l10n.companionToolBadgeUnwatched,
              color: watchArg ? theme.colorScheme.primary : dsh.textTertiary,
            ),
          if (done != null) Text(done, style: AppType.tabular(metaStyle!)),
          if (memberCount != null && memberCount > 0) Text('$memberCount', style: AppType.tabular(metaStyle!)),
          if (pendingAsks > 0) _InlineTag(label: '${l10n.companionHiveStateApprove} $pendingAsks', color: dsh.warning),
        ],
      );
    }

    final devices = res['devices'];
    final rooms = res['rooms'];
    if (devices is List || rooms is List) {
      final deviceCount = devices is List ? devices.length : 0;
      var agentCount = 0;
      if (devices is List) {
        for (final device in devices) {
          if (device is Map && device['agents'] is List) {
            agentCount += (device['agents']! as List).length;
          }
        }
      }
      final roomCount = res['totalRooms'] is int
          ? res['totalRooms']! as int
          : (rooms is List ? rooms.length : 0);
      final label = agentCount > 0
          ? l10n.companionToolHiveLookFullCounts(deviceCount, agentCount, roomCount)
          : l10n.companionToolHiveLookCounts(deviceCount, roomCount);
      return Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppType.tabular(metaStyle!),
      );
    }
    return null;
  }

  List<Widget> _configChangeItems(
    BuildContext context,
    Map<String, Object?> changes, {
    required bool resetFlag,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(fontSize: 12, color: dsh.textTertiary, height: 1.35);
    final items = <Widget>[];
    if (changes.containsKey('name')) {
      final v = changes['name'];
      items.add(Text(_isClearValue(v) ? l10n.companionToolBadgeDefault : '$v'.trim(), style: metaStyle));
    }
    if (changes.containsKey('model')) {
      final v = changes['model'];
      items.add(
        Text(_isClearValue(v) ? l10n.companionToolBadgeDefault : hiveShortModelLabel('$v'), style: metaStyle),
      );
    }
    if (changes.containsKey('effort')) {
      final v = changes['effort'];
      items.add(
        Text(_isClearValue(v) ? l10n.companionToolBadgeDefault : effortLabel('$v'.trim()), style: metaStyle),
      );
    }
    if (changes.containsKey('cwd')) {
      final v = changes['cwd'];
      items.add(
        Text(_isClearValue(v) ? l10n.roomMemberCwdFollowRoom : hiveFolderTail('$v'.trim()), style: metaStyle),
      );
    }
    if (changes.containsKey('mode')) {
      final v = changes['mode'];
      if (_isClearValue(v)) {
        items.add(Text(l10n.companionToolBadgeDefault, style: metaStyle));
      } else {
        items.add(_modeInlineText(context, '$v'.trim()));
      }
    }
    if (changes['reset'] == true || resetFlag) {
      final resetColor = theme.brightness == Brightness.dark
          ? Color.lerp(scheme.primary, Colors.white, 0.22)!
          : scheme.primary;
      items.add(_InlineTag(label: l10n.companionToolBadgeResetSession, color: resetColor));
    }
    return items;
  }

  static String _genericSummary(CompanionToolEntry entry) {
    if (entry.toolView case final view?) return view.summary;
    for (final key in const ['content', 'text', 'query', 'title', 'message', 'place', 'command', 'file_path', 'path']) {
      if (_str(entry.args, key) case final value?) return headlineOf(value);
    }
    return '';
  }
}

/// Groups consecutive multi-step tool calls under a borderless editorial header
/// and tight [CompanionProcessRail] vertical hairline (zero nested boxes).
class CompanionToolGroupCard extends StatefulWidget {
  const CompanionToolGroupCard({
    super.key,
    required this.entries,
    this.onOpenRoom,
    this.expandedImagesBuilder,
    this.initiallyExpanded = false,
  });

  final List<CompanionToolEntry> entries;
  final ValueChanged<String>? onOpenRoom;
  final Widget? Function(CompanionToolEntry entry)? expandedImagesBuilder;
  final bool initiallyExpanded;

  @override
  State<CompanionToolGroupCard> createState() => _CompanionToolGroupCardState();
}

class _CompanionToolGroupCardState extends State<CompanionToolGroupCard> {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    Feel.tick();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    if (entries.isEmpty) return const SizedBox.shrink();
    if (entries.length == 1) {
      return CompanionToolCard(
        entry: entries.single,
        onOpenRoom: widget.onOpenRoom,
        expandedImagesBuilder: widget.expandedImagesBuilder == null
            ? null
            : (_) => widget.expandedImagesBuilder!(entries.single),
        initiallyExpanded: widget.initiallyExpanded,
      );
    }

    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);

    var hiveCount = 0;
    var failedCount = 0;
    var completedCount = 0;
    var totalMs = 0;
    CompanionToolEntry? activeEntry;

    for (final entry in entries) {
      if (entry.isHiveTool) hiveCount++;
      if (entry.isFailed && !entry.isNeedsApproval) failedCount++;
      if (entry.isRunning) {
        activeEntry = entry;
      } else {
        completedCount++;
      }
      if (entry.duration case final d?) totalMs += d.inMilliseconds;
    }

    final running = activeEntry != null;
    final summaryTitle = companionToolCategorySummary(l10n, entries);
    final leadName = hiveCount > 0 ? 'hive_look' : entries.first.name;
    final (_, leadToneColor) = dsh.tool(ToolGlyphs.toneFor(leadName));

    final leadGlyph = SizedBox(
      width: CompanionProcessGrid.lead,
      height: 18,
      child: Center(
        child: running
            ? (AppMotion.fluid(context)
                  ? QuietArc(size: 13.5, color: scheme.primary)
                  : ThinkingOrb(state: companionToolOrbState(activeEntry), size: OrbSize.px20, displaySize: 15))
            : failedCount > 0
            ? Icon(AppIcons.error, size: 14.5, color: dsh.danger)
            : Icon(ToolGlyphs.iconFor(leadName), size: 15, color: leadToneColor),
      ),
    );

    final liveEntry = !_expanded ? activeEntry : null;
    return Material(
      key: const ValueKey('companion-tool-group-card'),
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            label: summaryTitle,
            child: InkWell(
              key: const ValueKey('companion-tool-group-header'),
              onTap: _toggle,
              borderRadius: AppShape.radiusSm,
              splashColor: Colors.transparent,
              focusColor: Colors.transparent,
              hoverColor: scheme.onSurface.withValues(alpha: 0.035),
              highlightColor: scheme.onSurface.withValues(alpha: 0.05),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      leadGlyph,
                      const SizedBox(width: CompanionProcessGrid.gap),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: TextShimmer(
                                summaryTitle,
                                active: running,
                                exclusive: true,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontSize: 13,
                                  fontWeight: running ? FontWeight.w600 : FontWeight.w500,
                                  color: running ? scheme.onSurface : scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (failedCount > 0) ...[
                              const _MutedDot(),
                              Text(
                                l10n.companionToolFailedCount(failedCount),
                                key: const ValueKey('companion-tool-group-failed'),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: dsh.danger,
                                  fontWeight: FontWeight.w500,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: CompanionProcessGrid.trailGap),
                      if (running)
                        Text(
                          '${completedCount + 1}/${entries.length}',
                          key: const ValueKey('companion-tool-group-progress'),
                          style: AppType.tabular(
                            theme.textTheme.labelSmall!.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                              fontSize: 11.5,
                            ),
                          ),
                        )
                      else if (totalMs > 0)
                        Text(
                          formatSpan(Duration(milliseconds: totalMs)),
                          style: AppType.tabular(
                            theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary, fontSize: 11.5),
                          ),
                        ),
                      const SizedBox(width: CompanionProcessGrid.trailGap),
                      _ProcessChevron(open: _expanded),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (liveEntry != null)
            CompanionProcessRail(
              child: Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 2),
                child: CompanionToolCard(
                  key: ValueKey('companion-tool-group-live-${liveEntry.id}'),
                  entry: liveEntry,
                  onOpenRoom: widget.onOpenRoom,
                  expandedImagesBuilder: widget.expandedImagesBuilder == null
                      ? null
                      : (_) => widget.expandedImagesBuilder!(liveEntry),
                  nested: true,
                ),
              ),
            ),
          ExpandReveal(
            open: _expanded,
            duration: AppMotion.collapse,
            curve: AppMotion.collapseCurve,
            child: CompanionProcessRail(
              topInset: 4,
              bottomInset: 6,
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 8,
                  children: [
                    for (final entry in entries)
                      CompanionToolCard(
                        key: ValueKey('companion-tool-group-item-${entry.id}'),
                        entry: entry,
                        onOpenRoom: widget.onOpenRoom,
                        expandedImagesBuilder: widget.expandedImagesBuilder == null
                            ? null
                            : (_) => widget.expandedImagesBuilder!(entry),
                        nested: true,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Live stage execution pill: `[icon] <localized verb> · <target>`.
/// Per `flutter-motion` §5, elapsed seconds and subtle spinner appear only once
/// `elapsed >= 2s` so sub-2s calls stay quiet and glitch-free.
class CompanionLiveToolBadge extends StatelessWidget {
  const CompanionLiveToolBadge({
    super.key,
    required this.name,
    this.target,
    this.startedAt,
    this.elapsed,
    this.onTap,
    this.grouped = false,
  });

  final String name;
  final String? target;
  final DateTime? startedAt;

  /// Optional explicit elapsed override for deterministic tests & previews.
  final Duration? elapsed;
  final VoidCallback? onTap;
  final bool grouped;

  static const _showElapsedAfter = Duration(seconds: 2);

  @override
  Widget build(BuildContext context) {
    final verb = ToolGlyphs.labelFor(name);
    final cleanTarget = target?.trim();
    final label = cleanTarget != null && cleanTarget.isNotEmpty ? '$verb · $cleanTarget' : verb;

    Widget buildPill(Duration? currentElapsed) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final dsh = DshColors.of(context);
      final dark = theme.brightness == Brightness.dark;
      final (_, iconColor) = dsh.tool(ToolGlyphs.toneFor(name));
      final showElapsed = currentElapsed != null && currentElapsed >= _showElapsedAfter;

      final pill = GlassSurface(
        key: const ValueKey('companion-live-tool-badge'),
        tier: GlassTier.pill,
        style: companionCardGlass(context).copyWith(
          hairline: scheme.primary.withValues(alpha: dark ? 0.30 : 0.20),
          shadows: [
            BoxShadow(
              color: (dark ? Colors.black : scheme.shadow).withValues(alpha: dark ? 0.14 : 0.045),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        grouped: grouped,
        stadium: true,
        padding: const EdgeInsets.fromLTRB(10, 5, 11, 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Icon(ToolGlyphs.iconFor(name), size: 15, color: iconColor),
            Flexible(
              child: TextShimmer(
                label,
                active: true,
                exclusive: true,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
            ),
            SmoothSize(
              duration: AppMotion.of(context, AppMotion.quick),
              alignment: AlignmentDirectional.centerEnd,
              child: showElapsed
                  ? Row(
                      key: const ValueKey('companion-live-tool-elapsed'),
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        if (AppMotion.fluid(context))
                          QuietArc(size: 11, color: scheme.primary)
                        else
                          ThinkingOrb(state: OrbState.working, size: OrbSize.px20, displaySize: 13),
                        Text(
                          formatSpan(Duration(seconds: currentElapsed.inSeconds)),
                          style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary)),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );

      return onTap == null ? pill : Pressable(onTap: onTap, semanticLabel: label, child: pill);
    }

    if (elapsed != null || startedAt == null) {
      return buildPill(elapsed);
    }
    return LiveElapsed(since: startedAt, builder: (_, liveElapsed) => buildPill(liveElapsed));
  }
}

class _ProcessChevron extends StatelessWidget {
  const _ProcessChevron({required this.open});

  final bool open;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: open ? 0.5 : 0.0,
    duration: AppMotion.of(context, AppMotion.quick),
    curve: AppMotion.collapseCurve,
    child: Icon(
      AppIcons.expand,
      size: CompanionProcessGrid.chevronSize,
      color: DshColors.of(context).textTertiary,
    ),
  );
}

class _StatusTrail extends StatelessWidget {
  const _StatusTrail({required this.entry});

  final CompanionToolEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dsh = DshColors.of(context);
    if (entry.isNeedsApproval) {
      return Icon(AppIcons.approval, size: 13, color: dsh.warning);
    }
    return switch (entry.status) {
      CompanionToolStatus.running => AppMotion.fluid(context)
          ? QuietArc(size: 13, color: scheme.primary)
          : ThinkingOrb(state: companionToolOrbState(entry), size: OrbSize.px20, displaySize: 14.5),
      CompanionToolStatus.succeeded => AppMotion.reduced(context)
          ? Icon(AppIcons.done, size: 13, color: dsh.success)
          : DrawnCheck(size: 13, color: dsh.success),
      CompanionToolStatus.failed => Icon(AppIcons.failed, size: 13, color: dsh.danger),
      CompanionToolStatus.denied => Icon(AppIcons.blocked, size: 13, color: dsh.warning),
      CompanionToolStatus.cancelled => Icon(AppIcons.stopped, size: 13, color: dsh.textTertiary),
    };
  }
}

/// Categorized summary across a batch of Companion tools (e.g. `蜂巢管理 2 项 · 记忆 1 项`).
String companionToolCategorySummary(L10n l10n, List<CompanionToolEntry> entries) {
  var hiveCount = 0;
  var memoryCount = 0;
  var deviceCount = 0;
  var hostCount = 0;
  for (final entry in entries) {
    if (entry.isHiveTool) {
      hiveCount++;
    } else if (entry.isMemoryTool) {
      memoryCount++;
    } else if (entry.isDeviceTool) {
      deviceCount++;
    } else {
      hostCount++;
    }
  }
  return [
    if (hiveCount > 0) l10n.companionToolCatHive(hiveCount),
    if (memoryCount > 0) l10n.companionToolCatMemory(memoryCount),
    if (deviceCount > 0) l10n.companionToolCatDevice(deviceCount),
    if (hostCount > 0) l10n.companionToolCatHost(hostCount),
  ].join(' · ');
}

/// Safe concise target label for a Companion tool entry without ever leaking raw room UUIDs.
String? companionToolTargetLabel(CompanionToolEntry entry) {
  if (entry.resolvedRoomTitle case final title? when title.isNotEmpty) return title;
  final args = entry.args;
  if (entry.isHiveTool) {
    for (final key in const ['member', 'name', 'title', 'to', 'job', 'text']) {
      if (_str(args, key) case final value?) return headlineOf(value);
    }
    return null;
  }
  if (entry.toolView case final view? when view.summary.isNotEmpty) return view.summary;
  for (final key in const ['title', 'member', 'name', 'query', 'content', 'text', 'address', 'command', 'file_path', 'path']) {
    if (_str(args, key) case final value?) return headlineOf(value);
  }
  return null;
}

/// Semantic [OrbState] animation preset matching a running [CompanionToolEntry].
OrbState companionToolOrbState(CompanionToolEntry entry) {
  if (entry.toolView case final view?) {
    return switch (toolKindOf(view.item)) {
      ToolKind.command => OrbState.solving,
      ToolKind.edit => OrbState.composing,
      ToolKind.read || ToolKind.search || ToolKind.web => OrbState.searching,
      ToolKind.agent => OrbState.working,
      ToolKind.todo => OrbState.weaving,
      ToolKind.other => OrbState.working,
    };
  }
  return switch (entry.canonicalName) {
    'hive_look' || 'recall' => OrbState.searching,
    'hive_task' || 'remember' || 'reminder' => OrbState.weaving,
    _ => OrbState.working,
  };
}

class _MutedDot extends StatelessWidget {
  const _MutedDot();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 5),
    child: Text(
      '·',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        fontSize: 12,
        color: DshColors.of(context).textTertiary.withValues(alpha: 0.55),
        height: 1.2,
      ),
    ),
  );
}

class _DotRow extends StatelessWidget {
  const _DotRow({required this.items});

  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final sepColor = DshColors.of(context).textTertiary.withValues(alpha: 0.5);
    final sepStyle = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11.5, color: sepColor, height: 1.3);
    return Wrap(
      spacing: 4,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) Text('·', style: sepStyle),
          items[i],
        ],
      ],
    );
  }
}

/// Subtle inline room link (`· 登录重构 ›`) with zero heavy pill chrome.
class _RoomLink extends StatelessWidget {
  const _RoomLink({super.key, required this.title, this.onTap});

  final String title;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final linkColor = onTap != null
        ? (dark ? Color.lerp(scheme.primary, Colors.white, 0.22)! : scheme.primary)
        : DshColors.of(context).textTertiary;
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const _MutedDot(),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 120),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12.5,
              color: linkColor,
              fontWeight: onTap != null ? FontWeight.w500 : FontWeight.w400,
              height: 1.25,
            ),
          ),
        ),
        if (onTap != null) ...[
          const SizedBox(width: 1),
          Icon(AppIcons.disclosure, size: 11, color: linkColor.withValues(alpha: 0.85)),
        ],
      ],
    );
    if (onTap == null) return label;
    return Semantics(
      button: true,
      label: title,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: feelTap(onTap!), child: label),
    );
  }
}

/// Borderless inline member indicator (`[mark] Name`, zero pill box).
class _MemberMeta extends StatelessWidget {
  const _MemberMeta({required this.agent, required this.name});

  final String agent;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        if (agent.isNotEmpty) HiveMark(agent, name: name, size: 13.5),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 12,
            color: scheme.onSurface.withValues(alpha: 0.85),
            fontWeight: FontWeight.w500,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

/// Borderless inline semantic accent text (`+ 入群`, `- 移出`, `重开会话`).
class _InlineTag extends StatelessWidget {
  const _InlineTag({this.icon, required this.label, required this.color});

  final IconData? icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 3,
    children: [
      if (icon != null) Icon(icon, size: 11.5, color: color),
      Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          fontSize: 12,
          color: color,
          fontWeight: FontWeight.w500,
          height: 1.35,
        ),
      ),
    ],
  );
}

class _ExpandedBody extends StatelessWidget {
  const _ExpandedBody({
    required this.entry,
    required this.onOpenRoom,
    required this.openRoomLabel,
    this.inRail = false,
    this.expandedImagesBuilder,
  });

  final CompanionToolEntry entry;
  final VoidCallback? onOpenRoom;
  final String openRoomLabel;
  final bool inRail;
  final Widget? Function(BuildContext context)? expandedImagesBuilder;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    final expandedImages = expandedImagesBuilder?.call(context);

    // Host tools (bash / edit / read / grep / ...) reuse the full chat ToolDetail.
    if (entry.toolView != null && entry.isHostTool) {
      return expandedImages == null
          ? ToolDetail(view: entry.toolView!)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                ToolDetail(view: entry.toolView!, showImages: false),
                expandedImages,
              ],
            );
    }

    final detail = _compactDetailRows(context, entry);
    final rows = detail.rows;
    final fallbackResult =
        !detail.hasRepresentedResult &&
            !entry.isRunning &&
            !entry.isFailed &&
            !entry.isDenied &&
            !entry.isNeedsApproval
        ? _fallbackResultText(entry)
        : null;
    final linkColor = dark ? Color.lerp(scheme.primary, Colors.white, 0.22)! : scheme.primary;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        if (rows.isNotEmpty) _KeyValueList(rows: rows),
        if (entry.isFailed || entry.isDenied || entry.isNeedsApproval)
          Text(
            entry.errorText ??
                (entry.isNeedsApproval
                    ? l10n.companionToolNeedsApproval
                    : entry.isDenied
                    ? l10n.chatToolDeclined
                    : l10n.hiveAskFailed),
            style: theme.textTheme.bodySmall?.copyWith(
              fontSize: 12,
              color: entry.isDenied || entry.isNeedsApproval ? dsh.warning : dsh.danger,
              height: 1.4,
            ),
          )
        else if (entry.status == CompanionToolStatus.cancelled)
          _InlineTag(icon: AppIcons.stopped, label: l10n.commonCancelled, color: dsh.textTertiary)
        else if (entry.isRunning && rows.isEmpty)
          Text(
            l10n.chatToolRunning,
            style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, color: dsh.textTertiary),
          )
        else if (fallbackResult != null)
          Text(
            fallbackResult,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: AppType.monoSmall(color: dsh.textTertiary),
          ),
        ?expandedImages,
        if (onOpenRoom != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Semantics(
                button: true,
                label: openRoomLabel,
                child: InkWell(
                  key: ValueKey('companion-tool-open-room-${entry.id}'),
                  onTap: feelTap(onOpenRoom!),
                  borderRadius: AppShape.radiusSm,
                  splashColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  hoverColor: scheme.onSurface.withValues(alpha: 0.035),
                  highlightColor: scheme.onSurface.withValues(alpha: 0.05),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 4,
                      children: [
                        Icon(AppIcons.hive, size: 12.5, color: linkColor),
                        Text(
                          openRoomLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: linkColor,
                            fontWeight: FontWeight.w500,
                            fontSize: 12,
                          ),
                        ),
                        Icon(AppIcons.disclosure, size: 11.5, color: linkColor.withValues(alpha: 0.85)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Borderless, ultra-compact key-value lines with fixed-width left labels.
class _KeyValueList extends StatelessWidget {
  const _KeyValueList({required this.rows});

  final List<({String label, String value, bool mono})> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 5,
      children: [
        for (final row in rows)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              SizedBox(
                width: 52,
                child: Text(
                  row.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: dsh.textTertiary,
                    fontSize: 11.5,
                    height: 1.45,
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  row.value,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: row.mono
                      ? AppType.monoSmall(color: scheme.onSurface.withValues(alpha: 0.88))
                      : theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurface.withValues(alpha: 0.86),
                          fontSize: 12,
                          height: 1.45,
                        ),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// Builds a single concise, deduplicated list of key-value facts (no redundant
/// separate `参数` + `结果` boxes repeating the same room/member names), and
/// reports whether [entry]'s result payload was represented so callers still
/// append a sanitized result fallback when only argument rows exist.
({List<({String label, String value, bool mono})> rows, bool hasRepresentedResult}) _compactDetailRows(
  BuildContext context,
  CompanionToolEntry entry,
) {
  final l10n = context.l10n;
  final rows = <({String label, String value, bool mono})>[];
  final seenLabels = <String>{};
  bool add(String label, String? value, {bool mono = false}) {
    final clean = value?.trim();
    if (clean == null || clean.isEmpty) return false;
    if (seenLabels.add(label)) {
      rows.add((label: label, value: clean, mono: mono));
      return true;
    }
    return false;
  }

  final args = entry.args;
  final res = entry.resultJson;
  var hasRepresentedResult = false;

  // Prefer structured non-redundant fields per tool.
  switch (entry.canonicalName) {
    case 'hive_invite':
      hasRepresentedResult = res != null;
      final members = _extractMemberItems(res?['added'] ?? args['members'] ?? args['agents']);
      if (members.isNotEmpty) {
        for (final m in members) {
          if (m.cwd case final cwd? when cwd.isNotEmpty) add(l10n.companionToolFieldCwd, cwd, mono: true);
          if (m.mode case final mode? when mode.isNotEmpty) {
            add(l10n.companionToolFieldMode, hiveModeLabel(l10n, mode));
          }
        }
        if (members.length > 1 || rows.isEmpty) {
          add(
            l10n.companionToolFieldMembers,
            [
              for (final m in members)
                [
                  m.name,
                  if (m.model != null) hiveShortModelLabel(m.model),
                  if (m.effort != null) effortLabel(m.effort!),
                ].join(' · '),
            ].join('、'),
          );
        }
      }
    case 'hive_kick':
      hasRepresentedResult = res != null;
      final removed = _asMap(res?['removed']);
      add(l10n.companionToolFieldMember, _str(removed, 'name') ?? _str(args, 'member'));
    case 'hive_member_config':
      hasRepresentedResult = res != null;
      final current = _asMap(res?['current']);
      add(l10n.companionToolFieldMember, _str(res, 'member') ?? _str(current, 'name') ?? _str(args, 'member'));
      final changes = _asMap(res?['changes']) ?? args;
      if (changes.containsKey('model')) {
        final v = changes['model'];
        add(l10n.companionToolFieldModel, _isClearValue(v) ? l10n.companionToolBadgeDefault : '$v', mono: !_isClearValue(v));
      } else if (_str(current, 'model') case final model?) {
        add(l10n.companionToolFieldModel, model, mono: true);
      }
      if (changes.containsKey('effort')) {
        final v = changes['effort'];
        add(l10n.companionToolFieldEffort, _isClearValue(v) ? l10n.companionToolBadgeDefault : effortLabel('$v'.trim()));
      } else if (_str(current, 'effort') case final effort?) {
        add(l10n.companionToolFieldEffort, effortLabel(effort));
      }
      if (changes.containsKey('cwd') || args.containsKey('folder')) {
        final v = changes.containsKey('cwd') ? changes['cwd'] : args['folder'];
        add(l10n.companionToolFieldCwd, _isClearValue(v) ? l10n.roomMemberCwdFollowRoom : '$v', mono: !_isClearValue(v));
      }
      if (changes.containsKey('mode')) {
        final v = changes['mode'];
        add(l10n.companionToolFieldMode, _isClearValue(v) ? l10n.companionToolBadgeDefault : hiveModeLabel(l10n, '$v'));
      }
      if (res?['reset'] == true || args['reset'] == true) {
        add(l10n.companionToolFieldReset, l10n.companionToolBadgeResetSession);
      }
    case 'hive_start':
      hasRepresentedResult = res != null;
      add(l10n.companionToolFieldDevice, _str(res, 'device') ?? _str(args, 'device'));
      if (_str(res, 'folder') ?? _str(args, 'folder') case final folder?) {
        add(l10n.companionToolFieldCwd, folder, mono: true);
      }
      final members = _extractMemberItems(res?['members'] ?? res?['agents'] ?? args['members'] ?? args['agents']);
      if (members.isNotEmpty) add(l10n.companionToolFieldMembers, members.map((m) => m.name).join('、'));
      add(l10n.companionToolFieldMessage, _str(args, 'job'));
    case 'hive_task':
      hasRepresentedResult = res != null;
      add(l10n.companionToolFieldTask, _str(res, 'taskTitle') ?? _str(args, 'title'));
      add(l10n.companionToolFieldMember, _str(res, 'to') ?? _str(args, 'to'));
    case 'hive_look':
      hasRepresentedResult = res != null;
      if (res?['devices'] is List) {
        final names = [
          for (final d in res!['devices']! as List)
            if (d is Map && d['name'] is String) d['name']! as String,
        ];
        if (names.isNotEmpty) add(l10n.companionToolFieldDevice, names.join('、'));
      }
      if (res?['rooms'] is List) {
        final titles = [
          for (final r in res!['rooms']! as List)
            if (r is Map && r['title'] is String) r['title']! as String,
        ];
        if (titles.isNotEmpty) add(l10n.companionToolFieldRoom, titles.take(5).join('、'));
      } else if (res != null) {
        add(l10n.companionToolFieldDevice, _str(res, 'device'));
        add(l10n.companionToolFieldTask, _str(res, 'done'));
        final members = _extractMemberItems(res['members']);
        if (members.isNotEmpty) add(l10n.companionToolFieldMembers, members.map((m) => m.name).join('、'));
      }
    case 'hive_say':
      hasRepresentedResult = res != null;
      add(l10n.companionToolFieldMember, _str(res, 'to') ?? _str(args, 'to'));
      add(l10n.companionToolFieldMessage, _str(args, 'text'));
    case 'hive_answer':
      hasRepresentedResult = res != null;
      add(l10n.companionToolFieldTask, _str(res, 'taskTitle'));
      add(l10n.companionToolFieldMessage, _str(args, 'text'));
    case 'hive_stop':
      hasRepresentedResult = res != null;
      if (res?['stopped'] == true) add(l10n.commonStatus, l10n.companionToolBadgeStopped);
    case 'hive_delete':
      hasRepresentedResult = res != null;
      if (res?['deleted'] == true) add(l10n.commonStatus, l10n.companionToolBadgeDeleted);
    default:
      add(
        l10n.companionToolFieldMessage,
        _str(args, 'content') ??
            _str(args, 'text') ??
            _str(args, 'question') ??
            _str(args, 'query') ??
            _str(args, 'address') ??
            _str(args, 'title'),
      );
      if (res != null) {
        if (_str(res, 'description') ?? _str(res, 'summary') ?? _str(res, 'message') case final msg?) {
          if (add(l10n.chatResult, msg)) hasRepresentedResult = true;
        }
      }
  }

  final candidates = _extractCandidates(res);
  if (candidates.isNotEmpty) {
    if (add(l10n.companionToolFieldCandidates, candidates.map((c) => c.name).join('、'))) {
      hasRepresentedResult = true;
    }
  }

  // Only show room title in expanded KV if it wasn't already shown in the header and no other rows exist.
  if (rows.isEmpty) {
    final title = entry.resolvedRoomTitle?.trim();
    if (title != null && title.isNotEmpty) {
      add(l10n.companionToolFieldRoom, title);
    }
  }
  return (rows: rows, hasRepresentedResult: hasRepresentedResult);
}

String? _fallbackResultText(CompanionToolEntry entry) {
  final res = entry.resultJson;
  if (res == null) {
    final raw = entry.resultText?.trim();
    return raw != null && raw.isNotEmpty ? raw : null;
  }
  Object? sanitize(Object? value, {bool topLevel = false}) {
    if (value is Map) {
      final out = <String, Object?>{};
      for (final item in value.entries) {
        final key = '${item.key}';
        if (key == 'room') continue;
        if (topLevel && key == 'ok') continue;
        if (entry.isHiveTool && topLevel && const {'title', 'seat', 'toSeat', 'note'}.contains(key)) continue;
        out[key] = sanitize(item.value);
      }
      return out;
    }
    if (value is List) {
      return [for (final item in value) sanitize(item)];
    }
    return value;
  }

  final cleaned = sanitize(res, topLevel: true);
  if (cleaned is Map && cleaned.isEmpty) return null;
  return const JsonEncoder.withIndent('  ').convert(cleaned);
}

typedef _MemberItem = ({String agent, String name, String? model, String? effort, String? cwd, String? mode});

List<_MemberItem> _extractMemberItems(Object? raw) {
  if (raw is! List) return const [];
  final out = <_MemberItem>[];
  for (final item in raw) {
    if (item is String && item.trim().isNotEmpty) {
      final clean = item.trim();
      final agent = clean.split('@').first.toLowerCase();
      out.add((agent: agent, name: clean, model: null, effort: null, cwd: null, mode: null));
    } else if (item is Map) {
      final map = item.map((k, v) => MapEntry('$k', v));
      final agent = _str(map, 'agent') ?? '';
      final name = _str(map, 'name') ?? agent;
      if (name.isEmpty) continue;
      out.add((
        agent: agent,
        name: name,
        model: _str(map, 'model'),
        effort: _str(map, 'effort'),
        cwd: _str(map, 'cwd'),
        mode: _str(map, 'mode'),
      ));
    }
  }
  return out;
}

List<({String agent, String name, String seat})> _extractCandidates(Map<String, Object?>? json) {
  final raw = json?['candidates'];
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is Map)
        () {
          final map = item.map((k, v) => MapEntry('$k', v));
          return (
            agent: _str(map, 'agent') ?? '',
            name: _str(map, 'name') ?? '',
            seat: _str(map, 'seat') ?? '',
          );
        }(),
  ].where((c) => c.name.isNotEmpty).toList();
}

Map<String, Object?>? _asMap(Object? value) =>
    value is Map ? value.map((k, v) => MapEntry('$k', v)) : null;

String? _str(Map<String, Object?>? map, String key) {
  final value = map?[key];
  return value is String && value.trim().isNotEmpty ? value.trim() : null;
}

bool _isClearValue(Object? value) =>
    value == null || (value is String && (value.trim().isEmpty || value.trim().toLowerCase() == 'default'));
