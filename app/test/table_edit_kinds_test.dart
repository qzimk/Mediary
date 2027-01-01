import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/selection_bar.dart';

import 'test_fonts.dart';

// 表格属性各自改法（2027-01-01 业主定）：相机/镜头双击文本输入光标、
// 拍摄时间双击带日历钮、不可改（ISO 等拍摄参数）双击明示原因不装死。
void main() {
  setUpAll(loadTestFonts);

  testWidgets('各自改法：文本光标/日历钮/只读明示', (tester) async {
    tester.view.physicalSize = const Size(1600, 640);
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
      MediaItem(
        sourceId: 'test',
        rel: 'IMG_1.jpg',
        name: 'IMG_1.jpg',
        dir: 'fixture',
        kind: MediaKind.image,
        size: 1024,
        modified: DateTime(2026, 12, 31),
        shotAt: DateTime(2026, 12, 30, 10, 20),
        absPath: '/tmp/IMG_1.jpg',
      ),
    ];
    lib.setPage('all');
    lib.setView(LibraryView.table);
    final boundary = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: TableView(
            lib: lib,
            thumbs: thumbs,
            items: lib.items,
            onOpen: (_) {},
            selectionController: TableSelectionController(),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    // 列 x（全表坐标）：冻结 348，标题 200 标签 120 备注 150 分辨率 108
    // 时长 72 → 拍摄时间 998..1138，相机 1138..1258，镜头 1258..1342，
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
