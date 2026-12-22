// What the hive's panel says of a cell, and of a device.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../desktop/platform.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/computers_state.dart';
import '../../state/hive_state.dart';
import '../../state/hosts_state.dart';
import '../../state/settings_state.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../common/text_shimmer.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_ask.dart';
import 'hive_bits.dart';
import 'hive_comb.dart';
import 'hive_doing.dart';
import 'hive_map.dart' show hiveCellState;
import 'hive_mode_badge.dart';
import 'hive_open.dart';

const _inside = EdgeInsets.fromLTRB(16, 16, 16, 14);

/// Its mark, its name, and a second line; at the end what leads on, and the way out.
class _Head extends StatelessWidget {
  const _Head({required this.mark, required this.name, required this.about, required this.onClose, this.action});

  final Widget mark;
  final String name;
  final Widget about;
  final Widget? action;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      spacing: 11,
      children: [
        mark,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                spacing: 6,
                children: [
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  ?action,
                  IconButton(
                    tooltip: context.l10n.hiveClose,
                    constraints: const BoxConstraints.tightFor(width: 32, height: 36),
                    padding: EdgeInsets.zero,
                    iconSize: 17,
                    color: theme.colorScheme.onSurfaceVariant,
                    onPressed: onClose,
                    icon: const Icon(AppIcons.close),
                  ),
                ],
              ),
              // The whole width: a device may have a long name.
              about,
            ],
          ),
        ),
      ],
    );
  }
}

class HivePanelCell extends ConsumerWidget {
  const HivePanelCell({super.key, required this.model, required this.cell, required this.now, required this.onClose});

  final HiveModel model;
  final HiveCell cell;
  final int now;
  final VoidCallback onClose;

  HiveRoom? get _room =>
      model.room(cell.room) ?? model.rooms.where((room) => room.cells.containsValue(cell.id)).firstOrNull;

  Future<bool> _say(BuildContext context, WidgetRef ref, String text) {
    final device = model.devices[cell.device], room = _room;
    final seat = room?.cells.entries.where((each) => each.value == cell.id).firstOrNull?.key;
    return hiveTry(context, () async {
      if (room != null && seat != null && room.source.watch != null) {
        return room.source.watch!.say(room.id, text, to: seat);
      }
      // Nobody has spoken to it here yet: a room of two.
      final target = device.direct || device.view.id.isEmpty ? cell.agent : '${cell.agent}@${device.view.id}';
      await device.watch!.openRoom(text: text, agents: [target], cwd: ref.read(agentNewChatCwdProvider));
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final device = model.devices[cell.device], task = cell.task;
    final room = _room;
    final seatId = room?.cells.entries.where((e) => e.key != roomYou && e.value == cell.id).firstOrNull?.key;
    final seat = seatId == null ? null : room?.view.seats[seatId];
    final effectiveMode = room != null && seat != null ? hiveSeatEffectiveMode(room, seat, cell) : cell.mode;
    final effectiveSynthetic = room != null && seat != null
        ? hiveSeatSyntheticBypass(room, cell)
        : cell.syntheticBypass;
    VoidCallback? modeTap;
    if (!cell.isYou) {
      if (room != null && seatId != null && room.source.watch != null) {
        modeTap = () => unawaited(
          showHiveSeatModeSheet(
            context,
            agentId: cell.agent,
            name: cell.name,
            currentMode: effectiveMode,
            syntheticBypass: effectiveSynthetic,
            onApply: (next) => setHiveSeatMode(room, seatId, next),
          ),
        );
      } else if (cell.session != null && device.client != null && device.client!.canReachAgentBackends) {
        modeTap = () => unawaited(
          showHiveSeatModeSheet(
            context,
            agentId: cell.agent,
            name: cell.name,
            currentMode: effectiveMode,
            syntheticBypass: effectiveSynthetic,
            onApply: (next) async {
              final channel = device.client!.openAgentChannel();
              try {
                await channel.setMode(cell.session!, next);
              } finally {
                unawaited(channel.dispose());
              }
            },
          ),
        );
      }
    }
    final talk = [
      for (final event in model.events.reversed)
        if (event.kind == HiveEventKind.say && (event.from == cell.id || (event.to.contains(cell.id) && !event.all)))
          event,
    ].take(3);
    final faint = AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary));
    final doing = cell.isYou ? null : hiveNowText(l10n, cell, now);
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      padding: _inside,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Head(
            mark: HiveComb.of(cell, size: 46),
            name: cell.name,
            onClose: onClose,
            about: Row(
              spacing: 8,
              children: [
                Flexible(
                  child: Text(
                    cell.isYou ? l10n.hiveOnline : device.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: quiet,
                  ),
                ),
                if (!cell.isYou)
                  HiveModeBadge(
                    mode: effectiveMode,
                    memberName: cell.name,
                    syntheticBypass: effectiveSynthetic,
                    compact: true,
                    onTap: modeTap,
                  ),
              ],
            ),
            // The way into its conversation, where the thumb already is.
            action: cell.isYou || !device.direct || device.watch == null
                ? null
                : HiveKey(
                    label: cell.session == null ? l10n.hiveNewChatWith : l10n.hiveOpenChat,
                    on: true,
                    height: 32,
                    onTap: () =>
                        unawaited(openHiveSession(ref, Navigator.of(context), model, cell, from: l10n.hiveTitle)),
                  ),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  HiveAsks(
                    asks: hiveAsksOf(model, cell: cell.id),
                    titled: false,
                    bare: true,
                    padding: const EdgeInsets.only(top: 14),
                    onAnswer: (ask, {option, text}) => answerHiveAsk(model, ask, option: option, text: text),
                    onAllowForRoom: (ask) => allowHiveAskForRoom(model, ask, room: room),
                    onApproveAllOnce: (asks) => approveAllHiveAskViewsOnce(model, asks),
                  ),
                  if (task != null) ...[
                    const SizedBox(height: 16),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      spacing: 10,
                      children: [
                        Expanded(
                          child: Text(
                            task.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 150),
                          child: Text(
                            [
                              ?room?.view.title,
                              if (task.steps.isNotEmpty) '${task.step}/${task.steps.length}',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppType.tabular(quiet!),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    if (task.question case final question? when task.state == RoomTaskState.need)
                      Text(
                        question,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
                      )
                    else if (task.steps.isNotEmpty)
                      HiveSteps(task),
                  ],
                  if (doing != null) ...[
                    const SizedBox(height: 12),
                    Row(
                      spacing: 9,
                      children: [
                        SizedBox(
                          width: 16,
                          child: Icon(
                            cell.doing == null ? AppIcons.more : hiveDoingIcon(cell.doing!),
                            size: 14,
                            color: colors.textTertiary,
                          ),
                        ),
                        Expanded(
                          child: FluidTextSwap(
                            value: doing,
                            child: TextShimmer(
                              doing,
                              active: cell.busy && cell.still == null && !cell.waiting,
                              exclusive: true,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (talk.isNotEmpty) const SizedBox(height: 8),
                  for (final event in talk)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        spacing: 9,
                        children: [
                          HiveGlyph.of(model.who(event.from), size: 16),
                          Expanded(
                            child: Text(event.headline, maxLines: 1, overflow: TextOverflow.ellipsis, style: quiet),
                          ),
                          Text(hiveAgo(l10n, event.time, now), style: faint),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (!cell.isYou && device.watch != null) ...[
            const SizedBox(height: 12),
            HiveInput(hint: hiveSayTo(l10n, cell.name), onSend: (text) => _say(context, ref, text)),
          ],
        ],
      ),
    );
  }
}

class HivePanelDevice extends ConsumerStatefulWidget {
  const HivePanelDevice({super.key, required this.model, required this.device, required this.onClose, this.onPick});

  final HiveModel model;
  final int device;
  final VoidCallback onClose;
  final ValueChanged<String>? onPick;

  @override
  ConsumerState<HivePanelDevice> createState() => _HivePanelDeviceState();
}

class _HivePanelDeviceState extends ConsumerState<HivePanelDevice> {
  bool _pairingSsh = false;

  Future<void> _pairSsh(HiveSource device) async {
    if (_pairingSsh) return;
    Feel.tap();
    setState(() => _pairingSsh = true);
    try {
      PairedComputer? paired;
      final ok = await hiveTry(context, () async {
        paired = await pairSshHiveSource(ref, device);
      });
      if (ok && paired != null && mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(context.l10n.hivePairSshNodeDone(paired!.name))));
      }
    } finally {
      if (mounted) setState(() => _pairingSsh = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final device = widget.model.devices[widget.device];
    final cells = widget.model.cells.values.where((cell) => cell.device == widget.device);
    final canPairSsh = device.host.kind == HostKind.ssh && device.client?.agentHost != null;
    final quiet = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Padding(
      padding: _inside,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Head(
            mark: SizedBox(
              width: 34,
              height: 40,
              child: Icon(
                device.mobile ? AppIcons.thisPhone : AppIcons.computer,
                size: 24,
                color: scheme.onSurfaceVariant,
              ),
            ),
            name: device.name,
            onClose: widget.onClose,
            about: Text(
              device.phone
                  ? (isDesktop ? l10n.hiveOnline : l10n.hiveThisDevice)
                  : [
                      if (device.view.name.isNotEmpty &&
                          device.view.name != device.name &&
                          device.view.name.toLowerCase() != 'localhost')
                        device.view.name,
                      l10n.hiveConnected,
                    ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: quiet,
            ),
          ),
          const SizedBox(height: 6),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (cells.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(l10n.hiveNoAgents, style: quiet),
                    )
                  else
                    for (final cell in cells)
                      Pressable(
                        onTap: widget.onPick == null || cell.isYou ? null : () => widget.onPick!(cell.id),
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            spacing: 11,
                            children: [
                              HiveComb.of(cell, size: 34),
                              Text(cell.name, style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                              Expanded(
                                child: Text(
                                  // Who has nothing to do says nothing.
                                  cell.busy || cell.waiting || cell.task != null ? hiveCellState(l10n, cell) : '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.end,
                                  style: quiet?.copyWith(color: cell.waiting ? scheme.primary : null),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
          if (canPairSsh) ...[
            const SizedBox(height: 10),
            Material(
              color: scheme.onSurface.withValues(alpha: 0.045),
              shape: AppShape.card,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('hive-pair-ssh-node'),
                onTap: _pairingSsh ? null : () => unawaited(_pairSsh(device)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
                  child: Row(
                    spacing: 10,
                    children: [
                      Icon(AppIcons.link, size: 17, color: scheme.primary),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(l10n.hivePairSshNode, style: theme.textTheme.bodyMedium),
                            Text(l10n.hivePairSshNodeAbout, style: quiet),
                          ],
                        ),
                      ),
                      if (_pairingSsh)
                        QuietArc(size: 16, color: scheme.primary)
                      else
                        Icon(AppIcons.disclosure, size: 14, color: colors.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ],
          if (widget.model.devices.length > 1 || ref.watch(hiveHasCrossDeviceHostsProvider)) ...[
            const SizedBox(height: 10),
            const _Across(),
          ],
        ],
      ),
    );
  }
}

/// Whether the agents of the devices on the map may talk to each other.
class _Across extends ConsumerWidget {
  const _Across();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n, theme = Theme.of(context);
    final on = ref.watch(settingsProvider.select((settings) => settings.hiveAcross));
    void change(bool next) {
      Feel.toggle(next);
      unawaited(ref.read(settingsProvider.notifier).setHiveAcross(next));
    }

    return MergeSemantics(
      child: Material(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.045),
        shape: AppShape.card,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => change(!on),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(13, 8, 8, 8),
            child: Row(
              spacing: 10,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.hiveAcross, style: theme.textTheme.bodyMedium),
                      Text(
                        l10n.hiveAcrossAbout,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Switch.adaptive(value: on, onChanged: change),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
