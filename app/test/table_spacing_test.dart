import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/content_thumb.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/selection_bar.dart';

import 'test_fonts.dart';

// 表格间距体系（2026-12-31）：元素缩小、呼吸间距拉开。
// 行高 40 / 表头 36 / 非文本缩略图 24（文本 28 保行数）/ 文件名 12.5 /
// 元数据 11.5 / 格内边距 14。
void main() {
  setUpAll(loadTestFonts);

  testWidgets('表格间距：截图 + 几何断言', (tester) async {
    tester.view.physicalSize = const Size(1280, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('mediary/tray'),
      (MethodCall call) async => null,
    );
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    const kinds = [
      ('IMG_20261231_日落.jpg', MediaKind.image),
      ('旅行记录-大理.mp4', MediaKind.video),
      ('夜航西飞.flac', MediaKind.audio),
      ('年度总结报告.pdf', MediaKind.pdf),
      ('随手记.txt', MediaKind.text),
      ('海报终稿.psd', MediaKind.design),
      ('IMG_20261230_清晨.jpg', MediaKind.image),
      ('会议录音.m4a', MediaKind.audio),
      ('产品需求文档.docx', MediaKind.office),
      ('数据表.xlsx', MediaKind.office),
    ];
    lib.items = [
      for (var i = 0; i < kinds.length; i++)
        MediaItem(
          sourceId: 'test',
          rel: kinds[i].$1,
          name: kinds[i].$1,
          dir: 'fixture',
          kind: kinds[i].$2,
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
    // 紧密体系几何：相邻行文件名纵距 = 行高 40，文件名 12.5。
    final a = tester.getTopLeft(find.text('IMG_20261231_日落.jpg'));
    final b = tester.getTopLeft(find.text('旅行记录-大理.mp4'));
    expect(b.dy - a.dy, 40);
    final name = tester.widget<Text>(find.text('IMG_20261231_日落.jpg'));
    expect(name.style?.fontSize, 12.5);
    // 骨架/小卡宽高统一（2026-12-31）：全类型同槽 28×28，不按类型变。
    final cards = find.byType(MediaSmallCard);
    expect(cards, findsWidgets);
    for (final e in cards.evaluate()) {
      expect(tester.getSize(find.byWidget(e.widget)), const Size(28, 28));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
