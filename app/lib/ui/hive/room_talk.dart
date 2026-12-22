// What is said and done in a room, from the oldest down to now. It keeps to the last line
// while the person is there; read further up, it stays where it is, and a key counts what
// came since and leads back.

import 'dart:async';

import 'package:flutter/material.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../../state/hive_talk_style.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_items.dart';
import 'hive_tint.dart';
import 'room_entries.dart';
import 'room_rows.dart';
import 'room_slack.dart';

class RoomTalk extends StatefulWidget {
  const RoomTalk({
    super.key,
    required this.room,
    required this.model,
    required this.now,
    required this.style,
    required this.onEnter,
  });

  final HiveRoom room;
  final HiveModel model;
  final int now;
  final HiveTalkStyle style;

  /// Into the conversation of whoever said it.
  final ValueChanged<HiveCell> onEnter;

  @override
  State<RoomTalk> createState() => _RoomTalkState();
}

class _RoomTalkState extends State<RoomTalk> {
  final _scroll = ScrollController(), _now = GlobalKey(), _slack = RoomSlack();

  /// Those up to here are laid from the bottom up. What comes while the person reads further up
  /// goes below that and moves nothing; back at the last line it is all one again.
  late int _settled;

  /// What was there before the page opened does not come in.
  final _old = <String>{};
  late List<RoomEntry> _entries;
  bool _away = false;

  @override
  void initState() {
    super.initState();
    _entries = roomEntries(widget.room, widget.model.events);
    _settled = _entries.length;
    _old.addAll(_entries.map((entry) => entry.id));
    _scroll.addListener(_scrolled);
  }

  @override
  void didUpdateWidget(RoomTalk old) {
    super.didUpdateWidget(old);
    final before = _entries.length;
    _entries = roomEntries(widget.room, widget.model.events);
    if (_settled > _entries.length || !_away && _settled == before) _settled = _entries.length;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scrolled() {
    final position = _scroll.position, up = position.pixels - position.minScrollExtent;
    // Further off than a line: the person is reading.
    final away = _away ? up > 8 : up > 72;
    if (away == _away) return;
    setState(() => _away = away);
  }

  /// Back at the last line and at rest: what came meanwhile joins the rest, with nothing to be
  /// seen of it.
  void _settle() {
    if (!mounted || _away || _settled == _entries.length) return;
    final position = _scroll.position, up = position.pixels - position.minScrollExtent;
    position.correctPixels(up);
    setState(() => _settled = _entries.length);
  }

  void _toNow() {
    Feel.tap();
    final time = AppMotion.of(context, AppMotion.slow), to = _scroll.position.minScrollExtent;
    if (time == Duration.zero) return _scroll.jumpTo(to);
    // From far away only the last stretch is seen to go by.
    if (_scroll.position.pixels - to > 2400) _scroll.jumpTo(to + 2400);
    unawaited(_scroll.animateTo(to, duration: time, curve: AppMotion.glide));
  }

  Widget _row(int at) {
    final entry = _entries[at], first = at == 0, fresh = _old.add(entry.id);
    final you = entry is RoomAnswered || entry is RoomSaid && entry.event.from == HiveCell.you;
    final parted = roomParts(first ? null : _entries[at - 1], entry, widget.style);
    return HiveComing(
      key: ValueKey(entry.id),
      still: !fresh || _away,
      // Out of the side of whoever it is from.
      from: you ? AlignmentDirectional.topEnd : AlignmentDirectional.topStart,
      child: Padding(
        padding: EdgeInsets.only(top: first ? 0 : roomGap(entry, widget.style)),
        child: RoomRow(
          entry: entry,
          room: widget.room,
          model: widget.model,
          now: widget.now,
          fresh: fresh && !_away,
          style: widget.style,
          parted: parted,
          timed: roomTimed(context.l10n, first ? null : _entries[at - 1], entry, widget.now),
          onEnter: widget.onEnter,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries, settled = _settled, since = entries.length - settled;
    final unread = entries
        .skip(settled)
        .where(
          (entry) =>
              entry is RoomFinished || entry is RoomAsked || entry is RoomSaid && entry.event.from != HiveCell.you,
        )
        .length;
    Widget list(int count, int Function(int index) at) => SliverList(
      delegate: SliverChildBuilderDelegate(
        (context, index) => _row(at(index)),
        childCount: count,
        findChildIndexCallback: (key) {
          final found = entries.indexWhere((entry) => ValueKey(entry.id) == key);
          if (found < 0) return null;
          for (final index in [settled - 1 - found, found - settled]) {
            if (index >= 0 && index < count && at(index) == found) return index;
          }
          return null;
        },
      ),
    );
    return Stack(
      children: [
        HiveFade(
          top: 26,
          bottom: 14,
          child: NotificationListener<ScrollEndNotification>(
            onNotification: (_) {
              if (settled < entries.length) WidgetsBinding.instance.addPostFrameCallback((_) => _settle());
              return false;
            },
            child: CustomScrollView(
              controller: _scroll,
              reverse: true,
              center: _now,
              physics: AppMotion.scrollPhysics(context),
              slivers: [
                // What came while the person was reading further up, the newest at the very end.
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(18, 0, 18, since > 0 ? 14 : 0),
                  sliver: list(since, (index) => settled + index),
                ),
                RoomSlackFoot(_slack, key: _now),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(18, 0, 18, since > 0 ? 0 : 14),
                  sliver: list(settled, (index) => settled - 1 - index),
                ),
                RoomSlackHead(_slack, extent: 26),
              ],
            ),
          ),
        ),
        PositionedDirectional(
          end: 14,
          bottom: 12,
          child: _ToNow(shown: _away, unread: unread, onTap: _toNow),
        ),
      ],
    );
  }
}

/// The way back to the last line, and how much came since.
class _ToNow extends StatelessWidget {
  const _ToNow({required this.shown, required this.unread, required this.onTap});

  final bool shown;
  final int unread;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, tint = HiveTint.of(context), news = unread > 0;
    final ink = news ? scheme.onPrimary : scheme.onSurfaceVariant;
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: AppMotion.of(context, AppMotion.quick),
        child: AnimatedScale(
          scale: shown ? 1 : 0.8,
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.glide,
          child: Pressable(
            onTap: onTap,
            semanticLabel: context.l10n.roomLatest,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.standard),
              curve: AppMotion.std,
              height: 38,
              padding: EdgeInsets.symmetric(horizontal: news ? 14 : 12),
              decoration: ShapeDecoration(
                color: news ? scheme.primary : tint.solid,
                shape: const StadiumBorder(),
                shadows: tint.lift(solid: true),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 7,
                children: [
                  if (news)
                    RollingCount(
                      unread > 99 ? '99+' : '$unread',
                      style: AppType.tabular(
                        theme.textTheme.labelLarge!.copyWith(color: ink, fontWeight: FontWeight.w600),
                      ),
                    ),
                  Icon(AppIcons.scrollToBottom, size: 15, color: ink),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
