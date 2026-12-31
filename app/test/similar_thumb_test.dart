import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/design/tokens.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/perf/tasks.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/content_thumb.dart';

final _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAF0lEQVR4nGP4z8BAEiJN9aiGUQ1DSgMAkPn/Afnh+ngAAAAASUVORK5CYII=');

MediaItem _item(String name, {String? absPath}) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: '',
      kind: MediaKind.image,
      size: _png.length,
      modified: DateTime(2026),
      absPath: absPath,
      demoBytes: absPath == null ? _png : null,
    );

void main() {
  testWidgets('相似区 PNG/JPG 焦点期也出图，不落应用图标', (tester) async {
    tester.view.physicalSize = const Size(640, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 关淡入动画：截图要看图本身，不看 150ms 淡入中间态。
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    // 影幕打开 = 焦点期：相似区在右栏正看着，必须优先真取图。
    final focus = TaskScheduler.instance.beginFocus('preview');
    addTearDown(focus.end);
    final thumbs = ThumbEngine();
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: mediaryTheme(),
        home: Scaffold(
          body: Row(children: [
            for (final name in ['a.png', 'b.jpg'])
              SizedBox(
                width: 140,
                height: 140,
                child: MediaSmallCard(
                  item: _item(name),
                  thumbs: thumbs,
                  radius: Radii.card,
                  surface: ThumbEngine.thumbSurfaceInspector,
                ),
              ),
          ]),
        ),
      ));
      // 冷解码在引擎异步线程，给真实时间到货。
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
        if (find.byType(Image).evaluate().length >= 2) break;
      }
    });
    // Image 字节落地后纹理解码是异步的：给真实时间解完再截图，
    // 否则截到的是占位底色、看不出出没出图。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Image), findsNWidgets(2),
        reason: '相似区 PNG/JPG 焦点期迟迟不出/回退图标即回归');
    expect(find.byType(BundledAppIcon), findsNothing);
    expect(find.byType(AppIconFace), findsNothing);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/similar_thumb.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('必出格式失败退避重试，修好后出图；销毁即停', (tester) async {
    final dir = Directory.systemTemp.createTempSync('mediary-sim-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/c.png')
      ..writeAsBytesSync([1, 2, 3, 4]); // 损坏 PNG
    final thumbs = ThumbEngine();
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: mediaryTheme(),
        home: Scaffold(
          body: SizedBox(
            width: 140,
            height: 140,
            child: MediaSmallCard(
              item: _item('c.png', absPath: file.path),
              thumbs: thumbs,
              surface: ThumbEngine.thumbSurfaceInspector,
            ),
          ),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await tester.pump();
      // 损坏期：占位重试，不落应用图标收场。
      expect(find.byType(BundledAppIcon), findsNothing);
      expect(find.byType(AppIconFace), findsNothing);
      // 文件修好，退避重试（0.8s 起）应自己把图取回来。
      file.writeAsBytesSync(_png);
      for (var i = 0; i < 50; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
        if (find.byType(Image).evaluate().isNotEmpty) break;
      }
    });
    await tester.pump();
    expect(find.byType(Image), findsOneWidget,
        reason: '必出格式失败后没有重复发起取图');
    // 滑出/退出 = 组件销毁：重试定时器必须停，不留 pending。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 35));
    expect(tester.takeException(), isNull);
  });
}
