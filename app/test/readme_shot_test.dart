import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/pdf_types.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/preview.dart';
import 'package:mediary/src/ui/settings.dart';

// README 新版界面截图：云端合成渲染（示例数据），字体用应用自带
// NotoSansSC 手动装载，避免测试环境豆腐块。
Future<void> _loadFont() async {
  final loader = FontLoader('NotoSansSC');
  for (final p in [
    'assets/fonts/NotoSansSC-Regular.otf',
    'assets/fonts/NotoSansSC-Bold.otf',
  ]) {
    final bytes = await File(p).readAsBytes();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await loader.load();
  final icons = FontLoader('MaterialIcons');
  final ib = await File(
          '/home/hatch/workspace/tools/flutter-sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
      .readAsBytes();
  icons.addFont(Future.value(ByteData.view(ib.buffer)));
  await icons.load();
}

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

Widget _app(Widget child) => MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(body: child),
    );

void main() {
  setUpAll(_loadFont);

  testWidgets('README 影幕', (tester) async {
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
    await tester.pumpWidget(_app(PreviewOverlay(
      lib: Library(ThumbEngine()),
      thumbs: ThumbEngine(),
      list: [item],
      index: 0,
      onClose: () {},
      onIndex: (_) {},
      onSwitchItem: (_) {},
    )));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump(const Duration(milliseconds: 100));
    await expectLater(find.byType(PreviewOverlay),
        matchesGoldenFile('goldens/readme_stage.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('README 设置', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final thumbs = ThumbEngine();
    await tester.pumpWidget(_app(SettingsPage(
      lib: Library(thumbs),
      thumbs: thumbs,
    )));
    await tester.pump(const Duration(milliseconds: 300));
    await expectLater(find.byType(SettingsPage),
        matchesGoldenFile('goldens/readme_settings.png'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
