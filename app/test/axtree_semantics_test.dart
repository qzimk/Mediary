// AXTree 报错回归（2026-12-29）：Windows 无障碍桥
// `Failed to update ui::AXTree, error: N will not be in the tree`。
//
// 根源是 OverlayPortal 类控件（Tooltip / MenuAnchor / Slider）的浮层
// 语义节点嫁接在锚点下，锚点被滚动区两段语义隔离、或被 Opacity(0)
// 摘掉时，框架漏发移除更新（Flutter #182444 / #190357）。本仓的
// 对策：Tooltip 提示文字全局不进语义树、页面入场不从 opacity 0 起、
// 影幕盖住图库时断指针。这里锁第一条，其余两条靠代码注释与手测。

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/plat/a11y_guard.dart';
import 'package:mediary/src/theme.dart';

void main() {
  test('主题层 Tooltip 语义排除开启', () {
    expect(mediaryTheme().tooltipTheme.excludeFromSemantics, isTrue);
  });

  testWidgets('滚动区里悬停 Tooltip 不产生语义节点', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: mediaryTheme(),
        home: Scaffold(
          body: ListView(
            children: const [
              Tooltip(message: '甲提示', child: SizedBox(height: 40)),
              Tooltip(message: '乙提示', child: SizedBox(height: 40)),
            ],
          ),
        ),
      ),
    );
    // 悬停甲再移乙：#182444 的触发顺序。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(10, 20));
    await tester.pump(const Duration(milliseconds: 500));
    await gesture.moveTo(const Offset(10, 60));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.bySemanticsLabel('甲提示'), findsNothing);
    expect(find.bySemanticsLabel('乙提示'), findsNothing);
    handle.dispose();
  });

  // runner 只拦子窗口两个对象号后重启仍报新编号（2887），Dart 侧
  // Windows 整树排除兜底；其它平台不许误伤读屏。
  testWidgets('Windows 根包裹排除语义，其它平台不包', (tester) async {
    final handle = tester.ensureSemantics();
    final child = MaterialApp(
      home: Scaffold(
          body: Semantics(label: '甲节点', child: const SizedBox())),
    );

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.pumpWidget(a11yGuardedRoot(child));
    expect(find.bySemanticsLabel('甲节点'), findsNothing);

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.pumpWidget(a11yGuardedRoot(child));
    expect(find.bySemanticsLabel('甲节点'), findsOneWidget);

    debugDefaultTargetPlatformOverride = null;
    handle.dispose();
  });
}
