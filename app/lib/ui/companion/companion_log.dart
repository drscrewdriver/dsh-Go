// 伙伴小屋's log: everything said in this room, newest at the bottom, scrolling up reads back,
// and in full mode reaching the top fetches what came before.
//
// In her room it is water that comes up around her (companion_log_water.dart): to her waist
// ([CompanionLogLayout.half]), or all the way ([CompanionLogLayout.full]), she in a glass ball
// at the surface, the room's view for getting things done. What she sent reads there as the
// chat reads it (Markdown, images, views to answer, files) and opens over her room. The tavern
// keeps the whole-screen veil ([CompanionLogLayout.page]).

import 'dart:async';
import 'dart:math' show max, min;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show DeviceGestureSettings;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliverMultiBoxAdaptor;
import 'package:flutter/scheduler.dart' show SchedulerPhase;

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../chat/widgets/tool_images.dart' show ToolImages;
import '../common/edge_fade.dart';
import '../common/expand_reveal.dart';
import '../common/pressable.dart';
import '../common/sliding_number.dart';
import '../hive/room_page.dart';
import '../theme/app_icons.dart';
import '../theme/motion.dart';
import '../theme/semantic_colors.dart';
import '../theme/surfaces.dart';
import '../theme/typography.dart';
import 'companion_backdrop.dart' show companionNight;
import 'companion_chrome.dart' show CompanionActivity, CompanionHerName, companionActivityLabel, companionEdge;
import 'companion_empty.dart';
import 'companion_hive_card.dart';
import 'companion_keys.dart';
import 'companion_log_entries.dart';
import 'companion_log_rows.dart';
import 'companion_log_veil.dart';
import 'companion_log_water.dart';
import 'companion_orb.dart';
import 'companion_process_card.dart' show CompanionProcessCard;
import 'companion_talk.dart';
import 'companion_tide.dart';
import 'companion_tool_card.dart' show CompanionToolEntry;
import 'companion_water.dart' show CompanionPondering;

export 'companion_log_entries.dart';
export 'companion_log_rows.dart' show CompanionLogRichScope;

/// Her colour in the log: the pink of her bond pearls.
const companionLogHerTone = Color(0xFFFF9DB5);

/// The person's colour in the log: the light water blue of the room's pills.
const companionLogYouTone = Color(0xFF9FD8F2);

/// The backlog. [onLoadOlder] is there while there is more to fetch (full
/// mode), and [history] counts what has been fetched (every item, shown or
/// not), so a fetch that brought nothing can be told from one that brought only
/// what the log leaves out. [onOpenChat] when the conversation also lives in
/// the main chat, for its tool details.
class CompanionLog extends StatefulWidget {
  const CompanionLog({
    super.key,
    required this.entries,
    required this.name,
    required this.onClose,
    this.onLoadOlder,
    this.loadingOlder = false,
    this.history = 0,
    this.onOpenChat,
    this.onOpenRoom,
    this.onOpenHive,
    this.hiveAutoApprove = false,
    this.onAskCompanion,
    this.scrim,
    this.herTone = companionLogHerTone,
    this.youTone = companionLogYouTone,
    this.layout = CompanionLogLayout.page,
    this.bubbles = false,
    this.onExpand,
    this.activity,
    this.richScope,
    this.sessionId,
    this.bottomInset = 0,
    this.halfTop = companionLogHalfTop,
    this.onPortrait,
    this.onCarry,
    this.low,
    this.orbFrame = CompanionOrbFrame.none,
    this.onOrbFrame,
    this.onLeave,
    this.onShrink,
    this.showProcess = false,
    this.onToggleShowProcess,
    this.onSay,
  });

  final List<CompanionLogEntry> entries;

  /// The veil over the stage, top to bottom; null: 伙伴小屋's night blue.
  /// A page with its own look (the tavern's 视觉小说) passes its colours.
  final List<Color>? scrim;

  /// The speakers' name colours.
  final Color herTone;
  final Color youTone;

  /// Her name, over her lines.
  final String name;
  final VoidCallback onClose;
  final Future<void> Function()? onLoadOlder;
  final bool loadingOlder;
  final int history;
  final VoidCallback? onOpenChat;

  /// Optional override when tapping a room pill in a tool card; defaults to
  /// navigating to [RoomPage.route].
  final ValueChanged<String>? onOpenRoom;

  /// To all the rooms of the hive; its key is in the full log's bar.
  final VoidCallback? onOpenHive;

  /// What she does in the hive is allowed without asking: marked on its key.
  final bool hiveAutoApprove;

  /// Optional quick-prompt callback wired to [CompanionHiveCard.onAskCompanion].
  final ValueChanged<String>? onAskCompanion;

  final CompanionLogLayout layout;

  /// In her room, what is said stands in bubbles ([CompanionTalk]) and not on the page.
  final bool bubbles;

  /// Half to full: the handle pulled up.
  final VoidCallback? onExpand;

  /// What she's doing, under her name in the full log.
  final CompanionActivity? activity;

  final CompanionLogRichScope? richScope;

  /// The host conversation (full mode): the files her turns left open from it.
  final String? sessionId;

  /// Kept clear at the bottom for the room's input over the drawer.
  final double bottomInset;

  /// Where the half drawer starts, as a share of the height from the top.
  final double halfTop;

  /// The full log's window for her, in this widget's own coordinates: where
  /// her stage is to put her head.
  final void Function(Offset center, double radius)? onPortrait;

  /// Her ball on its way between the surface and the bar: her stage is moved by this in the same
  /// frame, rather than told where to go, so that she never leaves the glass.
  final ValueChanged<Matrix4>? onCarry;

  /// How high the water at the foot of her stage stands, for the log to come up from and go
  /// back to.
  final double Function()? low;

  /// Where the person has moved her in that window, and how to move her: a
  /// long press on the ball, then a finger to move her and two to grow or
  /// shrink her. [settled] once a move is over (or put back), to keep.
  final CompanionOrbFrame orbFrame;
  final void Function(CompanionOrbFrame frame, {required bool settled})? onOrbFrame;

  /// Out of her room altogether, from the full log (it is a view of the room,
  /// not something over it); null: the full log only puts itself away.
  final VoidCallback? onLeave;

  /// Full to half: its top pulled down. A double tap on her ball is
  /// [onClose], her stage again.
  final VoidCallback? onShrink;

  /// Whether thinking and tool process details are shown in the log.
  /// Defaults to `false` for a serene companion chat experience.
  final bool showProcess;

  /// Shows or hides them, from under the search.
  final VoidCallback? onToggleShowProcess;

  /// Says a line as the person's own: the ways to begin, while nothing has been said.
  final ValueChanged<String>? onSay;

  @override
  State<CompanionLog> createState() => _CompanionLogState();
}

/// Where the half drawer starts: she has the screen above it.
const companionLogHalfTop = 0.42;

/// Where the person has put her in the full log's ball, from her own framing:
/// moved [dx], [dy] of its radius (right, down) and grown [zoom] times.
@immutable
class CompanionOrbFrame {
  const CompanionOrbFrame({this.dx = 0, this.dy = 0, this.zoom = 1});

  static const none = CompanionOrbFrame();

  final double dx;
  final double dy;
  final double zoom;

  /// Kept to where some of her is still in the ball: her framing fills it, so
  /// moved no further than she has grown, she still reaches its middle. Two
  /// radii at most, as far as her stage moves her.
  CompanionOrbFrame clamped() {
    final grown = zoom.clamp(0.6, 2.5);
    final reach = min(grown, 2.0);
    return CompanionOrbFrame(dx: dx.clamp(-reach, reach), dy: dy.clamp(-reach, reach), zoom: grown);
  }

  String encode() => '$dx,$dy,$zoom';

  /// Null for anything [encode] didn't write.
  static CompanionOrbFrame? decode(String? raw) {
    final parts = raw?.split(',');
    if (parts == null || parts.length != 3) return null;
    final [dx, dy, zoom] = [for (final part in parts) double.tryParse(part)];
    if (dx == null || dy == null || zoom == null || !dx.isFinite || !dy.isFinite || !(zoom > 0)) return null;
    return CompanionOrbFrame(dx: dx, dy: dy, zoom: zoom).clamped();
  }

  @override
  bool operator ==(Object other) =>
      other is CompanionOrbFrame && other.dx == dx && other.dy == dy && other.zoom == zoom;

  @override
  int get hashCode => Object.hash(dx, dy, zoom);
}

class _CompanionLogState extends State<CompanionLog> with TickerProviderStateMixin {
  final _scroll = ScrollController();
  final _search = TextEditingController();

  /// Half (0) to all the way (1).
  late final AnimationController _level;

  /// Her ball at the surface (0) or gone into the bar (1).
  late final AnimationController _fold;

  /// A ring going out from her along the surface.
  late final AnimationController _ripple;

  /// Whether what is said is in bubbles as drawn now, and the lines in sight: changed over,
  /// they go under, are set the other way, and come back where they were being read.
  late bool _bubbles = widget.bubbles;
  late final AnimationController _set;
  bool _setting = false;
  final _listKey = GlobalKey();

  /// Lines of talk as last drawn, and what each was drawn from: with something being said, the
  /// ones before it are not drawn again.
  final _drawn = <Object, (Object, Widget)>{};

  /// The last fetch brought nothing (it failed): no more on its own.
  bool _stalled = false;

  /// A fetch is out: one at a time, over when its future is.
  bool _fetching = false;

  CompanionLogFilter _filter = CompanionLogFilter.all;
  bool _searching = false;
  String _query = '';

  /// Runs of narration opened up, by their first line.
  final _opened = Set<CompanionLogEntry>.identity();

  /// What the last build showed, and what of it is only now coming in.
  List<CompanionLogRow> _rows = const [];
  Set<Object>? _known;
  Object? _knownAs;
  Set<Object> _fresh = const {};

  /// Reading further up: far enough for the ball to go into the bar.
  bool _up = false;

  /// The newest row when the person left the bottom. What comes after waits below it, so the
  /// lines being read stand still.
  CompanionLogRow? _left;

  /// How much had been said when she was asked: she thinks below the asking, not above it.
  int _asked = 0;

  (Offset, double)? _portrait;

  /// Where everything stands at this moment, as last laid out.
  CompanionLogPlace Function()? _place;

  /// The water coming up under the log, and whether it is all the way up: only then does nothing
  /// but the ball show her stage, and the ball may take it along.
  Animation<double> _rise = kAlwaysCompleteAnimation;
  bool _afloat = false;

  /// How far the full log's top has been pulled.
  double _pull = 0;

  /// Moving her in her ball (a long press on it): where she was as the
  /// fingers came down, where they came down, and where she was last moved
  /// (the log may not have been rebuilt with it before the fingers lift).
  /// [_frameMoving] while a gesture is moving her: its end keeps her there.
  bool _framing = false;
  bool _frameMoving = false;
  CompanionOrbFrame _frameFrom = CompanionOrbFrame.none;
  Offset _frameFocal = Offset.zero;
  late CompanionOrbFrame _frameLast = widget.orbFrame;

  /// Where one finger came down on her ball's stretch, until a move of it
  /// starts there: what it moved before it counted as a move moves her too.
  Offset? _frameDown;
  int _frameFingers = 0;

  bool get _veil => widget.layout == CompanionLogLayout.page;
  bool get _full => widget.layout == CompanionLogLayout.full;

  @override
  void initState() {
    super.initState();
    _level = AnimationController(vsync: this, value: _full ? 1 : 0)..addListener(_rose);
    _fold = AnimationController(vsync: this)..addListener(_carry);
    _ripple = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
    _set = AnimationController(vsync: this, value: 1);
    if (!_veil) _scroll.addListener(_moved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _drawn.clear();
    final rise = CompanionTide.riseOf(context) ?? kAlwaysCompleteAnimation;
    if (rise != _rise) {
      _rise.removeListener(_rose);
      _rise = rise..addListener(_rose);
    }
    _settle();
  }

  @override
  void didUpdateWidget(CompanionLog old) {
    super.didUpdateWidget(old);
    if (!_frameMoving && widget.orbFrame != old.orbFrame) _frameLast = widget.orbFrame;
    if (widget.activity == CompanionActivity.thinking && old.activity != CompanionActivity.thinking) {
      _asked = old.activity == CompanionActivity.speaking ? 0 : old.entries.length;
    }
    // Her ball is the full log's alone: a finger still on it moves her no more.
    if (!_full || widget.onOrbFrame == null) _framing = _frameMoving = false;
    if (widget.name != old.name) _drawn.clear();
    if (widget.bubbles != _bubbles) unawaited(_reset());
    _settle();
  }

  @override
  void dispose() {
    _rise.removeListener(_rose);
    _scroll.dispose();
    _search.dispose();
    _level.dispose();
    _fold.dispose();
    _ripple.dispose();
    _set.dispose();
    super.dispose();
  }

  // ── Where the water stands ─────────────────────────────────────────────

  /// Her ball is in the bar while the person reads back or types: the lines get its room.
  bool get _folded => _afloat && !_framing && (_up || MediaQuery.viewInsetsOf(context).bottom > 80);

  bool get _risen => _full && _rise.value > 0.97 && _level.value > 0.97;

  void _rose() {
    if (_risen != _afloat) _settle();
  }

  void _carry() {
    final carry = widget.onCarry, place = _place;
    if (carry == null || place == null) return;
    // Her stage is not under the log: it can't be told while this is being built.
    if (WidgetsBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _carry();
      });
    } else {
      carry(_afloat ? place().carried : Matrix4.identity());
    }
  }

  void _settle() {
    final afloat = _risen;
    if (afloat != _afloat) {
      _afloat = afloat;
      _carry();
    }
    _go(_level, _full ? 1 : 0);
    _go(_fold, _folded ? 1 : 0);
  }

  void _go(AnimationController motion, double to) {
    if (AppMotion.reduced(context)) {
      motion.value = to;
    } else if (_heading[motion] != to) {
      motion.animateTo(to, duration: CompanionStageEase.duration, curve: const CompanionStageEase());
    }
    _heading[motion] = to;
  }

  /// Where each is going, so a rebuild on the way doesn't start it over.
  late final _heading = {_level: _level.value, _fold: 0.0};

  void _moved() {
    final offset = _scroll.offset;
    final up = offset > (_up ? 16 : 72);
    if (up != _up) {
      _up = up;
      _settle();
      setState(() {});
    }
    final away = offset > (_left == null ? 160 : 24);
    if (away != (_left != null)) setState(() => _left = away ? _rows.lastOrNull : null);
  }

  void _toLatest() {
    if (_left != null) setState(() => _left = null);
    if (!_scroll.hasClients) return;
    final far = _scroll.position.viewportDimension * 1.5;
    // From far up it comes in from just above, not through everything between.
    if (_scroll.offset > far) _scroll.jumpTo(far);
    final time = AppMotion.of(context, AppMotion.emphasized);
    time == Duration.zero ? _scroll.jumpTo(0) : unawaited(_scroll.animateTo(0, duration: time, curve: AppMotion.glide));
  }

  // ── Page or talk ───────────────────────────────────────────────────────

  Future<void> _reset() async {
    if (_setting) return;
    _setting = true;
    final still = AppMotion.reduced(context) || !TickerMode.valuesOf(context).enabled;
    await (still ? Future<void>.value() : _set.animateTo(0, duration: AppMotion.press));
    while (mounted && widget.bubbles != _bubbles) {
      final reading = _reading();
      setState(() => _bubbles = widget.bubbles);
      if (reading != null) await _backTo(reading);
    }
    _setting = false;
    if (!mounted) return;
    still ? _set.value = 1 : unawaited(_set.animateTo(1, duration: AppMotion.standard, curve: AppMotion.enter));
  }

  RenderSliverMultiBoxAdaptor? get _lines {
    RenderSliverMultiBoxAdaptor? found;
    void look(RenderObject object) =>
        object is RenderSliverMultiBoxAdaptor ? found ??= object : object.visitChildren(look);
    if (_listKey.currentContext?.findRenderObject() case final list?) look(list);
    return found;
  }

  /// From the list's start to the middle of what is in sight.
  double get _middle => _scroll.offset + _scroll.position.viewportDimension / 2 - widget.bottomInset;

  /// Which line is in the middle of what is in sight, and how far into it that is; null at the
  /// newest, which stays in sight by itself.
  (int, double)? _reading() {
    final lines = _lines;
    if (lines == null || !_scroll.hasClients || _scroll.offset < 24) return null;
    for (var line = lines.firstChild; line != null; line = lines.childAfter(line)) {
      final into = _middle - lines.childScrollOffset(line)!;
      if (into < line.size.height) return (lines.indexOf(line), (into / line.size.height).clamp(0, 1));
    }
    return null;
  }

  /// Where [reading] is once every line has another height: the list only knows those near it,
  /// so it is gone after until it is among them.
  Future<void> _backTo((int, double) reading) async {
    final (index, into) = reading;
    for (var tries = 0; tries < 12; tries++) {
      await WidgetsBinding.instance.endOfFrame;
      final lines = mounted && _scroll.hasClients ? _lines : null;
      final last = lines?.lastChild;
      if (last == null) return;
      var line = lines!.firstChild;
      while (line != null && lines.indexOf(line) != index) {
        line = lines.childAfter(line);
      }
      final to = line == null
          ? (lines.childScrollOffset(last)! + last.size.height) / (lines.indexOf(last) + 1) * index
          : lines.childScrollOffset(line)! + line.size.height * into;
      _scroll.jumpTo((_scroll.offset + to - _middle).clamp(0, _scroll.position.maxScrollExtent));
      if (line != null) return;
    }
  }

  // ── Moving her in her ball ─────────────────────────────────────────────

  void _startFraming() {
    if (widget.onOrbFrame == null) return;
    Feel.press();
    setState(() {
      _framing = true;
      _closeSearch();
    });
    _settle();
  }

  void _frameStart(Offset focal, {int fingers = 1}) {
    _frameMoving = true;
    _frameFrom = _frameLast;
    _frameFocal = fingers == 1 ? _frameDown ?? focal : focal;
    _frameDown = null;
  }

  void _frameTo(Offset focal, double scale) {
    if (!_frameMoving) return;
    const radius = companionOrbSize / 2;
    final moved = focal - _frameFocal;
    _frameLast = CompanionOrbFrame(
      dx: _frameFrom.dx + moved.dx / radius,
      dy: _frameFrom.dy + moved.dy / radius,
      zoom: _frameFrom.zoom * scale,
    ).clamped();
    widget.onOrbFrame?.call(_frameLast, settled: false);
  }

  /// Kept where it left her, if it moved her.
  void _frameEnd() {
    if (!_frameMoving) return;
    _frameMoving = false;
    if (_frameLast != _frameFrom) widget.onOrbFrame?.call(_frameLast, settled: true);
  }

  /// Taken from the finger (the system's): back where she was before it.
  void _frameCancel() {
    if (!_frameMoving) return;
    _frameMoving = false;
    _frameLast = _frameFrom;
    widget.onOrbFrame?.call(_frameFrom, settled: false);
  }

  void _stopFraming() {
    _frameEnd();
    setState(() => _framing = false);
    _settle();
  }

  /// Her own framing again: a finger still moving her moves her no more.
  void _resetFrame() {
    _frameMoving = false;
    _frameLast = CompanionOrbFrame.none;
    widget.onOrbFrame?.call(CompanionOrbFrame.none, settled: true);
  }

  // ── Earlier history ────────────────────────────────────────────────────

  Future<void> _load() async {
    final load = widget.onLoadOlder;
    if (load == null || widget.loadingOlder || _fetching) return;
    _fetching = true;
    final before = widget.history;
    try {
      await load();
      // What it brought reaches this widget with the next build.
      await WidgetsBinding.instance.endOfFrame;
    } on Object {
      // Counted below as bringing nothing.
    }
    if (!mounted) return;
    _fetching = false;
    if (widget.history <= before) {
      setState(() => _stalled = true);
    } else {
      // Brought something, maybe nothing the log shows: on to the next page.
      WidgetsBinding.instance.addPostFrameCallback((_) => _fillUp());
    }
  }

  void _retry() {
    setState(() => _stalled = false);
    unawaited(_load());
  }

  /// Near the top (the end of a reversed list): fetch what came before.
  bool _onScroll(ScrollNotification notification) {
    // The history's own scrolling, not a wide formula's or table's inside it.
    if (notification.depth == 0 && !_stalled && notification.metrics.extentAfter < 240) unawaited(_load());
    return false;
  }

  /// A log too short to scroll never scrolls near its top: look after layout.
  /// One with nothing to show yet has no list at all: fetch on.
  void _fillUp() {
    if (!mounted || _stalled || _narrowed) return;
    if (_shown.isEmpty || (_scroll.hasClients && _scroll.position.extentAfter < 240)) unawaited(_load());
  }

  // ── What of it shows ───────────────────────────────────────────────────

  void _closeSearch() {
    _searching = false;
    _search.clear();
    _query = '';
    _filter = CompanionLogFilter.all;
  }

  /// A filter or a search is on: earlier history comes a page per tap, not on
  /// its own (a rare match would otherwise fetch the whole conversation).
  /// Only in the full log, where they can be seen and changed; the half log
  /// shows everything, and they are back when it opens up again.
  bool get _narrowed => _full && (_filter != CompanionLogFilter.all || _query.trim().isNotEmpty);

  bool _visibleUnderProcessToggle(CompanionLogEntry entry) {
    if (widget.showProcess) return true;
    return switch (entry.speaker) {
      CompanionLogSpeaker.thinking => false,
      // Keep generated/captured images visible even when tool process cards are hidden.
      CompanionLogSpeaker.narration => entry.tool?.hasImages == true,
      _ => true,
    };
  }

  /// What the process toggle, filter, and search leave.
  List<CompanionLogEntry> get _shown {
    final base = widget.showProcess
        ? widget.entries
        : [
            for (final entry in widget.entries)
              if (_visibleUnderProcessToggle(entry)) entry,
          ];
    if (!_narrowed) return base;
    final query = _query.trim().toLowerCase();
    return [
      for (final entry in base)
        if (switch (_filter) {
              CompanionLogFilter.all => true,
              CompanionLogFilter.hive => entry.isHive,
              CompanionLogFilter.media => entry.media,
              CompanionLogFilter.screen => entry.screen,
            } &&
            (query.isEmpty || _matchesQuery(entry, query)))
          entry,
    ];
  }

  static bool _matchesQuery(CompanionLogEntry entry, String query) {
    if (entry.text.toLowerCase().contains(query)) return true;
    final tool = entry.toolEntry;
    if (tool == null) return false;
    if (tool.verb.toLowerCase().contains(query)) return true;
    if (tool.resolvedRoomTitle?.toLowerCase().contains(query) ?? false) return true;
    if (tool.errorText?.toLowerCase().contains(query) ?? false) return true;
    return false;
  }

  /// She is about to say something and nothing in the log shows it yet.
  bool _ponderingAfter(CompanionLogEntry? last) =>
      !_veil &&
      !_narrowed &&
      widget.activity == CompanionActivity.thinking &&
      (last?.speaker == CompanionLogSpeaker.you || widget.entries.length > _asked) &&
      !(last != null && last.streaming) &&
      !(widget.showProcess && (last?.toolEntry?.isRunning ?? false));

  /// The rows to show, less those that wait below while the person reads further up, and how
  /// many of those say something.
  (List<CompanionLogRow>, int) _rowsNow(List<CompanionLogEntry> entries) {
    final rows = companionLogRows(
      entries,
      fold: !_veil,
      stamps: !_veil,
      process: widget.showProcess,
      talk: _bubbles,
      pondering: _ponderingAfter(entries.lastOrNull),
    );
    final left = _left;
    if (left == null || _narrowed) return (rows, 0);
    final at = rows.lastIndexWhere((row) => row.key == left.key);
    // Gone, or the person said something: down to it.
    if (at < 0 || rows.skip(at + 1).any((row) => row.yours)) {
      _left = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toLatest();
      });
      return (rows, 0);
    }
    final spoke = left.entry == null && rows[at].entry != null ? 1 : 0;
    return (
      [...rows.take(at), rows[at].steps == null ? rows[at].holding(left.entry) : rows[at]],
      rows.skip(at + 1).where((row) => row.told).length + spoke,
    );
  }

  /// Notes which of [rows] are only now coming in: new ones at the end, while what is shown
  /// was not itself changed under them.
  void _note(List<CompanionLogRow> rows) {
    final shownAs = (_filter, _query, widget.showProcess);
    final known = _known;
    var fresh = const <Object>{};
    if (known != null && _knownAs == shownAs) {
      var from = rows.length;
      while (from > 0 && !known.contains(rows[from - 1].key)) {
        from--;
      }
      // Many at once is a conversation being read in, not one going on.
      if (rows.length - from <= 4 && (from > 0 || known.isEmpty)) {
        fresh = {for (final row in rows.skip(from)) row.key};
      }
    }
    _rows = rows;
    _known = {for (final row in rows) row.key};
    _drawn.removeWhere((key, _) => !_known!.contains(key));
    _knownAs = shownAs;
    if (fresh.isEmpty) return;
    _fresh = fresh;
    final said = rows.any((row) => fresh.contains(row.key) && (row.yours || row.entry?.streaming == true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fresh = const {};
      if (said && mounted && !AppMotion.reduced(context)) unawaited(_ripple.forward(from: 0));
    });
  }

  void _openRoom(String roomId) {
    final custom = widget.onOpenRoom;
    if (custom != null) {
      custom(roomId);
      return;
    }
    unawaited(Navigator.of(context).push(RoomPage.route(roomId)));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onLoadOlder != null && !widget.loadingOlder && !_stalled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _fillUp());
    }
    final (rows, waiting) = _rowsNow(_shown);
    _note(rows);
    return _veil ? _page(context, rows) : _room(context, rows, waiting);
  }

  // ── The lines ──────────────────────────────────────────────────────────

  Widget _list(BuildContext context, List<CompanionLogRow> rows, {required EdgeInsets padding}) {
    final l10n = context.l10n;
    final narrowed = _narrowed;
    final older = widget.onLoadOlder != null || widget.loadingOlder;
    // Asked for by tap: narrowed, or after a fetch that brought nothing.
    final byTap = narrowed || _stalled;
    if (rows.isEmpty) {
      final waiting = older && !byTap || widget.loadingOlder;
      // Clear of her input and the keyboard, as the list is; scrolls when short.
      return Padding(
        padding: EdgeInsets.only(bottom: padding.bottom),
        child: waiting
            ? const Center(child: CompanionPondering())
            : !narrowed && !older && !_veil
            ? CompanionLogBeginning(onSay: widget.onSay)
            : Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        narrowed ? l10n.companionLogNoMatch : l10n.companionLogEmpty,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: DshColors.of(context).textTertiary),
                      ),
                      if (older) TextButton(onPressed: _retry, child: Text(l10n.companionLogOlder)),
                    ],
                  ),
                ),
              ),
      );
    }
    final list = ListView.builder(
      key: _listKey,
      controller: _scroll,
      reverse: true,
      padding: padding,
      itemCount: rows.length + (older ? 1 : 0),
      findChildIndexCallback: (key) {
        final at = rows.indexWhere((row) => row.key == (key as ValueKey<Object>).value);
        return at < 0 ? null : rows.length - 1 - at;
      },
      itemBuilder: (context, index) {
        if (index == rows.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: byTap && !widget.loadingOlder
                  ? TextButton(onPressed: _retry, child: Text(l10n.companionLogOlder))
                  : const CompanionPondering(),
            ),
          );
        }
        return _row(rows[rows.length - 1 - index]);
      },
    );
    return NotificationListener<ScrollNotification>(onNotification: older && !narrowed ? _onScroll : null, child: list);
  }

  Widget _row(CompanionLogRow row) {
    final key = ValueKey<Object>(row.key);
    if (_veil) {
      return CompanionVeilLine(
        key: key,
        row: row,
        name: widget.name,
        herTone: widget.herTone,
        youTone: widget.youTone,
        scope: widget.richScope,
      );
    }
    final fresh = _fresh.contains(row.key);
    final entry = row.entry;
    // Plain talk, all said: nothing but these can change how it looks. A time over it is today's
    // or yesterday's by when it is drawn.
    final made = entry == null || entry.streaming || entry.rich || row.stamp != null || !row.said
        ? null
        : (entry, entry.screen, row.gap, row.follows, row.followed, fresh, _bubbles);
    if (made != null) {
      if (_drawn[row.key] case (final before, final drawn) when before == made) return drawn;
    }
    final drawn = CompanionArrive(
      key: key,
      arriving: fresh,
      from: row.yours
          ? CompanionArrival.yours
          : row.entry == null || row.entry!.speaker == CompanionLogSpeaker.her
          ? CompanionArrival.hers
          : CompanionArrival.plain,
      // She takes a breath after what was said to her.
      delay: Duration(milliseconds: row.entry == null ? 180 : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (row.stamp case final at?)
            CompanionLogTime(at: at, newDay: row.newDay, first: row.key == _rows.first.key)
          else
            SizedBox(height: row.gap),
          _body(row),
        ],
      ),
    );
    if (made != null) _drawn[row.key] = (made, drawn);
    return drawn;
  }

  Widget _body(CompanionLogRow row) {
    if (row.process) return _process(row);
    if (row.steps case final steps?) {
      final open = _opened.contains(steps.first);
      return CompanionLogAside(
        padding: const EdgeInsets.fromLTRB(13, 3, 13, 4),
        child: CompanionLogSteps(
          steps: steps,
          open: open,
          onToggle: () => setState(() => open ? _opened.remove(steps.first) : _opened.add(steps.first)),
          scope: widget.richScope,
        ),
      );
    }
    final entry = row.entry;
    switch (entry?.speaker) {
      case CompanionLogSpeaker.you:
        return Semantics(
          label: '${context.l10n.companionLogYou}：${entry!.text}',
          excludeSemantics: true,
          child: CompanionYourWords(text: entry.text, follows: row.follows, followed: row.followed),
        );
      case null || CompanionLogSpeaker.her:
        final words = _bubbles
            ? CompanionHerTalk(entry: entry, scope: widget.richScope, follows: row.follows, followed: row.followed)
            : CompanionHerWords(entry: entry, scope: widget.richScope);
        return Semantics(
          label: entry == null
              ? companionActivityLabel(context, CompanionActivity.thinking)
              : '${entry.who ?? widget.name}：${entry.text}',
          excludeSemantics: !(entry?.rich ?? false),
          child: entry != null && entry.screen && !row.follows
              ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [const CompanionScreenMark(), words])
              : words,
        );
      case CompanionLogSpeaker.files:
        return CompanionLogFiles(entry: entry!, sessionId: widget.sessionId);
      case CompanionLogSpeaker.room:
        return CompanionHiveCard(
          room: entry!.text,
          onAskCompanion: widget.onAskCompanion == null
              ? null
              : (room) => widget.onAskCompanion!(context.l10n.companionHiveAskStatusPrompt(room.view.title)),
        );
      case CompanionLogSpeaker.narration || CompanionLogSpeaker.thinking:
        // With what she does put away, only the pictures it brought are left of it.
        if (!widget.showProcess) {
          final images = ToolImages(view: entry!.tool!, inline: true);
          return widget.richScope?.call(entry, images) ?? images;
        }
        return CompanionLogAside(
          child: CompanionNarration(entry: entry!, scope: widget.richScope),
        );
    }
  }

  Widget _process(CompanionLogRow row) {
    final thoughts = <String>[];
    var thinking = false;
    Duration? thought;
    final tools = <CompanionToolEntry, CompanionLogEntry>{};
    for (final step in row.steps!) {
      if (step.speaker == CompanionLogSpeaker.thinking) {
        if (step.text.trim() case final text when text.isNotEmpty) thoughts.add(text);
        thinking = thinking || step.streaming;
        if (step.duration case final took?) thought = (thought ?? Duration.zero) + took;
      } else {
        tools[step.toolEntry!] = step;
      }
    }
    final first = row.steps!.first;
    return CompanionLogAside(
      padding: const EdgeInsets.fromLTRB(12, 2, 13, 2),
      child: CompanionProcessCard(
        key: ValueKey('companion-log-process-${first.toolEntry?.id ?? first.messageId ?? row.key}'),
        thinkingText: thoughts.isEmpty ? null : thoughts.join('\n\n'),
        thinkingStreaming: thinking,
        thinkingDuration: thought,
        tools: [...tools.keys],
        onOpenRoom: _openRoom,
        expandedImagesBuilder: (tool) {
          final step = tools[tool];
          if (step == null || step.tool == null || !step.tool!.hasImages) return null;
          final images = ToolImages(view: step.tool!);
          return widget.richScope?.call(step, images) ?? images;
        },
      ),
    );
  }

  // ── The tavern's veil ──────────────────────────────────────────────────

  Widget _page(BuildContext context, List<CompanionLogRow> rows) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final surfaces = DshSurfaces.of(context);
    final padding = MediaQuery.paddingOf(context);
    final blur = surfaces.blurEnabled;
    return Listener(
      // Nothing reaches her stage underneath while the log is open.
      behavior: HitTestBehavior.opaque,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (blur) BackdropFilter(filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: const SizedBox.expand()),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors:
                    widget.scrim ??
                    [
                      surfaces.backdropTop.withValues(alpha: blur ? 0.86 : 0.96),
                      surfaces.backdropBottom.withValues(alpha: blur ? 0.94 : 0.99),
                    ],
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(28, padding.top + 8, companionEdge, 4),
                child: Row(
                  spacing: 6,
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          l10n.companionLogTitle,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    if (widget.onOpenChat case final open?)
                      TextButton(
                        onPressed: open,
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.onSurfaceVariant,
                          shape: const StadiumBorder(),
                        ),
                        child: Text(l10n.companionLogOpenChat),
                      ),
                    CompanionKey(
                      icon: AppIcons.close,
                      label: MaterialLocalizations.of(context).closeButtonTooltip,
                      onTap: widget.onClose,
                    ),
                  ],
                ),
              ),
              Expanded(
                // The veil is translucent: the lines fade themselves, so the page behind stays clean.
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (rect) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, 0.06, 1],
                    colors: [Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF)],
                  ).createShader(rect),
                  child: _list(context, rows, padding: EdgeInsets.fromLTRB(28, 20, 28, padding.bottom + 28)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Her room ───────────────────────────────────────────────────────────

  Widget _room(BuildContext context, List<CompanionLogRow> rows, int waiting) {
    final media = MediaQuery.of(context);
    final colors = CompanionLogWaterColors.of(context);
    final rise = _rise;
    final nameHeight = media.textScaler.scale(14) * 1.45;
    // Out only once what stood on her stage is under. The first words come in over the greeting
    // as it goes.
    final edge = _bubbles ? CompanionTalk.edge : companionLogEdge;
    final lines = FadeTransition(
      opacity: rise.drive(Animatable.fromCallback(CompanionTide.out)),
      child: FadeTransition(
        opacity: _set,
        child: CompanionTalk(
          bubbles: _bubbles,
          child: AnimatedSwitcher(
            duration: AppMotion.of(context, AppMotion.standard),
            reverseDuration: AppMotion.of(context, AppMotion.quick),
            // Gone before the first words come up through where it was.
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: companionFade,
            layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
            child: KeyedSubtree(
              key: ValueKey(rows.isEmpty),
              child: _list(context, rows, padding: EdgeInsets.fromLTRB(edge, 14, edge, widget.bottomInset + 16)),
            ),
          ),
        ),
      ),
    );
    final panel = _panel(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final keyWidth = companionLogKeyWidth(size.width);
        final leftKeys = [widget.onLeave, widget.onOpenChat].nonNulls.length;
        CompanionLogPlace at({double? fold}) => CompanionLogPlace(
          size: size,
          safeTop: media.padding.top,
          halfTop: widget.halfTop,
          bottomInset: widget.bottomInset,
          leftKeys: leftKeys == 0 ? companionLogEdge : companionEdge + leftKeys * keyWidth + 4,
          rightKeys: companionEdge + (widget.onOpenHive == null ? 2 : 3) * keyWidth,
          nameHeight: nameHeight,
          level: _level.value,
          fold: fold ?? _fold.value,
          rise: rise.value,
          low: widget.low?.call() ?? 0,
        );
        _place = at;
        if (_full) _tellPortrait(at(fold: 0));
        final header = _header(context, keyWidth);
        return Listener(
          // Where a lone finger came down, for moving her from there.
          onPointerDown: (event) => _frameDown = _frameFingers++ == 0 ? event.position : null,
          onPointerUp: (_) => _frameFingers = max(0, _frameFingers - 1),
          // Before the gestures hear of it (they end a move the same way a
          // lift does): a finger the system takes doesn't keep her move.
          onPointerCancel: (_) {
            _frameFingers = max(0, _frameFingers - 1);
            _frameCancel();
          },
          child: AnimatedBuilder(
            animation: Listenable.merge([_level, _fold, rise]),
            builder: (context, _) {
              final place = at();
              return Stack(
                fit: StackFit.expand,
                children: [
                  // Her stage is above the water, not under it.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: _full ? 0 : place.surface,
                    bottom: 0,
                    child: const Listener(behavior: HitTestBehavior.opaque, child: SizedBox.expand()),
                  ),
                  IgnorePointer(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: CompanionLogWaterPainter(
                          motion: Listenable.merge([_level, _fold, rise, _ripple]),
                          place: at,
                          ripple: _ripple,
                          colors: colors,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: place.list,
                    bottom: 0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        panel,
                        Expanded(
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              lines,
                              if (rows.isNotEmpty) ...[
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  top: 0,
                                  height: 30,
                                  child: CompanionLogVeil(
                                    color: colors.at(place.list - place.surface, size.height - place.surface),
                                  ),
                                ),
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  // Down from where the newest line rests: only what goes by
                                  // under her input goes under.
                                  height: widget.bottomInset + 14,
                                  child: CompanionLogVeil(
                                    color: colors.deep,
                                    up: true,
                                    solid: max(0, widget.bottomInset - 20) / (widget.bottomInset + 14),
                                  ),
                                ),
                              ],
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: widget.bottomInset + 6,
                                child: _Latest(shown: _left != null, waiting: waiting, onTap: _toLatest),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (place.level < 1)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: place.surface,
                      child: Opacity(
                        opacity: (1 - place.level) * CompanionTide.out(place.rise),
                        child: IgnorePointer(
                          ignoring: _full,
                          child: CompanionLogGrip(
                            label: context.l10n.companionLogExpand,
                            onUp: widget.onExpand ?? () {},
                            onDown: widget.onClose,
                          ),
                        ),
                      ),
                    ),
                  if (place.level > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: -14 * (1 - place.level),
                      height: place.head,
                      child: Opacity(
                        // Once her top bar has gone.
                        opacity: CompanionTide.out(min(place.level, place.rise)),
                        child: IgnorePointer(ignoring: !_full, child: header(place)),
                      ),
                    ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  /// Where her ball floats: her stage goes there as the water comes up.
  void _tellPortrait(CompanionLogPlace place) {
    final at = (place.ball, place.radius);
    if (_portrait == at) return;
    _portrait = at;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onPortrait?.call(at.$1, at.$2);
      _carry();
    });
  }

  /// The full log's top: its keys, her ball, her name and what she's doing.
  Widget Function(CompanionLogPlace place) _header(BuildContext context, double keyWidth) {
    final l10n = context.l10n;
    final media = MediaQuery.of(context);
    final keys = Positioned(
      left: companionEdge,
      right: companionEdge,
      top: media.padding.top + 4 + (companionLogBar - companionKeySize) / 2,
      child: Row(
        children: [
          if (widget.onLeave case final leave?)
            CompanionKey(
              icon: AppIcons.back,
              label: MaterialLocalizations.of(context).backButtonTooltip,
              onTap: leave,
              width: keyWidth,
            ),
          if (widget.onOpenChat case final open?)
            CompanionKey(icon: AppIcons.conversations, label: l10n.companionLogOpenChat, onTap: open, width: keyWidth),
          const Spacer(),
          if (widget.onOpenHive case final open?)
            CompanionHiveKey(onTap: open, autoApprove: widget.hiveAutoApprove, width: keyWidth),
          CompanionKey(
            icon: AppIcons.search,
            label: l10n.companionLogSearch,
            active: _searching,
            width: keyWidth,
            onTap: () {
              _frameEnd();
              setState(() {
                _framing = false;
                _searching ? _closeSearch() : _searching = true;
              });
              _settle();
            },
          ),
          CompanionKey(
            icon: AppIcons.keyDown,
            label: widget.onShrink == null ? l10n.companionLogCollapse : l10n.companionLogHalf,
            width: keyWidth,
            onTap: () {
              _frameEnd();
              (widget.onShrink ?? widget.onClose)();
            },
          ),
        ],
      ),
    );
    final name = Semantics(
      header: true,
      child: CompanionHerName(
        name: widget.name,
        doing: widget.activity == null ? null : companionActivityLabel(context, widget.activity!),
      ),
    );
    // Her ball: a double tap on her and she comes back out into her room; a long press and she
    // can be moved in it (a finger kept down moves her at once).
    final ball = Semantics(
      button: true,
      label: _framing ? l10n.companionOrbFrameHint : l10n.companionLogCollapse,
      onTap: _framing ? null : widget.onClose,
      onLongPress: widget.onOrbFrame == null || _framing ? null : _startFraming,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: _framing ? null : widget.onClose,
        onLongPressStart: widget.onOrbFrame == null
            ? null
            : (details) {
                if (!_framing) _startFraming();
                _frameDown = null;
                _frameStart(details.globalPosition);
              },
        onLongPressMoveUpdate: widget.onOrbFrame == null ? null : (details) => _frameTo(details.globalPosition, 1),
        onLongPressEnd: widget.onOrbFrame == null ? null : (_) => _frameEnd(),
        onLongPressCancel: widget.onOrbFrame == null ? null : _frameCancel,
        child: FittedBox(
          clipBehavior: Clip.none,
          child: CompanionOrb(activity: widget.activity, framing: _framing),
        ),
      ),
    );
    final pulls = !_framing && widget.onShrink != null;
    // Her ball and name pulled down: the half log, she above it. Moving her in the ball, the
    // same stretch moves her: a finger to move her, two to grow or shrink her, from the first
    // few pixels (a drag's usual slop would leave her behind the finger).
    return (place) => MediaQuery(
      data: _framing ? media.copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 6)) : media,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: pulls ? (_) => _pull = 0 : null,
        onVerticalDragUpdate: pulls ? (details) => _pull += details.delta.dy : null,
        onVerticalDragEnd: pulls
            ? (details) {
                if (_pull > 40 || (details.primaryVelocity ?? 0) > 400) widget.onShrink!();
              }
            : null,
        onScaleStart: _framing ? (details) => _frameStart(details.focalPoint, fingers: details.pointerCount) : null,
        onScaleUpdate: _framing ? (details) => _frameTo(details.focalPoint, details.scale) : null,
        onScaleEnd: _framing ? (_) => _frameEnd() : null,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            keys,
            Positioned.fromRect(
              rect: place.bubble,
              child: Opacity(opacity: ((120 - place.bubble.width / 2) / 70).clamp(0, 1), child: ball),
            ),
            Positioned.fromRect(
              rect: place.name,
              child: Align(
                alignment: Alignment.lerp(Alignment.center, Alignment.centerLeft, place.aside)!,
                // It would stand across her until the glass has closed above it.
                child: Opacity(opacity: (1 - (place.bubble.width / 2 - place.radius) / 24).clamp(0, 1), child: name),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Under the bar while it is wanted: finding something said, or moving her in her ball.
  Widget _panel(BuildContext context) =>
      ExpandReveal(open: _full && (_searching || _framing), child: _framing ? _frameBar(context) : _searchBar(context));

  /// While she's being moved in her ball: how, putting her back, and done.
  Widget _frameBar(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(companionLogEdge, 6, 16, 6),
      child: Row(
        spacing: 2,
        children: [
          Expanded(
            child: Text(
              l10n.companionOrbFrameHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
            ),
          ),
          _Chip(label: l10n.companionOrbFrameReset, selected: false, onTap: _resetFrame),
          _Chip(label: l10n.companionOrbFrameDone, selected: true, onTap: _stopFraming),
        ],
      ),
    );
  }

  Widget _searchBar(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: DecoratedBox(
            decoration: ShapeDecoration(color: scheme.onSurface.withValues(alpha: 0.06), shape: const StadiumBorder()),
            child: SizedBox(
              height: 40,
              child: Row(
                spacing: 9,
                children: [
                  const SizedBox(width: 5),
                  Icon(AppIcons.search, size: 16, color: colors.textTertiary),
                  Expanded(
                    child: TextField(
                      controller: _search,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      style: theme.textTheme.bodyMedium,
                      decoration: InputDecoration.collapsed(
                        hintText: l10n.companionLogSearch,
                        hintStyle: theme.textTheme.bodyMedium?.copyWith(color: colors.textTertiary),
                      ),
                      onChanged: (value) => setState(() => _query = value),
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
              ),
            ),
          ),
        ),
        SizedBox(
          height: 40,
          child: HorizontalEdgeFade(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              children: [
                for (final (filter, label) in [
                  (CompanionLogFilter.all, l10n.companionLogFilterAll),
                  (CompanionLogFilter.hive, l10n.hiveTitle),
                  (CompanionLogFilter.media, l10n.companionLogFilterMedia),
                  (CompanionLogFilter.screen, l10n.companionLogFilterScreen),
                ])
                  _Chip(
                    key: ValueKey('companion-log-filter-${filter.name}'),
                    label: label,
                    selected: _filter == filter,
                    onTap: () => setState(() => _filter = filter),
                  ),
                if (widget.onToggleShowProcess case final toggle?)
                  _Chip(
                    key: const ValueKey('companion-process-toggle-button'),
                    icon: AppIcons.trajectory,
                    label: l10n.companionLogProcess,
                    selected: widget.showProcess,
                    onTap: toggle,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.label, required this.selected, required this.onTap, this.icon});

  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      child: Pressable(
        scale: 0.95,
        onTap: () {
          Feel.tick();
          onTap();
        },
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.quick),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: scheme.primary.withValues(alpha: selected ? 0.14 : 0),
            shape: const StadiumBorder(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              if (icon != null) Icon(icon, size: 14, color: color),
              Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: color,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Back down to the newest, once the person has read far enough up; it says how many new things
/// were said since.
class _Latest extends StatelessWidget {
  const _Latest({required this.shown, required this.waiting, required this.onTap});

  final bool shown;
  final int waiting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final duration = AppMotion.of(context, AppMotion.standard);
    return IgnorePointer(
      ignoring: !shown,
      child: AnimatedSlide(
        offset: shown ? Offset.zero : const Offset(0, 0.3),
        duration: duration,
        curve: shown ? AppMotion.enter : AppMotion.exit,
        child: AnimatedOpacity(
          opacity: shown ? 1 : 0,
          duration: duration,
          child: Center(
            child: Pressable(
              semanticLabel: shown ? context.l10n.companionLogLatest : null,
              onTap: onTap,
              child: DecoratedBox(
                // Words go by under it, on a colour of their own: it stands clear of both.
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: dark ? companionNight(theme.colorScheme.primary, 0.42) : Colors.white,
                  shadows: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? 0.34 : 0.13),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: SizedBox(
                  height: 34,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: waiting > 0 ? 12 : 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        if (waiting > 0)
                          SlidingNumber(
                            waiting,
                            style: AppType.tabular(
                              theme.textTheme.labelLarge!.copyWith(
                                color: dark ? theme.colorScheme.onSurface : theme.colorScheme.primary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        Icon(AppIcons.scrollToBottom, size: 18, color: theme.colorScheme.onSurface),
                      ],
                    ),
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

/// The tavern's log fading in over what is behind it, and out again.
class CompanionLogTransition extends StatelessWidget {
  const CompanionLogTransition({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: AppMotion.of(context, AppMotion.standard),
    switchInCurve: AppMotion.enter,
    switchOutCurve: AppMotion.exit,
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.025), end: Offset.zero).animate(animation),
        child: child,
      ),
    ),
    child: child ?? const SizedBox.shrink(key: ValueKey('no-log')),
  );
}
