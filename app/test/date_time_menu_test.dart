import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/date_time_menu.dart';

void main() {
  test('选时间格式与解析往返', () {
    final v = DateTime(2026, 12, 29, 21, 42, 3);
    expect(fmtPickedDateTime(v), '2026-12-29 21:42:03');
    expect(parsePickedDateTime('2026-12-29 21:42:03'), v);
    expect(parsePickedDateTime('2026-13-01'), isNull);
    expect(parsePickedDateTime('乱写'), isNull);
  });
}
