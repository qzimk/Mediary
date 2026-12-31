import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/dom.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/inspector.dart';

/// 信息栏双形态回归（2026-12-31 业主定）：窗口宽高比变小后信息栏
/// 呼不出——旧逻辑 showInspector=_showInspector&&isWide，窄窗按钮
/// 点了没反应。现与左栏一致：宽窗挤占并排，窄窗覆盖抽屉+遮罩。
void main() {
  testWidgets('窄窗覆盖抽屉呼出，遮罩关闭（截图）', (tester) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (_) async => null,
    );
    lsSet('mediary.ui.inspector', 'closed');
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
    lib.setPage('drive:C');
    lib.setPage('path:C:/Users');
    
    
    await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(), home: Shell(lib: lib, thumbs: thumbs)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(InspectorPanel), findsNothing);

    await tester.tap(find.byIcon(Icons.vertical_split));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.byType(InspectorPanel), findsOneWidget,
        reason: '窄窗信息栏必须呼得出');
    final rect = tester.getRect(find.byType(InspectorPanel));
    expect(rect.right, closeTo(800, 1));
    expect(rect.width, closeTo(312, 1));
    expect(tester.takeException(), isNull);
    await expectLater(
        find.byType(Shell), matchesGoldenFile('goldens/infobar_overlay.png'));
    // 点遮罩（抽屉左侧）关闭。
    await tester.tapAt(const Offset(70, 120));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(InspectorPanel), findsNothing);


    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
    lib.dispose();
  });

  testWidgets('宽窗 1400：信息栏挤占并排', (tester) async {
    tester.view.physicalSize = const Size(1400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (_) async => null,
    );
    lsSet('mediary.ui.inspector', 'closed');
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    lib.setPage('drive:C');
    lib.setPage('path:C:/Users');
    await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(), home: Shell(lib: lib, thumbs: thumbs)));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byIcon(Icons.vertical_split));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.byType(InspectorPanel), findsOneWidget);
    final rect = tester.getRect(find.byType(InspectorPanel));
    expect(rect.right, closeTo(1400, 1));
    expect(rect.width, closeTo(312, 1));
    expect(tester.getRect(find.byIcon(Icons.vertical_split)).right,
        lessThan(rect.left));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
    lib.dispose();
  });
}
