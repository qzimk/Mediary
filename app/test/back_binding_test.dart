import 'dart:io';

import 'package:flutter/gestures.dart' show kBackMouseButton, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

/// 回退的入口只剩两个：顶栏箭头与 `Alt+←`。
///
/// 鼠标侧键（XBUTTON1/2）曾经在 `Shell` 的根 `Listener` 上映射到同一套回退，
/// 2026-12-24 业主把这一个入口取消。这里钉住两件事：根节点不再引用侧键常量
/// （防止有人顺手加回来），以及顶栏箭头的提示里不再出现「鼠标侧键」
/// （R25：提示要么真、要么不放）。
void main() {
  test('Shell 根节点不再监听鼠标侧键', () {
    final src = File('lib/src/app/shell.dart').readAsStringSync();
    expect(src.contains('kBackMouseButton'), isFalse,
        reason: '根节点又挂上了侧键回退：回退入口只该有顶栏箭头与 Alt+←');
  });

  testWidgets('顶栏回退键的提示只写 Alt+←', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = Library(ThumbEngine());
    // 盘 → 目录才算往下钻，才会点亮回退键。
    lib.setPage('drive:C');
    lib.setPage('path:C:/Users');
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (BuildContext context, Widget? _) => SizedBox(
            width: 1280,
            child: Toolbar(
              lib: lib,
              searchCtrl: ctrl,
              searchFocus: focus,
              showInspector: false,
              onToggleInspector: () {},
              onSearchChanged: (_) {},
              onBack: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));

    final tip = tester.widget<Tooltip>(find.ancestor(
      of: find.byIcon(Icons.arrow_back_rounded),
      matching: find.byType(Tooltip),
    ));
    expect(tip.message, '返回（Alt+←）', reason: '提示里还留着已经不成立的「鼠标侧键」');

    // 顶栏里有隐式动画和提示定时器，拆树再 pump 一次别留给下一个用例。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
    lib.dispose();
  });

  testWidgets('侧键按下去不回退，Alt+← 仍然回退', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // 托盘通道是原生侧的能力，测试环境里给个空实现，别让启动里的 await 报错。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (MethodCall call) async => null,
    );

    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    lib.items = [
      MediaItem(
        sourceId: 'test',
        rel: 'a.jpg',
        name: 'a.jpg',
        dir: 'fixture',
        kind: MediaKind.image,
        size: 1,
        modified: DateTime(2026, 1, 1),
      ),
    ];
    // 盘 → 目录才算往下钻，才有可退的一步。
    lib.setPage('drive:C');
    lib.setPage('path:C:/Users');

    await tester.pumpWidget(MaterialApp(home: Shell(lib: lib, thumbs: thumbs)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(lib.page, 'path:C:/Users');
    expect(lib.canGoBack, isTrue, reason: '用例前提：这一页本来可以退');

    // 真侧键：按下后退侧键，页面不该动。
    final gesture = await tester.startGesture(
      const Offset(700, 400),
      kind: PointerDeviceKind.mouse,
      buttons: kBackMouseButton,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(lib.page, 'path:C:/Users', reason: '侧键又把页面退回去了');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(lib.page, 'drive:C', reason: 'Alt+← 这条该保留的回退没了');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    lib.dispose();

    // 对照：同一个手势交给「被删掉的旧写法」，它确实会触发——说明上面对侧键
    // 的断言不是空转（手势真的带着后退侧键这个按钮位）。
    var oldHits = 0;
    await tester.pumpWidget(MaterialApp(
      home: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (PointerDownEvent e) {
          if (e.buttons == kBackMouseButton) oldHits++;
        },
        child: const SizedBox.expand(),
      ),
    ));
    final probe = await tester.startGesture(
      const Offset(700, 400),
      kind: PointerDeviceKind.mouse,
      buttons: kBackMouseButton,
    );
    await probe.up();
    expect(oldHits, 1, reason: '对照手势没带上后退侧键，用例本身不成立');
  });
}
