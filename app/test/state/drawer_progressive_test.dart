import 'package:dsh_app/ui/shell/drawer/drawer_list.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('drawer renders one screenful of rows and appends one page at a time', () {
    expect(firstScreenDrawerRows(800), inInclusiveRange(12, 24));
    expect(firstScreenDrawerRows(300), 12);
    expect(firstScreenDrawerRows(4000), 24);
    expect(nextDrawerVisibleRows(12, 50, 12), 24);
    expect(nextDrawerVisibleRows(48, 50, 12), 50);
    expect(nextDrawerVisibleRows(50, 50, 12), 50);
  });
}
