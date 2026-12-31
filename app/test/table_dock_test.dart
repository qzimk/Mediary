import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/selection_bar.dart';

void main() {
  testWidgets('表格外部 Dock：四种选择状态不改变 TableView 几何', (tester) async {
    tester.view.physicalSize = const Size(1024, 768);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (MethodCall call) async => null,
    );

    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    lib.items = [
      for (var i = 0; i < 12; i++)
        MediaItem(
          sourceId: 'test',
          rel: '$i.jpg',
          name: '$i.jpg',
          dir: 'fixture',
          kind: MediaKind.image,
          size: 100 + i,
          modified: DateTime(2026, 1, i + 1),
        ),
    ];
    lib.setPage('all');
    lib.setView(LibraryView.table);
    final controller = TableSelectionController();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              Expanded(
                child: TableView(
                  lib: lib,
                  thumbs: thumbs,
                  items: lib.items,
                  onOpen: (_) {},
                  selectionController: controller,
                ),
              ),
              SelectionBar(
                lib: lib,
                onOpen: (_) {},
                tableController: controller,
                tableMode: true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    final table = find.byType(TableView);
    final dock = find.byType(SelectionBar);
    expect(table, findsOneWidget);
    expect(dock, findsOneWidget);
    final initial = tester.getRect(table);
    expect(
      tester.getSize(dock).height,
      tableSelectionBarHeightOf(tester.element(dock)),
    );

    TableView.debugSelectCell?.call('1,1,2,3');
    await tester.pump();
    await tester.pump();
    expect(find.text('单元格选择'), findsOneWidget);
    expect(tester.getRect(table), initial);

    lib.select(lib.items.first, list: lib.items, toggle: true);
    await tester.pump();
    await tester.pump();
    expect(find.text('文件 1'), findsOneWidget);
    expect(find.text('单元格 6'), findsOneWidget);
    expect(tester.getRect(table), initial);

    await tester.tap(find.text('单元格 6'));
    await tester.pump();
    expect(find.text('修改会写入选中的 2 行 · Delete 清空单元格'), findsOneWidget);
    expect(tester.getRect(table), initial);

    lib.clearSelection();
    await tester.pump();
    await tester.pump();
    expect(find.text('单元格选择'), findsOneWidget);
    expect(tester.getRect(table), initial);

    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('显示 1–'), findsOneWidget);
    expect(tester.getRect(table), initial);

    // 真实指针路径：按下会显示 Dock，继续拖拽时表体不得移动或改变高度。
    final body = find.descendant(of: table, matching: find.byType(ListView));
    final bodyRect = tester.getRect(body);
    final gesture = await tester.startGesture(
      Offset(bodyRect.left + 356, bodyRect.top + 2 * 40 + 20),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture
        .moveTo(Offset(bodyRect.left + 356, bodyRect.top + 4 * 40 + 20));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();
    expect(find.text('3 行 × 1 列 · 3 个单元格'), findsOneWidget);
    expect(tester.getRect(table), initial);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    controller.dispose();
    lib.dispose();
  });
}
