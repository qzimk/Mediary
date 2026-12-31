// uiux-fluid 实验线指标基线探针：合成场景量化，后续节点同口径对比。
// 注意：widget test 的 pump 墙钟含测试框架开销，只作同机相对对比，
// 不是真机帧时间；真机帧时间/启动时间缺口见 docs/UIUX流畅性实验线.md。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/collections.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII=');

MediaItem _item(String name) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: '',
      kind: MediaKind.image,
      size: _png.length,
      modified: DateTime(2026),
      demoBytes: _png,
    );

void _report(String name, Object value) =>
    // ignore: avoid_print
    print('BASELINE $name = $value');

void main() {
  testWidgets('基线：网格滚动 pump 墙钟（合成 600 格）', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        backgroundColor: Pal.bg,
        body: GridView.builder(
          controller: controller,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 6, crossAxisSpacing: 8, mainAxisSpacing: 8),
          itemCount: 600,
          itemBuilder: (_, i) => Container(
            color: Pal.bg2,
            child: Center(child: Text('$i')),
          ),
        ),
      ),
    ));
    final times = <int>[];
    for (var step = 0; step < 30; step++) {
      controller.jumpTo(step * 400.0);
      final sw = Stopwatch()..start();
      await tester.pump();
      times.add(sw.elapsedMicroseconds);
    }
    times.sort();
    _report('grid_scroll_pump_us_p50', times[times.length ~/ 2]);
    _report('grid_scroll_pump_us_max', times.last);
  });

  testWidgets('基线：左栏收展/影幕切换 pump 墙钟（合成）', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var expanded = true;
    late StateSetter setState;
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: StatefulBuilder(builder: (context, ss) {
        setState = ss;
        return Scaffold(
          backgroundColor: Pal.bg,
          body: Row(children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: expanded ? 236 : 56,
              color: Pal.bg1,
            ),
            Expanded(child: Container(color: Pal.bg)),
          ]),
        );
      }),
    ));
    final sw = Stopwatch()..start();
    setState(() => expanded = false);
    await tester.pump();
    _report('rail_toggle_first_pump_us', sw.elapsedMicroseconds);
    await tester.pumpAndSettle();
    _report('rail_toggle_settle_ms', sw.elapsedMilliseconds);
  });

  test('基线：缩略图一屏冷/热与集合封面冷/热', () async {
    final thumbs = ThumbEngine();
    final screen = [for (var i = 0; i < 60; i++) _item('screen$i.png')];
    var sw = Stopwatch()..start();
    await Future.wait([for (final it in screen) thumbs.request(it)]);
    _report('thumb_screen60_cold_ms', sw.elapsedMilliseconds);
    sw = Stopwatch()..start();
    await Future.wait([for (final it in screen) thumbs.request(it)]);
    _report('thumb_screen60_hot_ms', sw.elapsedMilliseconds);

    final covers = [for (var i = 0; i < 80; i++) _item('cov$i.png')];
    thumbs.pinItems(covers);
    sw = Stopwatch()..start();
    await Future.wait([
      for (final it in covers)
        thumbs.request(it, surface: ThumbEngine.thumbSurfaceCollection)
    ]);
    _report('cover80_cold_ms', sw.elapsedMilliseconds);
    sw = Stopwatch()..start();
    await Future.wait([
      for (final it in covers)
        thumbs.request(it, surface: ThumbEngine.thumbSurfaceCollection)
    ]);
    _report('cover80_hot_ms', sw.elapsedMilliseconds);
    _report('thumb_cached_count', thumbs.cachedCount);
    _report('thumb_pinned_count', thumbs.pinnedCount);
  });

  testWidgets('基线：集合墙首帧/出图（20 集合×4 格）', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 预热 1 次（JIT/字体/主题）后冷引擎冷条目重复 5 次取中位：
    // 单跑首帧含框架预热（实测 757ms），不可比。UniqueKey 强制整树
    // 重挂，避免 State 复用把冷构建测成热更新。
    final firsts = <int>[];
    final settles = <int>[];
    for (var rep = 0; rep < 6; rep++) {
      final thumbs = ThumbEngine();
      final views = [
        for (var c = 0; c < 20; c++)
          CollectionView(
            Collection(
                id: 'b${rep}_$c', name: '集合$c', smart: false, ruleLabel: ''),
            [for (var i = 0; i < 4; i++) _item('b${rep}_${c}_$i.png')],
          ),
      ];
      final sw = Stopwatch()..start();
      await tester.pumpWidget(MaterialApp(
        key: UniqueKey(),
        theme: mediaryTheme(),
        home: Scaffold(
          backgroundColor: Pal.bg,
          body: GridView.count(crossAxisCount: 5, children: [
            for (final v in views)
              Padding(
                  padding: const EdgeInsets.all(4),
                  child: CoverMosaic(view: v, thumbs: thumbs)),
          ]),
        ),
      ));
      if (rep > 0) firsts.add(sw.elapsedMilliseconds);
      await tester.pumpAndSettle();
      if (rep > 0) settles.add(sw.elapsedMilliseconds);
    }
    firsts.sort();
    settles.sort();
    _report('cover_wall_first_frame_ms', firsts[firsts.length ~/ 2]);
    _report('cover_wall_settle_ms', settles[settles.length ~/ 2]);
  });

  test('基线：进程内存 RSS（探针进程）', () {
    _report('rss_mb', (ProcessInfo.currentRss / 1048576).toStringAsFixed(1));
    _report('max_rss_mb',
        (ProcessInfo.maxRss / 1048576).toStringAsFixed(1));
  });
}
