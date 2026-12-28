import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app_update.dart';

void main() {
  test('compareVersions 语义版本比较', () {
    expect(compareVersions('v0.4.0', '0.3.0'), greaterThan(0));
    expect(compareVersions('0.3.0', '0.3.0'), 0);
    expect(compareVersions('0.2.9', '0.3.0'), lessThan(0));
    expect(compareVersions('v1.0.0+5', '0.9.9'), greaterThan(0));
    expect(compareVersions('0.3', '0.3.0'), 0);
  });
}
