// Companion Hive Command Center glass sheet & top-bar badge capsule:
// unifies auto-approve mode, cross-room approvals, connected device & agent load,
// active/watched rooms, room creation, full Hive map entry, and default helpers.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_hive.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_known_state.dart';
import '../../state/hive_state.dart';
import '../common/app_sheet.dart';
import '../common/list_page_row.dart';
import '../common/pressable.dart';
import '../common/sheet_title_bar.dart';
import '../common/status_chip.dart' show StatusDot, StatusTone;
import '../hive/hive_ask.dart';
import '../hive/hive_bits.dart';
import '../hive/hive_page.dart' show HivePage;
import '../hive/hive_panel.dart' show openHiveSession;
import '../hive/new_room_sheet.dart' show showNewRoomSheet;
import '../hive/room_page.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_hive_card.dart';
import 'companion_hive_helpers.dart';

/// Opens the Companion Hive Command Center glass sheet.
Future<void> showCompanionHiveSheet(
  BuildContext context, {
  bool autoApprove = false,
  ValueChanged<bool>? onToggleAutoApprove,
  ValueChanged<String>? onAskCompanion,
}) => showAppSheet<void>(
  context,
  isScrollControlled: true,
  builder: (_) => CompanionHiveSheet(
    autoApprove: autoApprove,
    onToggleAutoApprove: onToggleAutoApprove,
    onAskCompanion: onAskCompanion,
  ),
);

/// Companion Hive Command Center: auto-approve mode toggle, pinned cross-room
/// approvals, connected device & agent load strip, active & watched rooms,
/// full Hive map link, and default helpers picker.
class CompanionHiveSheet extends ConsumerStatefulWidget {
  const CompanionHiveSheet({super.key, this.autoApprove = false, this.onToggleAutoApprove, this.onAskCompanion});

  final bool autoApprove;
  final ValueChanged<bool>? onToggleAutoApprove;

  /// Optional quick-prompt callback to ask Companion about a room after closing the sheet.
  final ValueChanged<String>? onAskCompanion;

  @override
  ConsumerState<CompanionHiveSheet> createState() => _CompanionHiveSheetState();
}

class _CompanionHiveSheetState extends ConsumerState<CompanionHiveSheet> {
  late bool _autoApprove = widget.autoApprove;
  bool _openingSession = false;

  @override
  void didUpdateWidget(CompanionHiveSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.autoApprove != widget.autoApprove) {
      _autoApprove = widget.autoApprove;
    }
  }

  void _toggleAutoApprove() {
    Feel.tick();
    final next = !_autoApprove;
    setState(() => _autoApprove = next);
    widget.onToggleAutoApprove?.call(next);
  }

  Future<void> _newRoom() async {
    final navigator = Navigator.of(context);
    final created = await showNewRoomSheet(context);
    if (created != null && mounted) {
      navigator.pop();
      unawaited(navigator.push(RoomPage.route(created)));
    }
  }

  void _openFullMap() {
    final navigator = Navigator.of(context);
    navigator.pop();
    unawaited(navigator.push(HivePage.route()));
  }

  Future<void> _openAskSession(HiveModel model, HiveAskView ask) async {
    if (_openingSession) return;
    final cell = model.cells[ask.cell];
    if (cell == null) return;
    if (cell.device < 0 || cell.device >= model.devices.length) return;
    if (!model.devices[cell.device].direct) return;
    final navigator = Navigator.of(context);
    final sheetRoute = ModalRoute.of(context);
    final from = context.l10n.companionHiveHubTitle;
    _openingSession = true;
    try {
      await openHiveSession(ref, navigator, model, cell, from: from);
      if (mounted && sheetRoute != null && sheetRoute.isActive && navigator.mounted) {
        navigator.removeRoute(sheetRoute);
      }
    } finally {
      _openingSession = false;
    }
  }

  void _askCompanionAbout(HiveRoom room) {
    final callback = widget.onAskCompanion;
    if (callback == null) return;
    final prompt = context.l10n.companionHiveAskStatusPrompt(room.view.title);
    Navigator.of(context).pop();
    callback(prompt);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);

    final model = ref.watch(hiveProvider);
    final keptRooms = ref.watch(companionHiveProvider.select((s) => s.rooms));
    final helpers = ref.watch(companionHiveHelpersProvider);
    final knownAgents = ref.watch(knownAgentsProvider);
    final asks = hiveAsksOf(model);

    final liveIds = {for (final r in model.rooms) r.id};
    final roomIds = <String>[
      for (final r in model.rooms) r.id,
      for (final kept in keptRooms.reversed)
        if (!liveIds.contains(kept.id) && kept.watched) kept.id,
    ];
    final canCreateRoom = model.devices.any((d) => d.watch != null && d.view.agents.isNotEmpty);

    final helpersValue = switch (helpers) {
      null => l10n.companionHiveHelpersAll,
      [final one] => hiveAgentName(
        one,
        knownAgents.where((a) => a.id == one).firstOrNull?.label ?? one.replaceFirst('acp:', ''),
      ),
      _ => l10n.companionHiveHelpersCount(helpers.length),
    };

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetTitleBar(l10n.companionHiveHubTitle),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ── 1. Summary & Companion Hive Auto-Approve pill toggle ──
                    Padding(
                      padding: const EdgeInsets.fromLTRB(kSheetGutter, 2, kSheetGutter, 0),
                      child: HivePane(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 7,
                            children: [
                              Row(
                                spacing: 10,
                                children: [
                                  Expanded(
                                    child: Text(
                                      model.busy > 0
                                          ? l10n.hiveCounts(model.devices.length, model.agents, model.busy)
                                          : l10n.hiveCountsQuiet(model.devices.length, model.agents),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppType.tabular(
                                        theme.textTheme.bodySmall!.copyWith(
                                          color: scheme.onSurfaceVariant,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ),
                                  _AutoApproveTogglePill(
                                    key: const ValueKey('companion-hive-auto-approve-toggle'),
                                    enabled: _autoApprove,
                                    label: l10n.companionHiveAutoApprove,
                                    onTap: widget.onToggleAutoApprove == null ? null : _toggleAutoApprove,
                                  ),
                                ],
                              ),
                              Text(
                                _autoApprove
                                    ? l10n.companionHiveAutoApproveOnHint
                                    : l10n.companionHiveAutoApproveOffHint,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: _autoApprove ? dsh.warning : dsh.textTertiary,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // ── 2. Pinned cross-room HiveAsks (decisions & batch approve-once) ──
                    if (asks.isNotEmpty)
                      HiveAsks(
                        asks: asks,
                        shown: 1,
                        padding: const EdgeInsets.fromLTRB(kSheetGutter, 14, kSheetGutter, 0),
                        onAnswer: (ask, {option, text}) => answerHiveAsk(model, ask, option: option, text: text),
                        onAllowForRoom: (ask) => allowHiveAskForRoom(model, ask),
                        onApproveAllOnce: (permissionAsks) => approveAllHiveAskViewsOnce(model, permissionAsks),
                        onOpen: (ask) => unawaited(_openAskSession(model, ask)),
                      ),

                    // ── 3. Connected devices & online agent load strip + New Room CTA ──
                    Padding(
                      padding: const EdgeInsets.fromLTRB(kSheetGutter + 4, 16, kSheetGutter, 8),
                      child: Row(
                        spacing: 8,
                        children: [
                          Expanded(child: Text(l10n.companionHiveHubDevices, style: groupTitleStyle(context))),
                          FilledButton.tonalIcon(
                            key: const ValueKey('companion-hive-new-room'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 32),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 11),
                              textStyle: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            onPressed: canCreateRoom ? () => unawaited(_newRoom()) : null,
                            icon: const Icon(AppIcons.newGroupChat, size: 15),
                            label: Text(l10n.companionHiveHubNewRoom),
                          ),
                        ],
                      ),
                    ),
                    if (model.devices.isNotEmpty)
                      SizedBox(
                        height: 82,
                        child: ListView.separated(
                          key: const ValueKey('companion-hive-devices-strip'),
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
                          itemCount: model.devices.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, index) =>
                              _DeviceLoadTile(device: model.devices[index], index: index, model: model),
                        ),
                      ),

                    // ── 4. Active & watched rooms list ──
                    Padding(
                      padding: const EdgeInsets.fromLTRB(kSheetGutter + 4, 18, kSheetGutter + 4, 8),
                      child: Row(
                        spacing: 6,
                        children: [
                          Text(l10n.companionHiveHubRooms, style: groupTitleStyle(context)),
                          if (roomIds.isNotEmpty)
                            Text(
                              '${roomIds.length}',
                              style: AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: dsh.textTertiary)),
                            ),
                        ],
                      ),
                    ),
                    if (roomIds.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
                        child: HivePane(
                          key: const ValueKey('companion-hive-hub-empty'),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                Icon(AppIcons.hive, size: 26, color: dsh.textTertiary),
                                Text(
                                  l10n.companionHiveHubEmpty,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                Text(
                                  l10n.companionHiveHubEmptySub,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                                if (canCreateRoom) ...[
                                  const SizedBox(height: 4),
                                  FilledButton.tonalIcon(
                                    onPressed: () => unawaited(_newRoom()),
                                    icon: const Icon(AppIcons.newGroupChat, size: 15),
                                    label: Text(l10n.companionHiveHubNewRoom),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: kSheetGutter),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 10,
                          children: [
                            for (final roomId in roomIds)
                              CompanionHiveCard(
                                key: ValueKey('companion-hive-hub-room-$roomId'),
                                room: roomId,
                                onAskCompanion: widget.onAskCompanion == null ? null : _askCompanionAbout,
                              ),
                          ],
                        ),
                      ),

                    // ── 5. Footer: Full Hive Map + Default Helpers ──
                    Padding(
                      padding: const EdgeInsets.only(top: 18),
                      child: SheetGroup(
                        children: [
                          ListPageRow(
                            key: const ValueKey('companion-hive-open-map'),
                            leading: Icon(AppIcons.hive, size: 18, color: scheme.primary),
                            title: l10n.companionHiveHubOpenMap,
                            trailing: Icon(AppIcons.disclosure, size: 15, color: dsh.textTertiary),
                            onTap: _openFullMap,
                          ),
                          ListPageRow(
                            key: const ValueKey('companion-hive-open-helpers'),
                            leading: Icon(AppIcons.team, size: 18, color: scheme.onSurfaceVariant),
                            title: l10n.companionHiveHelpers,
                            value: helpersValue,
                            trailing: Icon(AppIcons.disclosure, size: 15, color: dsh.textTertiary),
                            onTap: () => unawaited(showCompanionHelpersSheet(context)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AutoApproveTogglePill extends StatelessWidget {
  const _AutoApproveTogglePill({super.key, required this.enabled, required this.label, this.onTap});

  final bool enabled;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;

    final bg = enabled
        ? Color.alphaBlend(dsh.warningContainer.withValues(alpha: dark ? 0.78 : 0.94), scheme.surface)
        : scheme.onSurface.withValues(alpha: dark ? 0.09 : 0.055);
    final fg = enabled ? dsh.onWarningContainer : scheme.onSurfaceVariant;
    final rim = enabled
        ? dsh.warning.withValues(alpha: dark ? 0.45 : 0.35)
        : scheme.onSurface.withValues(alpha: dark ? 0.12 : 0.08);
    final shape = StadiumBorder(side: BorderSide(color: rim, width: 0.6));

    final pill = AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.std,
      decoration: ShapeDecoration(color: bg, shape: shape),
      child: Material(
        type: MaterialType.transparency,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap == null ? null : feelTap(onTap!),
          customBorder: shape,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Icon(enabled ? AppIcons.autoApprove : AppIcons.permissions, size: 13.5, color: fg),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: fg,
                    fontWeight: enabled ? FontWeight.w600 : FontWeight.w500,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Semantics(
      button: onTap != null,
      toggled: enabled,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: onTap == null ? pill : Pressable(child: pill),
    );
  }
}

class _DeviceLoadTile extends StatelessWidget {
  const _DeviceLoadTile({required this.device, required this.index, required this.model});

  final HiveSource device;
  final int index;
  final HiveModel model;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);

    final connected = device.watch != null;
    final onlineAgents = device.view.agents;
    final busyCount = model.cells.values.where((c) => !c.isYou && c.device == index && c.busy).length;
    final tone = !connected
        ? StatusTone.idle
        : busyCount > 0
        ? StatusTone.busy
        : StatusTone.ok;

    final loadText = !connected
        ? l10n.companionHiveHubDeviceOffline
        : busyCount > 0
        ? l10n.companionHiveHubDeviceLoad(onlineAgents.length, busyCount)
        : l10n.companionHiveHubDeviceIdle(onlineAgents.length);

    final marks = [for (final agent in onlineAgents) (agent: agent.id, name: hiveAgentName(agent.id, agent.label))];

    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 148, maxWidth: 204),
      child: HivePane(
        radius: AppShape.md,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: 6,
                children: [
                  Icon(
                    device.mobile ? AppIcons.thisPhone : AppIcons.computer,
                    size: 14,
                    color: connected ? scheme.onSurfaceVariant : dsh.textTertiary,
                  ),
                  Expanded(
                    child: Text(
                      device.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  StatusDot(tone: tone, size: 6.5),
                ],
              ),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      loadText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppType.tabular(
                        theme.textTheme.labelSmall!.copyWith(color: busyCount > 0 ? scheme.primary : dsh.textTertiary),
                      ),
                    ),
                  ),
                  if (marks.isNotEmpty) HiveMarkStack(marks, size: 16, most: 3),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
