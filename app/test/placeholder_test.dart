import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/app_icon_assets.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';

import 'test_fonts.dart';

MediaItem _item(String name, MediaKind kind) => MediaItem(
    sourceId: 's',
    rel: name,
    name: name,
    dir: 'd',
    kind: kind,
    size: 2048,
    modified: DateTime(2026),
    createdAt: DateTime(2026));

void main() {
  setUpAll(loadTestFonts);
  testWidgets('占位图：图标+扩展名居中偏上，不压底部信息层', (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 200,
                height: 240,
                child: MediaPlaceholder(
                    item: _item('片段.mp4', MediaKind.video))))));
    expect(find.text('MP4'), findsOneWidget);
    expect(find.byIcon(MediaKind.video.icon), findsOneWidget);
    // 标签中心在上 2/3，底部 48px 让给卡片信息层
    expect(tester.getCenter(find.text('MP4')).dy, lessThan(240 - 48));
  });
  testWidgets('小卡骨架图标下也有类型文字', (tester) async {
    for (final (w, h) in [(58.0, 58.0), (58.0, 44.0), (40.0, 40.0)]) {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                      width: w,
                      height: h,
                      child: MediaPlaceholder(
                          item: _item('a.png', MediaKind.image)))))));
      expect(find.text('PNG'), findsOneWidget, reason: '${w}x$h');
      final icon = tester.getRect(find.byIcon(MediaKind.image.icon));
      final text = tester.getRect(find.text('PNG'));
      expect(text.top, greaterThanOrEqualTo(icon.bottom),
          reason: '${w}x$h 类型文字不在图标下方');
      expect(text.bottom, lessThanOrEqualTo(h), reason: '${w}x$h 文字溢出');
    }
  });

  testWidgets('应用图标面分界：多尺寸长扩展名文字与图标零重合', (tester) async {
    for (final (w, h) in [
      (58.0, 58.0),
      (58.0, 44.0),
      (90.0, 90.0),
      (160.0, 64.0),
      (200.0, 240.0)
    ]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: w,
              height: h,
              child: AppIconFace(
                ext: 'afdesign',
                icon: Container(key: const Key('icon'), color: Colors.orange),
              ),
            ),
          ),
        ),
      ));
      final text = tester.getRect(find.text('AFDESIGN'));
      final icon = tester.getRect(find.byKey(const Key('icon')));
      expect(text.overlaps(icon), isFalse, reason: '${w}x$h 文字压图标');
      expect(icon.top, greaterThan(text.bottom + 4), reason: '${w}x$h 分界净距不足');
      expect(text.right, lessThanOrEqualTo(w), reason: '${w}x$h 长扩展名溢出');
      // 格式文字水平居中与图标同轴（2026-12-31 业主定），截断也居中。
      expect((text.center.dx - w / 2).abs(), lessThan(1.5),
          reason: '${w}x$h 格式文字未居中 center=${text.center.dx}');
      expect((icon.center.dx - w / 2).abs(), lessThan(1.5),
          reason: '${w}x$h 图标未居中');
    }
  });

  testWidgets('大卡应用图标上移：上方区域居中不挤底部信息层', (tester) async {
    // 2027-01-01 业主定：大卡底部有文件名/大小，图标全高居中偏下。
    for (final (w, h, large) in [(200.0, 240.0, true), (58.0, 58.0, false)]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: w,
              height: h,
              child: AppIconFace(
                ext: 'aep',
                icon: Container(key: const Key('icon'), color: Colors.orange),
              ),
            ),
          ),
        ),
      ));
      final icon = tester.getRect(find.byKey(const Key('icon')));
      if (large) {
        // 图标中心明显高于卡面中线，底部整段让给信息层。
        expect(icon.center.dy, lessThan(h / 2 - 12),
            reason: '大卡图标仍偏下 center=${icon.center.dy}');
        expect(icon.bottom, lessThan(h - 48),
            reason: '大卡图标挤进底部信息层 bottom=${icon.bottom}');
      } else {
        expect((icon.center.dy - (18 + 1 + (h - 19) / 2)).abs(), lessThan(1.5),
            reason: '小卡图标应保持正中 center=${icon.center.dy}');
      }
    }
  });

  testWidgets('骨架无投影：祖先 IconTheme 带影也不继承', (tester) async {
    // 2026-12-31 业主实测 PNG 骨架图标下一团黑影压扩展名。
    for (final (name, kind) in [
      ('a.png', MediaKind.image),
      ('a.jpg', MediaKind.image),
      ('a.mp4', MediaKind.video),
      ('a.txt', MediaKind.text),
    ]) {
      await tester.pumpWidget(MaterialApp(
        theme: mediaryTheme(),
        home: Scaffold(
          body: IconTheme(
            data: const IconThemeData(shadows: [
              Shadow(color: Colors.black, blurRadius: 12, offset: Offset(0, 6))
            ]),
            child: SizedBox(
                width: 58,
                height: 58,
                child: MediaPlaceholder(item: _item(name, kind))),
          ),
        ),
      ));
      final icon = tester.widget<Icon>(find.byIcon(kind.icon));
      expect(icon.shadows, isEmpty, reason: '$name 骨架图标继承了投影');
      final ext = tester.widget<Text>(find.text(name.split('.').last.toUpperCase()));
      expect(ext.style?.shadows, isEmpty, reason: '$name 扩展名带投影');
    }
  });

  test('内置图标映射不错配：fontview 只给字体，Affinity 只给自家格式', () {
    // 2026-12-28 事故：51 个扩展名误映射 fontview（Font Book 的 a 标），
    // mp3/mp4 在胶片序列里显示成 a。2026-12-29 起音频波形/封面与
    // 视频帧缩略图同地位，不许落应用图标，映射表不收音视频扩展名。
    expect(kExtStandardApp.containsKey('mp3'), isFalse);
    expect(kExtStandardApp.containsKey('mp4'), isFalse);
    expect(kExtStandardApp.values.contains('vlc'), isFalse);
    expect(kExtStandardApp['jpg'], 'photos');
    // 文本直接透视不用回退图标（2026-12-29）：log/txt/md 等不映射。
    for (final e in [
      'log',
      'txt',
      'md',
      'markdown',
      'ass',
      'srt',
      'json',
      'csv'
    ]) {
      expect(kExtStandardApp.containsKey(e), isFalse, reason: e);
    }
    expect(kExtStandardApp['tar'], '7zip');
    expect(kExtStandardApp['svg'], 'inkscape');
    final fontview = kExtStandardApp.entries
        .where((e) => e.value == 'fontview')
        .map((e) => e.key)
        .toSet();
    expect(fontview, {'ttf', 'otf', 'woff', 'woff2'});
    final affinity = kExtStandardApp.entries
        .where((e) => e.value.startsWith('affinity'))
        .map((e) => e.key)
        .toSet();
    expect(affinity, {'afdesign', 'afphoto', 'afpub'});
  });

  testWidgets('应用图标面条带回调：多尺寸截图验文字可读', (tester) async {
    Widget cell(double w, double h, String name) => SizedBox(
          width: w,
          height: h,
          child: BundledAppIcon(item: _item(name, MediaKind.office)),
        );
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell(58, 58, 'a.docx'),
              const SizedBox(width: 12),
              cell(90, 90, 'b.pptx'),
              const SizedBox(width: 12),
              cell(160, 64, 'c.psd'),
              const SizedBox(width: 12),
              cell(200, 240, 'd.docx'),
            ],
          ),
        ),
      ),
    ));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    // 大卡格式文字字号 >=11（旧 8.5 压太小），小卡 >=9。
    final styles = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.style?.fontSize ?? 0)
        .toList();
    expect(styles.any((f) => f >= 11), isTrue, reason: '大卡文字仍太小 $styles');
    expect(styles.every((f) => f >= 9), isTrue, reason: '小卡文字仍太小 $styles');
    await expectLater(find.byType(Row).first,
        matchesGoldenFile('goldens/smallcard-divider2.png'));
  });

  testWidgets('应用图标面格式文字居中：多尺寸截图验平衡', (tester) async {
    Widget cell(double w, double h, String name) => SizedBox(
          width: w,
          height: h,
          child: BundledAppIcon(item: _item(name, MediaKind.office)),
        );
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              cell(58, 58, 'a.docx'),
              const SizedBox(width: 12),
              cell(58, 44, 'b.afdesign'),
              const SizedBox(width: 12),
              cell(90, 90, 'c.pptx'),
              const SizedBox(width: 12),
              cell(160, 64, 'd.psd'),
              const SizedBox(width: 12),
              cell(200, 240, 'e.docx'),
            ],
          ),
        ),
      ),
    ));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await expectLater(find.byType(Row).first,
        matchesGoldenFile('goldens/smallcard-center.png'));
  });

  testWidgets('稍小容器图标上方间距不小于线到文字底端间距', (tester) async {
    // 2027-01-01 业主定：图标不要太上面，上方至少留线到上方
    // 文字底端那个间距。宽矮/稍小容器逐个量几何。
    final boundary = GlobalKey();
    tester.view.physicalSize = const Size(1520, 360);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (w, h) in [
                (160.0, 64.0),
                (90.0, 64.0),
                (72.0, 64.0),
                (58.0, 44.0),
              ])
                Padding(
                  padding: const EdgeInsets.all(6),
                  child: SizedBox(
                    width: w,
                    height: h,
                    child: AppIconFace(
                      ext: 'aep',
                      icon: Container(
                          key: ValueKey('icon-$w-$h'), color: Colors.orange),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ));
    final texts = find.text('AEP');
    expect(texts, findsNWidgets(4));
    var i = 0;
    for (final (w, h) in [(160.0, 64.0), (90.0, 64.0), (72.0, 64.0), (58.0, 44.0)]) {
      final text = tester.getRect(texts.at(i++));
      final icon = tester.getRect(find.byKey(ValueKey('icon-$w-$h')));
      final headerH = w < 72 ? 18.0 : 20.0;
      final lineY = text.top - (headerH - text.height) / 2 + headerH;
      final lineToText = lineY - text.bottom;
      expect(icon.top - lineY, greaterThanOrEqualTo(lineToText - 0.01),
          reason: '${w}x$h 图标上方间距 ${icon.top - lineY} < 线到文字底端 $lineToText');
    }
    await tester.runAsync(() async {
      final rb = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final img = await rb.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('/tmp/appicon-topgap-verify.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull);
  });
}
