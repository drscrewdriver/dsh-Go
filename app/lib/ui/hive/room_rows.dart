// The lines of a room's talk. Over what an agent says stands who speaks to whom; to everybody
// goes without saying. What the person says is a block of their colour. A task done is a cell
// that fills, with what it made folded under it; whatever else happened is said small.
//
// Down the page all marks stand in one column and all words in another, and a line runs from a
// question to its answer:
//
// ```
//   ◉  Codex 问 Claude
//   │  只看 lib/auth 就够吗？
//   ✳  Claude 回复 Codex
//      ◉ 只看 lib/auth 就够吗？
//      够，别的地方没调用它。
//                          19 分钟前
//   ⬢  找出重复提交                       ▬▭▭▭▭ 1/5
//      ◉ Codex 已完成 · 14 分钟 · 4 个文件 ⌄
//      找到了：连点两次会发出两个请求。
//      看原文 · 197 字 ⌄
//                      ( 好，先发测试版。 )
// ```
//
// In bubbles what is answered, and whose it is, is set in the head of the bubble:
//
// ```
//   ✳ Claude  45 分钟前
//   (  [ ◉ Codex              ] )
//   (  [ 只看 lib/auth 就够吗？ ] )
//   (  够，别的地方没调用它。    )
// ```

import 'dart:async';
import 'dart:math';

import 'package:dsh_client/dsh_client.dart' show RoomFile, headlineOf;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../../state/hive_talk_style.dart';
import '../chat/render/markdown_body.dart';
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart';
import '../common/pressable.dart';
import '../common/sliding_number.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_bits.dart';
import 'hive_files.dart';
import 'hive_layout.dart' show hiveHexagon;
import 'hive_tint.dart';
import 'room_entries.dart';
import 'room_live.dart' show roomSpan;
import 'room_made.dart';

/// The column the marks stand in, and the air between it and the words.
const _mark = 28.0, _markGap = 10.0;

/// The air over [entry].
double roomGap(RoomEntry entry, HiveTalkStyle style) {
  final bubbles = style == HiveTalkStyle.bubbles;
  return switch (entry) {
    RoomSaid(settles: true) => bubbles ? 12 : 7,
    RoomSaid(goesOn: true) || RoomAsked(goesOn: true) => bubbles ? 5 : 10,
    RoomSaid(under: true) => _railGap,
    RoomNote() => 12,
    _ => bubbles ? 18 : _apart,
  };
}

/// Between a question and its answer, for the line to run through; and between two that have
/// nothing to do with each other.
const _railGap = 14.0, _apart = 26.0;

/// Whether a hairline parts [entry] from the one [before] it: down the page, where somebody
/// else begins on something of their own. A pause and the person's block part well enough.
bool roomParts(RoomEntry? before, RoomEntry entry, HiveTalkStyle style) {
  if (style == HiveTalkStyle.bubbles || before == null || before is RoomPause || before is RoomAnswered) return false;
  if (before is RoomSaid && before.event.from == HiveCell.you) return false;
  return switch (entry) {
    RoomSaid(:final event, :final goesOn, :final under) => event.from != HiveCell.you && !goesOn && !under,
    RoomAsked(:final goesOn) => !goesOn,
    RoomFinished() => true,
    _ => false,
  };
}

/// Whether [entry] says when it was: what comes right after a pause, or in the same minute as
/// what is above it, need not.
bool roomTimed(L10n l10n, RoomEntry? before, RoomEntry entry, int now) {
  int? of(RoomEntry? entry) => switch (entry) {
    RoomPause(:final time) => time,
    RoomSaid(:final event) || RoomAsked(:final event) => event.time,
    _ => null,
  };
  final time = of(entry), above = of(before);
  return time != null && (above == null || hiveAgo(l10n, time, now) != hiveAgo(l10n, above, now));
}

/// What [seat] is called in the room, which may be before it ever spoke.
String roomCellName(HiveRoom room, HiveCell? cell) {
  if (cell == null) return '';
  final id = room.cells.entries.where((each) => each.key != HiveCell.you && each.value == cell.id).firstOrNull?.key;
  final seat = id == null ? null : room.view.seats[id];
  return seat != null ? hiveSeatName(seat) : cell.name;
}

class RoomRow extends StatelessWidget {
  const RoomRow({
    super.key,
    required this.entry,
    required this.room,
    required this.model,
    required this.now,
    required this.fresh,
    required this.style,
    this.parted = false,
    this.timed = false,
    required this.onEnter,
  });

  final RoomEntry entry;
  final HiveRoom room;
  final HiveModel model;
  final int now;

  /// It just happened: what there is to it plays, once.
  final bool fresh;
  final HiveTalkStyle style;
  final ValueChanged<HiveCell> onEnter;

  /// A hairline stands in the air over it ([roomParts]).
  final bool parted;

  /// When it was said has not been told by what is above it.
  final bool timed;

  bool get bubbles => style == HiveTalkStyle.bubbles;

  @override
  Widget build(BuildContext context) {
    final row = _row(context);
    if (!parted) return row;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        row,
        PositionedDirectional(
          top: -_apart / 2,
          start: _mark + _markGap,
          end: 0,
          child: SizedBox(
            height: 0.8,
            child: ColoredBox(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.09)),
          ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context) => switch (entry) {
    RoomPause(:final time) => _Pause(hiveAgo(context.l10n, time, now)),
    final RoomSaid said when said.event.from == HiveCell.you => _Mine(said: said, room: room, bubbles: bubbles),
    final RoomSaid said => _Theirs(said: said, row: this),
    RoomAsked(:final event, :final goesOn) => _Spoken(
      row: this,
      event: event,
      asks: true,
      head: !goesOn,
      child: Text(
        event.headline,
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.45),
      ),
    ),
    RoomAnswered(:final text) => _Block(text: text, bubbles: bubbles),
    final RoomFinished done when bubbles => DecoratedBox(
      decoration: ShapeDecoration(
        color: HiveTint.of(context).plate,
        shape: const RoundedSuperellipseBorder(borderRadius: AppShape.radiusLg),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 11, 14, 11),
        child: _Finished(done: done, room: room, model: model, fresh: fresh),
      ),
    ),
    final RoomFinished done => _Finished(done: done, room: room, model: model, fresh: fresh),
    RoomNote(:final event) => _Note(event: event, room: room, model: model, centred: bubbles),
  };
}

class _Pause extends StatelessWidget {
  const _Pause(this.time);

  final String time;

  @override
  Widget build(BuildContext context) => Text(
    time,
    textAlign: TextAlign.center,
    style: AppType.tabular(Theme.of(context).textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary)),
  );
}

void _copy(BuildContext context, String text) {
  Feel.press();
  unawaited(Clipboard.setData(ClipboardData(text: text)));
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(context.l10n.commonCopied)));
}

List<RoomFile> _filesOf(HiveRoom room, HiveEvent event) =>
    room.view.records.where((record) => record.id == event.id).firstOrNull?.files ?? const [];

/// The person's own words.
class _Mine extends StatelessWidget {
  const _Mine({required this.said, required this.room, required this.bubbles});

  final RoomSaid said;
  final HiveRoom room;
  final bool bubbles;

  @override
  Widget build(BuildContext context) {
    final event = said.event, files = _filesOf(room, event);
    final to = room.cells.entries.where((each) => each.value == event.to.firstOrNull).firstOrNull?.key;
    final seat = event.all ? null : room.view.seats[to];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 6,
      children: [
        _Block(
          text: event.text,
          bubbles: bubbles,
          lead: seat == null ? null : _To(agent: seat.agent, name: hiveSeatName(seat)),
        ),
        if (files.isNotEmpty) HiveSaidFiles(room: room.id, files: files, watch: room.source.watch),
      ],
    );
  }
}

/// A block of the person's colour, on their side.
class _Block extends StatelessWidget {
  const _Block({required this.text, required this.bubbles, this.lead});

  final String text;
  final bool bubbles;
  final Widget? lead;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), dark = theme.brightness == Brightness.dark;
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 56),
        child: HoldLift(
          onLongPress: () => _copy(context, text),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: theme.colorScheme.primary.withValues(alpha: dark ? 0.24 : 0.13),
              shape: RoundedSuperellipseBorder(borderRadius: bubbles ? _bubbleCorners(yours: true) : AppShape.radiusLg),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 9, 14, 10),
              child: _Lines(text: text, lead: lead),
            ),
          ),
        ),
      ),
    );
  }
}

/// A bubble comes from the side of who says it: its corner there is the least round.
BorderRadiusGeometry _bubbleCorners({required bool yours}) {
  const round = Radius.circular(AppShape.lg), near = Radius.circular(AppShape.xs);
  return BorderRadiusDirectional.only(
    topStart: yours ? round : near,
    topEnd: yours ? near : round,
    bottomStart: round,
    bottomEnd: round,
  );
}

/// 「@ ◉ Codex」: the sign first, then who, by mark and by name. On a tint of its own, or it
/// would read as who speaks.
class _To extends StatelessWidget {
  const _To({required this.agent, required this.name});

  final String agent;
  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final style = theme.textTheme.bodyMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600, height: 1.3);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: scheme.primary.withValues(alpha: theme.brightness == Brightness.dark ? 0.2 : 0.09),
        shape: const RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(8))),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(6, 1, 7, 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('@', style: style),
            const SizedBox(width: 3),
            HiveGlyph(agent, name: name, size: 14),
            const SizedBox(width: 4),
            Text(name, style: style),
          ],
        ),
      ),
    );
  }
}

/// Words as they are: a line of text with whom it is for in front of it, or marked up.
class _Lines extends StatelessWidget {
  const _Lines({required this.text, this.lead});

  final String text;
  final Widget? lead;

  static final _marked = RegExp(r'[\n`*_#\[|>]');

  @override
  Widget build(BuildContext context) {
    final words = text.trim(), theme = Theme.of(context);
    if (!words.contains(_marked)) {
      return Text.rich(
        TextSpan(
          children: [
            if (lead case final lead?)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                // The line it stands in scales it already.
                child: MediaQuery.withNoTextScaling(
                  child: Padding(padding: const EdgeInsetsDirectional.only(end: 7), child: lead),
                ),
              ),
            TextSpan(text: words),
          ],
        ),
        style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [?lead, _Marked(words)],
    );
  }
}

/// Marked up words, of the size of the lines around them: the chat's own are a size up.
class _Marked extends StatelessWidget {
  const _Marked(this.text);

  final String text;

  /// The markdown keeps what it works out off a theme with that theme.
  static final _sized = Expando<ThemeData>();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), type = theme.textTheme;
    return Theme(
      data: _sized[theme] ??= theme.copyWith(
        textTheme: type.copyWith(
          bodyLarge: type.bodyLarge?.copyWith(fontSize: type.bodyMedium?.fontSize, height: 1.55),
        ),
      ),
      child: MarkdownBody(text: text, selectable: false),
    );
  }
}

/// Who speaks to whom, over the words: 「Codex 回复 DSH」. The marks have the colours; only what is
/// for the person is in theirs. Where the speaker is, in a room on more than one device, and when
/// it was follow, small.
class _Who extends StatelessWidget {
  const _Who({required this.row, required this.event, required this.asks, this.quote});

  final RoomRow row;
  final HiveEvent event;
  final bool asks;
  final HiveEvent? quote;

  /// As high as its line, however large that is, and no less than the mark.
  static double height(BuildContext context, {required bool bubbles}) =>
      max(bubbles ? _tile : _mark, MediaQuery.textScalerOf(context).scale(21));

  /// The mark over a bubble.
  static const _tile = 24.0;

  // In place of the two names, to find where a language puts them.
  static const _speaker = '\u0001', _hearer = '\u0002';
  static final _names = RegExp('[$_speaker$_hearer]');

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final room = row.room, model = row.model, cell = model.who(event.from), name = roomCellName(room, cell);
    final bubbles = row.bubbles;
    final to = quote != null
        // In a bubble whom it answers stands with their words; the person is told all the same.
        ? [if (!bubbles || quote!.from == HiveCell.you) quote!.from]
        : event.kind == HiveEventKind.need
        ? const [HiveCell.you]
        : event.all
        ? const <String>[]
        : event.to;
    final you = to.length == 1 && to.single == HiveCell.you, answers = quote != null;
    final line = to.isEmpty
        ? _speaker
        : you
        ? answers
              ? l10n.roomRepliesYou(_speaker)
              : asks
              ? l10n.roomAsksYou(_speaker)
              : l10n.roomTellsYou(_speaker)
        : answers
        ? l10n.roomReplies(_speaker, _hearer)
        : asks
        ? l10n.roomAsks(_speaker, _hearer)
        : l10n.roomTells(_speaker, _hearer);
    final names = {_speaker: name, _hearer: to.map((id) => roomCellName(room, model.who(id))).join('、')};

    final style = theme.textTheme.labelLarge!.copyWith(fontSize: bubbles ? 14 : 15, fontWeight: FontWeight.w600);
    final between = you
        ? style.copyWith(color: scheme.primary)
        : style.copyWith(color: colors.textTertiary, fontWeight: FontWeight.w400);
    final spans = <TextSpan>[];
    final said = line.splitMapJoin(
      _names,
      onMatch: (match) {
        final speaks = match[0] == _speaker, text = names[match[0]]!;
        spans.add(
          TextSpan(
            text: text,
            style: speaks
                ? style.copyWith(color: scheme.onSurface)
                : style.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w500),
          ),
        );
        return text;
      },
      onNonMatch: (text) {
        spans.add(TextSpan(text: text, style: between));
        return text;
      },
    );
    // Where the speaker is, and when it was.
    final about = [
      if (room.spread && cell != null) ?model.placeOf(cell),
      if (row.timed) hiveAgo(l10n, event.time, row.now),
    ];
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Pressable(
        onTap: cell == null ? null : () => row.onEnter(cell),
        semanticLabel: cell == null ? null : '$said, ${l10n.hiveOpenChatOf(name)}',
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          height: height(context, bubbles: bubbles),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              HiveMark.of(cell, size: bubbles ? _tile : _mark),
              SizedBox(width: bubbles ? 8 : _markGap),
              Flexible(
                child: Text.rich(
                  TextSpan(
                    children: [
                      ...spans,
                      if (about.isNotEmpty)
                        TextSpan(
                          text: '  ${about.join(' · ')}',
                          style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: colors.textTertiary)),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is answered, a quiet line of it by the mark of whoever said it.
class _Quote extends StatelessWidget {
  const _Quote({required this.row, required this.quote});

  final RoomRow row;
  final HiveEvent quote;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 6,
    children: [
      HiveGlyph.of(row.model.who(quote.from), size: 13),
      Flexible(
        child: Text(
          quote.headline,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
        ),
      ),
    ],
  );
}

/// What is answered, set in the head of the bubble: who said it, and a line or two of it.
class _Cited extends StatelessWidget {
  const _Cited({required this.row, required this.quote});

  final RoomRow row;
  final HiveEvent quote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, cell = row.model.who(quote.from);
    final style = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return DecoratedBox(
      decoration: ShapeDecoration(
        // A shade of the theme's colour, next to grey; in the dark lighter than the bubble, not darker.
        color: theme.brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.06)
            : scheme.primary.withValues(alpha: 0.07),
        // Round the same middle as the bubble's own corners.
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadiusDirectional.only(
            topStart: Radius.circular(AppShape.xs - 1),
            topEnd: Radius.circular(AppShape.lg - _Bubble.inset),
            bottomStart: Radius.circular(9),
            bottomEnd: Radius.circular(9),
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 12, 7),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: 1,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                HiveGlyph.of(cell, size: 13),
                Flexible(
                  child: Text(
                    roomCellName(row.room, cell),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            Text(quote.headline, maxLines: 2, overflow: TextOverflow.ellipsis, style: style),
          ],
        ),
      ),
    );
  }
}

/// Its last child as wide as it likes, and over that the first, at least as wide. What is said may
/// lay itself out by the width it is given, so it cannot be asked for its width beforehand.
class _Over extends MultiChildRenderObjectWidget {
  const _Over({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderOver();
}

class _OverData extends ContainerBoxParentData<RenderBox> {}

class _RenderOver extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _OverData>, RenderBoxContainerDefaultsMixin<RenderBox, _OverData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _OverData) child.parentData = _OverData();
  }

  @override
  void performLayout() {
    final over = firstChild!, words = lastChild!, loose = constraints.loosen();
    words.layout(loose, parentUsesSize: true);
    over.layout(loose.copyWith(minWidth: words.size.width), parentUsesSize: true);
    (words.parentData! as _OverData).offset = Offset(0, over.size.height);
    size = constraints.constrain(Size(over.size.width, over.size.height + words.size.height));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);
}

/// What an agent says, in a bubble, with what it answers at its head.
class _Bubble extends StatelessWidget {
  const _Bubble({this.cited, required this.child});

  final Widget? cited;
  final Widget child;

  /// From the bubble's edge to [cited].
  static const inset = 5.0;

  @override
  Widget build(BuildContext context) {
    final tint = HiveTint.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: Colors.white.withValues(alpha: tint.dark ? 0.095 : 0.9),
        shape: RoundedSuperellipseBorder(borderRadius: _bubbleCorners(yours: false)),
        // Close under it, and wide and faint; in the dark its own light lifts it.
        shadows: [
          if (!tint.dark) ...[
            BoxShadow(color: tint.shadow.withValues(alpha: 0.05), blurRadius: 2, offset: const Offset(0, 1)),
            BoxShadow(color: tint.shadow.withValues(alpha: 0.07), blurRadius: 18, offset: const Offset(0, 6)),
          ],
        ],
      ),
      child: cited == null
          ? Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 11), child: child)
          : _Over(
              children: [
                Padding(padding: const EdgeInsets.fromLTRB(inset, inset, inset, 0), child: cited),
                Padding(padding: const EdgeInsets.fromLTRB(15, 8, 15, 11), child: child),
              ],
            ),
    );
  }
}

/// Words of an agent's with who speaks to whom over them ([head]), down the page or in a bubble.
class _Spoken extends StatelessWidget {
  const _Spoken({
    required this.row,
    required this.event,
    this.asks = false,
    this.head = true,
    this.quote,
    this.under = false,
    this.answered = false,
    this.onTap,
    this.after,
    required this.child,
  });

  final RoomRow row;
  final HiveEvent event;
  final bool asks;
  final bool head;

  /// What it answers, whether that is right above, and whether an answer is right below.
  final HiveEvent? quote;
  final bool under;
  final bool answered;
  final VoidCallback? onTap;

  /// What came with the words.
  final Widget? after;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bubbles = row.bubbles, tint = HiveTint.of(context);
    final quote = this.quote;
    Widget words;
    if (bubbles) {
      words = _Bubble(
        cited: quote == null ? null : _Cited(row: row, quote: quote),
        child: child,
      );
    } else if (quote == null) {
      words = child;
    } else {
      words = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          _Quote(row: row, quote: quote),
          child,
        ],
      );
    }
    words = HoldLift(
      onLongPress: () => _copy(context, event.text),
      child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: words),
    );
    final whole = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (head)
          Padding(
            padding: EdgeInsets.only(bottom: bubbles ? 6 : 2),
            child: _Who(row: row, event: event, asks: asks, quote: quote),
          ),
        Padding(
          padding: bubbles
              ? const EdgeInsetsDirectional.only(end: 24)
              : const EdgeInsetsDirectional.only(start: _mark + _markGap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              words,
              if (after case final after?) Padding(padding: const EdgeInsets.only(top: 8), child: after),
            ],
          ),
        ),
      ],
    );
    if (bubbles) return whole;
    final high = _Who.height(context, bubbles: false);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: answered ? 1 : 0),
      duration: AppMotion.of(context, AppMotion.emphasized),
      curve: AppMotion.glide,
      builder: (context, down, child) => CustomPaint(
        painter: _Rail(
          color: tint.ghost.withValues(alpha: tint.dark ? 0.3 : 0.26),
          head: head ? high : 0,
          up: under,
          down: down,
          end: Directionality.of(context) == TextDirection.rtl,
        ),
        child: child,
      ),
      child: whole,
    );
  }
}

/// From the mark of who asks down to the mark of who answers: each row draws its part, the
/// asking one through the air under it.
class _Rail extends CustomPainter {
  const _Rail({required this.color, required this.head, required this.up, required this.down, required this.end});

  final Color color;

  /// How high the line with the mark is; none: the one above goes on.
  final double head;
  final bool up;
  final double down;
  final bool end;

  @override
  void paint(Canvas canvas, Size size) {
    if (!up && down == 0) return;
    // Off the mark by as much above as below.
    const clear = _mark / 2 + 3;
    final x = end ? size.width - _mark / 2 : _mark / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    if (up && head / 2 - clear > 0) canvas.drawLine(Offset(x, 0), Offset(x, head / 2 - clear), paint);
    if (down == 0) return;
    // Up to the mark below, which stands as far down its own line as this one does.
    final from = head == 0 ? 0.0 : head / 2 + clear, to = size.height + _railGap + min(0, head / 2 - clear);
    canvas.drawLine(Offset(x, from), Offset(x, from + (to - from) * down), paint);
  }

  @override
  bool shouldRepaint(_Rail old) =>
      old.color != color || old.head != head || old.up != up || old.down != down || old.end != end;
}

/// What an agent said.
class _Theirs extends StatefulWidget {
  const _Theirs({required this.said, required this.row});

  final RoomSaid said;
  final RoomRow row;

  @override
  State<_Theirs> createState() => _TheirsState();
}

class _TheirsState extends State<_Theirs> {
  static final _block = RegExp(r'^(?:[-*+>|]|#{1,6}\s|\d+[.)]\s|```|\$\$)');
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final said = widget.said, event = said.event, row = widget.row, room = row.room, files = _filesOf(room, event);
    final text = event.text.trim(), first = text.split('\n').first;
    // The point, then what it rests on: a line of its own at the start says the first.
    final parted = first.length < text.length && first.length <= 120 && !_block.hasMatch(first);
    final rest = parted ? text.substring(first.length).trim() : '', long = rest.length > 80 || text.length > 320;
    final faint = theme.textTheme.labelMedium?.copyWith(color: colors.textTertiary);

    final body = !long && !parted
        ? _Lines(text: text)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 5,
            children: [
              if (parted)
                Text(
                  headlineOf(first),
                  style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.45),
                ),
              if (!long)
                _Marked(rest)
              else ...[
                // A taste of the rest, till it is asked for.
                ExpandReveal(
                  open: !_open,
                  child: Text(
                    _plain(parted ? rest : text),
                    maxLines: parted ? 2 : 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: parted ? scheme.onSurfaceVariant : scheme.onSurface,
                      height: 1.55,
                    ),
                  ),
                ),
                ExpandReveal(open: _open, child: _Marked(parted ? rest : text)),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    FluidTextSwap(
                      value: '$_open',
                      child: Text(_open ? l10n.roomLess : l10n.roomWhole(event.text.length), style: faint),
                    ),
                    _Turn(_open),
                  ],
                ),
              ],
            ],
          );

    return _Spoken(
      row: row,
      event: event,
      asks: event.ask,
      // Among bubbles each run of them says whose it is, though the task above does.
      head: !said.goesOn || row.bubbles && said.settles,
      quote: said.quote,
      under: said.under,
      answered: said.answered,
      onTap: long
          ? () {
              Feel.tap();
              setState(() => _open = !_open);
            }
          : null,
      after: files.isEmpty ? null : HiveSaidFiles(room: room.id, files: files, watch: room.source.watch),
      child: body,
    );
  }

  /// Text off its marks, for a line or two of it.
  static String _plain(String text) => text
      .replaceAll(RegExp(r'```[\s\S]*?(?:```|$)'), '')
      .split('\n')
      .map((line) => headlineOf(line))
      .where((line) => line.isNotEmpty)
      .join('  ');
}

/// Down while folded, up once open.
class _Turn extends StatelessWidget {
  const _Turn(this.open);

  final bool open;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: open ? 0.5 : 0,
    duration: AppMotion.of(context, AppMotion.collapse),
    curve: AppMotion.collapseCurve,
    child: Icon(AppIcons.expand, size: 11, color: DshColors.of(context).textTertiary),
  );
}

/// A task done. As it happens its cell fills, is ticked off, and the room's count goes on by one.
class _Finished extends StatefulWidget {
  const _Finished({required this.done, required this.room, required this.model, required this.fresh});

  final RoomFinished done;
  final HiveRoom room;
  final HiveModel model;
  final bool fresh;

  @override
  State<_Finished> createState() => _FinishedState();
}

class _FinishedState extends State<_Finished> with SingleTickerProviderStateMixin {
  late final _at = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
    value: widget.fresh ? 0 : 1,
  )..addListener(_counted);
  bool _open = false, _count = false;

  /// The number goes on as the cell is full.
  void _counted() {
    if (_count != _at.value >= 0.5) setState(() => _count = _at.value >= 0.5);
  }

  @override
  void initState() {
    super.initState();
    _count = !widget.fresh;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_at.value > 0) return;
    AppMotion.reduced(context) ? _at.value = 1 : unawaited(_at.forward());
  }

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, theme = Theme.of(context), scheme = theme.colorScheme, colors = DshColors.of(context);
    final tint = HiveTint.of(context), done = widget.done, task = done.task, made = task.made;
    final took = task.since == null ? 0 : done.event.time - task.since!, who = widget.model.who(done.event.from);
    final faint = AppType.tabular(theme.textTheme.labelMedium!.copyWith(color: colors.textTertiary));
    // One or two are named; more of them are a number that opens.
    final many = made.length > 2;
    return Semantics(
      container: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: _markGap,
        children: [
          CustomPaint(size: const Size.square(_mark), painter: _Tick(_at, tint)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  spacing: 9,
                  children: [
                    Expanded(
                      child: Text(
                        task.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.35),
                      ),
                    ),
                    if (done.total > 1) ...[
                      if (done.total <= 8)
                        CustomPaint(
                          size: Size(done.total * 8.0, 4),
                          painter: _Pieces(_at, done.count, done.total, tint),
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          SlidingNumber(_count ? done.count : done.count - 1, style: faint),
                          Text('/${done.total}', style: faint.copyWith(height: 1)),
                        ],
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 1),
                Pressable(
                  onTap: many ? () => setState(() => _open = !_open) : null,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        HiveGlyph.of(who, size: 13),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            [
                              l10n.hiveMsgTaskDoneBy(roomCellName(widget.room, who)),
                              if (took >= 60_000) roomSpan(l10n, 0, took),
                              if (many) '',
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: faint,
                          ),
                        ),
                        if (many) ...[
                          Text(
                            l10n.roomMadeCount(made.length),
                            style: faint.copyWith(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 4),
                          _Turn(_open),
                        ],
                      ],
                    ),
                  ),
                ),
                if (headlineOf(task.result ?? '') case final result when result.isNotEmpty)
                  ExpandReveal(
                    open: !done.told,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2, bottom: 2),
                      child: Text(
                        result,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
                      ),
                    ),
                  ),
                if (made.isNotEmpty)
                  ExpandReveal(
                    open: _open || !many,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 5, bottom: 3),
                      child: RoomMadeChips(room: widget.room, task: task),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The cell of a task done: honey rises in it, a light goes over it, it is ticked off.
class _Tick extends CustomPainter {
  _Tick(this.at, this.tint) : super(repaint: at);

  final Animation<double> at;
  final HiveTint tint;

  @override
  void paint(Canvas canvas, Size box) {
    const size = Size.square(34);
    canvas.scale(box.width / size.width);
    _draw(canvas, size);
  }

  void _draw(Canvas canvas, Size size) {
    final t = at.value, middle = size.center(Offset.zero), outer = size.width / 2, shape = hiveHexagon(middle, outer);
    // Not before the line itself has come in.
    final full = Curves.easeInOutCubic.transform(((t - 0.12) / 0.4).clamp(0.0, 1.0)), box = Offset.zero & size;
    canvas
      ..drawPath(shape, Paint()..color = tint.ghost.withValues(alpha: tint.dark ? 0.1 : 0.075))
      ..save()
      ..clipPath(shape);
    final top = size.height * (1 - full), lean = sin(t * pi * 5) * 2.4 * (1 - t) * (t < 0.6 ? 1 : 0);
    canvas.drawPath(
      Path()
        ..moveTo(0, top - lean)
        ..quadraticBezierTo(middle.dx, top + lean, size.width, top - lean)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close(),
      Paint()..color = tint.honeyIn.withValues(alpha: (tint.honeyIn.a * 1.3).clamp(0.0, 1.0)),
    );
    final sweep = ((t - 0.5) / 0.4).clamp(0.0, 1.0);
    if (sweep > 0 && sweep < 1) {
      canvas.drawRect(
        box,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment(-3 + sweep * 4, -0.4),
            end: Alignment(-1 + sweep * 4, 0.4),
            colors: [
              Colors.white.withValues(alpha: 0),
              Colors.white.withValues(alpha: tint.dark ? 0.3 : 0.75),
              Colors.white.withValues(alpha: 0),
            ],
          ).createShader(box),
      );
    }
    canvas.restore();
    final drawn = Curves.easeOutCubic.transform(((t - 0.48) / 0.2).clamp(0.0, 1.0));
    if (drawn <= 0) return;
    final path =
        (Path()
              ..moveTo(middle.dx - 5.4, middle.dy + 0.3)
              ..lineTo(middle.dx - 1.5, middle.dy + 4)
              ..lineTo(middle.dx + 5.6, middle.dy - 4))
            .computeMetrics()
            .first;
    canvas.drawPath(
      path.extractPath(0, path.length * drawn),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = tint.honeyInk,
    );
  }

  @override
  bool shouldRepaint(_Tick old) => old.tint != tint;
}

/// How far the room was with that: a piece a task, this one's filling last.
class _Pieces extends CustomPainter {
  _Pieces(this.at, this.count, this.total, this.tint) : super(repaint: at);

  final Animation<double> at;
  final int count;
  final int total;
  final HiveTint tint;

  @override
  void paint(Canvas canvas, Size size) {
    const gap = 2.0, round = Radius.circular(2);
    final wide = (size.width - gap * (total - 1)) / total, paint = Paint();
    final filling = AppMotion.glide.transform(((at.value - 0.35) / 0.35).clamp(0.0, 1.0));
    for (var i = 0; i < total; i++) {
      final piece = Rect.fromLTWH(i * (wide + gap), 0, wide, size.height);
      canvas.drawRRect(
        RRect.fromRectAndRadius(piece, round),
        paint..color = tint.ghost.withValues(alpha: tint.dark ? 0.18 : 0.15),
      );
      final part = i < count - 1
          ? 1.0
          : i == count - 1
          ? filling
          : 0.0;
      if (part <= 0) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(piece.left, 0, wide * part, size.height), round),
        paint..color = tint.honey,
      );
    }
  }

  @override
  bool shouldRepaint(_Pieces old) => old.count != count || old.total != total || old.tint != tint;
}

/// A task taken or put down, a conversation begun anew; and what kept somebody from going on,
/// which is worth more than that.
class _Note extends StatelessWidget {
  const _Note({required this.event, required this.room, required this.model, required this.centred});

  final HiveEvent event;
  final HiveRoom room;
  final HiveModel model;

  /// Between bubbles what is small stands in the middle, as the time does.
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = DshColors.of(context), cell = model.who(event.from);
    final trouble = event.kind == HiveEventKind.trouble, need = event.kind == HiveEventKind.need;
    final ink = trouble
        ? colors.warning
        : need
        ? theme.colorScheme.primary
        : colors.textTertiary;
    final middle = centred && !trouble && !need;
    return Row(
      mainAxisAlignment: middle ? MainAxisAlignment.center : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: centred ? 7 : _markGap,
      children: [
        SizedBox(
          // Under the marks over the bubbles, or in their column down the page.
          width: middle
              ? null
              : centred
              ? 18
              : _mark,
          // As high as its first line, however large that is.
          height: MediaQuery.textScalerOf(context).scale(17.5),
          child: Center(
            widthFactor: middle ? 1 : null,
            child: HiveGlyph.of(cell, size: trouble || need ? 16 : 13),
          ),
        ),
        Flexible(
          child: Text(
            '${roomCellName(room, cell)} ${hiveEventText(context.l10n, event)}',
            maxLines: trouble || need ? 3 : 1,
            overflow: TextOverflow.ellipsis,
            style: (trouble || need ? theme.textTheme.bodySmall : theme.textTheme.labelMedium)?.copyWith(
              color: ink,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}
