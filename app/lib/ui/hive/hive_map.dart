// The hive, drawn: every device a comb of cells, every agent a cell, all of them one figure
// in the middle of the honeycomb. What is going on is read off it without words. Honey
// stands in the cell of an agent at work, higher as its task gets done; the cell of one that
// waits for the person has their colour. What agents say travels along the gaps to whoever it is for.
//
// Three layers: the ground, the cells, and what goes over the marks. The last two are
// painted again only while something moves; with an agent at work and nothing else going on,
// the honey sways at a few frames a second and no ticker runs.

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../l10n/l10n.dart';
import '../../state/hive_state.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'hive_comb.dart' show hiveLevel;
import 'hive_doing.dart';
import 'hive_layout.dart';
import 'hive_map_paint.dart';
import 'hive_map_parts.dart';
import 'hive_motion.dart';
import 'hive_tint.dart';

export 'hive_map_parts.dart' show hiveCellLabel, hiveCellState;
export 'hive_tint.dart';

class HiveMap extends StatefulWidget {
  const HiveMap({
    super.key,
    required this.model,
    required this.height,
    this.picked,
    this.device,
    this.cover = 0,
    this.onPick,
    this.onPickDevice,
    this.roomy = false,
  });

  /// A wide window's map: bigger cells.
  final bool roomy;

  final HiveModel model;
  final double height;

  /// The cell in hand: the map glides to it, its company stands out.
  final String? picked;

  /// The device in hand, by its place among the devices.
  final int? device;

  /// How much of the map's foot lies under what is shown about the one in hand.
  final double cover;
  final ValueChanged<String?>? onPick;
  final ValueChanged<int>? onPickDevice;

  /// Placeholder cell key for a connected device that currently reports zero agents.
  static String emptyCell(int deviceIndex) => hiveEmptyCell(deviceIndex);

  @override
  State<HiveMap> createState() => _HiveMapState();
}

class _HiveMapState extends State<HiveMap> with SingleTickerProviderStateMixin {
  final _motion = HiveMotion();
  late final Ticker _ticker = createTicker(_tick);
  var _seen = <String>{};
  Duration _since = Duration.zero;

  /// Slow enough to cost next to nothing, and the sway is so small that it still flows.
  static const _beat = Duration(milliseconds: 55);
  Timer? _sway;

  /// Whether the page is in view at all.
  bool _shown = true;

  /// Cells settle for a moment after anything changed.
  double _settled = 300;
  HiveLayout? _layout;
  String? _laidOut;

  @override
  void initState() {
    super.initState();
    _seen = {for (final event in widget.model.events) event.id};
    _ticker.start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motion.still = AppMotion.reduced(context);
    _shown = TickerMode.valuesOf(context).enabled;
    _rest();
  }

  @override
  void didUpdateWidget(HiveMap old) {
    super.didUpdateWidget(old);
    if (identical(old.model, widget.model) &&
        old.picked == widget.picked &&
        old.device == widget.device &&
        old.cover == widget.cover) {
      return;
    }
    final events = widget.model.events,
        fresh = [
          for (final event in events)
            if (!_seen.contains(event.id)) event,
        ];
    final back = events.length < _seen.length;
    if (back) _motion.clear();
    // A page full of news (it was away) is read from the list, not flown in.
    if (!back && fresh.length <= 6 && _layout != null) {
      for (final event in fresh) {
        _motion.show(event, _layout!);
      }
    }
    if (!back) {
      for (final cell in widget.model.cells.values) {
        final doing = cell.doing;
        if (doing == null || doing == old.model.cells[cell.id]?.doing || !hiveDoingShows(doing)) continue;
        _motion.note(cell.id, hiveDoingText(doing));
      }
    }
    if (back || fresh.isNotEmpty) _seen = {for (final event in events) event.id};
    if (widget.picked case final picked? when picked != old.picked) _motion.touch(picked);
    _wake();
  }

  void _wake() {
    _settled = _motion.now + 120;
    _sway?.cancel();
    _sway = null;
    if (!_ticker.isActive) {
      _since = Duration(microseconds: (_motion.now * 1000).round());
      unawaited(_ticker.start());
    }
  }

  @override
  void dispose() {
    _sway?.cancel();
    _ticker.dispose();
    _motion.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final picked = widget.picked, cells = widget.model.cells, layout = _layout;
    if (layout == null) return;
    _aim(layout);
    _motion.tick(
      (_since + elapsed).inMicroseconds / 1000,
      {
        for (final cell in cells.values)
          cell.id: (level: hiveLevel(cell), works: cell.busy && !cell.waiting, waits: cell.waiting),
      },
      picked: picked,
      company: _company(picked),
    );
    if (!_motion.moving && _motion.now > _settled) {
      _ticker.stop();
      _rest();
    }
  }

  Set<String>? _company(String? picked) {
    if (picked != null) return {picked, ...widget.model.matesOf(picked)};
    final device = widget.device;
    if (device == null) return null;
    return {
      for (final cell in widget.model.cells.values)
        if (cell.device == device) cell.id,
    };
  }

  /// Nothing is under way: only the honey of those at work moves on.
  void _rest() {
    _sway?.cancel();
    _sway = null;
    if (_ticker.isActive || _motion.still || !_shown) return;
    if (!widget.model.cells.values.any((cell) => (cell.busy && !cell.waiting) || cell.asked)) return;
    _sway = Timer.periodic(_beat, (_) {
      if (SchedulerBinding.instance.framesEnabled) _motion.drift(_beat.inMilliseconds.toDouble());
    });
  }

  /// The one in hand comes to the middle of what is seen of the map.
  void _aim(HiveLayout layout) {
    final spots = switch ((widget.picked, widget.device)) {
      (final picked?, _) => [?layout.cells[picked]],
      (_, final device?) => [
        for (final cell in widget.model.cells.values)
          if (cell.device == device) ?layout.cells[cell.id],
        ?layout.cells[hiveEmptyCell(device)],
      ],
      _ => const <Offset>[],
    };
    if (spots.isEmpty) return _motion.aim(Offset.zero, 0);
    final at = spots.reduce((a, b) => a + b) / spots.length.toDouble();
    _motion.aim(_eye(layout) - at, widget.picked == null ? 0.02 : 0.07);
  }

  /// Whether [caption] lies over the name of [device].
  bool _over(BuildContext context, HiveCaption caption, HiveLayout layout, int device) {
    final at = layout.cells[caption.cell], name = layout.names[device];
    if (at == null) return false;
    final wide = min(name.room - 24, 18 + widget.model.devices[device].name.length * 13.0);
    final middle = name.at + Offset(name.lean * (12 + wide / 2), 0);
    return HiveSpoken.box(
      context,
      caption,
      layout,
      at,
    ).overlaps(Rect.fromCenter(center: middle, width: wide, height: 18).inflate(2));
  }

  Offset _eye(HiveLayout layout) =>
      Offset(layout.size.width / 2, max(layout.radius * 1.3, (layout.size.height - widget.cover) * 0.47));

  HiveLayout _layOut(Size size) {
    final model = widget.model;
    final devices = [
      for (final index in Iterable<int>.generate(model.devices.length))
        [
          for (final cell in model.cells.values)
            if (cell.device == index) cell.id,
        ],
    ];
    final key = '$size ${widget.roomy} ${devices.join('|')}';
    if (_laidOut != key) {
      _laidOut = key;
      final shown = [
        for (final (index, ids) in devices.indexed) ids.isEmpty ? [hiveEmptyCell(index)] : ids,
      ];
      final layout = HiveLayout.of(
        size,
        shown,
        [for (var i = 1; i < devices.length; i++) (0, i)],
        // A few cells have the map to themselves, but one alone is no poster.
        largest: widget.roomy ? 56 : 46,
      );
      _layout = layout;
      _motion.settle(layout);
      _settled = _motion.now + 300;
      if (!_ticker.isActive) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _wake() : null);
    }
    return _layout!;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n, tint = HiveTint.of(context), model = widget.model;
    if (model.devices.isEmpty) return SizedBox(height: widget.height);
    return SizedBox(
      height: widget.height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final layout = _layOut(Size(constraints.maxWidth, widget.height)), radius = layout.radius;
          // Where each device's cells lie, and how far they reach: the light it stands in.
          final nests = <({Offset at, double reach})>[
            for (final index in Iterable<int>.generate(model.devices.length))
              if ([
                    for (final cell in model.cells.values)
                      if (cell.device == index) ?layout.cells[cell.id],
                    ?layout.cells[hiveEmptyCell(index)],
                  ]
                  case final spots when spots.isNotEmpty)
                () {
                  final at = spots.reduce((a, b) => a + b) / spots.length.toDouble();
                  return (at: at, reach: spots.map((spot) => (spot - at).distance).reduce(max) + radius * 2.6);
                }(),
          ];
          final hive = Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: RepaintBoundary(child: CustomPaint(painter: HiveGround(layout, tint, _motion, nests))),
              ),
              Positioned.fill(
                child: RepaintBoundary(
                  child: CustomPaint(painter: HiveCells(layout, tint, _motion, model, widget.picked)),
                ),
              ),
              for (final cell in model.cells.values)
                if (layout.cells[cell.id] case final at?)
                  Positioned(
                    key: ValueKey(cell.id),
                    left: at.dx - radius,
                    top: at.dy - radius,
                    width: radius * 2,
                    height: radius * 2,
                    child: HiveStand(
                      id: cell.id,
                      at: at,
                      layout: layout,
                      motion: _motion,
                      child: HiveCellMark(
                        cell: cell,
                        radius: radius,
                        motion: _motion,
                        label: hiveCellLabel(l10n, model, cell),
                        onTap: () => widget.onPick?.call(cell.id),
                      ),
                    ),
                  ),
              for (var index = 0; index < model.devices.length; index++)
                if (layout.cells[hiveEmptyCell(index)] case final at?)
                  Positioned(
                    left: at.dx - radius,
                    top: at.dy - radius,
                    width: radius * 2,
                    height: radius * 2,
                    child: HiveStand(
                      id: hiveEmptyCell(index),
                      at: at,
                      layout: layout,
                      motion: _motion,
                      child: Semantics(
                        button: true,
                        label: '${model.devices[index].name}，${l10n.hiveConnected}',
                        excludeSemantics: true,
                        onTap: () => widget.onPickDevice?.call(index),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => widget.onPickDevice?.call(index),
                          child: Center(
                            child: Icon(
                              model.devices[index].mobile ? AppIcons.thisPhone : AppIcons.computer,
                              size: radius * 0.66,
                              color: tint.ink.withValues(alpha: 0.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(child: CustomPaint(painter: HiveOverlay(layout, tint, _motion, model))),
                ),
              ),
              for (final (index, (:at, :lean, :room)) in layout.names.indexed)
                Positioned(
                  left: at.dx - room * (1 - lean) / 2,
                  top: at.dy - 18 + radius * 0.06,
                  width: room,
                  height: 36,
                  child: ListenableBuilder(
                    listenable: _motion,
                    builder: (context, child) {
                      final named = _motion.named(index), company = _company(widget.picked);
                      final aside = company != null && !company.any((id) => model.cells[id]?.device == index);
                      return Transform.translate(
                        offset: Offset(0, (1 - named) * 6),
                        child: Opacity(
                          opacity: named * hiveVeil(_motion, layout, at),
                          alwaysIncludeSemantics: true,
                          child: ValueListenableBuilder(
                            valueListenable: _motion.captions,
                            // Words that come to lie there have the place to themselves.
                            builder: (context, captions, _) => AnimatedOpacity(
                              opacity: captions.any((each) => _over(context, each, layout, index))
                                  ? 0
                                  : aside
                                  ? 0.35
                                  : 1,
                              alwaysIncludeSemantics: true,
                              duration: AppMotion.of(context, AppMotion.quick),
                              child: child,
                            ),
                          ),
                        ),
                      );
                    },
                    child: Align(
                      alignment: Alignment(-lean.toDouble(), 0),
                      child: HiveDeviceName(
                        device: model.devices[index],
                        tint: tint,
                        onTap: () => widget.onPickDevice?.call(index),
                      ),
                    ),
                  ),
                ),
              Positioned.fill(
                child: IgnorePointer(
                  child: ValueListenableBuilder(
                    valueListenable: _motion.captions,
                    builder: (context, captions, _) => Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (final caption in captions)
                          if (layout.cells[caption.cell] case final at?)
                            HiveSpoken(
                              key: ValueKey(caption.id),
                              caption: caption,
                              at: at,
                              layout: layout,
                              tint: tint,
                              onRead: () => _motion.read(caption.id),
                            ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onPick?.call(null),
            child: ListenableBuilder(
              listenable: _motion,
              builder: (context, child) {
                final eye = _eye(layout), to = eye + _motion.camera * _motion.near - eye * _motion.near;
                return Transform(
                  transform: Matrix4.diagonal3Values(_motion.near, _motion.near, 1)..setTranslationRaw(to.dx, to.dy, 0),
                  child: child,
                );
              },
              child: hive,
            ),
          );
        },
      ),
    );
  }
}
