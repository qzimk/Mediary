import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/app/title_bar.dart';
import 'package:mediary/src/design/tokens.dart';
import 'package:flutter/services.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/settings.dart';
import 'package:mediary/src/ui/common.dart';

void main() {
  group('DisplayScale 统一标尺', () {
    test('界面比例小/中/大三档，密度步距对称收敛', () {
      expect(DisplayScale.ui, [1.0, 1.4, 1.75]);
      expect(DisplayScale.density[1], 1.0);
      // 紧凑与宽松近互倒数：一档下去再上来回到原尺寸附近。
      expect(DisplayScale.density[0] * DisplayScale.density[2],
          closeTo(1.0, 0.01));
      // 不再是旧的 0.82/1.26 大步距。
      expect(DisplayScale.density[0], greaterThan(0.85));
      expect(DisplayScale.density[2], lessThan(1.2));
    });

    test('clampUi 夹回最近档，旧 90%/110% 存档回小档', () {
      expect(DisplayScale.clampUi(0.9), 1.0);
      expect(DisplayScale.clampUi(1.1), 1.0);
      expect(DisplayScale.clampUi(1.25), 1.4);
      expect(DisplayScale.clampUi(1.5), 1.75, reason: '旧大档迁新大档，不误降中档');
      expect(DisplayScale.clampUi(2.0), 1.75);
    });

    for (final (label, w) in [
      ('中档 140% 窄窗', 1280 / 1.4 - 56),
      ('大档 175% 1080p', 1920 / 1.75 - 56),
      ('极窄主区', 459.0),
    ]) {
      testWidgets('$label：设置页窗口内重排无溢出', (tester) async {
        tester.view.physicalSize = Size(w, 617);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final thumbs = ThumbEngine();
        final lib = Library(thumbs)..uiScale = 1.75;
        await tester.pumpWidget(MaterialApp(
          theme: mediaryTheme(),
          home: Scaffold(body: SettingsPage(lib: lib, thumbs: thumbs)),
        ));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.scrollUntilVisible(find.text('大 175%'), 300,
            scrollable: find.byType(Scrollable).first);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('中 140%'), findsOneWidget);
        expect(tester.getRect(find.text('大 175%')).right,
            lessThanOrEqualTo(w + 0.5));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        lib.dispose();
        // 交互闸门按真实时钟续期，fake pump 推进不了它。
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 600)));
        await tester.pump(const Duration(seconds: 9));
      });
    }

    for (final (label, size) in [
      ('中档 140% 窄窗', const Size(1280 / 1.4, 800 / 1.4)),
      ('大档 175% 1080p', const Size(1920 / 1.75, 1080 / 1.75)),
    ]) {
      testWidgets('$label：Shell 自动收栏窗口内重排', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('mediary/tray'),
          (_) async => null,
        );
        final thumbs = ThumbEngine();
        final lib = Library(thumbs);
        lib.items = [
          MediaItem(
              sourceId: 't',
              rel: 'a.jpg',
              name: 'a.jpg',
              dir: 'fixture',
              kind: MediaKind.image,
              size: 1,
              modified: DateTime(2026)),
        ];
        lib.setPage('drive:C'); lib.setPage('path:C:/Users');
        await tester.pumpWidget(
            MaterialApp(theme: mediaryTheme(), home: Shell(lib: lib, thumbs: thumbs)));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.widget<Sidebar>(find.byType(Sidebar).first).collapsed,
            isTrue,
            reason: '逻辑宽 <1120 必须自动收左栏');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 600)));
        await tester.pump(const Duration(seconds: 9));
        await tester.pump(const Duration(seconds: 2));
        lib.dispose();
      });
    }
  });

  group('UiScale 真实缩放路径（builder 紧约束回归）', () {
    test('PC 默认小比例 100%', () {
      final thumbs = ThumbEngine();
      final lib = Library(thumbs);
      expect(lib.uiScale, 1.0);
      lib.dispose();
    });

    // 旧测试直接按缩小后逻辑尺寸泵 Shell，绕过了 main builder 的
    // Transform，紧约束盖掉 SizedBox 宽的 bug 测不出来（2026-12-30
    // 用户实机：140%/175% 内容怼出窗口）。这里走 UiScale 真路径，
    // 窗口取用户实机 2228×1254 物理像素、DPI 125%。
    for (final scale in [1.4, 1.75]) {
      testWidgets('比例 $scale：Shell 与设置控件都在窗口内', (tester) async {
        tester.view.physicalSize = const Size(2228, 1254);
        tester.view.devicePixelRatio = 1.25;
        addTearDown(tester.view.reset);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('mediary/tray'),
          (_) async => null,
        );
        final thumbs = ThumbEngine();
        final lib = Library(thumbs)..uiScale = scale;
        lib.setPage('settings');
        await tester.pumpWidget(MaterialApp(
          theme: mediaryTheme(),
          builder: (context, child) => UiScale(scale: scale, child: child!),
          home: Shell(lib: lib, thumbs: thumbs),
        ));
        await tester.pump(const Duration(milliseconds: 300));
        const winW = 2228 / 1.25;
        expect(tester.getRect(find.byType(Shell)).right,
            lessThanOrEqualTo(winW + 0.5),
            reason: 'Shell 排版宽必须先除倍率再放大，右缘贴窗口');
        for (var i = 0;
            i < 20 && find.text('大 175%').evaluate().isEmpty;
            i++) {
          await tester.drag(find.byType(ListView).last, const Offset(0, -400));
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('大 175%'), findsOneWidget);
        expect(tester.getRect(find.text('大 175%')).right,
            lessThanOrEqualTo(winW + 0.5));
        expect(tester.getRect(find.text('表格')).right,
            lessThanOrEqualTo(winW + 0.5));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 600)));
        await tester.pump(const Duration(seconds: 11));
        lib.dispose();
      });
    }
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
    setUpAll(() {
    // 2027-01-02：Windows 优先原生标题菜单通道，测试环境无 runner
    // 时通道返回 null 会把菜单吞掉；mock 抛 MissingPluginException
    // 走既有回退窗口内菜单，断言口径不变。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/title_menu'),
      (call) async => throw MissingPluginException(),
    );
    });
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
