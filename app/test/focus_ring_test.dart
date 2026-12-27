// 键盘焦点环：只有键盘把焦点移进来才画，且回车/空格能触发。
//
// 这条守的是高对比验收里的「焦点环可见」：以前 `FocusRing.color` 零引用，
// 焦点环根本不存在；现在由 FocusRingBox 统一提供，鼠标点选不画（不会污染
// 日常视觉与截图），键盘 Tab 进来画一圈不占布局的描边。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/ui/common.dart';

bool _hasRing(WidgetTester tester) {
  return tester
      .widgetList<Container>(find.byType(Container))
      .any((c) => c.foregroundDecoration is BoxDecoration);
}

void main() {
  testWidgets('Tab 进来画焦点环，回车触发激活；鼠标之外不常驻', (tester) async {
    var activated = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: FocusRingBox(
            onActivate: () => activated++,
            child: const SizedBox(width: 48, height: 24),
          ),
        ),
      ),
    ));

    expect(_hasRing(tester), isFalse, reason: '没焦点时不该有环');

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(_hasRing(tester), isTrue, reason: '键盘焦点进来后要看得见环');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(activated, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(activated, 2);
  });
}
