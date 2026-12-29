import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';
import 'package:mediary/src/design/tokens.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/common.dart';

void main() {
  group('DisplayScale 统一标尺', () {
    test('界面比例步距 ±10%，密度步距对称收敛', () {
      expect(DisplayScale.ui, [0.9, 1.0, 1.1]);
      expect(DisplayScale.density[1], 1.0);
      // 紧凑与宽松近互倒数：一档下去再上来回到原尺寸附近。
      expect(DisplayScale.density[0] * DisplayScale.density[2],
          closeTo(1.0, 0.01));
      // 不再是旧的 0.82/1.26 大步距。
      expect(DisplayScale.density[0], greaterThan(0.85));
      expect(DisplayScale.density[2], lessThan(1.2));
    });

    test('clampUi 夹回最近档', () {
      expect(DisplayScale.clampUi(0.5), 0.9);
      expect(DisplayScale.clampUi(0.96), 1.0);
      expect(DisplayScale.clampUi(2.0), 1.1);
    });
  });

  group('appMenuItem 美化水平', () {
    testWidgets('图标底块+小字说明+危险色，点按触发', (tester) async {
      var tapped = 0;
      await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(),
        home: Scaffold(
          body: MenuAnchor(
            style: appMenuStyle(),
            menuChildren: [
              appMenuItem(
                icon: Icons.close,
                label: '关闭窗口',
                hint: '收进托盘',
                width: 204,
                onPressed: () => tapped++,
              ),
              appMenuDivider(),
              appMenuItem(
                icon: Icons.power_settings_new,
                label: '退出应用',
                danger: true,
                width: 204,
                onPressed: () {},
              ),
            ],
            builder: (context, controller, child) => TextButton(
              onPressed: controller.open,
              child: const Text('开'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('开'));
      await tester.pumpAndSettle();
      expect(find.text('关闭窗口'), findsOneWidget);
      expect(find.text('收进托盘'), findsOneWidget);
      expect(find.text('退出应用'), findsOneWidget);
      // 图标底块：26×26 容器两块。
      final tiles = tester
          .widgetList<Container>(find.byType(Container))
          .where((c) =>
              c.constraints?.maxWidth == 26 && c.constraints?.maxHeight == 26)
          .length;
      expect(tiles, greaterThanOrEqualTo(2));
      await tester.tap(find.text('关闭窗口'));
      await tester.pumpAndSettle();
      expect(tapped, 1);
    });
  });

  group('标题栏左键点别处关菜单', () {
    testWidgets('点标题开菜单，点标题栏别处关，点标题本身也能关', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(),
        home: const Scaffold(
          body: Column(children: [TitleBar(), Expanded(child: SizedBox())]),
        ),
      ));
      await tester.pump();
      // 点标题文字开菜单。
      await tester.tap(find.text('Mediary'));
      // 标题栏有双击切换最大化，单击要等双击窗口过期才解发。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsOneWidget);
      // 左键点标题栏别的地方（左端）关菜单。
      final bar = tester.getRect(find.byType(TitleBar));
      await tester.tapAt(Offset(bar.left + 20, bar.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsNothing);
      // 再开，点标题本身关（不能关了又被标题按钮重开）。
      await tester.tap(find.text('Mediary'));
      // 标题栏有双击切换最大化，单击要等双击窗口过期才解发。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsOneWidget);
      await tester.tap(find.text('Mediary'));
      // 标题栏有双击切换最大化，单击要等双击窗口过期才解发。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsNothing);
    });

    testWidgets('右键标题栏开菜单，鼠标扫过标题与菜单不抛异常', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(),
        home: const Scaffold(
          body: Column(children: [TitleBar(), Expanded(child: SizedBox())]),
        ),
      ));
      await tester.pump();
      final bar = tester.getRect(find.byType(TitleBar));
      // 鼠标横扫标题栏（悬浮进出标题按钮）。
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset(bar.left + 10, bar.center.dy));
      await gesture.moveTo(Offset(bar.center.dx, bar.center.dy));
      await tester.pump();
      await gesture.moveTo(Offset(bar.right - 10, bar.center.dy));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 右键呼出菜单（延到帧后开），扫过菜单项再左键点别处关。
      await tester.tapAt(Offset(bar.left + 30, bar.center.dy),
          buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsOneWidget);
      await gesture.moveTo(tester.getCenter(find.text('最小化')));
      await tester.pump();
      await gesture.moveTo(Offset(bar.left + 20, bar.center.dy));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tapAt(Offset(bar.left + 20, bar.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('最大化'), findsNothing);
      expect(tester.takeException(), isNull);
      await gesture.removePointer();
    });
  });
}
