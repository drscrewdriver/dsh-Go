// The rows of her room's log. Her words stand on the page itself and the person's in a soft
// block of the room's colour, neither under a name: the side says who. What she did, found or
// made stands among her words at their own edge, and a line of water parts the days.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/artifacts.dart' show Artifact;
import '../chat/render/markdown_body.dart';
import '../chat/widgets/artifact_card.dart' show ArtifactTile;
import '../chat/widgets/tool_images.dart' show ToolImages;
import '../common/brief_notice.dart';
import '../common/expand_reveal.dart';
import '../common/fluid_bits.dart' show HoldLift;
import '../common/pressable.dart';
import '../common/smooth_size.dart';
import '../theme/app_icons.dart';
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';
import '../theme/squircle.dart';
import '../theme/surfaces.dart';
import '../theme/typography.dart';
import 'companion_backdrop.dart' show companionNight;
import 'companion_keys.dart' show companionFade;
import 'companion_log_entries.dart';
import 'companion_talk.dart';
import 'companion_water.dart';

/// From the screen's edge to the words.
const companionLogEdge = 22.0;

/// Wraps what of hers the chat would draw (a rich reply, a tool's images) in
/// what it needs there: its turn, for images as they were then, and for a
/// reply's views, the room's conversation to answer into.
typedef CompanionLogRichScope = Widget Function(CompanionLogEntry entry, Widget child);

/// One row: a line, a run of what she did under one head, or her about to speak.
@immutable
class CompanionLogRow {
  const CompanionLogRow({
    required this.key,
    this.entry,
    this.steps,
    this.process = false,
    this.gap = 0,
    this.stamp,
    this.newDay = false,
    this.named = false,
    this.follows = false,
    this.followed = false,
  });

  /// The same for the same line however far it has come: the place she is thinking in is
  /// the place her words come in.
  final Object key;

  /// Null: she is about to speak.
  final CompanionLogEntry? entry;

  /// A run of what she did: her thinking and tools ([process]), or plain narration.
  final List<CompanionLogEntry>? steps;
  final bool process;

  /// Clear above it.
  final double gap;

  /// When it was said, where that is worth saying: after a long pause, or on [newDay].
  final DateTime? stamp;
  final bool newDay;

  /// Under someone's name (the tavern's log, or someone other than her).
  final bool named;

  /// Right after, right before, another line of the same side.
  final bool follows;
  final bool followed;

  /// Counted as something new said while the person reads further up.
  bool get told => switch (entry?.speaker) {
    CompanionLogSpeaker.her || CompanionLogSpeaker.files || CompanionLogSpeaker.room => true,
    _ => false,
  };

  bool get yours => entry?.speaker == CompanionLogSpeaker.you;

  /// Words, of either side.
  bool get said => yours || entry?.speaker == CompanionLogSpeaker.her;

  CompanionLogRow holding(CompanionLogEntry? entry) => CompanionLogRow(
    key: key,
    entry: entry,
    gap: gap,
    stamp: stamp,
    newDay: newDay,
    named: named,
    follows: follows,
    followed: followed,
  );
}

/// A pause this long is worth the time.
const _pause = Duration(minutes: 20);

bool _isProcess(CompanionLogEntry entry) =>
    entry.speaker == CompanionLogSpeaker.thinking ||
    (entry.speaker == CompanionLogSpeaker.narration && entry.toolEntry != null);

bool _isPlainStep(CompanionLogEntry entry) => entry.speaker == CompanionLogSpeaker.narration && entry.toolEntry == null;

/// [entries] as rows. [fold]: runs of narration under one head. [stamps]: the time after long
/// pauses, the day where it changes. [talk]: the words are in bubbles, which part them as it is.
/// [pondering]: she is about to speak.
List<CompanionLogRow> companionLogRows(
  List<CompanionLogEntry> entries, {
  required bool fold,
  required bool stamps,
  required bool process,
  bool talk = false,
  bool pondering = false,
}) {
  final rows = <CompanionLogRow>[];
  final seen = <Object, int>{};
  (Object, int) keyFor(Object base) => (base, seen.update(base, (count) => count + 1, ifAbsent: () => 0));
  Object turn = 'before';
  CompanionLogEntry? before;
  DateTime? lastAt;

  void add(
    Object key,
    CompanionLogEntry entry, {
    List<CompanionLogEntry>? steps,
    bool process = false,
    required CompanionLogEntry last,
  }) {
    DateTime? stamp;
    var newDay = false;
    if (stamps && entry.at != null) {
      final at = entry.at!.toLocal();
      newDay = lastAt == null ? !DateUtils.isSameDay(at, DateTime.now()) : !DateUtils.isSameDay(at, lastAt);
      if (lastAt == null || newDay || at.difference(lastAt!) >= _pause) stamp = at;
      lastAt = at;
    }
    final side = _side(entry);
    final follows = stamp == null && before != null && side != null && side == _side(before!) && steps == null;
    if (follows && rows.last.steps == null) {
      final above = rows.removeLast();
      rows.add(
        CompanionLogRow(
          key: above.key,
          entry: above.entry,
          gap: above.gap,
          stamp: above.stamp,
          newDay: above.newDay,
          named: above.named,
          follows: above.follows,
          followed: true,
        ),
      );
    }
    rows.add(
      CompanionLogRow(
        key: key,
        entry: entry,
        steps: steps,
        process: process,
        gap: before == null || stamp != null
            ? 0
            : _gap(_side(before!), _side(entry), rich: before!.rich || entry.rich, talk: talk),
        stamp: stamp,
        newDay: newDay,
        named: before == null || before!.speaker != entry.speaker || before!.who != entry.who,
        follows: follows,
      ),
    );
    before = last;
  }

  for (var i = 0; i < entries.length; i++) {
    final entry = entries[i];
    final steps = process && _isProcess(entry)
        ? _isProcess
        : process && fold && _isPlainStep(entry)
        ? _isPlainStep
        : null;
    if (steps != null) {
      var end = i + 1;
      while (end < entries.length && steps(entries[end])) {
        end++;
      }
      if (steps == _isProcess || end - i > 1) {
        final run = entries.sublist(i, end);
        add(keyFor((turn, 'did')), entry, steps: run, process: steps == _isProcess, last: run.last);
        lastAt = run.last.at?.toLocal() ?? lastAt;
        i = end - 1;
        continue;
      }
    }
    final Object base;
    switch (entry.speaker) {
      case CompanionLogSpeaker.you:
        turn = keyFor(('you', entry.text));
        base = turn;
      case CompanionLogSpeaker.her when entry.screen:
        base = ('screen', entry.at ?? entry.text);
      case CompanionLogSpeaker.her:
        base = (turn, 'her');
      case CompanionLogSpeaker.room:
        base = ('room', entry.text);
      case CompanionLogSpeaker.files:
        base = ('files', entry.text);
      case CompanionLogSpeaker.narration || CompanionLogSpeaker.thinking:
        base = (turn, 'did');
    }
    add(entry.speaker == CompanionLogSpeaker.you ? base : keyFor(base), entry, last: entry);
  }
  if (pondering) {
    rows.add(
      CompanionLogRow(
        key: keyFor((turn, 'her')),
        gap: before == null ? 0 : _gap(_side(before!), 1, talk: talk),
      ),
    );
  }
  return rows;
}

/// Which side a line of words is on; null for what is not words.
int? _side(CompanionLogEntry entry) => switch (entry.speaker) {
  CompanionLogSpeaker.you => 0,
  CompanionLogSpeaker.her => entry.screen ? 2 : 1,
  _ => null,
};

/// The breath between two rows, by their sides: words of one side keep together, the other side
/// answers after one, and a long reply stands clear of what is around it. Bubbles in [talk] part
/// things as they are, and want less.
double _gap(int? from, int? to, {bool rich = false, required bool talk}) {
  if (talk) return from == null || to == null ? CompanionHerTalk.apart : (from == to ? CompanionHerTalk.near : 15);
  if (to == 0) return from == 0 ? 5 : 26;
  if (from == 0) return 20;
  if (to == null || from == null) return 14;
  if (from != to) return 20;
  return rich ? 16 : 8;
}

/// What copying a row of words says.
void _copy(BuildContext context, String text) {
  Feel.press();
  unawaited(Clipboard.setData(ClipboardData(text: text)));
  showBriefNotice(context, context.l10n.commonCopied);
}

// ── Coming in ────────────────────────────────────────────────────────────

/// Where a new row comes from.
enum CompanionArrival {
  /// The person's words: up out of the input, across to their side.
  yours,

  /// Hers: out of her side, a little up.
  hers,

  /// Everything else rises in place.
  plain,
}

/// A row making its own room as it comes in, once: [arriving] is read as it is made. Rows that
/// were there before stand still.
class CompanionArrive extends StatefulWidget {
  const CompanionArrive({
    super.key,
    required this.arriving,
    required this.from,
    this.delay = Duration.zero,
    required this.child,
  });

  final bool arriving;
  final CompanionArrival from;
  final Duration delay;
  final Widget child;

  @override
  State<CompanionArrive> createState() => _CompanionArriveState();
}

class _CompanionArriveState extends State<CompanionArrive> with SingleTickerProviderStateMixin {
  AnimationController? _in;

  static const _travel = Duration(milliseconds: 420);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_in != null || !widget.arriving || AppMotion.reduced(context)) return;
    _in = AnimationController(vsync: this, duration: widget.delay + _travel)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) setState(() {});
      })
      ..forward();
  }

  @override
  void dispose() {
    _in?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _in;
    // Nested the same whether it moves or not: the words keep their state as it settles.
    if (controller == null) return widget.child;
    final lead = widget.delay.inMicroseconds / controller.duration!.inMicroseconds;
    Animation<double> along(double from, double to, Curve curve) => CurvedAnimation(
      parent: controller,
      curve: Interval(lead + from * (1 - lead), lead + to * (1 - lead), curve: curve),
    );
    final room = CurvedAnimation(
      parent: controller,
      curve: Interval(0, lead + 0.8 * (1 - lead), curve: AppMotion.glide),
    );
    final yours = widget.from == CompanionArrival.yours;
    // Across faster than up: the path bends, as something thrown does.
    final across = along(0, 0.86, Curves.easeOutQuart);
    final up = along(0, 1, yours ? AppMotion.glide : AppMotion.enter);
    final seen = along(0, yours ? 0.3 : 0.62, Curves.easeOut);
    return AnimatedBuilder(
      animation: controller,
      child: widget.child,
      builder: (context, child) => Align(
        alignment: Alignment.topCenter,
        heightFactor: room.value,
        child: Opacity(
          opacity: seen.value,
          child: switch (widget.from) {
            CompanionArrival.yours => Transform.translate(
              offset: Offset(0, 62 * (1 - up.value)),
              child: _Across(at: across.value, child: child!),
            ),
            // Out of the corner it is spoken from.
            CompanionArrival.hers when CompanionTalk.of(context) => Transform.scale(
              scale: 0.84 + 0.16 * up.value,
              alignment: Alignment.bottomLeft,
              child: child,
            ),
            CompanionArrival.hers => Transform.translate(
              offset: Offset(-8 * (1 - up.value), 10 * (1 - up.value)),
              child: child,
            ),
            CompanionArrival.plain => Transform.translate(offset: Offset(0, 10 * (1 - up.value)), child: child),
          },
        ),
      ),
    );
  }
}

/// Moves a block that sits at the right end back towards the input's left as [at] goes from 1
/// to 0: how far depends on how much of the line it leaves free.
class _Across extends StatelessWidget {
  const _Across({required this.at, required this.child});

  final double at;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) =>
        Transform.translate(offset: Offset(-constraints.maxWidth * 0.34 * (1 - at), 0), child: child),
  );
}

// ── The person ───────────────────────────────────────────────────────────

/// What the person said: a soft block of the room's colour at their side. Lines said one after
/// another sit closer and round into one another.
class CompanionYourWords extends StatelessWidget {
  const CompanionYourWords({super.key, required this.text, this.follows = false, this.followed = false, this.maxLines});

  final String text;

  /// Only the start of it, on her stage; all of it, to select from, in the log.
  final int? maxLines;
  final bool follows;
  final bool followed;

  static const _round = Radius.circular(20);
  static const _near = Radius.circular(7);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surfaces = DshSurfaces.of(context);
    final style = AppType.chatBody(context, height: 1.5, color: surfaces.onUserBubble);
    final words = maxLines == null
        ? CompanionEven(
            text: text,
            style: style,
            child: SelectableText(text, style: style),
          )
        : Text(text, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: style);
    if (CompanionTalk.of(context)) {
      return CompanionBubble(yours: true, follows: follows, followed: followed, tail: !followed, child: words);
    }
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.76),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.standard),
          curve: AppMotion.std,
          padding: const EdgeInsets.fromLTRB(15, 8.5, 15, 9.5),
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.dark
                ? companionNight(theme.colorScheme.primary, 0.31)
                : surfaces.userBubble,
            borderRadius: BorderRadius.only(
              topLeft: _round,
              bottomLeft: _round,
              topRight: follows ? _near : _round,
              bottomRight: followed ? _near : _round,
            ),
          ),
          child: words,
        ),
      ),
    );
  }
}

// ── Her ──────────────────────────────────────────────────────────────────

/// Her words, or the water she thinks in until they come: the same place, so nothing jumps
/// when she starts to speak.
class CompanionHerWords extends StatefulWidget {
  const CompanionHerWords({super.key, this.entry, this.whole, this.scope});

  /// Null: she is about to speak.
  final CompanionLogEntry? entry;

  /// All she said, where [entry] is a part of it: what copying it takes.
  final String? whole;
  final CompanionLogRichScope? scope;

  @override
  State<CompanionHerWords> createState() => _CompanionHerWordsState();
}

class _CompanionHerWordsState extends State<CompanionHerWords> {
  /// Watched as they came: they go on being drawn the way they were then, so the last word
  /// changes nothing.
  late bool _live = widget.entry?.streaming ?? true;

  @override
  void didUpdateWidget(CompanionHerWords old) {
    super.didUpdateWidget(old);
    if (widget.entry?.streaming ?? true) _live = true;
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final Widget words;
    if (entry == null) {
      words = const Align(
        key: ValueKey('water'),
        alignment: Alignment.centerLeft,
        widthFactor: 1,
        child: CompanionPondering(),
      );
    } else if (entry.rich || (_live && entry.messageId != null)) {
      final body = MarkdownBody(
        text: entry.text,
        selectable: false,
        repairBareViews: true,
        replyTypography: true,
        reveal: _live,
        streaming: entry.streaming,
      );
      words = HoldLift(
        key: const ValueKey('words'),
        onLongPress: () => _copy(context, widget.whole ?? entry.text),
        child: widget.scope?.call(entry, body) ?? body,
      );
    } else {
      final style = AppType.chatBody(context);
      words = KeyedSubtree(
        key: const ValueKey('words'),
        child: _live
            ? CompanionFreshText(entry.text, style: style)
            : CompanionEven(
                text: entry.text,
                style: style,
                child: SelectableText(entry.text, style: style),
              ),
      );
    }
    if (!_live) return words;
    final come = AnimatedSwitcher(
      duration: AppMotion.of(context, AppMotion.standard),
      transitionBuilder: companionFade,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        children: [
          // What is on its way out takes no room of its own.
          for (final old in previous) Positioned(left: 0, top: 0, child: old),
          ?current,
        ],
      ),
      child: words,
    );
    if (CompanionTalk.of(context)) return CompanionSwell(child: come);
    return SmoothSize(
      duration: AppMotion.of(context, AppMotion.quick),
      curve: AppMotion.std,
      alignment: Alignment.topLeft,
      clipBehavior: Clip.none,
      child: come,
    );
  }
}

/// A few lines of talk, set over the whole width, or a little less where the last of them would
/// be left with a word or two: talk is short, and one character alone is the first thing seen of
/// it. [text] in [style] is what [child] draws.
class CompanionEven extends StatelessWidget {
  const CompanionEven({super.key, required this.text, required this.style, required this.child});

  final String text;
  final TextStyle style;
  final Widget child;

  static const _most = 10;

  /// What selectable words keep free at the end of a line for a caret.
  static const _caret = 3.0;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: Alignment.topLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: _width(constraints.maxWidth, scaler)),
          child: child,
        ),
      ),
    );
  }

  double _width(double full, TextScaler scaler) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    );
    List<LineMetrics> at(double width) => (painter..layout(maxWidth: width - _caret)).computeLineMetrics();
    final em = scaler.scale(style.fontSize!);
    final lines = at(full);
    var width = full;
    if (lines.length > 1 && lines.length <= _most) {
      var last = lines.last.width;
      while (last < em * 3.6 && width > full * 0.7) {
        final next = at(width - em / 2);
        if (next.length > lines.length) break;
        width -= em / 2;
        last = next.last.width;
      }
      if (last < em * 3) width = full;
    }
    painter.dispose();
    return width;
  }
}

/// Words that come in as they are said: what is new is faint at first and settles into the
/// line.
class CompanionFreshText extends StatefulWidget {
  const CompanionFreshText(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<CompanionFreshText> createState() => _CompanionFreshTextState();
}

class _CompanionFreshTextState extends State<CompanionFreshText> with SingleTickerProviderStateMixin {
  static const _settle = Duration(milliseconds: 420);

  late final Ticker _ticker = createTicker((elapsed) => setState(() => _now = elapsed));
  Duration _now = Duration.zero;

  /// What came when: from which character on.
  final _fresh = <(int, Duration)>[];
  var _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduced(context);
    if (_fresh.isEmpty && !_ticker.isActive) _came(0);
  }

  @override
  void didUpdateWidget(CompanionFreshText old) {
    super.didUpdateWidget(old);
    if (widget.text == old.text) return;
    if (widget.text.startsWith(old.text)) {
      _came(old.text.length);
    } else {
      _fresh.clear();
    }
  }

  void _came(int from) {
    if (_reduced) return;
    if (!_ticker.isActive) {
      _now = Duration.zero;
      _fresh.clear();
      unawaited(_ticker.start());
    }
    _fresh.add((from, _now));
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _fresh.removeWhere((run) => _now - run.$2 >= _settle);
    if (_fresh.isEmpty) _ticker.stop();
    final color = widget.style.color ?? DefaultTextStyle.of(context).style.color!;
    final settled = _fresh.isEmpty ? widget.text.length : _fresh.first.$1;
    return SelectableText.rich(
      TextSpan(
        style: widget.style,
        children: [
          TextSpan(text: widget.text.substring(0, settled)),
          for (final (index, (from, at)) in _fresh.indexed)
            TextSpan(
              text: widget.text.substring(from, index + 1 < _fresh.length ? _fresh[index + 1].$1 : widget.text.length),
              style: TextStyle(
                color: color.withValues(
                  alpha: color.a * Curves.easeOut.transform((_now - at).inMicroseconds / _settle.inMicroseconds),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Over what she said unasked, of what was on the screen: once for a run of them.
class CompanionScreenMark extends StatelessWidget {
  const CompanionScreenMark({super.key});

  @override
  Widget build(BuildContext context) {
    final color = DshColors.of(context).textTertiary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        spacing: 5,
        children: [
          Icon(AppIcons.readScreen, size: 13, color: color),
          Text(
            context.l10n.companionLogScreenTag,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }
}

// ── Between the words ────────────────────────────────────────────────────

/// The time after a long pause, small and in the middle; where a day begins it sits on a line
/// of water.
class CompanionLogTime extends StatelessWidget {
  const CompanionLogTime({super.key, required this.at, this.newDay = false, this.first = false});

  final DateTime at;
  final bool newDay;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final material = MaterialLocalizations.of(context);
    final now = DateTime.now();
    final time = material.formatTimeOfDay(TimeOfDay.fromDateTime(at));
    final day = DateUtils.isSameDay(at, now)
        ? l10n.stateDrawerToday
        : DateUtils.isSameDay(at, now.subtract(const Duration(days: 1)))
        ? l10n.commonYesterday
        : material.formatShortMonthDay(at);
    final style = AppType.tabular(
      Theme.of(context).textTheme.labelSmall!.copyWith(color: DshColors.of(context).textTertiary, letterSpacing: 0.3),
    );
    if (!newDay) {
      return Padding(
        padding: EdgeInsets.only(top: first ? 0 : 30, bottom: 16),
        child: Text(time, textAlign: TextAlign.center, style: style),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: first ? 4 : 38, bottom: 22),
      child: Row(
        children: [
          const Expanded(child: CompanionWaterline(fadeStart: true)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text('$day  $time', style: style),
          ),
          const Expanded(child: CompanionWaterline(fadeEnd: true)),
        ],
      ),
    );
  }
}

/// A run of what she did, one line until opened.
class CompanionLogSteps extends StatelessWidget {
  const CompanionLogSteps({super.key, required this.steps, required this.open, required this.onToggle, this.scope});

  final List<CompanionLogEntry> steps;
  final bool open;
  final VoidCallback onToggle;
  final CompanionLogRichScope? scope;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = DshColors.of(context);
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.textTertiary);
    final last = steps.last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: Pressable(
            scale: 0.98,
            onTap: onToggle,
            child: SizedBox(
              height: 32,
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      open ? l10n.companionLogSteps(steps.length) : last.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: last.code && !open ? AppType.monoSmall(color: colors.textTertiary) : style,
                    ),
                  ),
                  if (!open) Text(l10n.companionLogSteps(steps.length), style: style),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: AppMotion.of(context, AppMotion.quick),
                    curve: AppMotion.collapseCurve,
                    child: Icon(AppIcons.expand, size: 14, color: colors.textTertiary),
                  ),
                ],
              ),
            ),
          ),
        ),
        ExpandReveal(
          open: open,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, step) in steps.indexed)
                Padding(
                  padding: EdgeInsets.only(top: index == 0 ? 2 : 8),
                  child: CompanionNarration(entry: step, scope: scope),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Something she did, in one quiet line, and the pictures it brought.
class CompanionNarration extends StatelessWidget {
  const CompanionNarration({super.key, required this.entry, this.scope});

  final CompanionLogEntry entry;
  final CompanionLogRichScope? scope;

  @override
  Widget build(BuildContext context) {
    final color = DshColors.of(context).textTertiary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: 8,
          children: [
            Container(width: 14, height: 1, color: color.withValues(alpha: 0.5)),
            Expanded(
              child: Text(
                entry.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: entry.code
                    ? AppType.monoSmall(color: color)
                    : Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
          ],
        ),
        if (entry.tool case final tool?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: scope?.call(entry, ToolImages(view: tool, inline: true)) ?? ToolImages(view: tool, inline: true),
          ),
      ],
    );
  }
}

/// Files a turn of hers left, a line each to open them from; only their names where they cannot
/// be opened.
class CompanionLogFiles extends StatefulWidget {
  const CompanionLogFiles({super.key, required this.entry, this.sessionId});

  final CompanionLogEntry entry;
  final String? sessionId;

  @override
  State<CompanionLogFiles> createState() => _CompanionLogFilesState();
}

class _CompanionLogFilesState extends State<CompanionLogFiles> {
  static const _few = 3;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final quiet = DshColors.of(context).textTertiary;
    final id = widget.sessionId;
    if (id == null) {
      return CompanionLogAside(
        child: Row(
          spacing: 8,
          children: [
            Icon(AppIcons.document, size: 14, color: quiet),
            Expanded(
              child: Text(
                widget.entry.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: quiet),
              ),
            ),
          ],
        ),
      );
    }
    final files = widget.entry.files!.files;
    Widget line(Artifact file) =>
        ArtifactTile(key: ValueKey(file.path), sessionId: id, artifact: file.withImageSnapshot(), dense: true);
    return CompanionLogPane(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final file in files.take(_few)) line(file),
            if (files.length > _few) ...[
              ExpandReveal(
                open: _all,
                child: Column(children: [for (final file in files.skip(_few)) line(file)]),
              ),
              Pressable(
                semanticLabel: _all ? l10n.chatCollapseFileList : l10n.chatExpandAllFiles(files.length),
                onTap: () {
                  Feel.tick();
                  setState(() => _all = !_all);
                },
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
                  child: Text(
                    _all ? l10n.commonCollapse : l10n.chatAllFiles(files.length),
                    style: theme.textTheme.bodySmall?.copyWith(color: quiet),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A quiet line of what she did or left: on the page as it is, between bubbles on a pane.
class CompanionLogAside extends StatelessWidget {
  const CompanionLogAside({super.key, this.padding = const EdgeInsets.fromLTRB(13, 9, 13, 9), required this.child});

  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => CompanionTalk.of(context)
      ? CompanionLogPane(
          child: Padding(padding: padding, child: child),
        )
      : child;
}

/// What stands among her words and is not words: a shade of its own and no line round it.
class CompanionLogPane extends StatelessWidget {
  const CompanionLogPane({super.key, this.shown = true, required this.child});

  /// Whether there is a pane at all; without it what is on it stands on the page.
  final bool shown;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final color = dark
        ? theme.colorScheme.primary.withValues(alpha: 0.085)
        // Among bubbles, which are white and lifted, it lies in the water.
        : CompanionTalk.of(context)
        ? theme.colorScheme.primary.withValues(alpha: 0.06)
        : Colors.white.withValues(alpha: 0.66);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: shown ? 1 : 0),
      duration: AppMotion.of(context, AppMotion.collapse),
      curve: AppMotion.collapseCurve,
      child: Material(type: MaterialType.transparency, child: child),
      builder: (_, shown, child) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: ShapeDecoration(
          color: color.withValues(alpha: color.a * shown),
          shape: const SquircleBorder(borderRadius: BorderRadius.all(Radius.circular(18))),
        ),
        child: child,
      ),
    );
  }
}
