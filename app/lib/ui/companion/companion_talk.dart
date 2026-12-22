// Her log as talk: what is said stands in bubbles, hers and the person's each drawn out at the
// foot towards who said it, and what she did, found or made stands between them on its own. It
// is the page's log (companion_log_rows.dart) in another shape: the same rows, the same words.

import 'dart:async';
import 'dart:math' show exp;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ClipRectLayer, LayerHandle, RenderProxyBox;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:gpt_markdown/gpt_markdown.dart' show splitStreamSegments;

import '../theme/motion.dart';
import '../theme/surfaces.dart';
import 'companion_backdrop.dart' show companionNight;
import 'companion_log_entries.dart';
import 'companion_log_rows.dart';

/// Whether the log below is set as talk.
class CompanionTalk extends InheritedWidget {
  const CompanionTalk({super.key, required this.bubbles, required super.child});

  final bool bubbles;

  /// From the screen's edge to her bubbles and what stands between them; their drawn-out foot
  /// is in the margin.
  static const edge = 17.0;

  /// Clear at the far end of a bubble, for its side to show.
  static const _side = 30.0;

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<CompanionTalk>()?.bubbles ?? false;

  @override
  bool updateShouldNotify(CompanionTalk old) => old.bubbles != bubbles;
}

// ── A bubble ─────────────────────────────────────────────────────────────

/// Something said, at the side of who said it. Said right after ([follows]) or before
/// ([followed]) something else of theirs, it rounds into it; the last one has the foot ([tail]).
class CompanionBubble extends StatelessWidget {
  const CompanionBubble({
    super.key,
    this.yours = false,
    this.follows = false,
    this.followed = false,
    this.tail = true,
    required this.child,
  });

  final bool yours;
  final bool follows;
  final bool followed;
  final bool tail;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: yours ? Alignment.centerRight : Alignment.centerLeft,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: yours ? constraints.maxWidth * 0.8 : constraints.maxWidth - CompanionTalk._side,
          ),
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.standard),
            curve: AppMotion.std,
            padding: const EdgeInsets.fromLTRB(14, 8.5, 14, 9.5),
            decoration: ShapeDecoration(
              color: switch ((yours, dark)) {
                (true, true) => companionNight(scheme.primary, 0.33),
                (true, false) => Color.lerp(DshSurfaces.of(context).userBubble, scheme.primary, 0.05),
                (false, true) => companionNight(scheme.primary, 0.24),
                (false, false) => Colors.white.withValues(alpha: 0.94),
              },
              // Lifted off the water as little as shows.
              shadows: [
                BoxShadow(
                  color: (dark ? Colors.black : scheme.primary).withValues(alpha: dark ? 0.2 : 0.08),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
              shape: _BubbleShape(yours: yours, above: follows ? 1 : 0, below: followed ? 1 : 0, tail: tail ? 1 : 0),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Round, less so where it meets the one [above] and [below] it, and at [tail] its lower corner
/// drawn out sideways as a drop is by the water it leaves.
class _BubbleShape extends OutlinedBorder {
  const _BubbleShape({required this.yours, required this.above, required this.below, required this.tail});

  final bool yours;
  final double above;
  final double below;
  final double tail;

  static const _round = 19.0;
  static const _near = 6.0;

  /// How far the foot reaches out, and how high up the side it begins.
  static const _reach = 6.5;
  static const _rise = 16.0;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final most = rect.shortestSide / 2;
    double corner(double near) => lerpDouble(_round, _near, near)!.clamp(0, most);
    final far = corner(0), top = corner(above), bottom = corner(below);
    final w = rect.width, h = rect.height;
    // How far along a corner's sides its curve's handles stand.
    const bend = 0.448;
    double foot(double plain, double drawn) => lerpDouble(plain, drawn, tail)!;
    // Drawn as hers, the foot on the left.
    final path = Path()
      ..moveTo(0, top)
      ..arcToPoint(Offset(top, 0), radius: Radius.circular(top))
      ..lineTo(w - far, 0)
      ..arcToPoint(Offset(w, far), radius: Radius.circular(far))
      ..lineTo(w, h - far)
      ..arcToPoint(Offset(w - far, h), radius: Radius.circular(far))
      ..lineTo(foot(bottom, -_reach + 1.4), h)
      ..cubicTo(
        foot(bottom * bend, -_reach - 0.4),
        h,
        foot(0, -_reach + 0.2),
        foot(h - bottom * bend, h - 1.9),
        foot(0, -_reach + 1.7),
        foot(h - bottom, h - 2.9),
      )
      ..cubicTo(foot(0, -2), foot(h - bottom, h - 5.6), 0, foot(h - bottom, h - 9.5), 0, foot(h - bottom, h - _rise))
      ..close();
    if (!yours) return path.shift(rect.topLeft);
    return path.transform((Matrix4.translationValues(rect.right, rect.top, 0)..scaleByDouble(-1, 1, 1, 1)).storage);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => getOuterPath(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is _BubbleShape ? _between(a, this, t) : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is _BubbleShape ? _between(this, b, t) : super.lerpTo(b, t);

  static _BubbleShape _between(_BubbleShape a, _BubbleShape b, double t) => _BubbleShape(
    yours: b.yours,
    above: lerpDouble(a.above, b.above, t)!,
    below: lerpDouble(a.below, b.below, t)!,
    tail: lerpDouble(a.tail, b.tail, t)!,
  );

  @override
  _BubbleShape copyWith({BorderSide? side}) => this;

  @override
  _BubbleShape scale(double t) => this;

  @override
  bool operator ==(Object other) =>
      other is _BubbleShape &&
      other.yours == yours &&
      other.above == above &&
      other.below == below &&
      other.tail == tail;

  @override
  int get hashCode => Object.hash(yours, above, below, tail);
}

/// Goes after the size of [child] and is there a moment later, however often that changes on the
/// way: words come one at a time, a line at a time, and the bubble round them only ever swells.
class CompanionSwell extends StatefulWidget {
  const CompanionSwell({super.key, required this.child});

  final Widget child;

  @override
  State<CompanionSwell> createState() => _CompanionSwellState();
}

class _CompanionSwellState extends State<CompanionSwell> with TickerProviderStateMixin {
  @override
  Widget build(BuildContext context) =>
      AppMotion.reduced(context) ? widget.child : _Swell(vsync: this, child: widget.child);
}

class _Swell extends SingleChildRenderObjectWidget {
  const _Swell({required this.vsync, required super.child});

  final TickerProvider vsync;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSwell(vsync);
}

class _RenderSwell extends RenderProxyBox {
  _RenderSwell(TickerProvider vsync) {
    _ticker = vsync.createTicker(_tick);
  }

  late final Ticker _ticker;
  final _clip = LayerHandle<ClipRectLayer>();
  Duration _last = Duration.zero;
  Size? _now;

  /// How much of what is left it goes in a second, as an exponent.
  static const _rate = 16.0;

  void _tick(Duration elapsed) {
    final step = (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    final next = Size.lerp(_now, child!.size, 1 - exp(-_rate * step))!;
    final off = child!.size - next as Offset;
    _now = off.distance < 0.5 ? child!.size : next;
    if (_now == child!.size) _ticker.stop();
    markNeedsLayout();
  }

  @override
  void performLayout() {
    child!.layout(constraints.loosen(), parentUsesSize: true);
    final now = _now ??= child!.size;
    if (now != child!.size && !_ticker.isActive) {
      _last = Duration.zero;
      unawaited(_ticker.start());
    }
    size = constraints.constrain(now);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // What it has not come round yet is not seen.
    if (_now != child!.size) {
      final seen = Offset.zero & size;
      _clip.layer = context.pushClipRect(needsCompositing, offset, seen, super.paint, oldLayer: _clip.layer);
    } else {
      _clip.layer = null;
      super.paint(context, offset);
    }
  }

  @override
  void detach() {
    _ticker.stop();
    _now = null;
    super.detach();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clip.layer = null;
    super.dispose();
  }
}

// ── What she says ────────────────────────────────────────────────────────

/// A stretch of a reply: words for one bubble, or something as [wide] as it is given (code, a
/// table, a picture, a view), which stands on its own.
typedef CompanionTalkPart = ({String text, bool wide});

/// A reply as she would say it: each short sentence at its head by itself, and once she goes on
/// at length, the rest together. Only what is already said decides, so a reply still coming
/// never has a cut taken back. [marked]: drawn as Markdown, where some of it is not words.
List<CompanionTalkPart> companionTalkParts(String text, {bool marked = true}) {
  // A reference here is explained somewhere else: it is all one text.
  if (marked && _definition.hasMatch(text)) return [(text: text, wide: false)];
  final parts = <CompanionTalkPart>[];
  final words = <String>[];
  var long = false;
  void close() {
    if (words.isNotEmpty) parts.add((text: words.join('\n\n'), wide: false));
    words.clear();
  }

  final segments = [for (final segment in splitStreamSegments(text)) ..._fences(segment)];
  for (final (index, segment) in segments.indexed) {
    if (marked && _open.hasMatch(segment)) {
      // It may go on past blank lines: from here on it is not taken apart.
      close();
      parts.add((text: segments.skip(index).join('\n\n'), wide: segment.startsWith('{')));
      return parts;
    }
    if (marked && _wide.hasMatch(segment)) {
      close();
      parts.add((text: segment, wide: true));
      continue;
    }
    words.add(segment);
    final short = !long && segment.length <= 64 && !_structure.hasMatch(segment) && parts.length < _most;
    if (!short) {
      long = true;
    } else if (!_leadsOn.hasMatch(segment)) {
      close();
    }
  }
  close();
  return parts;
}

/// No more bubbles than this out of one reply's words.
const _most = 3;

final _definition = RegExp(r'^ {0,3}\[[^\]]+\]:', multiLine: true);
final _open = RegExp(r'^\s*(?:\{|<(?!https?:)|\\\[|\$\$)');

/// Code, a table, or nothing but a picture, however much of it is there yet.
final _wide = RegExp(r'^\s*(?:`{3}|~{3}|\||!\[[^\]]*(?:\](?:\([^)]*\)?)?)?\s*$)');
final _structure = RegExp(r'^\s*(?:#|>|[-*+]\s|\d+[.)]\s)');
final _leadsOn = RegExp(r'[:：]\**\s*$');
final _fence = RegExp(r'^(`{3,}|~{3,}).*(?:\n[\s\S]*?)??(?:\n\1[`~]*[ \t]*$|(?![\s\S]))', multiLine: true);

/// [segment] with the code in it apart from the words written right up against it.
Iterable<String> _fences(String segment) sync* {
  var from = 0;
  for (final fence in _fence.allMatches(segment)) {
    if (fence.start > from) yield segment.substring(from, fence.start).trimRight();
    yield fence.group(0)!.trimRight();
    from = fence.end;
  }
  if (segment.substring(from).trim() case final rest when rest.isNotEmpty) yield from == 0 ? segment : rest;
}

/// Her words in bubbles, the water she thinks in standing in the first of them until they come.
class CompanionHerTalk extends StatefulWidget {
  const CompanionHerTalk({super.key, this.entry, this.scope, this.follows = false, this.followed = false});

  /// Null: she is about to speak.
  final CompanionLogEntry? entry;
  final CompanionLogRichScope? scope;
  final bool follows;
  final bool followed;

  /// Between two bubbles of one side, and between one and what is not a bubble.
  static const near = 4.0;
  static const apart = 9.0;

  @override
  State<CompanionHerTalk> createState() => _CompanionHerTalkState();
}

class _CompanionHerTalkState extends State<CompanionHerTalk> {
  String? _text;
  List<CompanionTalkPart> _parts = const [(text: '', wide: false)];

  /// How many there were when this was first drawn: the ones after come in as they are said.
  int? _first;

  /// Each part as last drawn, and what it was drawn from: only the one she is at changes.
  final _drawn = <(Object, Widget)>[];

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    if (entry != null && entry.text != _text) {
      _text = entry.text;
      _parts = companionTalkParts(entry.text, marked: entry.messageId != null);
    }
    _first ??= _parts.length;
    final foot = _parts.lastIndexWhere((part) => !part.wide);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [for (final index in Iterable<int>.generate(_parts.length)) _part(index, foot: index == foot)],
    );
  }

  Widget _part(int index, {required bool foot}) {
    final entry = widget.entry, part = _parts[index];
    final last = index == _parts.length - 1;
    final streaming = last && (entry?.streaming ?? false);
    final after = index > 0 && !_parts[index - 1].wide;
    final follows = index == 0 ? widget.follows : after;
    final followed = last ? widget.followed : !_parts[index + 1].wide;
    final made = (entry == null, part, streaming, foot, follows, followed);
    // A view in it reads its answers from the scope round it.
    final still = !part.wide && !part.text.contains('```');
    if (still && index < _drawn.length && _drawn[index].$1 == made) return _drawn[index].$2;

    final words = CompanionHerWords(
      entry: entry == null
          ? null
          : CompanionLogEntry.her(part.text, messageId: entry.messageId, at: entry.at, streaming: streaming),
      whole: entry?.text,
      scope: widget.scope,
    );
    final drawn = CompanionArrive(
      key: ValueKey(index),
      arriving: index >= _first!,
      from: CompanionArrival.hers,
      child: Padding(
        padding: EdgeInsets.only(
          top: index == 0
              ? 0
              : part.wide || !after
              ? CompanionHerTalk.apart
              : CompanionHerTalk.near,
        ),
        child: part.wide
            ? part.text.trimLeft().startsWith('|')
                  ? CompanionLogPane(
                      child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 12), child: words),
                    )
                  : words
            : CompanionBubble(follows: follows, followed: followed, tail: foot && !widget.followed, child: words),
      ),
    );
    index < _drawn.length ? _drawn[index] = (made, drawn) : _drawn.add((made, drawn));
    return drawn;
  }
}
