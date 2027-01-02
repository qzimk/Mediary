import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/file_panel.dart';

import 'test_fonts.dart';

// 2027-01-01 业主报：信息栏「收藏」二字某宽度下消失。
// 根因：宽度测量漏算按钮边框 2px，临界宽度进入三颗分槽档时
// 收藏槽比需要窄一截，标签被省略号吃掉。扫宽度×字号档锁死。
void main() {
  setUpAll(loadTestFonts);

  testWidgets('收藏标签任何宽度/字号档不被省略', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine());
    final item = MediaItem(
      sourceId: 'machine',
      rel: 'a/x.jpg',
      name: 'x.jpg',
      dir: 'a',
      kind: MediaKind.image,
      size: 1,
      modified: DateTime(2026),
    );
    for (final scale in [1.0, 1.4, 1.75]) {
      for (var w = 200.0; w <= 360; w += 5) {
        await tester.pumpWidget(MaterialApp(
          theme: mediaryTheme(),
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: w,
                child: PanelActionRow(lib: lib, item: item),
              ),
            ),
          ),
        ));
        await tester.pump();
        final f = find.text('收藏');
        expect(f, findsOneWidget, reason: 'scale=$scale w=$w 收藏消失');
        final rp = tester.renderObject<RenderParagraph>(f);
        expect(rp.didExceedMaxLines, isFalse,
            reason: 'scale=$scale w=$w 收藏被省略号吃掉');
      }
    }
    // 临界宽度截图：300（1.0 档旧版消失点）。
    final boundary = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: RepaintBoundary(
          key: boundary,
          child: Center(
            child: SizedBox(
              width: 300,
              child: PanelActionRow(lib: lib, item: item),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() async {
      final rb = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final img = await rb.toImage(pixelRatio: 2);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      await File('${Directory.systemTemp.path}/fav-label-verify.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    });
    expect(tester.takeException(), isNull);
  });
}
