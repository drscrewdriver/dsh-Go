// What an agent waits for the person to decide, shown where the person is: on the hive
// page, in the room, in the agent's panel. A permission is given or refused with one tap;
// a question is answered with one of its choices or in the person's own words. Without
// this the work stands still unseen, in a conversation nobody has open.
//
// ```
//   ╭ ◉ Codex  等你允许                     登录重构 · 书房电脑 › ╮
//   │   运行命令                                                │
//   │ ▏flutter test test/auth                                   │
//   ╰ (⋯)  (      拒绝      )  (            允许            )   ╯
// ```

import 'dart:async';

import 'package:dsh_client/dsh_client.dart' show HiveAsk;
import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../chat/widgets/approval_card.dart' show formatAllowAlwaysLabel;
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../common/risk_notice.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_comb.dart';
import 'hive_items.dart';

typedef HiveAskOption = ({String id, String label, String kind});

/// One ask as a page shows it: who, where, what, and what can be answered.
@immutable
class HiveAskView {
  const HiveAskView({
    required this.id,
    required this.cell,
    required this.agent,
    required this.name,
    required this.where,
    required this.permission,
    required this.title,
    this.text,
    this.options = const [],
    this.free = false,
  });

  /// The request's id, unique with [cell].
  final String id;
  final String cell;
  final String agent;
  final String name;

  /// The room and the device it works on, as the person calls them.
  final String where;

  /// A permission; else a question.
  final bool permission;
  final String title;
  final String? text;
  final List<HiveAskOption> options;

  /// A question that also takes the person's own words.
  final bool free;
}

/// What waits for the person in [model], newest device first: all of it, or only what [room]'s
/// members or one [cell] ask.
List<HiveAskView> hiveAsksOf(HiveModel model, {String? room, String? cell}) => [
  for (final each in model.cells.values)
    if ((room == null || each.room == room) && (cell == null || each.id == cell))
      for (final ask in each.asks)
        HiveAskView(
          id: ask.id,
          cell: each.id,
          agent: each.agent,
          name: each.name,
          // What the place it is shown in says already is left out.
          where: [
            if (room == null && cell == null) ?model.room(each.room)?.view.title,
            if (model.devices.length > 1 && cell == null && (room == null || (model.room(room)?.spread ?? true)))
              model.devices[each.device].name,
          ].join(' · '),
          permission: ask.kind == 'permission',
          title: ask.title,
          text: ask.text,
          options: ask.options,
          free: ask.free,
        ),
];

/// Sends an answer to the Host the asking agent is on.
Future<bool> answerHiveAsk(HiveModel model, HiveAskView ask, {String? option, String? text}) async {
  final cell = model.cells[ask.cell], watch = cell == null ? null : model.devices[cell.device].watch;
  final session = cell?.session;
  if (watch == null || session == null) return false;
  await watch.answerAsk(session, ask.id, option: option, text: text);
  return true;
}

/// Escalates the asking cell to bypass mode for its room (or standalone live session).
Future<bool> allowHiveAskForRoom(HiveModel model, HiveAskView ask, {HiveRoom? room}) async {
  final cell = model.cells[ask.cell];
  if (cell == null || cell.device < 0 || cell.device >= model.devices.length) return false;
  final source = model.devices[cell.device];
  final rawAsk = cell.asks.where((each) => each.id == ask.id).firstOrNull;
  if (rawAsk == null) return false;
  final targetRoom =
      room ?? model.room(cell.room) ?? model.rooms.where((r) => r.cells.containsValue(cell.id)).firstOrNull;
  await allowHiveCellForRoom(targetRoom, source, cell, rawAsk);
  return true;
}

/// Approves all pending permission asks in [asks] once (questions are skipped).
Future<bool> approveAllHiveAskViewsOnce(HiveModel model, List<HiveAskView> asks) async {
  final items = <({HiveSource source, HiveCell cell, HiveAsk ask})>[];
  for (final view in asks) {
    if (!view.permission) continue;
    final cell = model.cells[view.cell];
    if (cell == null || cell.device < 0 || cell.device >= model.devices.length) continue;
    final raw = cell.asks.where((each) => each.id == view.id).firstOrNull;
    if (raw == null) continue;
    items.add((source: model.devices[cell.device], cell: cell, ask: raw));
  }
  if (items.isEmpty) return false;
  await approveAllHiveAsksOnce(items);
  return true;
}

/// True when the Host took it.
typedef HiveAnswer = Future<bool> Function(HiveAskView ask, {String? option, String? text});

/// True when the room/session bypass escalation succeeded.
typedef HiveAllowForRoom = Future<bool> Function(HiveAskView ask);

/// True when batch `allow-once` for pending permission asks succeeded.
typedef HiveApproveAllOnce = Future<bool> Function(List<HiveAskView> permissionAsks);

/// Everything that waits for the person, the most recent first; nothing at all when
/// nothing waits. More than [shown] fold behind a toggle that opens/collapses them.
class HiveAsks extends StatefulWidget {
  const HiveAsks({
    super.key,
    required this.asks,
    required this.onAnswer,
    this.onAllowForRoom,
    this.onApproveAllOnce,
    this.onOpen,
    this.shown = 2,
    this.padding = EdgeInsets.zero,
    this.titled = true,
    this.bare = false,
    this.also = const [],
  });

  final List<HiveAskView> asks;

  /// Other cards that wait, after these and counted with them.
  final List<HiveItem> also;
  final HiveAnswer onAnswer;

  /// One-tap bypass escalation for the asking member in its room.
  final HiveAllowForRoom? onAllowForRoom;

  /// Batch `allow-once` across all pending permission asks when >= 2 wait.
  final HiveApproveAllOnce? onApproveAllOnce;

  /// Into the conversation of the one that asks.
  final ValueChanged<HiveAskView>? onOpen;
  final int shown;
  final EdgeInsetsGeometry padding;

  /// With 「等你决定」 above; a place that says so itself goes without.
  final bool titled;

  /// In a pane that says who it is already: what is asked and the answers alone.
  final bool bare;

  @override
  State<HiveAsks> createState() => _HiveAsksState();
}

class _HiveAsksState extends State<HiveAsks> {
  bool _all = false;
  bool _approvingAll = false;

  Future<void> _approveAll(List<HiveAskView> permissionAsks) async {
    final batch = widget.onApproveAllOnce;
    if (_approvingAll || batch == null || permissionAsks.isEmpty) return;
    setState(() => _approvingAll = true);
    var ok = false;
    try {
      ok = await batch(permissionAsks);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _approvingAll = false);
    if (ok) Feel.tap();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), asks = widget.asks;
    final permissionAsks = [
      for (final ask in asks)
        if (ask.permission) ask,
    ];
    final showBatch = widget.onApproveAllOnce != null && permissionAsks.length >= 2;
    final more = asks.length - widget.shown;
    final listed = _all || more <= 0 ? asks : asks.take(widget.shown).toList();
    return ExpandReveal(
      open: asks.isNotEmpty || widget.also.isNotEmpty,
      // The cards stand off the page; a clip would cut their shade.
      clipWhenOpen: false,
      child: Padding(
        padding: widget.padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.titled || showBatch)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Row(
                  spacing: 8,
                  children: [
                    if (widget.titled)
                      Expanded(
                        child: Row(
                          spacing: 6,
                          children: [
                            Flexible(
                              child: Text(
                                l10n.hiveAsksTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary),
                              ),
                            ),
                            if (asks.length + widget.also.length > 1)
                              Text(
                                '${asks.length + widget.also.length}',
                                style: AppType.tabular(
                                  theme.textTheme.labelMedium!.copyWith(color: DshColors.of(context).textTertiary),
                                ),
                              ),
                          ],
                        ),
                      )
                    else
                      const Spacer(),
                    if (showBatch)
                      TextButton(
                        key: const ValueKey('hive-asks-approve-all'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          textStyle: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        onPressed: _approvingAll ? null : () => unawaited(_approveAll(permissionAsks)),
                        child: _approvingAll
                            ? QuietArc(size: 13, color: theme.colorScheme.primary)
                            : Text(l10n.hiveAsksApproveAllOnce(permissionAsks.length)),
                      ),
                  ],
                ),
              ),
            HiveItems(
              gap: 8,
              items: [
                for (final ask in listed)
                  (
                    id: '${ask.cell} ${ask.id}',
                    child: HiveAskCard(
                      ask: ask,
                      bare: widget.bare,
                      onAnswer: widget.onAnswer,
                      onAllowForRoom: ask.permission ? widget.onAllowForRoom : null,
                      onOpen: widget.onOpen == null ? null : () => widget.onOpen!(ask),
                    ),
                  ),
                ...widget.also,
              ],
            ),
            if (more > 0)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('hive-asks-toggle-more'),
                  onPressed: () {
                    Feel.tick();
                    setState(() => _all = !_all);
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Text(_all ? l10n.roomLess : l10n.hiveAsksMore(more)),
                      Icon(_all ? AppIcons.collapse : AppIcons.expand, size: 12),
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

class HiveAskCard extends StatefulWidget {
  const HiveAskCard({
    super.key,
    required this.ask,
    required this.onAnswer,
    this.onAllowForRoom,
    this.onOpen,
    this.bare = false,
  });

  final HiveAskView ask;
  final bool bare;
  final HiveAnswer onAnswer;
  final HiveAllowForRoom? onAllowForRoom;
  final VoidCallback? onOpen;

  @override
  State<HiveAskCard> createState() => _HiveAskCardState();
}

class _HiveAskCardState extends State<HiveAskCard> {
  static const _roomBypassSending = '__room_bypass__';

  /// The option being sent; '' for the person's own words; [_roomBypassSending] for room bypass.
  String? _sending;
  bool _failed = false;

  /// What goes beyond once and no is a step away: allowing for good, and why not.
  bool _more = false;
  bool _rejecting = false;

  Future<bool> _answer({String? option, String? text}) async {
    if (_sending != null) return false;
    setState(() {
      _sending = option ?? '';
      _failed = false;
    });
    var taken = false;
    try {
      taken = await widget.onAnswer(widget.ask, option: option, text: text);
    } catch (_) {
      // Said below: the card stays to be answered again.
    }
    if (!mounted) return taken;
    setState(() {
      _sending = null;
      _failed = !taken;
      if (taken) _rejecting = false;
    });
    if (taken) Feel.tap();
    return taken;
  }

  Future<void> _allowForRoom() async {
    final allowForRoom = widget.onAllowForRoom;
    if (_sending != null || allowForRoom == null) return;
    Feel.tap();
    if (!await confirmRisk(context, RiskNotices.allowForRoom(widget.ask.name)) || !mounted) return;
    setState(() {
      _sending = _roomBypassSending;
      _failed = false;
    });
    var taken = false;
    try {
      taken = await allowForRoom(widget.ask);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _sending = null;
      _failed = !taken;
    });
    if (taken) Feel.tap();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final ask = widget.ask, busy = _sending != null;
    HiveAskOption? first(String kind) => ask.options.where((option) => option.kind.startsWith(kind)).firstOrNull;
    final once =
        ask.options.where((option) => option.kind == 'allow-once' || option.kind == 'allow_once').firstOrNull ??
        first('allow');
    final always = ask.options
        .where((option) => option.kind == 'allow-always' || option.kind == 'allow_always')
        .firstOrNull;
    final reject = first('reject');
    // Whatever a backend offers beyond those three stays reachable.
    final others = ask.permission
        ? [
            for (final option in ask.options)
              if (option != once && option != always && option != reject) option,
          ]
        : ask.options;
    final beyond = ask.permission && (always != null || widget.onAllowForRoom != null || reject != null);
    return Semantics(
      container: true,
      label: '${ask.name}，${ask.permission ? l10n.hiveAskWantsLeave : l10n.hiveAskAsksYou}，${ask.title}',
      child: _Ground(
        bare: widget.bare,
        child: Padding(
          padding: widget.bare ? EdgeInsets.zero : const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.bare) ...[
                HiveAskHead(
                  agent: ask.agent,
                  name: ask.name,
                  asks: ask.permission ? l10n.hiveAskWantsLeave : l10n.hiveAskAsksYou,
                  where: ask.where,
                  onOpen: widget.onOpen,
                  open: l10n.hiveOpenChat,
                ),
                const SizedBox(height: 10),
              ],
              Text(
                ask.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: ask.permission
                    ? theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)
                    : theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (ask.text case final text? when text.isNotEmpty) ...[
                const SizedBox(height: 6),
                if (ask.permission)
                  // What exactly it would do, as it would be typed.
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: scheme.onSurface.withValues(alpha: 0.045),
                      shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusSm),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(11, 9, 11, 10),
                      child: Text(
                        text,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.mono(size: 12.5, color: scheme.onSurface),
                      ),
                    ),
                  )
                else
                  Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
              ],
              if (others.isNotEmpty) ...[
                const SizedBox(height: 12),
                HiveChoices(
                  options: [for (final option in others) option.label],
                  sending: others.indexWhere((option) => option.id == _sending),
                  onPick: (index) => unawaited(_answer(option: others[index].id)),
                ),
              ],
              if (!ask.permission && ask.free) ...[
                const SizedBox(height: 10),
                HiveInput(
                  hint: l10n.hiveAskOwnWords,
                  onSend: (text) => _answer(text: text),
                ),
              ],
              if (ask.permission && (once != null || beyond)) ...[
                const SizedBox(height: 12),
                Row(
                  spacing: 8,
                  children: [
                    if (beyond)
                      _MoreKey(
                        open: _more,
                        onTap: busy
                            ? null
                            : () {
                                Feel.tick();
                                setState(() {
                                  _more = !_more;
                                  if (!_more) _rejecting = false;
                                });
                              },
                      ),
                    if (reject case final reject?)
                      Expanded(
                        flex: 2,
                        child: _AnswerKey(
                          label: l10n.hiveAskDeny,
                          sending: _sending == reject.id && !_rejecting,
                          onTap: busy ? null : () => unawaited(_answer(option: reject.id)),
                        ),
                      ),
                    if (once case final once?)
                      Expanded(
                        flex: 3,
                        child: _AnswerKey(
                          label: l10n.hiveAskAllow,
                          chief: true,
                          sending: _sending == once.id,
                          onTap: busy ? null : () => unawaited(_answer(option: once.id)),
                        ),
                      ),
                  ],
                ),
                ExpandReveal(
                  open: _more,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (always case final always?)
                          _MoreRow(
                            key: const ValueKey('hive-ask-always'),
                            icon: AppIcons.done,
                            label: formatAllowAlwaysLabel(l10n, always.label),
                            sending: _sending == always.id,
                            onTap: busy ? null : () => unawaited(_answer(option: always.id)),
                          ),
                        if (widget.onAllowForRoom != null)
                          _MoreRow(
                            key: const ValueKey('hive-ask-allow-room'),
                            icon: AppIcons.autoApprove,
                            label: l10n.hiveAskAllowForRoom(ask.name),
                            color: colors.warning,
                            sending: _sending == _roomBypassSending,
                            onTap: busy ? null : () => unawaited(_allowForRoom()),
                          ),
                        if (reject case final reject?) ...[
                          _MoreRow(
                            key: const ValueKey('hive-ask-reject-reason'),
                            icon: AppIcons.edit,
                            label: l10n.hiveAskRejectWithReason,
                            on: _rejecting,
                            onTap: busy
                                ? null
                                : () {
                                    Feel.tick();
                                    setState(() => _rejecting = !_rejecting);
                                  },
                          ),
                          ExpandReveal(
                            open: _rejecting,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: HiveInput(
                                hint: l10n.hiveAskRejectReasonHint,
                                onSend: (text) => _answer(option: reject.id, text: text),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
              ExpandReveal(
                open: _failed,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(l10n.hiveAskFailed, style: theme.textTheme.bodySmall?.copyWith(color: colors.warning)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Ground extends StatelessWidget {
  const _Ground({required this.bare, required this.child});

  final bool bare;
  final Widget child;

  @override
  Widget build(BuildContext context) => bare ? child : HivePane(solid: true, child: child);
}

/// Who wants what of the person, and about what: the first line of a card that waits.
class HiveAskHead extends StatelessWidget {
  const HiveAskHead({
    super.key,
    required this.agent,
    required this.name,
    required this.asks,
    required this.where,
    required this.open,
    this.onOpen,
  });

  final String agent;
  final String name;
  final String asks;
  final String where;

  /// Where [onOpen] leads, in words.
  final String open;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    return Row(
      spacing: 9,
      children: [
        HiveComb(agent: agent, name: name, waiting: true, size: 30),
        // Who and what comes whole; where it is gives way.
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(
                  text: '  $asks',
                  style: TextStyle(color: scheme.primary),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium,
          ),
        ),
        Expanded(
          child: Text(
            where,
            maxLines: 1,
            textAlign: TextAlign.end,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(color: colors.textTertiary),
          ),
        ),
        if (onOpen != null)
          IconButton(
            tooltip: open,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            iconSize: 13,
            onPressed: onOpen,
            icon: Icon(AppIcons.disclosure, color: colors.textTertiary),
          ),
      ],
    );
  }
}

/// Answers of equal weight, a key each.
class HiveChoices extends StatelessWidget {
  const HiveChoices({super.key, required this.options, required this.onPick, this.sending = -1, this.last});

  final List<String> options;
  final ValueChanged<int> onPick;

  /// The one on its way; -1: none.
  final int sending;

  /// After them, something that is no answer yet.
  final Widget? last;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final (index, option) in options.indexed)
        AnimatedOpacity(
          opacity: sending >= 0 && sending != index ? 0.45 : 1,
          duration: AppMotion.of(context, AppMotion.quick),
          child: HiveKey(label: option, height: 38, on: true, onTap: () => onPick(index)),
        ),
      ?last,
    ],
  );
}

/// Yes, or no: as wide as its weight.
class _AnswerKey extends StatelessWidget {
  const _AnswerKey({required this.label, required this.onTap, this.chief = false, this.sending = false});

  final String label;
  final VoidCallback? onTap;
  final bool chief;
  final bool sending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, ink = chief ? scheme.onPrimary : scheme.onSurface;
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: Pressable(
        child: Material(
          color: chief ? scheme.primary : scheme.onSurface.withValues(alpha: 0.065),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Center(
                child: sending
                    ? QuietArc(size: 15, color: ink)
                    : Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: ink,
                          fontWeight: chief ? FontWeight.w600 : null,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreKey extends StatelessWidget {
  const _MoreKey({required this.open, required this.onTap});

  final bool open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      key: const ValueKey('hive-ask-more'),
      tooltip: context.l10n.commonMore,
      constraints: const BoxConstraints.tightFor(width: 42, height: 42),
      padding: EdgeInsets.zero,
      iconSize: 17,
      style: IconButton.styleFrom(backgroundColor: scheme.onSurface.withValues(alpha: 0.065)),
      onPressed: onTap,
      icon: AnimatedRotation(
        turns: open ? 0.5 : 0,
        duration: AppMotion.of(context, AppMotion.collapse),
        curve: AppMotion.collapseCurve,
        child: Icon(AppIcons.expand, color: scheme.onSurfaceVariant),
      ),
    );
  }
}

class _MoreRow extends StatelessWidget {
  const _MoreRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.on = false,
    this.sending = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final bool on;
  final bool sending;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, ink = on ? scheme.primary : color ?? scheme.onSurface;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppShape.radiusSm,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13),
            child: Row(
              spacing: 11,
              children: [
                SizedBox.square(
                  dimension: 16,
                  child: sending
                      ? QuietArc(size: 15, color: ink)
                      : Icon(icon, size: 16, color: ink.withValues(alpha: 0.8)),
                ),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: ink),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
