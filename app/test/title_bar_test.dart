import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';
import 'package:mediary/src/plat/dom.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/common.dart';

import 'test_fonts.dart';

void main() {
  group('titleBarTitleX 标题文字始终在屏幕内', () {
    test('窗口全在屏内：标题居中', () {
      expect(
        titleBarTitleX(
            windowLeft: 100,
            windowWidth: 1200,
            visibleLeft: 0,
            visibleRight: 1920),
        (1200 - TitleBar.titleWidth) / 2,
      );
    });

    test('窗口左探出但居中标题仍在屏内：不挪', () {
      final x = titleBarTitleX(
          windowLeft: -300,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, (1200 - TitleBar.titleWidth) / 2);
      expect(-300 + x, greaterThan(0));
    });

    test('窗口左探出到标题要出屏：标题右移贴回工作区左界', () {
      final x = titleBarTitleX(
          windowLeft: -800,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(x, 812);
      // 屏幕坐标 = -800 + 812 = 12，在屏内。
      expect(-800 + x, 12);
    });

    test('窗口右探出到标题要出屏：标题左移贴回工作区右界', () {
      final x = titleBarTitleX(
          windowLeft: 1500,
          windowWidth: 1200,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(1500 + x + TitleBar.titleWidth, 1920 - 12);
    });

    test('第二块屏（工作区左界 1920）标题居中在屏内：不挪', () {
      final x = titleBarTitleX(
          windowLeft: 1700,
          windowWidth: 1200,
          visibleLeft: 1920,
          visibleRight: 3840);
      expect(x, (1200 - TitleBar.titleWidth) / 2);
      expect(1700 + x, greaterThan(1920));
    });

    test('窗口比工作区宽且标题探出左界：以左界为准', () {
      final x = titleBarTitleX(
          windowLeft: -1400,
          windowWidth: 2400,
          visibleLeft: 0,
          visibleRight: 1920);
      expect(-1400 + x, 12);
    });
  });

  group('titleBarTitleXForScale 多显示器不同缩放', () {
    test('150% 屏左探出：物理像素算完换回逻辑，标题贴左界内 12 逻辑像素', () {
      // 窗口物理左 -1200、宽 1800（逻辑 1200），工作区物理 0..2880。
      final x = titleBarTitleXForScale(
        windowLeftPhysical: -1200,
        windowWidthPhysical: 1800,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 2880,
        windowScale: 1.5,
      );
      expect(x, 812);
      // 标题左缘物理坐标 = -1200 + 812*1.5 = 18，即 12 逻辑像素。
      expect(-1200 + x * 1.5, 18);
    });

    test('同一物理几何拖到 100% 屏：逻辑结果随比例变', () {
      final x = titleBarTitleXForScale(
        windowLeftPhysical: -1200,
        windowWidthPhysical: 1800,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 2880,
        windowScale: 1.0,
      );
      // 标题宽按 80 物理像素算：贴左界 x = 1200 + 12。
      expect(x, 1212);
    });

    test('200% 屏右探出：标题右缘贴工作区右界内 12 逻辑像素', () {
      // 窗口物理左 3000、宽 2400（逻辑 1200），工作区物理 0..3840。
      final x = titleBarTitleXForScale(
        windowLeftPhysical: 3000,
        windowWidthPhysical: 2400,
        visibleLeftPhysical: 0,
        visibleRightPhysical: 3840,
        windowScale: 2.0,
      );
      // 右缘物理 = 3000 + x*2 + 80*2 = 3840 - 24。
      expect(3000 + x * 2 + TitleBar.titleWidth * 2, 3840 - 24);
    });

    test('全在屏内：任何缩放都居中', () {
      for (final scale in [1.0, 1.25, 1.5, 2.0]) {
        final x = titleBarTitleXForScale(
          windowLeftPhysical: 100 * scale,
          windowWidthPhysical: 1200 * scale,
          visibleLeftPhysical: 0,
          visibleRightPhysical: 1920 * scale,
          windowScale: scale,
        );
        expect(x, (1200 - TitleBar.titleWidth) / 2);
      }
    });
  });

  group('clampMenuX 菜单落点钳制', () {
    test('标题贴左界时菜单不探出左界', () {
      // 标题中心在 52，菜单居中左缘 -56，钳到可见左界+8。
      expect(
          clampMenuX(
              desiredX: -56,
              menuWidth: 216,
              visibleLeft: 0,
              visibleRight: 1200),
          8);
    });
    test('标题贴右界时菜单右缘贴可见右界', () {
      expect(
          clampMenuX(
              desiredX: 1100,
              menuWidth: 216,
              visibleLeft: 0,
              visibleRight: 1200),
          976);
    });
    test('窗口探出屏幕：可见范围比窗口窄，按可见钳', () {
      // 窗口左半出屏，可见 600..1200。
      expect(
          clampMenuX(
              desiredX: 500,
              menuWidth: 216,
              visibleLeft: 600,
              visibleRight: 1200),
          608);
    });
    test('可见范围比菜单窄贴左界', () {
      expect(
          clampMenuX(
              desiredX: 0, menuWidth: 216, visibleLeft: 100, visibleRight: 250),
          108);
    });
  });
  group('macOS 交通灯让位', () {
    test('左探出时标题左缘不进交通灯区', () {
      final x = titleBarTitleXForScale(
          windowLeftPhysical: -900,
          windowWidthPhysical: 2000,
          visibleLeftPhysical: 0,
          visibleRightPhysical: 1920,
          windowScale: 1,
          margin: 84);
      expect(x, 984); // 屏幕坐标 84，居中 960 会压交通灯
    });
  });

  group('标题菜单逐项置出（2027-01-01）', () {
    setUpAll(() async {
      await loadTestFonts();
    // 2027-01-02：Windows 优先原生标题菜单通道，测试环境无 runner
    // 时通道返回 null 会把菜单吞掉；mock 抛 MissingPluginException
    // 走既有回退窗口内菜单，断言口径不变。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/title_menu'),
      (call) async => throw MissingPluginException(),
    );
    });

    Future<Map<String, int>> pumpBar(WidgetTester tester) async {
      lsSet('mediary.titlePins.v1', '');
      lsSet('mediary.titleButtons.v1', '0');
      final hits = <String, int>{
        'min': 0,
        'max': 0,
        'close': 0,
        'quit': 0,
        'drag': 0
      };
      tester.view.physicalSize = const Size(900, 300);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: mediaryTheme(),
        home: Scaffold(
          backgroundColor: Pal.bg,
          body: TitleBar(
            onMinimize: () => hits['min'] = hits['min']! + 1,
            onToggleMaximize: () => hits['max'] = hits['max']! + 1,
            onClose: () => hits['close'] = hits['close']! + 1,
            onQuit: () => hits['quit'] = hits['quit']! + 1,
            onTitleDragStart: () => hits['drag'] = hits['drag']! + 1,
          ),
        ),
      ));
      await tester.pump();
      return hits;
    }

    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(find.text('Mediary'));
      await tester.pumpAndSettle();
    }

    testWidgets('默认不放出；逐项置出只出该钮，菜单项不消失，可收起', (tester) async {
      await pumpBar(tester);
      expect(find.byIcon(Icons.horizontal_rule), findsNothing);
      expect(find.byIcon(Icons.close), findsNothing);
      await openMenu(tester);
      // 最大化/最小化/关闭有置出钮，退出不许置出（2027-01-01 业主定）。
      // 置出只用单箭头示方向：最大化/最小化左箭头，关闭右箭头。
      expect(find.byIcon(Icons.north_west), findsNWidgets(2));
      expect(find.byIcon(Icons.north_east), findsOneWidget);
      expect(find.bySemanticsLabel('置出退出应用'), findsNothing);
      await tester.tap(find.bySemanticsLabel('置出最小化'));
      await tester.pumpAndSettle();
      // 只出最小化一钮，菜单仍开着且四项都在（置出不消失）。
      expect(find.byIcon(Icons.horizontal_rule), findsNWidgets(2));
      expect(find.byIcon(Icons.close), findsOneWidget); // 仅菜单项图标
      for (final label in ['最大化', '最小化', '关闭窗口', '退出应用']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(lsGet('mediary.titlePins.v1'), 'minimize');
      await expectLater(find.byType(MaterialApp),
          matchesGoldenFile('goldens/title-menu-pins.png'));
      // 再点同一置出钮收起。
      await tester.tap(find.bySemanticsLabel('收起最小化'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.horizontal_rule), findsOneWidget);
      expect(lsGet('mediary.titlePins.v1'), '');
      await tester.tapAt(const Offset(10, 250));
      await tester.pumpAndSettle();
    });

    testWidgets('三钮全置出：最小化+最大化在左、关闭在右，圆形暗灰可点，退出无钮', (tester) async {
      final hits = await pumpBar(tester);
      await openMenu(tester);
      for (final label in ['置出最大化', '置出最小化', '置出关闭窗口']) {
        await tester.tap(find.bySemanticsLabel(label));
        await tester.pumpAndSettle();
      }
      await tester.tapAt(const Offset(10, 250));
      await tester.pumpAndSettle();
      final title = tester.getCenter(find.text('Mediary'));
      final min = tester.getCenter(find.byIcon(Icons.horizontal_rule));
      final max = tester.getCenter(find.byIcon(Icons.crop_square));
      final close = tester.getCenter(find.byIcon(Icons.close));
      expect(find.byIcon(Icons.logout), findsNothing);
      expect(min.dx, lessThan(max.dx));
      expect(max.dx, lessThan(title.dx));
      expect(title.dx, lessThan(close.dx));
      for (final c in [min, max, close]) {
        expect(c.dy, title.dy);
      }
      final faces = tester
          .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
          .where(
              (c) => (c.decoration as BoxDecoration?)?.shape == BoxShape.circle)
          .toList();
      expect(faces.length, 3);
      for (final f in faces) {
        expect((f.decoration as BoxDecoration).color, Pal.bg3);
      }
      await tester.tap(find.byIcon(Icons.horizontal_rule));
      await tester.tap(find.byIcon(Icons.crop_square));
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(hits['min'], 1);
      expect(hits['max'], 1);
      expect(hits['close'], 1);
      expect(hits['quit'], 0);
      expect(hits['drag'], 0);
      await tester.pump(const Duration(seconds: 3));
      await expectLater(find.byType(TitleBar),
          matchesGoldenFile('goldens/title-bar-circles.png'));
    });

    testWidgets('标题单击开菜单，拖过阈值起拖不开菜单', (tester) async {
      final hits = await pumpBar(tester);
      final center = tester.getCenter(find.text('Mediary'));
      // 阈值内小位移松手：单击开菜单。
      final g1 = await tester.startGesture(center);
      await g1.moveBy(const Offset(2, 0));
      await g1.up();
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsOneWidget);
      expect(hits['drag'], 0);
      await tester.tap(find.text('Mediary'));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsNothing);
      // 拖过阈值：起拖一次，不开菜单。
      final g2 = await tester.startGesture(center);
      await g2.moveBy(const Offset(30, 0));
      await g2.moveBy(const Offset(30, 0));
      await g2.up();
      await tester.pumpAndSettle();
      expect(hits['drag'], 1);
      expect(find.text('最大化'), findsNothing);
    });
  });
}
