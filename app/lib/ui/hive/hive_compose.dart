// How the devices of the hive are set on one honeycomb: each a close comb of cells, all
// of them together one figure in the middle of the map, as large as the map allows. Pure
// arithmetic on the lattice, in units of a cell's radius.

import 'dart:math';
import 'dart:ui';

/// A cell of the lattice: steps to the right, and rows down (each half a cell further on).
typedef HiveStep = (int, int);

const hiveRoot3 = 1.7320508075688772;

Offset hiveStepAt(HiveStep step) => Offset(hiveRoot3 * (step.$1 + step.$2 / 2), 1.5 * step.$2);

class HiveFigure {
  HiveFigure(this.devices, this.bounds);

  /// The cells of each device, in its own order.
  final List<List<HiveStep>> devices;

  /// What cells and names take up.
  final Rect bounds;
}

/// Close combs by how many cells they have, the ones that stand most evenly first.
const _combs = <List<List<HiveStep>>>[
  [
    [(0, 0)],
  ],
  [
    [(0, 0), (1, 0)],
  ],
  [
    [(0, 0), (1, 0), (0, 1)],
    [(0, 0), (-1, 1), (0, 1)],
  ],
  [
    [(0, 0), (1, 0), (0, 1), (1, -1)],
    [(0, 0), (1, 0), (0, 1), (1, 1)],
  ],
  [
    [(0, 0), (1, 0), (-1, 1), (0, 1), (1, 1)],
    [(0, 0), (1, 0), (2, 0), (0, 1), (1, 1)],
  ],
  [
    [(0, 0), (-1, 1), (0, 1), (-2, 2), (-1, 2), (0, 2)],
    [(0, 0), (1, 0), (2, 0), (0, 1), (1, 1), (2, 1)],
  ],
  [
    [(0, 0), (1, 0), (-1, 1), (0, 1), (1, 1), (-1, 2), (0, 2)],
    [(0, 0), (1, 0), (2, 0), (-1, 1), (0, 1), (1, 1), (2, 1)],
  ],
  [
    [(0, 0), (1, 0), (2, 0), (0, 1), (1, 1), (-1, 2), (0, 2), (1, 2)],
    [(0, 0), (1, 0), (2, 0), (3, 0), (0, 1), (1, 1), (2, 1), (3, 1)],
  ],
  [
    [(0, 0), (1, 0), (-1, 1), (0, 1), (1, 1), (-2, 2), (-1, 2), (0, 2), (1, 2)],
    [(0, 0), (1, 0), (2, 0), (3, 0), (-1, 1), (0, 1), (1, 1), (2, 1), (3, 1)],
  ],
  [
    [(0, 0), (1, 0), (2, 0), (-1, 1), (0, 1), (1, 1), (2, 1), (-1, 2), (0, 2), (1, 2)],
  ],
];

/// The most cells of one device that are drawn.
const hiveMostCells = 10;

/// Between two combs there is always a cell nobody is in: the way between them runs there.
const _apart = 2.9;

/// Two cells so far apart face each other over the gap: one side of a cell leads straight from
/// a corner of the one to a corner of the other.
const _facing = 3.0;

/// A name under a comb, in units: how far below its lowest cell, and how high.
const _nameDown = 1.42, _nameHigh = 0.3;

class _Comb {
  _Comb(this.steps, Offset by, this.wide) : spots = [for (final step in steps) hiveStepAt(step) + by];

  final List<HiveStep> steps;

  /// How far the name reaches to a side.
  final double wide;
  final List<Offset> spots;
  late final Offset middle = spots.reduce((a, b) => a + b) / spots.length.toDouble();
  late final Offset name = () {
    final low = spots.map((spot) => spot.dy).reduce(max), foot = spots.where((spot) => spot.dy > low - 0.1);
    return Offset(foot.map((spot) => spot.dx).reduce((a, b) => a + b) / foot.length, low + _nameDown);
  }();

  List<HiveStep> placed(HiveStep by) => [for (final step in steps) (step.$1 + by.$1, step.$2 + by.$2)];

  bool clearOf(_Comb other) =>
      spots.every((a) => other.spots.every((b) => (a - b).distance > _apart)) &&
      _names(other) &&
      other._names(this) &&
      ((name.dx - other.name.dx).abs() > wide * 2 || (name.dy - other.name.dy).abs() > 0.9);

  /// What is lost by how the way to [other] runs: nothing where two of their cells face each
  /// other, a little where that goes through the middle of a name, much where it goes round.
  double gap(_Comb other) {
    var least = 5.0;
    for (final a in spots) {
      for (final b in other.spots) {
        if (((a - b).distance - _facing).abs() > 0.05) continue;
        final upper = a.dy < b.dy ? this : other, spot = a.dy < b.dy ? a : b;
        final through =
            (a.dx - b.dx).abs() < 0.1 &&
            (spot.dx - upper.name.dx).abs() < 0.5 &&
            (upper.name.dy - spot.dy - _nameDown).abs() < 0.1;
        least = min(least, through ? 0.8 : 0);
      }
    }
    return least;
  }

  bool _names(_Comb other) =>
      other.spots.every((spot) => (spot.dy - name.dy).abs() > 1 + _nameHigh || (spot.dx - name.dx).abs() > 0.9 + wide);

  Rect get bounds {
    var box = Rect.fromLTRB(name.dx - wide, name.dy, name.dx + wide, name.dy + _nameHigh);
    for (final spot in spots) {
      box = box.expandToInclude(Rect.fromCenter(center: spot, width: hiveRoot3, height: 2));
    }
    return box;
  }
}

/// Sets devices of [counts] cells on the lattice for a map of [size]: whichever way lets the
/// cells be largest (up to [largest]) and leaves the figure even about its middle. The first
/// device is the one the others are joined to, so they stay near it.
HiveFigure composeHive(List<int> counts, Size size, {required double largest}) {
  final figure = _compose(counts, size, largest, 1.4);
  // A name does not shrink with the cells: among small ones it is wider than was counted on.
  final radius = min(size.width / figure.bounds.width, size.height / figure.bounds.height);
  return counts.length < 2 || radius > 34 ? figure : _compose(counts, size, largest, 50 / radius);
}

HiveFigure _compose(List<int> counts, Size size, double largest, double wide) {
  final shapes = [for (final count in counts) _combs[count.clamp(1, hiveMostCells) - 1]];
  final chosen = <(List<HiveStep>, HiveStep)>[(shapes.first.first, (0, 0))];
  _Comb comb((List<HiveStep>, HiveStep) each) => _Comb(each.$1, hiveStepAt(each.$2), wide);

  double worth(List<_Comb> combs) {
    var box = combs.first.bounds;
    var middle = Offset.zero, cells = 0;
    for (final each in combs) {
      box = box.expandToInclude(each.bounds);
      middle += each.middle * each.spots.length.toDouble();
      cells += each.spots.length;
    }
    final radius = min(size.width / box.width, size.height / box.height);
    var worth = min(radius, largest) + min(radius, largest * 1.4) * 0.08;
    // Heavier to one side than the other it looks as if it slid there.
    worth -= ((middle / cells.toDouble()) - box.center).distance * 1.8;
    // From one corner to the other it leaves the middle and two corners bare.
    var slant = 0.0, spread = 0.0;
    for (final spot in combs.expand((each) => each.spots)) {
      final off = spot - middle / cells.toDouble();
      slant += off.dx * off.dy;
      spread += off.distanceSquared;
    }
    worth -= slant.abs() / spread * 22;
    for (final each in combs.skip(1)) {
      final way = each.middle - combs.first.middle;
      worth -= way.distance * 0.9 + combs.first.gap(each);
    }
    return worth;
  }

  void settle(int index) {
    final others = [
      for (final (at, each) in chosen.indexed)
        if (at != index) comb(each),
    ];
    var best = double.negativeInfinity;
    (List<HiveStep>, HiveStep)? found;
    for (final shape in shapes[index]) {
      for (var r = -9; r <= 9; r++) {
        for (var q = -9 - r ~/ 2; q <= 9 - r ~/ 2; q++) {
          final here = _Comb(shape, hiveStepAt((q, r)), wide);
          if (!others.every(here.clearOf)) continue;
          final all = [...others]..insert(index, here);
          final value = worth(all);
          if (value > best + 1e-6) {
            best = value;
            found = (shape, (q, r));
          }
        }
      }
    }
    if (found == null) return;
    index < chosen.length ? chosen[index] = found : chosen.add(found);
  }

  for (var index = 1; index < shapes.length; index++) {
    settle(index);
  }
  // Once everybody is there each looks again whether it would stand better elsewhere.
  if (shapes.length > 1 && chosen.length == shapes.length) {
    for (var round = 0; round < 2; round++) {
      for (var index = 0; index < shapes.length; index++) {
        settle(index);
      }
    }
  }
  final combs = [for (final each in chosen) comb(each)];
  return HiveFigure([
    for (final (index, each) in combs.indexed) each.placed(chosen[index].$2),
  ], combs.map((each) => each.bounds).reduce((a, b) => a.expandToInclude(b)));
}
