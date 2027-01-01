import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/imps/local_service.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/gallery/geometry_engine.dart';
import 'package:mediary/src/ui/gallery/time_ticks.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

MediaItem gridItem(int index) {
  final item = MediaItem(
    sourceId: 'test',
    rel: '$index.jpg',
    name: '$index.jpg',
    dir: 'fixture',
    kind: MediaKind.image,
    size: 1000 + index,
    modified: DateTime(2026, 1, 1).subtract(Duration(days: index)),
  );
  // 故意留一部分为空：真实本机索引也允许宽高元数据缺失。
  if (index % 3 != 0) item.aspect = index % 3 == 1 ? 0.7 : 1.5;
  return item;
}

void main() {
  test('重复图片统计：原件取最大文件，冗余与总数一次落定', () {
    DupFile file(int size) =>
        DupFile(path: '$size.jpg', name: '$size.jpg', size: size);
    final group = DupGroup([file(100), file(50), file(75)]);
    final report = DupReport(scanned: 3, groups: [group]);
    expect(group.redundantBytes, 125);
    expect(report.fileCount, 3);
    expect(report.redundantBytes, 125);
  });

  test('滚动条弹簧：长帧不发散，稳定收敛且速度归零', () {
    var state = (displacement: 11.0, velocity: 0.0);
    var previous = state.displacement.abs();
    for (var i = 0; i < 120; i++) {
      state = criticallyDampedSpringStep(
        displacement: state.displacement,
        velocity: state.velocity,
        omega: 40,
        dt: 1 / 30,
      );
      expect(state.displacement.isFinite, isTrue);
      expect(state.velocity.isFinite, isTrue);
      expect(state.displacement.abs(), lessThanOrEqualTo(previous + 1e-9));
      previous = state.displacement.abs();
    }
    expect(state.displacement.abs(), lessThan(1e-6));
    expect(state.velocity.abs(), lessThan(1e-5));

    final afterLongFrame = criticallyDampedSpringStep(
      displacement: 11.0,
      velocity: 0.0,
      omega: 40,
      dt: 2,
    );
    expect(afterLongFrame.displacement.abs(), lessThan(1e-10));
    expect(afterLongFrame.velocity.abs(), lessThan(1e-8));
  });

  testWidgets('全量网格深跳：总高度稳定，实体数量有界，元数据不重排', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final items = List<MediaItem>.generate(6000, gridItem);
    final sections = <GallerySection>[GallerySection('none', '', items)];
    final basePlans = debugGalleryCompletedPlans;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VirtualGrid(
          lib: lib,
          thumbs: thumbs,
          sections: sections,
          items: items,
          mode: GridMode.square,
          controller: controller,
          onOpen: (_) {},
        ),
      ),
    ));
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == basePlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    // ignore: avoid_print
    print('plans=${debugGalleryCompletedPlans - basePlans} '
        'input=$debugGalleryInputsStarted/$debugGalleryInputsCompleted '
        'cancelled=$debugGalleryInputsCancelled');
    expect(debugGalleryCompletedPlans, basePlans + 1);
    expect(find.byType(MediaCard), findsWidgets);
    expect(debugGalleryVisibleCards, lessThan(100));
    expect(galleryTimeTicks.value, isNotEmpty);

    final initialHeight = debugGalleryContentHeight;
    final initialMax = controller.position.maxScrollExtent;
    controller.jumpTo(initialHeight * 0.8);
    await tester.pump();
    await tester.pump();
    expect(controller.offset, greaterThan(0));
    expect(debugGalleryVisibleCards, lessThan(100));
    expect(find.byType(MediaCard), findsWidgets);
    expect(debugGalleryContentHeight, initialHeight);
    expect(controller.position.maxScrollExtent, initialMax);

    // 缩略图/嗅探晚到只更新 MediaItem 字段，不改变列表身份，因此不能重排。
    items[0].aspect = 0.43;
    items[4000].aspect = 1.9;
    await tester.pump();
    expect(debugGalleryCompletedPlans, basePlans + 1);
    expect(debugGalleryContentHeight, initialHeight);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    lib.dispose();
  });

  testWidgets('后台日期分组接入组件：标题与重排后的卡片一致', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    final items = List<MediaItem>.generate(30, gridItem).reversed.toList();
    final basePlans = debugGalleryCompletedPlans;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VirtualGrid(
          lib: lib,
          thumbs: thumbs,
          grouping: galleryGroupingDay,
          items: items,
          mode: GridMode.square,
          onOpen: (_) {},
        ),
      ),
    ));
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == basePlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    expect(debugGalleryCompletedPlans, basePlans + 1);
    // 标题同年不带年份、跨年带年份（2027-01-01 门禁实测）：
    // fixture 是 2026-01-01，断言不能写死当年形态。
    expect(find.textContaining('1 月 1 日'), findsOneWidget);
    expect(find.text('0.jpg'), findsOneWidget);
    expect(find.text('29.jpg'), findsNothing);
    expect(debugGalleryVisibleCards, lessThan(30));
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    lib.dispose();
  });

  testWidgets('计划中途外部滚动优先：旧恢复不得拉回初始位置', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final items = List<MediaItem>.generate(6000, gridItem);
    final basePlans = debugGalleryCompletedPlans;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VirtualGrid(
          lib: lib,
          thumbs: thumbs,
          sections: [GallerySection('none', '', items)],
          items: items,
          mode: GridMode.square,
          controller: controller,
          onOpen: (_) {},
        ),
      ),
    ));
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == basePlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    expect(debugGalleryCompletedPlans, basePlans + 1);
    expect(controller.offset, 0);

    final resizePlans = debugGalleryCompletedPlans;
    final cacheHits = debugGalleryInputCacheHits;
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    await tester.pump();
    controller.jumpTo(1200);
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == resizePlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    await tester.pump();
    expect(debugGalleryCompletedPlans, resizePlans + 1);
    expect(debugGalleryInputCacheHits, greaterThan(cacheHits));
    expect(controller.offset, 1200);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    lib.dispose();
  });

  testWidgets('拖面板改宽：拖动窗口内一次都不重排，停手后只补排一次', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final thumbs = ThumbEngine();
    final lib = Library(thumbs);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final items = List<MediaItem>.generate(6000, gridItem);
    final basePlans = debugGalleryCompletedPlans;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: VirtualGrid(
          lib: lib,
          thumbs: thumbs,
          sections: [GallerySection('none', '', items)],
          items: items,
          mode: GridMode.square,
          controller: controller,
          onOpen: (_) {},
        ),
      ),
    ));
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == basePlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    expect(debugGalleryCompletedPlans, basePlans + 1);
    final settledHeight = debugGalleryContentHeight;

    // 拖把手的一帧：宽度变了，但 Library 报了「正在拖」。此时只该推迟，
    // 不该起后台几何排布——否则每一帧都在起一份、取消一份，画面追不上手。
    lib.noteResize();
    final dragPlans = debugGalleryCompletedPlans;
    await tester.binding.setSurfaceSize(const Size(1040, 800));
    await tester.pump();
    await tester.pump();
    expect(debugGalleryCompletedPlans, dragPlans);
    expect(debugGalleryContentHeight, settledHeight);

    // 停手：真实时间过了 120ms 的拖动窗口，160ms 的安定计时器到点，
    // 才允许排一次新的几何。计时器跑在测试的假时钟里，所以要显式推进。
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)));
    await tester.pump(const Duration(milliseconds: 260));
    for (var i = 0; i < 100 && debugGalleryCompletedPlans == dragPlans; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      // 必须推进假时钟：`pump()` 不带时长不推进时间，而几何计划里的让路、
      // 拖动安定计时器都是定时器——不推进就永远等不到计划完成。
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pump();
    expect(debugGalleryCompletedPlans, dragPlans + 1);
    expect(debugGalleryContentHeight, isNot(settledHeight));

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    lib.dispose();
  });
}
