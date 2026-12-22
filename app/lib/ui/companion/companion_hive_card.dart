// A room in the hive among her words, or under them on her stage: one line that says how far it
// is and what is going on in it. A tap opens the rest in place (who is in it, going in,
// stopping, watching, asking after it); what waits for the person opens by itself, and a room
// that is done is a line and no more.

import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../companion/companion_hive.dart';
import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_settings_state.dart' show agentModeIsBypass;
import '../../state/hive_state.dart';
import '../chat/model_sheet.dart' show effortLabel;
import '../common/edge_fade.dart';
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart' show DrawnCheck;
import '../common/pressable.dart';
import '../hive/hive_ask.dart';
import '../hive/hive_bits.dart';
import '../hive/hive_tint.dart' show HiveTint;
import '../hive/hive_member_config_sheet.dart';
import '../hive/hive_mode_badge.dart' show hiveModeLabel;
import '../hive/hive_page.dart' show hiveClockProvider;
import '../hive/room_page.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'companion_keys.dart' show CompanionChanging, companionFade;
import 'companion_log_rows.dart' show CompanionLogPane;
import 'companion_talk.dart' show CompanionTalk;

class CompanionHiveCard extends ConsumerStatefulWidget {
  const CompanionHiveCard({super.key, required this.room, this.onStage = false, this.onAskCompanion});

  final String room;

  /// Under her words, where there is little room: at most two things to allow at a time.
  final bool onStage;

  /// Asks her how it is going there.
  final ValueChanged<HiveRoom>? onAskCompanion;

  @override
  ConsumerState<CompanionHiveCard> createState() => _CompanionHiveCardState();
}

class _CompanionHiveCardState extends ConsumerState<CompanionHiveCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final room = widget.room;
    final kept = ref.watch(companionHiveProvider.select((hive) => hive.room(room)));
    final model = ref.watch(hiveProvider), live = model.room(room);
    if (live == null && kept == null) return const SizedBox.shrink();

    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme;
    final quiet = DshColors.of(context).textTertiary;
    final asks = live == null ? const <HiveAskView>[] : hiveAsksOf(model, room: room);
    final held = live != null && model.heldUp(live).isNotEmpty;
    final question = live?.question;
    final yours = question != null || held || asks.isNotEmpty;
    final done = live != null && live.over && !yours;

    final String status;
    if (live == null) {
      final away = !model.devices.any((device) => device.host == kept!.host && device.watch != null);
      status = away ? l10n.companionHiveAway(_apart(l10n, kept!.device)) : '';
    } else if (question != null) {
      status = l10n.companionHiveStateDecide;
    } else if (yours) {
      status = l10n.companionHiveStateApprove;
    } else if (live.view.paused) {
      status = l10n.companionHiveStatePaused;
    } else if (done) {
      status = l10n.companionHiveStateDone;
    } else {
      status = roomStatus(l10n, live, model, ref.read(hiveClockProvider)()).$1;
    }
    final title = live?.view.title ?? kept!.title;
    final tasks = live?.view.tasks.length ?? 0;
    final small = done && !_open && !widget.onStage && !CompanionTalk.of(context);

    final line = Semantics(
      button: live != null,
      expanded: live == null ? null : _open,
      label: l10n.companionHiveCard(title, status),
      excludeSemantics: true,
      onTap: live == null ? null : _toggle,
      child: Pressable(
        key: ValueKey('companion-hive-line-$room'),
        scale: 0.985,
        onTap: live == null ? null : _toggle,
        child: AnimatedPadding(
          duration: AppMotion.of(context, AppMotion.collapse),
          curve: AppMotion.collapseCurve,
          padding: small ? const EdgeInsets.fromLTRB(0, 4, 13, 4) : const EdgeInsets.fromLTRB(11, 10, 13, 10),
          child: Row(
            children: [
              _RoomMark(room: live, kept: kept, model: model, done: done),
              SizedBox(width: small ? 8 : 11),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.38),
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: small
                        ? theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)
                        : theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: CompanionChanging(
                  value: status,
                  fill: true,
                  child: Text(
                    status,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: yours ? scheme.primary : quiet,
                      fontWeight: yours ? FontWeight.w600 : null,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (tasks > 0 && !done)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    '${live!.done}/$tasks',
                    style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: quiet)),
                  ),
                ),
              if (live != null)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: AppMotion.of(context, AppMotion.collapse),
                    curve: AppMotion.collapseCurve,
                    child: Icon(AppIcons.expand, size: 14, color: quiet),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        line,
        if (live != null) ...[
          ExpandReveal(open: question != null, child: question == null ? const SizedBox() : _question(live, question)),
          ExpandReveal(open: asks.isNotEmpty, child: _asks(model, live, asks)),
          ExpandReveal(
            open: _open,
            child: _rest(model, live, watched: kept?.watched ?? false),
          ),
        ],
      ],
    );
    return CompanionLogPane(shown: !small, child: body);
  }

  void _toggle() {
    Feel.tick();
    setState(() => _open = !_open);
  }

  static const _inset = EdgeInsets.fromLTRB(14, 0, 14, 13);

  /// What the room cannot go on without, and the ways to answer it.
  Widget _question(HiveRoom live, RoomTask question) {
    final theme = Theme.of(context);
    final watch = live.source.watch;
    return Padding(
      padding: _inset,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            headlineOf(question.question ?? question.title),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
          if (watch != null && question.options.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in question.options)
                    _Answer(
                      option,
                      onTap: () {
                        Feel.press();
                        unawaited(hiveTry(context, () => watch.answer(widget.room, question.id, option)));
                      },
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _asks(HiveModel model, HiveRoom live, List<HiveAskView> asks) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
    child: Column(
      key: ValueKey('companion-hive-inline-asks-${widget.room}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        for (final ask in widget.onStage ? asks.take(2) : asks)
          HiveAskCard(
            key: ValueKey('companion-hive-ask-${ask.cell}-${ask.id}'),
            ask: ask,
            onAnswer: (ask, {option, text}) => answerHiveAsk(model, ask, option: option, text: text),
            onAllowForRoom: ask.permission ? (ask) => allowHiveAskForRoom(model, ask, room: live) : null,
          ),
      ],
    ),
  );

  /// Who is in it, and what can be done about it.
  Widget _rest(HiveModel model, HiveRoom live, {required bool watched}) {
    final l10n = context.l10n;
    final room = widget.room;
    final watch = live.source.watch;
    final seats = live.view.seats.values.toList();
    final canAdd = watch != null && seats.length < hiveMaxRoomSeats && hiveAddableDevices(model, live).isNotEmpty;
    final busy = live.cells.values.any((id) => model.cells[id]?.busy ?? false);
    final quiet = Theme.of(context).textTheme.labelSmall?.copyWith(color: DshColors.of(context).textTertiary);
    final when = live.last > 0 ? hiveAgo(l10n, live.last, ref.read(hiveClockProvider)()) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (seats.isNotEmpty || canAdd)
          SizedBox(
            height: 34,
            child: HorizontalEdgeFade(
              child: ListView(
                key: ValueKey('companion-hive-members-strip-$room'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  for (final seat in seats)
                    _Member(
                      key: ValueKey('companion-hive-member-${seat.id}'),
                      room: live,
                      seat: seat,
                      cell: model.who(live.cells[seat.id]),
                      onTap: watch == null
                          ? null
                          : () {
                              final cell = model.who(live.cells[seat.id]);
                              if (cell == null || cell.isYou) return;
                              unawaited(
                                showConfigureHiveMemberSheet(context, room: live, model: model, seat: seat, cell: cell),
                              );
                            },
                    ),
                  if (canAdd)
                    Pressable(
                      key: ValueKey('companion-hive-add-member-$room'),
                      semanticLabel: l10n.roomAddMember,
                      onTap: () => unawaited(showAddHiveMemberSheet(context, room: live, model: model)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        child: Icon(AppIcons.add, size: 17, color: Theme.of(context).colorScheme.primary),
                      ),
                    ),
                ],
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 14, 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  children: [
                    _Action(
                      key: ValueKey('companion-hive-action-enter-$room'),
                      label: l10n.companionHiveActionEnter,
                      strong: true,
                      onTap: () => unawaited(Navigator.of(context).push(RoomPage.route(room))),
                    ),
                    if (watch != null && !live.view.paused && busy)
                      _Action(
                        key: ValueKey('companion-hive-action-stop-$room'),
                        label: l10n.companionHiveActionStop,
                        onTap: () => unawaited(hiveTry(context, () => watch.stopRoom(room))),
                      )
                    else if (watch != null && live.view.paused)
                      _Action(
                        key: ValueKey('companion-hive-action-resume-$room'),
                        label: l10n.companionHiveActionResume,
                        strong: true,
                        onTap: () => unawaited(hiveTry(context, () => watch.say(room, l10n.companionHiveResumePrompt))),
                      ),
                    _Action(
                      key: ValueKey('companion-hive-action-watch-$room'),
                      label: watched ? l10n.companionHiveWatchOn : l10n.companionHiveWatchOff,
                      onTap: () => ref.read(companionHiveProvider.notifier).watch(live, model, on: !watched),
                    ),
                    if (widget.onAskCompanion case final ask?)
                      _Action(
                        key: ValueKey('companion-hive-action-report-$room'),
                        label: l10n.companionHiveActionReport,
                        onTap: () => ask(live),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 9),
                child: Text(
                  [live.view.each ? l10n.companionHiveModeEach : l10n.companionHiveModeSplit, ?when].join(' · '),
                  style: quiet,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// How far a room is, round whoever is at it: done in full honey, under way in thin. Once all of
/// it is done, a tick is what is left.
class _RoomMark extends StatelessWidget {
  const _RoomMark({required this.room, required this.kept, required this.model, required this.done});

  final HiveRoom? room;
  final CompanionHiveRoom? kept;
  final HiveModel model;
  final bool done;

  static const _size = 26.0;

  @override
  Widget build(BuildContext context) {
    final colors = DshColors.of(context);
    final room = this.room;
    if (done) {
      return SizedBox(
        width: 16,
        height: 20,
        child: Center(child: DrawnCheck(size: 15, color: colors.success)),
      );
    }
    final seats = room?.view.seats.values ?? const <RoomSeat>[];
    bool at(RoomSeat seat) => model.cells[room!.cells[seat.id]]?.busy ?? false;
    final seat = seats.where(at).firstOrNull ?? seats.firstOrNull;
    final agent = seat?.agent ?? kept?.agents.firstOrNull?.agent;
    final tasks = room?.view.tasks.values ?? const <RoomTask>[];
    final under = tasks.where((task) => task.state == RoomTaskState.doing).length;
    final total = math.max(1, tasks.length);
    final duration = AppMotion.of(context, AppMotion.slow);
    return SizedBox.square(
      dimension: _size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (agent != null)
            AnimatedSwitcher(
              duration: AppMotion.of(context, AppMotion.standard),
              transitionBuilder: companionFade,
              child: Opacity(
                key: ValueKey(seat?.id ?? agent),
                opacity: room == null ? 0.5 : 1,
                child: HiveMark(agent, name: seat == null ? '' : hiveSeatName(seat), size: 15),
              ),
            ),
          Positioned.fill(
            child: TweenAnimationBuilder<Offset>(
              tween: Tween(end: Offset((room?.done ?? 0) / total, ((room?.done ?? 0) + under) / total)),
              duration: duration,
              curve: AppMotion.glide,
              builder: (context, share, _) => CustomPaint(
                painter: _RingPainter(
                  done: share.dx,
                  under: share.dy,
                  honey: HiveTint.of(context).honey,
                  rest: colors.textTertiary.withValues(alpha: 0.24),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.done, required this.under, required this.honey, required this.rest});

  final double done;
  final double under;
  final Color honey;
  final Color rest;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1);
    Paint stroke(Color color) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..color = color;
    void arc(double share, Color color) {
      if (share > 0) canvas.drawArc(rect, -math.pi / 2, share * 2 * math.pi, false, stroke(color));
    }

    arc(1, rest);
    arc(under, honey.withValues(alpha: 0.36));
    arc(done, honey);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.done != done || old.under != under || old.honey != honey || old.rest != rest;
}

/// One way to answer what waits for the person.
class _Answer extends StatelessWidget {
  const _Answer(this.label, {required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Pressable(
      semanticLabel: label,
      onTap: onTap,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: scheme.primary.withValues(alpha: 0.13), shape: const StadiumBorder()),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 8),
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({super.key, required this.label, required this.onTap, this.strong = false});

  final String label;
  final bool strong;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Pressable(
      semanticLabel: label,
      onTap: () {
        Feel.tick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
        child: Text(
          label,
          style: theme.textTheme.labelLarge?.copyWith(
            color: strong ? scheme.primary : scheme.onSurfaceVariant,
            fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

/// Someone in the room: their mark, name and model, and a dot for whether they are at it.
class _Member extends StatelessWidget {
  const _Member({super.key, required this.room, required this.seat, required this.cell, this.onTap});

  final HiveRoom room;
  final RoomSeat seat;
  final HiveCell? cell;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    final name = hiveSeatName(seat);
    final effort = hiveSeatEffectiveEffort(room, seat, cell) ?? '';
    final mode = hiveSeatEffectiveMode(room, seat, cell);
    final meta = [
      hiveShortModelLabel(hiveSeatEffectiveModel(room, seat, cell)),
      if (effort.isNotEmpty) effortLabel(effort),
    ].where((part) => part.isNotEmpty).join(' · ');
    final away = cell == null || cell!.device < 0;
    final dot = cell?.waiting ?? false
        ? colors.warning
        : cell?.busy ?? false
        ? HiveTint.of(context).honey
        : null;
    final small = theme.textTheme.labelSmall;
    return Pressable(
      semanticLabel: l10n.roomSeatConfigureTitle(name),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Row(
          spacing: 6,
          children: [
            HiveMark(seat.agent, name: name, size: 17),
            Text(
              name,
              style: theme.textTheme.bodySmall?.copyWith(
                color: away ? colors.textTertiary : theme.colorScheme.onSurface,
              ),
            ),
            if (dot != null)
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
            if (meta.isNotEmpty) Text(meta, style: small?.copyWith(color: colors.textTertiary)),
            if (agentModeIsBypass(mode)) Text(hiveModeLabel(l10n, mode), style: small?.copyWith(color: colors.warning)),
          ],
        ),
      ),
    );
  }
}

/// A name in Latin letters stands apart from the Chinese around it.
String _apart(L10n l10n, String name) =>
    l10n.localeName.startsWith('zh') && RegExp(r'^[ -~]+$').hasMatch(name) ? '$name ' : name;
