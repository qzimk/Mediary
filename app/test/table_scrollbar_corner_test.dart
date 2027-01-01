import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/scroll_memory.dart';
import 'package:mediary/src/ui/thumb_pace.dart';
import 'package:mediary/src/ui/selection_bar.dart';

import 'test_fonts.dart';

// 表格滑轨圆角避让（2027-01-01 业主定）：触及外框圆角的那段判不算，
// 滚动光标只落在直的部分。表格延长一个圆角半径后依然居中，延长
// 宽度全部贡献给滑轨槽（24→36），中轴线左移；滑轨上下内缩 12，
// 滑块/位置线滚到最顶/最底不进圆角区、不被圆角遮住。
void main() {
  setUpAll(loadTestFonts);

  Library? _lib;
  Future<ScrollController> pumpTable(WidgetTester tester, int count) async {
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
    _lib = lib;
    lib.items = [
      for (var i = 0; i < count; i++)
        MediaItem(
          sourceId: 'test',
          rel: 'IMG_$i.jpg',
          name: 'IMG_$i.jpg',
          dir: 'fixture',
          kind: MediaKind.image,
          size: 1024 * (i + 3),
          modified: DateTime(2026, 12, 31),
        ),
    ];
    lib.setPage('all');
    lib.setView(LibraryView.table);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: TableView(
          lib: lib,
          thumbs: thumbs,
          items: lib.items,
          onOpen: (_) {},
          selectionController: TableSelectionController(),
          controller: controller,
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(tester.takeException(), isNull);
    return controller;
  }

  // 外框几何：延长后依然居中，左右留白各 14、下留白 20。
  Rect frameRect(WidgetTester tester) {
    final t = tester.getRect(find.byType(TableView));
    // 内框：再扣 1px 外框边。
    return Rect.fromLTRB(t.left + 15, t.top + 1, t.right - 15, t.bottom - 21);
  }

  // 竖向滑轨槽容器（SlimScrollbar 本体只有定位子，尺寸为零，认槽容器）。
  Rect barRect(WidgetTester tester) {
    final bar = find.byWidgetPredicate(
        (w) => w is SlimScrollbar && w.axis == Axis.vertical);
    for (final e in find
        .ancestor(of: bar, matching: find.byType(Container))
        .evaluate()) {
      final r = tester.getRect(find.byWidget(e.widget));
      if (r.width == 28) return r;
    }
    fail('找不到宽 28 的竖向滑轨槽');
  }

  // 轨道直段顶/底：竖向 SlimScrollbar 的定位原点与槽底内缩。
  double trackTop(WidgetTester tester) => tester
      .getTopLeft(find.byWidgetPredicate(
          (w) => w is SlimScrollbar && w.axis == Axis.vertical))
      .dy;

  void expectSlot(WidgetTester tester) {
    final frame = frameRect(tester);
    final bar = barRect(tester);
    // 居中延长：外框左右留白相等；槽加宽到 36、贴外框右缘，
    // 中轴线距右缘 18（旧位 12，左移 6）。
    expect(frame.left - tester.getRect(find.byType(TableView)).left,
        tester.getRect(find.byType(TableView)).right - frame.right);
    expect(bar.width, 28);
    expect(bar.right, frame.right);
    expect(bar.center.dx, frame.right - 14);
    // 槽本身满高（分界线直通），轨道上下各内缩圆角半径 12 只算直段。
    expect(bar.top, frame.top);
    expect(bar.bottom, frame.bottom);
    expect(trackTop(tester), frame.top + 12);
  }

  // 经典滑块本体：滑轨内宽 6–8、高 >50 的 DecoratedBox。
  Rect thumbRect(WidgetTester tester) {
    final bar = find.byWidgetPredicate(
        (w) => w is SlimScrollbar && w.axis == Axis.vertical);
    for (final e in find
        .descendant(of: bar, matching: find.byType(DecoratedBox))
        .evaluate()) {
      final r = tester.getRect(find.byWidget(e.widget));
      if (r.width >= 6 && r.width <= 8 && r.height > 50) return r;
    }
    fail('找不到经典滑块');
  }

  // 位置线本体：线宽 12、粗 3–6 的 DecoratedBox。
  Rect rodRect(WidgetTester tester) {
    for (final e in find
        .descendant(
            of: find.byType(ScrollLineIndicator),
            matching: find.byType(DecoratedBox))
        .evaluate()) {
      final r = tester.getRect(find.byWidget(e.widget));
      if (r.width >= 11 && r.width <= 12 && r.height >= 3 && r.height <= 6) return r;
    }
    fail('找不到位置线');
  }

  Future<void> teardown(WidgetTester tester) async {
    // 先把在途定时器（缩略图节流/提示）泵完再拆树，拆后残留定时器
    // 会被框架 invariant 判失败，与几何断言无关。
    await tester.pumpWidget(const SizedBox());
    _lib?.dispose();
    ThumbPace.reset();
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
  }

  testWidgets('经典滑块：滚顶/滚底不进圆角区', (tester) async {
    final controller = await pumpTable(tester, 30);
    final frame = frameRect(tester);
    expectSlot(tester);
    // 滚到最顶：滑块顶贴直段顶，不进上圆角区。
    var thumb = thumbRect(tester);
    expect(thumb.top, frame.top + 12);
    expect(thumb.center.dx, closeTo(frame.right - 14, 0.6));
    // 滚到最底：滑块底贴直段底，不进下圆角区。
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    thumb = thumbRect(tester);
    expect(thumb.bottom, closeTo(frame.bottom - 12, 0.6));
    expect(thumb.top, greaterThanOrEqualTo(frame.top + 12));
    await expectLater(find.byType(TableView),
        matchesGoldenFile('goldens/table_scrollbar_corner.png'));
    await teardown(tester);
  });

  testWidgets('位置线：滚顶/滚底不进圆角区', (tester) async {
    final controller = await pumpTable(tester, 2000);
    final frame = frameRect(tester);
    expectSlot(tester);
    var rod = rodRect(tester);
    expect(rod.top, greaterThanOrEqualTo(frame.top + 12));
    expect(rod.center.dx, closeTo(frame.right - 14, 0.6));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    rod = rodRect(tester);
    expect(rod.bottom, lessThanOrEqualTo(frame.bottom - 12 + 0.6));
    expect(rod.bottom, closeTo(frame.bottom - 12, 0.6));
    await teardown(tester);
  });
}
