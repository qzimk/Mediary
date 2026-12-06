// Runs the same acceptance checks as `dart run tool/center_check.dart`, but
// through the test runner. The rules under test are Flutter-free, so this needs
// no browser and no CanvasKit download.
import 'package:flutter_test/flutter_test.dart';

import '../tool/center_check.dart' as checks;

void main() {
  test('PRD 2.2 v3.3 three centres + audio audition', () {
    checks.main();
    expect(checks.failures, 0, reason: 'see FAIL lines above');
  });
}