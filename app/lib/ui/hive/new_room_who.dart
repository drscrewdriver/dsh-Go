import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_items.dart';
import 'hive_layout.dart' show hiveHexagon;
import 'hive_menu.dart';
import 'hive_mode_badge.dart';

/// An agent and the device it is on.
typedef RoomPick = ({HiveSource device, ({String id, String label}) agent});

/// Somebody who is to join a room that is not there yet, as set up so far.
@immutable
class RoomDraftMember {
  const RoomDraftMember({
    required this.id,
    required this.device,
    required this.agent,
    this.name,
    this.model,
    this.effort,
    this.cwd,
    this.mode,
    this.session,
  });

  final int id;
  final HiveSource device;
  final ({String id, String label}) agent;
  final String? name;
  final String? model;
  final String? effort;
  final String? cwd;
  final String? mode;
  final String? session;

  bool isOf(RoomPick pick) => device.host == pick.device.host && agent.id == pick.agent.id;

  RoomDraftMember copyWith({
    int? id,
    HiveSource? device,
    ({String id, String label})? agent,
    String? name,
    bool clearName = false,
    String? model,
    bool clearModel = false,
    String? effort,
    bool clearEffort = false,
    String? cwd,
    bool clearCwd = false,
    String? mode,
    String? session,
    bool clearSession = false,
  }) => RoomDraftMember(
    id: id ?? this.id,
    device: device ?? this.device,
    agent: agent ?? this.agent,
    name: clearName ? null : (name ?? this.name),
    model: clearModel ? null : (model ?? this.model),
    effort: clearEffort ? null : (effort ?? this.effort),
    cwd: clearCwd ? null : (cwd ?? this.cwd),
    mode: mode ?? this.mode,
    session: clearSession ? null : (session ?? this.session),
  );
}

/// Everybody who could join, by device, and those who do ticked off: what one may do without
/// asking stands at the end of its line, the rest of its set-up behind the dots.
///
/// ```
///  这台手机
///  ⬡    🐋 DSH
///  书房电脑
///  ⬢✓  ✳ Claude                 每次询问 ⌄  ⋯
///  ⬢✓  ◎ 审查员                 只读 ⌄      ⋯
///         gpt-5.4-mini · 高 · review
///  +   添加成员
/// ```
class NewRoomWho extends StatefulWidget {
  const NewRoomWho({
    super.key,
    required this.devices,
    required this.picked,
    required this.nameOf,
    required this.aboutOf,
    required this.modeOf,
    required this.onAdd,
    required this.onDrop,
    required this.onMode,
    required this.onSetUp,
    required this.onAnother,
    required this.full,
  });

  final List<HiveSource> devices;
  final List<RoomDraftMember> picked;
  final String Function(RoomDraftMember member) nameOf;

  /// What it is set up with other than the usual; empty when nothing.
  final String Function(RoomDraftMember member) aboutOf;
  final String Function(RoomDraftMember member) modeOf;
  final ValueChanged<RoomPick> onAdd;
  final ValueChanged<RoomDraftMember> onDrop;
  final ValueChanged<RoomDraftMember> onMode;
  final ValueChanged<RoomDraftMember> onSetUp;
  final ValueChanged<RoomDraftMember> onAnother;

  /// No more can join.
  final bool full;

  @override
  State<NewRoomWho> createState() => _NewRoomWhoState();
}

class _NewRoomWhoState extends State<NewRoomWho> {
  /// Devices opened or folded by hand.
  final _open = <Object, bool>{};

  /// With many to choose from, those nobody was picked on are a line each.
  late final _many = widget.devices.fold(0, (sum, device) => sum + device.view.agents.length) > 9;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, keyed = <String>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final device in widget.devices)
          () {
            final picks = [for (final agent in device.view.agents) (device: device, agent: agent)];
            final joins = widget.picked.where((member) => member.device.host == device.host).length;
            final open = _open[device.host] ?? (!_many || joins > 0);
            final rows = HiveItems(
              items: [
                for (final pick in picks)
                  ...() {
                    final id = '${device.view.id}/${pick.agent.id}',
                        name = hiveAgentName(pick.agent.id, pick.agent.label);
                    final members = widget.picked.where((member) => member.isOf(pick)).toList();
                    if (members.isEmpty) {
                      return [
                        (
                          id: id,
                          child: _Row(
                            agent: pick.agent.id,
                            name: name,
                            on: false,
                            onTap: widget.full ? null : () => widget.onAdd(pick),
                          ),
                        ),
                      ];
                    }
                    return [
                      for (final (index, member) in members.indexed)
                        (
                          id: index == 0 ? id : '$id#${member.id}',
                          child: _Row(
                            agent: pick.agent.id,
                            name: widget.nameOf(member),
                            about: widget.aboutOf(member),
                            on: true,
                            onTap: () => widget.onDrop(member),
                            mode: member.session != null
                                ? null
                                : HiveModeBadge(
                                    key: ValueKey(
                                      keyed.add(id) ? 'new-room-mode-$id' : 'new-room-mode-$id#${member.id}',
                                    ),
                                    mode: widget.modeOf(member),
                                    memberName: widget.nameOf(member),
                                    quiet: true,
                                    onTap: () => widget.onMode(member),
                                  ),
                            menu: [
                              (
                                key: ValueKey('new-room-member-${member.id}'),
                                icon: AppIcons.configure,
                                label: l10n.roomSeatConfigure,
                                danger: false,
                                onTap: () => widget.onSetUp(member),
                              ),
                              if (!widget.full)
                                (
                                  key: ValueKey('new-room-add-another-${member.id}'),
                                  icon: AppIcons.add,
                                  label: l10n.hiveNewRoomAddAnother(name),
                                  danger: false,
                                  onTap: () => widget.onAnother(member),
                                ),
                            ],
                          ),
                        ),
                    ];
                  }(),
              ],
            );
            if (widget.devices.length == 1) return rows;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Device(
                  device: device,
                  open: open,
                  count: device.view.agents.length,
                  onTap: () => setState(() => _open[device.host] = !open),
                ),
                ExpandReveal(open: open, child: rows),
              ],
            );
          }(),
      ],
    );
  }
}

class _Device extends StatelessWidget {
  const _Device({required this.device, required this.open, required this.count, required this.onTap});

  final HiveSource device;
  final bool open;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), faint = DshColors.of(context).textTertiary;
    final style = theme.textTheme.labelMedium?.copyWith(color: faint);
    return Semantics(
      button: true,
      expanded: open,
      child: Pressable(
        onTap: feelTap(onTap),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            spacing: 6,
            children: [
              Icon(device.mobile ? AppIcons.thisPhone : AppIcons.computer, size: 13, color: faint),
              Flexible(
                child: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
              ),
              if (!open) Text('$count', style: style),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: AppMotion.of(context, AppMotion.collapse),
                curve: AppMotion.collapseCurve,
                child: Icon(AppIcons.expand, size: 10, color: faint),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.agent,
    required this.name,
    required this.on,
    required this.onTap,
    this.about = '',
    this.mode,
    this.menu = const [],
  });

  final String agent;
  final String name;
  final bool on;
  final VoidCallback? onTap;
  final String about;
  final Widget? mode;
  final List<HiveMenuItem> menu;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    return Semantics(
      container: true,
      checked: on,
      child: InkWell(
        onTap: onTap == null ? null : feelTap(onTap!),
        child: SizedBox(
          height: 46,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: 20, end: 8),
            child: Row(
              children: [
                _Tick(on),
                const SizedBox(width: 13),
                AnimatedOpacity(
                  opacity: on ? 1 : 0.55,
                  duration: AppMotion.of(context, AppMotion.quick),
                  child: HiveGlyph(agent, name: name, size: 20),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: on ? null : scheme.onSurfaceVariant,
                          fontWeight: on ? FontWeight.w600 : null,
                          height: 1.3,
                        ),
                      ),
                      if (about.isNotEmpty)
                        Text(
                          about,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                ?mode,
                if (menu.isNotEmpty) HiveMenu(items: menu, label: '$name ${context.l10n.commonMore}', size: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A cell that is ticked off in the person's colour once it joins.
class _Tick extends StatelessWidget {
  const _Tick(this.on);

  final bool on;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: on ? 1 : 0),
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.glide,
      builder: (context, value, child) => CustomPaint(
        painter: _TickPainter(value, scheme.onSurface.withValues(alpha: 0.1), scheme.primary),
        child: child,
      ),
      child: SizedBox.square(
        dimension: 24,
        child: on ? Center(child: DrawnCheck(size: 13, color: scheme.onPrimary)) : null,
      ),
    );
  }
}

class _TickPainter extends CustomPainter {
  const _TickPainter(this.on, this.off, this.full);

  final double on;
  final Color off;
  final Color full;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.center(Offset.zero), outer = size.width / 2;
    canvas.drawPath(hiveHexagon(middle, outer), Paint()..color = off);
    if (on > 0) canvas.drawPath(hiveHexagon(middle, outer * on), Paint()..color = full);
  }

  @override
  bool shouldRepaint(_TickPainter old) => old.on != on || old.off != off || old.full != full;
}
