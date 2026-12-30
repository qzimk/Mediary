import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/thumbs.dart';

/// 设置突出化回归（2026-12-31 业主定）：展开态左上角与更新状态、收起
/// 按钮并列；收起态图标条保留齿轮；媒体库列表不再有旧设置入口。
void main() {
  Future<Library> pumpSidebar(WidgetTester tester,
      {required bool collapsed}) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine());
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (context, _) => Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: collapsed ? 56 : 236,
              height: 800,
              child: Sidebar(
                lib: lib,
                collapsed: collapsed,
                onAddStorageSource: () {},
                onToggleCollapsed: () {},
                onOpenItem: (_) {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    return lib;
  }

  testWidgets('展开态：设置齿轮在顶部一行、点按进设置、列表无旧入口', (tester) async {
    final lib = await pumpSidebar(tester, collapsed: false);
    final gear = find.byIcon(Icons.settings_outlined);
    expect(gear, findsOneWidget);
    // 顶部一行：齿轮与收起箭头同高（中心 y 差 < 2），且在收起箭头左侧。
    final gearC = tester.getCenter(gear);
    final collapseC = tester.getCenter(find.byIcon(Icons.chevron_left));
    expect((gearC.dy - collapseC.dy).abs(), lessThan(2));
    expect(gearC.dx, lessThan(collapseC.dx));
    expect(gearC.dy, lessThan(56), reason: '设置不在顶部 56 区内');
    // 旧入口已撤：媒体库列表里没有「设置」文字行。
    expect(find.text('设置'), findsNothing);
    await tester.tap(gear);
    await tester.pump(const Duration(milliseconds: 50));
    expect(lib.page, 'settings');
    expect(lib.pageTitle, '设置');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('收起态：图标条保留设置齿轮、点按进设置', (tester) async {
    final lib = await pumpSidebar(tester, collapsed: true);
    final gear = find.byIcon(Icons.settings_outlined);
    expect(gear, findsOneWidget);
    // 在展开箭头下方、导航列表顶部区域。
    final toggleC = tester.getCenter(find.byIcon(Icons.chevron_right).first);
    final gearC = tester.getCenter(gear);
    expect(gearC.dy, greaterThan(toggleC.dy));
    expect(gearC.dy, lessThan(140), reason: '收起态设置不在图标条顶部');
    await tester.tap(gear);
    await tester.pump(const Duration(milliseconds: 50));
    expect(lib.page, 'settings');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('左栏最小宽 236：顶行三者不溢出（截图）', (tester) async {
    await pumpSidebar(tester, collapsed: false);
    expect(tester.takeException(), isNull, reason: '236 宽左栏溢出/塌陷');
    await expectLater(find.byType(Sidebar),
        matchesGoldenFile('goldens/leftrail-width.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
