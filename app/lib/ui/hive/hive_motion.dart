// What moves on the hive map: the hive opening from its middle, words on their way between
// cells and the ring where they arrive, honey that rises as work gets done and sways when it
// is touched, the map gliding to the cell in hand. [HiveMap] drives it with a ticker that
// runs only while something is under way.

import 'dart:math';

import 'package:flutter/widgets.dart';

import '../../state/hive_state.dart';
import '../theme/theme.dart';
import 'hive_layout.dart';

/// Words on their way.
class HiveDrop {
  HiveDrop(this.path, this.to, this.start, this.span, this.caption, {required this.ask});

  final HivePath path;
  final String to;
  final double start;
  final double span;

  /// Shown where it arrives; a message to several is read out once.
  final String? caption;
  final bool ask;

  static const _pace = Cubic(0.5, 0.05, 0.2, 1);

  /// How far along it is at [now].
  double at(double now) => _pace.transform(((now - start) / span).clamp(0.0, 1.0)) * path.length;
}

typedef HiveCaption = ({String id, String cell, String text, bool note});

/// How a cell stands at this moment.
typedef HivePose = ({double scale, double show, Offset shift});

/// Something on a spring: it can be sent elsewhere on its way.
class _Spring {
  _Spring(this.stiff, this.drag, [this.at = 0]) : to = at;

  final double stiff;
  final double drag;
  double at;
  double to;
  double speed = 0;

  bool get moving => (to - at).abs() > 0.004 || speed.abs() > 0.03;

  void rest([double? where]) {
    at = to = where ?? to;
    speed = 0;
  }

  void step(double ms) {
    if (!moving) {
      at = to;
      speed = 0;
      return;
    }
    for (var left = ms / 1000; left > 0; left -= 0.008) {
      final span = min(left, 0.008);
      speed += ((to - at) * stiff - speed * drag) * span;
      at += speed * span;
    }
  }
}

/// One cell's share of the movement.
class _Body {
  _Body(this.born);

  /// When it comes in.
  double born;

  /// Lifted for being in hand; stepped back for another being in hand.
  final lift = _Spring(300, 25), back = _Spring(220, 30);

  /// How full it is, which way its honey leans, and how much it is at work.
  final level = _Spring(70, 11), lean = _Spring(110, 3.6), work = _Spring(60, 15);

  /// On its way over from where it was in another figure.
  final dx = _Spring(150, 21), dy = _Spring(150, 21);
  double kicked = double.negativeInfinity;
  double finished = double.negativeInfinity;

  /// When it last began to wait for the person.
  double called = double.negativeInfinity;

  /// The badge that says the person is waited for.
  final badge = _Spring(320, 20);

  Iterable<_Spring> get springs => [lift, back, level, lean, work, dx, dy, badge];
}

/// What the map wants of a cell: how full, and whether it is at work.
typedef HiveWant = ({double level, bool works, bool waits});

class HiveMotion extends ChangeNotifier {
  /// Milliseconds, by the map's ticker.
  double now = 0;

  /// With animations off everything is simply where it ends up.
  bool still = false;
  final drops = <HiveDrop>[];
  final rings = <({String cell, double start})>[];
  final heat = <int, double>{};
  final captions = ValueNotifier<List<HiveCaption>>(const []);

  /// The honey of those at work sways on while nothing else moves: only what shows it
  /// listens to this.
  final sway = ValueNotifier<double>(0);

  /// The honeycomb round about: painted again only while the hive opens.
  final ground = ValueNotifier<double>(0);
  final _bodies = <String, _Body>{};
  final _noted = <String, double>{};
  final _x = _Spring(120, 21), _y = _Spring(120, 21), _near = _Spring(120, 21);
  HiveLayout? _layout;

  /// When the hive began to open, and when it is all there.
  double _opened = double.negativeInfinity, _open = double.negativeInfinity;
  double _joined = double.negativeInfinity;

  static const ringSpan = 1500.0, finishSpan = 2600.0;
  static const _kickSpan = 460.0, _growSpan = 520.0, _ringStep = 95.0, _joinSpan = 620.0, _callSpan = 2800.0;

  /// The map moved so that the cell in hand is where the eye is, and a little nearer.
  Offset get camera => Offset(_x.at, _y.at);
  double get near => 1 + _near.at;

  double level(String cell) => _bodies[cell]?.level.at ?? 0;
  double lift(String cell) => _bodies[cell]?.lift.at ?? 0;
  double back(String cell) => (_bodies[cell]?.back.at ?? 0).clamp(0.0, 1.0);
  double work(String cell) => (_bodies[cell]?.work.at ?? 0).clamp(0.0, 1.0);

  /// How the honey's surface leans, -1 to 1: thrown by what touched the cell, and while its
  /// agent works never quite at rest.
  double lean(String cell) {
    final body = _bodies[cell];
    if (body == null || still) return 0;
    return body.lean.at + body.work.at * 0.2 * sin(now / 3400 * 2 * pi + cell.hashCode % 7);
  }

  /// How far the light on the honey's surface has gone across it, for a cell at work.
  double glint(String cell) => still ? 0.35 : 0.5 + 0.42 * sin(now / 5200 * 2 * pi + cell.hashCode % 5);

  /// 0 → 1 since its work was done; null when it is long past.
  double? finish(String cell) {
    final age = now - (_bodies[cell]?.finished ?? double.negativeInfinity);
    return age < finishSpan && !still ? age / finishSpan : null;
  }

  /// 0 → 1 twice over from when it began to wait for the person; null when they were told.
  double? call(String cell) {
    final age = now - (_bodies[cell]?.called ?? double.negativeInfinity);
    return age >= 0 && age < _callSpan && !still ? age / _callSpan * 2 % 1 : null;
  }

  /// How much of the badge of a cell that waits for the person is there.
  double badge(String cell) => (_bodies[cell]?.badge.at ?? 0).clamp(0.0, 1.2);

  HivePose pose(String cell) {
    final body = _bodies[cell];
    if (body == null) return (scale: 1, show: 1, shift: Offset.zero);
    final age = still ? double.infinity : now - body.born, t = (age / _growSpan).clamp(0.0, 1.0);
    final kick = sin(pi * ((now - body.kicked) / _kickSpan).clamp(0.0, 1.0));
    final grown = AppMotion.enter.transform(t);
    return (
      scale:
          (0.9 + 0.1 * (t < 1 ? AppMotion.popCurve.transform(t) : 1)) *
          (1 + body.lift.at * 0.1) *
          (1 - body.back.at * 0.05) *
          (1 + kick * 0.045),
      show: (age / 220).clamp(0.0, 1.0) * (1 - back(cell) * 0.66),
      shift: Offset(body.dx.at, body.dy.at + (1 - grown) * 9 - body.lift.at * 2),
    );
  }

  /// How far the honeycomb around is there, as a distance from the middle of the hive.
  double get field => still ? double.infinity : (now - _opened + 90) * 0.62;

  /// How much of each way between devices is drawn: it grows out from the first.
  double get joined => still ? 1 : AppMotion.glide.transform(((now - _joined) / _joinSpan).clamp(0.0, 1.0));

  /// How much of a device's name is there.
  double named(int device) =>
      still ? 1 : AppMotion.enter.transform(((now - _joined - 120 - device * 70) / 260).clamp(0.0, 1.0));

  /// Everything on the ground stands still: it need not be painted again.
  bool get grown => still || now > _open;

  bool get moving =>
      !still &&
      (!grown ||
          drops.isNotEmpty ||
          rings.isNotEmpty ||
          heat.values.any((each) => each > 0.02) ||
          _x.moving ||
          _y.moving ||
          _near.moving ||
          _bodies.values.any(
            (body) =>
                now - body.kicked < _kickSpan ||
                now - body.finished < finishSpan ||
                now - body.called < _callSpan ||
                now - body.born < _growSpan ||
                body.springs.any((spring) => spring.moving),
          ));

  /// The hive as [layout] sets it. The first time it opens from its middle; after that cells
  /// go over to where they are now, unless only the map's [size] changed.
  void settle(HiveLayout layout) {
    final old = _layout;
    _layout = layout;
    if (old == null || old.cells.isEmpty) {
      _opened = now;
      var last = 0.0;
      final first = layout.cells.values.map((at) => (at - layout.heart).distance).reduce(min);
      for (final MapEntry(:key, :value) in layout.cells.entries) {
        // The innermost are on their way already in the first frame.
        final after = ((value - layout.heart).distance - first) / (layout.radius * hiveRingWidth) * _ringStep - 100;
        _bodies[key] = _Body(now + after);
        last = max(last, after);
      }
      _joined = now + last + 80;
      _open = max(_joined + _joinSpan, now - 90 + (layout.size.longestSide + HiveLayout.bleed) / 0.62);
      return;
    }
    drops.clear();
    rings.clear();
    heat.clear();
    final same = old.size == layout.size;
    var moved = false;
    for (final MapEntry(:key, :value) in layout.cells.entries) {
      final body = _bodies[key], was = old.cells[key];
      if (body == null || was == null) {
        _bodies[key] = _Body(now + 120);
        moved = true;
        continue;
      }
      if (!same) {
        body.dx.rest(0);
        body.dy.rest(0);
      } else if (was != value) {
        body.dx.at += was.dx - value.dx;
        body.dy.at += was.dy - value.dy;
        moved = true;
      }
    }
    _bodies.removeWhere((cell, _) => !layout.cells.containsKey(cell));
    if (moved && same) {
      _joined = now + 160;
      _open = _joined + _joinSpan;
    }
  }

  /// The map glides until [camera] is [to], [nearer] by so much.
  void aim(Offset to, double nearer) {
    _x.to = to.dx;
    _y.to = to.dy;
    _near.to = nearer;
    if (still) {
      for (final spring in [_x, _y, _near]) {
        spring.rest();
      }
    }
  }

  /// [cell] gives a little; [from]: which way it was hit, by how much its honey is thrown.
  void touch(String cell, {double from = 0.6}) {
    final body = _bodies[cell];
    if (body == null) return;
    body.kicked = now;
    body.lean.speed += from * 9;
  }

  void show(HiveEvent event, HiveLayout layout) {
    touch(event.from, from: -0.5);
    switch (event.kind) {
      case HiveEventKind.say:
        for (final (index, to) in event.to.indexed) {
          if (!layout.cells.containsKey(to) || !layout.cells.containsKey(event.from)) continue;
          final path = layout.route(event.from, to);
          drops.add(
            HiveDrop(
              path,
              to,
              // To several at once, one just after the other.
              now + index * 90,
              min(1400, 460 + path.length * 3.6),
              index == 0 ? event.headline : null,
              ask: event.ask,
            ),
          );
        }
        if (still) _arrive(drops.toList());
      case HiveEventKind.done:
        _bodies[event.from]?.finished = now;
        rings.add((cell: event.from, start: now + 380));
      case HiveEventKind.step || HiveEventKind.claim:
        _caption(event.from, event.headline, note: true);
      case HiveEventKind.need || HiveEventKind.back || HiveEventKind.trouble:
        _caption(event.from, event.headline, note: false);
      case HiveEventKind.afresh:
        break;
    }
    notifyListeners();
  }

  /// A word about what [cell] is at: one at a time, and only while nothing else is there
  /// to read.
  void note(String cell, String text) {
    if (captions.value.isNotEmpty || drops.isNotEmpty || now - (_noted[cell] ?? -1e9) < 6000) return;
    _noted[cell] = now;
    _caption(cell, text, note: true);
  }

  void _caption(String cell, String text, {required bool note}) {
    if (text.isEmpty) return;
    // Two at a time can be read.
    final kept = captions.value.where((each) => each.cell != cell).toList();
    if (kept.length > 1) kept.removeAt(0);
    captions.value = [...kept, (id: '$cell@$now', cell: cell, text: text, note: note)];
  }

  /// [id] was there long enough to be read.
  void read(String id) => captions.value = [
    for (final each in captions.value)
      if (each.id != id) each,
  ];

  void _arrive(List<HiveDrop> arrived) {
    for (final drop in arrived) {
      drops.remove(drop);
      final points = drop.path.points;
      final way = points.length < 2 ? 0.0 : (points.last - points[max(0, points.length - 4)]).dx;
      touch(drop.to, from: way < 0 ? -1 : 1);
      rings.add((cell: drop.to, start: now));
      if (drop.caption case final text?) _caption(drop.to, text, note: false);
    }
  }

  /// One frame later. [wants]: how each cell should be; [picked]: the one in hand, and
  /// [company]: those that stay clear beside it (null: nobody is picked).
  void tick(double time, Map<String, HiveWant> wants, {String? picked, Set<String>? company}) {
    final span = min(64.0, time - now), grew = grown;
    now = time;
    if (!grew) ground.value = now;
    for (final MapEntry(:key, value: want) in wants.entries) {
      final body = _bodies[key];
      if (body == null) continue;
      final fresh = now - body.born < 260, level = finish(key) != null && finish(key)! < 0.5 ? 1.0 : want.level;
      // Empty until the cell itself is there, then the honey runs in.
      if (!fresh && (level - body.level.to).abs() > 0.01) {
        if (body.level.to < level) body.lean.speed += 3;
        body.level.to = level;
      }
      if (want.waits && body.badge.to == 0 && !fresh) body.called = now + 200;
      body
        ..work.to = want.works && !fresh ? 1 : 0
        ..badge.to = want.waits && !fresh ? 1 : 0
        ..lift.to = key == picked ? 1 : 0
        ..back.to = company == null || key == picked || company.contains(key) ? 0 : 1;
      if (still) {
        body.level.to = want.level;
        body.work.to = want.works ? 1 : 0;
        body.badge.to = want.waits ? 1 : 0;
      }
      for (final spring in body.springs) {
        still ? spring.rest() : spring.step(span);
      }
    }
    _x.step(span);
    _y.step(span);
    _near.step(span);
    for (final drop in drops) {
      for (final link in drop.path.links) {
        heat[link] = min(1, (heat[link] ?? 0) + span / 260);
      }
    }
    heat
      ..updateAll((_, value) => value * exp(-span / 700))
      ..removeWhere((_, value) => value < 0.01);
    _arrive([
      for (final drop in drops)
        if (now - drop.start >= drop.span) drop,
    ]);
    rings.removeWhere((ring) => now - ring.start > ringSpan);
    notifyListeners();
  }

  /// Time went on by [span] with nothing under way but the sway.
  void drift(double span) {
    now += span;
    sway.value = now;
  }

  /// Forgets what was under way: another moment is shown.
  void clear() {
    drops.clear();
    rings.clear();
    captions.value = const [];
  }

  @override
  void dispose() {
    captions.dispose();
    sway.dispose();
    ground.dispose();
    super.dispose();
  }
}
