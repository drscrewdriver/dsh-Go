// Where everything on the hive map is. The whole map is one honeycomb: a device is a
// few cells side by side, a link runs in the gaps between cells, and so does whatever
// is said. Pure geometry, worked out once for a size and a set of devices.

import 'dart:math';
import 'dart:ui';

import 'hive_compose.dart';

/// A way along the gaps, as points with how far each is from the start.
class HivePath {
  HivePath._(this.points, this.links) : _at = [0] {
    for (var i = 1; i < points.length; i++) {
      _at.add(_at.last + (points[i] - points[i - 1]).distance);
    }
  }

  /// [corners] with every turn rounded.
  factory HivePath._through(List<Offset> corners, Set<int> links) {
    final points = [corners.first];
    for (var i = 1; i < corners.length - 1; i++) {
      final at = corners[i], from = Offset.lerp(at, corners[i - 1], 0.42)!, to = Offset.lerp(at, corners[i + 1], 0.42)!;
      for (var k = 0; k <= 5; k++) {
        final t = k / 5;
        points.add(Offset.lerp(Offset.lerp(from, at, t), Offset.lerp(at, to, t), t)!);
      }
    }
    if (corners.length > 1) points.add(corners.last);
    return HivePath._(points, links);
  }

  final List<Offset> points;
  final List<double> _at;

  /// The links it goes along.
  final Set<int> links;

  double get length => _at.last;

  Offset at(double distance) {
    if (points.length < 2) return points.first;
    final d = distance.clamp(0.0, length);
    var i = 1;
    while (i < points.length - 1 && _at[i] < d) {
      i++;
    }
    final span = _at[i] - _at[i - 1];
    return Offset.lerp(points[i - 1], points[i], span == 0 ? 0 : (d - _at[i - 1]) / span)!;
  }

  late final Path whole = part(0, length);

  Path part(double from, double to) {
    final start = at(from), path = Path()..moveTo(start.dx, start.dy);
    for (var i = 0; i < points.length; i++) {
      if (_at[i] > from && _at[i] < to) path.lineTo(points[i].dx, points[i].dy);
    }
    final end = at(to);
    return path..lineTo(end.dx, end.dy);
  }
}

/// A cell nobody is in: how much of it shows this far from anybody ([fade]), how near the edge
/// of the map it is ([edge]: 0 there, 1 well inside), and how much it belongs to the hive
/// itself, for lying beside a cell or along a way between devices ([wax]).
typedef HiveGhost = ({Offset at, double fade, double edge, double wax});

/// Where a device's name stands: round [at] (0), from there on (1) or up to there (-1), and
/// how wide it may be.
typedef HiveName = ({Offset at, int lean, double room});

/// One corner of the honeycomb.
class _Corner {
  _Corner(this.at);
  final Offset at;
  final next = <int>{};
  final devices = <int>{};
}

/// From one cell to the next, in units of a cell's radius.
const hiveRingWidth = hiveRoot3;

class HiveLayout {
  HiveLayout._(this.size, this.radius, this._origin);

  final Size size;

  /// From a cell's middle to its corners.
  final double radius;

  /// Where the lattice begins: set so that the whole figure is in the middle.
  final Offset _origin;
  final cells = <String, Offset>{};

  /// Where each device's name goes.
  final names = <HiveName>[];

  /// The middle of the lowest row of each, on the line its name stands on.
  final _feet = <Offset>[];
  final links = <HivePath>[];
  final ghosts = <HiveGhost>[];

  final _corners = <int, _Corner>{};
  final _cornersOf = <String, List<int>>{};
  final _deviceOf = <String, int>{};
  final _linkOf = <(int, int), int>{};
  final _routes = <(String, String), HivePath>{};

  /// How far beyond the map the honeycomb goes on, for the pages it lies on.
  static const bleed = 46.0;

  /// What a name takes under the lowest cells.
  static const nameRoom = 30.0;

  /// The middle of all cells, and how far the farthest is from it: the hive opens from there.
  late final Offset heart = cells.isEmpty
      ? size.center(Offset.zero)
      : cells.values.reduce((a, b) => a + b) / cells.length.toDouble();
  late final double reach = cells.values.fold(0, (far, at) => max(far, (at - heart).distance));

  /// [devices]: the cells of each, in order. [joined]: which devices are linked. [largest]: the
  /// biggest a cell gets.
  factory HiveLayout.of(Size size, List<List<String>> devices, List<(int, int)> joined, {double largest = 46}) {
    const side = 14.0, top = 6.0;
    final room = Size(max(40, size.width - side * 2), max(40, size.height - top * 2));
    final figure = composeHive([for (final ids in devices) ids.length], room, largest: largest);
    final cells = figure.devices.expand((each) => each).map(hiveStepAt).toList();
    final box = cells
        .map((at) => Rect.fromCenter(center: at, width: hiveRoot3, height: 2))
        .reduce((a, b) => a.expandToInclude(b));
    final radius = [
      largest,
      room.width / max(box.width, figure.bounds.width),
      // The lowest name is as high however small the cells are.
      (room.height - nameRoom) / box.height,
    ].reduce(min);
    final origin = Offset(
      size.width / 2 - box.center.dx * radius,
      (size.height - nameRoom) / 2 - box.center.dy * radius + 1,
    );
    return HiveLayout._(size, radius, origin)
      .._grid()
      .._place(devices, figure)
      .._join(joined)
      .._name()
      .._haunt();
  }

  Offset _at(HiveStep step) => _origin + hiveStepAt(step) * radius;

  /// The corners of the honeycomb lie on a lattice of their own, half a cell wide and half a
  /// radius high: a corner's place on it is its name, whichever cell it is asked of.
  int _key(HiveStep cell, int k) {
    const across = [0, 1, 1, 0, -1, -1], down = [-2, -1, 1, 2, 1, -1];
    final x = 2 * cell.$1 + cell.$2 + across[k], y = 3 * cell.$2 + down[k];
    return (x + 5000) * 100000 + y + 5000;
  }

  Offset _corner(HiveStep cell, int k) => _at(cell) + Offset.fromDirection(pi / 180 * (60 * k - 90), radius);

  final _grounds = <Offset>[];

  void _grid() {
    final from = ((-bleed - _origin.dy) / (1.5 * radius)).floor(),
        to = ((size.height + bleed - _origin.dy) / (1.5 * radius)).ceil();
    for (var r = from; r <= to; r++) {
      final left = ((-radius - _origin.dx) / (hiveRoot3 * radius) - r / 2).floor(),
          right = ((size.width + radius - _origin.dx) / (hiveRoot3 * radius) - r / 2).ceil();
      for (var q = left; q <= right; q++) {
        final cell = (q, r), keys = [for (var k = 0; k < 6; k++) _key(cell, k)];
        _grounds.add(_at(cell));
        for (var k = 0; k < 6; k++) {
          (_corners[keys[k]] ??= _Corner(_corner(cell, k))).next
            ..add(keys[(k + 1) % 6])
            ..add(keys[(k + 5) % 6]);
        }
      }
    }
  }

  void _place(List<List<String>> devices, HiveFigure figure) {
    for (final (index, steps) in figure.devices.indexed) {
      final own = [for (final step in steps) _at(step)];
      for (final (n, id) in devices[index].take(hiveMostCells).indexed) {
        cells[id] = own[n];
        _deviceOf[id] = index;
        _cornersOf[id] = [for (var k = 0; k < 6; k++) _key(steps[n], k)];
        for (final key in _cornersOf[id]!) {
          _corners[key]?.devices.add(index);
        }
      }
      final low = own.map((each) => each.dy).reduce(max), bottom = own.where((each) => each.dy > low - 1);
      _feet.add(Offset(bottom.map((each) => each.dx).reduce((a, b) => a + b) / bottom.length, low + radius + 14));
    }
  }

  void _haunt() {
    final ways = [for (final link in links) ...link.points];
    for (final at in _grounds) {
      final near = cells.values.map((cell) => (cell - at).distance).fold(double.infinity, min);
      if (near < 1) continue;
      final way = ways.map((point) => (point - at).distance).fold(double.infinity, min);
      final edge = ((at.dy + bleed) / 80).clamp(0.0, 1.0) * ((size.height + bleed - at.dy) / 80).clamp(0.0, 1.0);
      ghosts.add((
        at: at,
        fade: pow(max(0.0, 1 - near / (radius * 7.5)), 1.4) * edge,
        edge: edge,
        wax: max(near < radius * 1.9 ? 0.55 : 0.0, way < radius * 1.02 ? 1.0 : 0.0) * edge,
      ));
    }
  }

  bool _footed(Offset a, Offset b) => [0.0, 0.5, 1.0].any((t) {
    final at = Offset.lerp(a, b, t)!;
    return _feet.any((foot) => (at.dx - foot.dx).abs() < radius / 2 && (at.dy - foot.dy).abs() < 9);
  });

  /// Names stand under the middle of their cells, or beside what comes down there: a way to
  /// another device, its cells, its name.
  void _name() {
    // Most names, with the picture before them, are no wider than this.
    const need = 80.0, high = 10.0, inset = 12.0;
    for (final (index, foot) in _feet.indexed) {
      final taken = <(double, double)>[(double.negativeInfinity, 6), (size.width - 6, double.infinity)];
      for (final cell in cells.values) {
        if ((cell.dy - foot.dy).abs() < radius + 6) taken.add((cell.dx - radius * 0.9 - 4, cell.dx + radius * 0.9 + 4));
      }
      for (final link in links) {
        for (var at = 0.0; at <= link.length; at += 3) {
          final spot = link.at(at);
          if ((spot.dy - foot.dy).abs() < high) taken.add((spot.dx - 8, spot.dx + 8));
        }
      }
      for (final (other, where) in _feet.indexed) {
        if (other == index || (where.dy - foot.dy).abs() > high * 2) continue;
        final middle = other < index ? names[other].at.dx + names[other].lean * (inset + need / 2) : where.dx;
        taken.add((middle - need / 2, middle + need / 2));
      }
      taken.sort((a, b) => a.$1.compareTo(b.$1));
      HiveName? name;
      var least = double.infinity, left = 6.0;
      for (final (from, to) in taken) {
        final wide = from - left;
        if (wide > 36) {
          final half = min(need, wide) / 2, middle = foot.dx.clamp(left + half, from - half);
          final lost = (middle - foot.dx).abs() + (need / 2 - half) * 4;
          if (lost < least) {
            least = lost;
            name = middle == foot.dx
                ? (at: foot, lean: 0, room: min(220, 2 * min(foot.dx - left, from - foot.dx) + inset * 2))
                : middle > foot.dx
                ? (at: Offset(left - inset, foot.dy), lean: 1, room: min(220, wide + inset * 2))
                : (at: Offset(from + inset, foot.dy), lean: -1, room: min(220, wide + inset * 2));
          }
        }
        left = max(left, to);
      }
      names.add(name ?? (at: foot, lean: 0, room: need + inset * 2));
    }
  }

  void _join(List<(int, int)> joined) {
    Offset middle(int device) {
      final own = [
        for (final cell in cells.entries)
          if (_deviceOf[cell.key] == device) cell.value,
      ];
      return own.reduce((a, b) => a + b) / own.length.toDouble();
    }

    Set<int> comb(int device) => {
      for (final entry in _cornersOf.entries)
        if (_deviceOf[entry.key] == device) ...entry.value,
    };
    for (final (index, (a, b)) in joined.indexed) {
      final from = middle(a), line = middle(b) - from;
      final way = _walk(comb(a), comb(b), (v, w) {
        final corner = _corners[w]!, at = corner.at - from;
        final off = (line.dx * at.dy - line.dy * at.dx).abs() / max(1, line.distance);
        return 1 +
            off * 0.03 +
            (_footed(_corners[v]!.at, corner.at) ? 2 : 0) +
            (_linkOf.containsKey(_edge(v, w)) ? 3 : 0) +
            (corner.devices.any((device) => device != a && device != b) ? 5 : 0) +
            (corner.at.dx < 6 || corner.at.dx > size.width - 6 || corner.at.dy < -6 || corner.at.dy > size.height - 2
                ? 20
                : 0);
      });
      for (var i = 1; i < way.length; i++) {
        _linkOf.putIfAbsent(_edge(way[i - 1], way[i]), () => index);
      }
      links.add(HivePath._through([for (final key in way) _corners[key]!.at], {index}));
    }
  }

  static (int, int) _edge(int a, int b) => a < b ? (a, b) : (b, a);

  /// The way from one cell to another: along the links, else round the cells between.
  HivePath route(String from, String to) => _routes[(from, to)] ??= () {
    final a = _cornersOf[from] ?? const [], b = _cornersOf[to] ?? const [];
    if (a.isEmpty || b.isEmpty) return HivePath._([cells[from] ?? cells[to] ?? Offset.zero], const {});
    final touching = a.any(b.contains);
    final way = _walk(
      touching ? {...a}.difference({...b}) : {...a},
      touching ? {...b}.difference({...a}) : {...b},
      (v, w) => _linkOf.containsKey(_edge(v, w))
          ? 0.25
          : _corners[v]!.devices.isNotEmpty && _corners[w]!.devices.isNotEmpty
          ? 1
          // Across the open only when nothing leads there: what two computers say goes by the phone.
          : 40,
    );
    return HivePath._through(
      [for (final key in way) _corners[key]!.at],
      {for (var i = 1; i < way.length; i++) ?_linkOf[_edge(way[i - 1], way[i])]},
    );
  }();

  /// The cheapest way from any of [from] to any of [to].
  List<int> _walk(Set<int> from, Set<int> to, double Function(int, int) cost) {
    final far = {for (final key in from) key: 0.0}, came = <int, int>{}, open = {...from};
    while (open.isNotEmpty) {
      final at = open.reduce((a, b) => far[a]! <= far[b]! ? a : b);
      if (to.contains(at)) {
        final way = [at];
        for (var before = came[at]; before != null; before = came[before]) {
          way.add(before);
        }
        return way.reversed.toList();
      }
      open.remove(at);
      for (final next in _corners[at]!.next) {
        if (!_corners.containsKey(next)) continue;
        final d = far[at]! + cost(at, next);
        if (d < (far[next] ?? double.infinity)) {
          far[next] = d;
          came[next] = at;
          open.add(next);
        }
      }
    }
    return [from.first];
  }

  String? hit(Offset at) => cells.entries.where((cell) => (cell.value - at).distance < radius).firstOrNull?.key;
}

/// A cell's outline, its corners rounded by [soft] of a side.
Path hiveHexagon(Offset at, double radius, {double soft = 0.26}) {
  final corners = [for (var k = 0; k < 6; k++) at + Offset.fromDirection(pi / 180 * (60 * k - 90), radius)];
  final path = Path();
  for (var k = 0; k < 6; k++) {
    final corner = corners[k], from = Offset.lerp(corner, corners[(k + 5) % 6], soft)!;
    final to = Offset.lerp(corner, corners[(k + 1) % 6], soft)!;
    k == 0 ? path.moveTo(from.dx, from.dy) : path.lineTo(from.dx, from.dy);
    path.quadraticBezierTo(corner.dx, corner.dy, to.dx, to.dy);
  }
  return path..close();
}
