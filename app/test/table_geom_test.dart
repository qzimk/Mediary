import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/selection_bar.dart';

import 'test_fonts.dart';

// 单源几何（2027-01-01）：点击命中/显示/选中框共用 TableGeom，
// 间距只改单一常量。断言锁死三层同宽高同位置，改间距先红这里。
void main() {
  setUpAll(loadTestFonts);

  test('几何：命中反查与显示矩形互逆，选区=格矩形并集', () {
    for (final hx in [0.0, 137.0, 900.0]) {
      for (var c = 2; c < TableGeom.colCount; c++) {
        final r = TableGeom.cellRect(3, c, hx, 80);
        expect(r.height, TableGeom.rowH);
        expect(r.width, TableGeom.colW(c));
        // 格中心命中必须反查回本列（点击层=显示层）；被冻结列
        // 遮住的格中心落在冻结区，命中归冻结列，不在此断言。
        if (r.left >= TableGeom.frozenW) {
          expect(TableGeom.colAt(r.center.dx, hx), c, reason: 'hx=$hx c=$c');
        }
        expect(TableGeom.rowAt(r.center.dy, 80, 100), 3);
      }
      final sel = TableGeom.selRect(2, 4, 5, 7, hx, 40);
      expect(sel.top, TableGeom.cellRect(2, 4, hx, 40).top);
      expect(sel.bottom, TableGeom.cellRect(5, 7, hx, 40).bottom);
      expect(sel.right, TableGeom.cellRect(5, 7, hx, 40).right);
      if (TableGeom.cellRect(2, 4, hx, 40).left >= TableGeom.frozenW) {
        expect(sel.left, TableGeom.cellRect(2, 4, hx, 40).left);
      } else {
        expect(sel.left, TableGeom.frozenW); // 不覆盖锁定列
      }
    }
    // 冻结列命中与矩形一致。
    expect(TableGeom.colAt(10, 500), 0);
    expect(TableGeom.colAt(TableGeom.frozenW - 1, 500), 1);
    expect(TableGeom.cellRect(0, 1, 500, 0).left, TableGeom.colW(0));
  });

  testWidgets('几何：截图清晰（原字号光栅化，无缩放凑尺寸）', (tester) async {
    tester.view.physicalSize = const Size(1280, 640);
    tester.view.devicePixelRatio = 2.0; // 高清截图验锐利
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (MethodCall call) async => null,
    );
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    lib.items = [
      for (var i = 0; i < 8; i++)
        MediaItem(
          sourceId: 'test',
          rel: '文件$i.txt',
          name: '清晰显示验证文件$i.txt',
          dir: 'fixture',
          kind: MediaKind.text,
          size: 1024 * (i + 3),
          modified: DateTime(2026, 12, 31 - i),
        ),
    ];
    lib.setPage('all');
    lib.setView(LibraryView.table);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: TableView(
          lib: lib,
          thumbs: thumbs,
          items: lib.items,
          onOpen: (_) {},
          selectionController: TableSelectionController(),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(tester.takeException(), isNull);
    // 文件名左缘 = 序号列 + 格边距 + 行图 + 图名间距（单源常量推导）。
    final nameX = tester.getTopLeft(find.text('清晰显示验证文件0.txt')).dx;
    final frameX = tester.getTopLeft(find.byType(TableView)).dx;
    // 表格居中时外框左缘不为 0，按相对值断言。
    expect(
      nameX - frameX,
      greaterThanOrEqualTo(TableGeom.colW(0) +
          TableGeom.cellPad +
          TableGeom.thumb +
          TableGeom.thumbGap -
          1),
    );
    await expectLater(
      find.byType(TableView),
      matchesGoldenFile('goldens/table_geom_clear.png'),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
