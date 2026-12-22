// The honeycomb holds whatever lives in it: nothing overlaps, names stay readable, and
// what is said finds its way.
import 'dart:math';
import 'dart:ui';

import 'package:dsh_app/ui/hive/hive_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('any few devices fit, apart from each other and clear of their names', () {
    final random = Random(7);
    // Where the words of a name are, for one of four letters.
    double half(HiveName name) => min(33, name.room / 2 - 12);
    double middle(HiveName name) => name.at.dx + name.lean * (12 + half(name));
    var crossed = 0, straight = 0, links = 0;
    for (var round = 0; round < 120; round++) {
      final size = Size(340.0 + random.nextInt(320), 290.0 + random.nextInt(110));
      final devices = [
        for (var d = 0; d < 1 + round % 4; d++) [for (var c = 0; c < 1 + random.nextInt(d == 0 ? 3 : 6); c++) '$d/$c'],
      ];
      final layout = HiveLayout.of(size, devices, [for (var d = 1; d < devices.length; d++) (0, d)]);
      final cells = layout.cells.entries.toList();
      expect(cells.length, devices.fold(0, (n, each) => n + each.length));
      for (final (i, a) in cells.indexed) {
        expect(a.value.dx, inInclusiveRange(layout.radius, size.width - layout.radius));
        expect(a.value.dy, inInclusiveRange(layout.radius, size.height - layout.radius));
        for (final b in cells.skip(i + 1)) {
          final same = a.key.split('/').first == b.key.split('/').first;
          expect(
            (a.value - b.value).distance,
            greaterThan(layout.radius * (same ? 1.7 : 2.5)),
            reason: '${a.key} ${b.key}',
          );
        }
        for (final name in layout.names) {
          final apart = a.value - Offset(middle(name), name.at.dy);
          expect(
            apart.dy.abs() > layout.radius + 4 || apart.dx.abs() > layout.radius * 0.9 + half(name),
            isTrue,
            reason: 'a name is free',
          );
        }
      }
      for (final link in layout.links) {
        links++;
        if (link.length < layout.radius * 1.1) straight++;
        final near = [for (var t = 0.0; t <= 1; t += 0.05) link.at(link.length * t)].any(
          (point) => layout.names.any(
            (name) => (point.dx - middle(name)).abs() < half(name) && (point.dy - name.at.dy).abs() < 7,
          ),
        );
        if (near) crossed++;
      }
    }
    expect(crossed, lessThan(links * 0.03), reason: 'names stand beside the links');
    expect(straight, greaterThan(links * 0.9), reason: 'devices face each other over one gap');
  });

  test('words go from cell to cell along the links', () {
    final layout = HiveLayout.of(
      const Size(390, 350),
      [
        ['you', 'a'],
        ['b', 'c', 'd'],
        ['e'],
      ],
      [(0, 1), (0, 2)],
    );
    final path = layout.route('b', 'e');
    expect(
      path.links,
      contains(1),
      reason:
          'the way to the last one is the phone'
          "'"
          's: these two are not linked',
    );
    expect((path.points.first - layout.cells['b']!).distance, closeTo(layout.radius, 0.5));
    expect((path.points.last - layout.cells['e']!).distance, closeTo(layout.radius, 0.5));
    expect(path.at(0), path.points.first);
    expect(path.at(path.length), path.points.last);
    expect(layout.route('b', 'c').links, isEmpty);
    expect(layout.route('b', 'c').length, lessThan(layout.radius * 7));
    expect(layout.hit(layout.cells['e']! + const Offset(5, 5)), 'e');
    expect(layout.hit(Offset.zero), isNull);
  });
}
