import 'package:dsh_app/ui/hive/room_side.dart' show RoomMemberRow;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// [text] in the row of a member, not where the room mentions them.
Finder seatText(String text) => find.descendant(of: find.byType(RoomMemberRow), matching: find.text(text));

/// Opens what the members on the page are set up with: of one cell, or of all.
Future<void> unfoldSeats(WidgetTester tester, {String? cell}) async {
  final keys = cell == null
      ? find.byWidgetPredicate((widget) => widget.key.toString().contains('room-seat-more-'))
      : find.byKey(ValueKey('room-seat-more-$cell'));
  for (var i = 0; i < keys.evaluate().length; i++) {
    await tester.ensureVisible(keys.at(i));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(keys.at(i));
    // Beyond its end: a list keeps what it animates only while it does.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }
}
