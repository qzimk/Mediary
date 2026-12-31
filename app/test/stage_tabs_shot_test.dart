import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/pdf_types.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/preview.dart';

class _FakeDoc implements PdfDoc {
  @override
  PdfInfo get info => const PdfInfo(pageCount: 3, pageSizes: [
        PdfPageSize(960, 540),
        PdfPageSize(960, 540),
        PdfPageSize(960, 540),
      ]);
  @override
  Future<PdfBitmap?> renderPage(int index, {required double width}) async {
    const w = 480, h = 270;
    final rgba = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      rgba[i * 4] = 245;
      rgba[i * 4 + 1] = 243;
      rgba[i * 4 + 2] = 238;
      rgba[i * 4 + 3] = 255;
    }
    return PdfBitmap(width: w, height: h, rgba: rgba);
  }

  @override
  void dispose() {}
}

void main() {
  testWidgets('影幕顶层四 Tab：放映/阅读/关联/推荐，推荐无徽标', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    PreviewStage.debugPdfDoc = _FakeDoc();
    addTearDown(() => PreviewStage.debugPdfDoc = null);
    final item = MediaItem(
      sourceId: 'test',
      rel: 'deck.pdf',
      name: 'deck.pdf',
      dir: '',
      kind: MediaKind.pdf,
      size: 1024,
      modified: DateTime(2026, 12, 9),
    );
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: PreviewOverlay(
          lib: Library(ThumbEngine()),
          thumbs: ThumbEngine(),
          list: [item],
          index: 0,
          onClose: () {},
          onIndex: (_) {},
          onSwitchItem: (_) {},
        ),
      ),
    ));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    for (final label in ['放映', '阅读', '关联', '推荐']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('呈现'), findsNothing);
    expect(find.textContaining('即将接入'), findsNothing,
        reason: '推荐 Tab 不带徽标');
    await expectLater(find.byType(PreviewOverlay),
        matchesGoldenFile('goldens/stage_tabs.png'));

    // 点阅读：连续滚动出现，顶层 Tab 仍四颗。
    await tester.tap(find.text('阅读'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ListView), findsWidgets);
    expect(find.text('推荐'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
