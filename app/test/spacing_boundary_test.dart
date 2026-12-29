import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/tokens.dart';

/// 边界退让（2026-12-29 业主定，设计系统 §3）：
/// 相邻控件行间隔只算一次、上下各担一半；贴内容边界一侧退让 12。
void main() {
  test('相邻行总间隔 8，上下各担 4，不叠双倍', () {
    expect(Insets.barGap, 8);
    expect(Insets.barGap / 2 + Insets.barGap / 2, Insets.barGap);
  });

  test('贴内容边界退让 12，大于相邻行间隔', () {
    expect(Insets.boundaryRetreat, 12);
    expect(Insets.boundaryRetreat, greaterThan(Insets.barGap));
  });

  test('无相邻行时工具栏下边距 8 + 胶囊行上担一半 = 12', () {
    expect(Insets.sm + Insets.barGap / 2, 12);
  });
}
