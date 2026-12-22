import 'package:dsh_app/ui/common/expand_reveal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('what casts a shadow keeps it while it folds away, and is not clipped once it is out', (tester) async {
    Widget reveal(bool open) => MaterialApp(
      home: Align(
        alignment: Alignment.topCenter,
        child: ExpandReveal(open: open, clipWhenOpen: false, child: const SizedBox(height: 60)),
      ),
    );
    final clip = find.descendant(of: find.byType(ExpandReveal), matching: find.byType(ClipRect));
    await tester.pumpWidget(reveal(true));
    expect(tester.widget<ClipRect>(clip).clipBehavior, Clip.none);

    await tester.pumpWidget(reveal(false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final moving = tester.widget<ClipRect>(clip), size = tester.getSize(clip);
    expect(size.height, inExclusiveRange(0, 60));
    expect(moving.clipBehavior, Clip.hardEdge);
    final seen = moving.clipper!.getClip(size);
    // Never the box itself: cut along that, the shadow stands out as a grey block at the corners.
    expect(seen.left, lessThan(-20));
    expect(seen.right, greaterThan(size.width + 20));
    expect(seen.bottom, greaterThan(size.height));

    await tester.pumpAndSettle();
    expect(clip, findsNothing);
  });

  test('the clip opens up without a jump', () {
    const size = Size(200, 60);
    expect(const RevealClipper(0).getClip(size).bottom, size.height);
    expect(const RevealClipper(1).getClip(size).bottom, size.height + RevealClipper.reach);
  });
}
