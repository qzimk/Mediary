// PDF 预览的两条底线。
//
// 1. 不依赖浏览器、不依赖系统装的阅读器：渲染走随包分发的 pdfium.dll。
// 2. 万一这个 dll 不在（打包漏了、被杀软删了），必须当场说清楚，并给一条
//    「用系统程序打开」的出路——不能转圈，也不能装作能开。
//
// 这里跑的是第 2 条：测试进程旁边没有 pdfium.dll，正好等于「缺组件」的现场。

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/pdf.dart';
import 'package:mediary/src/plat/dom.dart';
import 'package:mediary/src/plat/pdf_types.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/preview.dart';

MediaItem _pdfItem(String absPath) => MediaItem(
      sourceId: 'test',
      rel: absPath,
      name: absPath,
      dir: '',
      kind: MediaKind.pdf,
      size: 1024,
      modified: DateTime(2026, 12, 9),
      absPath: absPath,
    );

Future<void> _pump(WidgetTester tester, MediaItem item) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: SizedBox(
          width: 1000,
          height: 640,
          child: PreviewStage(
            lib: Library(ThumbEngine()),
            item: item,
            thumbs: ThumbEngine(),
            list: [item],
            onIndex: (_) {},
            onOpenExternal: () {},
          ),
        ),
      ),
    ),
  );
}

/// 假文档：3 页 16:9，位图按页涂色（云端无 pdfium 也能验放映 UI）。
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
    final colors = [
      [245, 243, 238],
      [232, 238, 245],
      [240, 245, 232],
    ][index];
    for (var i = 0; i < w * h; i++) {
      rgba[i * 4] = colors[0];
      rgba[i * 4 + 1] = colors[1];
      rgba[i * 4 + 2] = colors[2];
      rgba[i * 4 + 3] = 255;
    }
    // 标题条 + 正文行，截图里能看出是「一页」。
    void rect(int x, int y, int rw, int rh, List<int> c) {
      for (var yy = y; yy < y + rh && yy < h; yy++) {
        for (var xx = x; xx < x + rw && xx < w; xx++) {
          final o = (yy * w + xx) * 4;
          rgba[o] = c[0];
          rgba[o + 1] = c[1];
          rgba[o + 2] = c[2];
        }
      }
    }

    rect(40, 36, 260, 22, [40, 40, 46]);
    for (var r = 0; r < 6; r++) {
      rect(40, 84 + r * 26, 400 - r * 30, 9, [150, 150, 158]);
    }
    rect(40, 228, 90, 18, [217, 164, 65]);
    return PdfBitmap(width: w, height: h, rgba: rgba);
  }

  @override
  void dispose() {}
}

void main() {
  test('滚轮锚点缩放：锚点下的页面点不动', () {
    // 两页 A4 比例，页宽 480，锚点落在第二页中部。
    const ratios = [1.414, 1.414];
    const pageW = 480.0;
    const anchor = Offset(300, 200);
    const hOff = 0.0;
    // 第二页顶 = 10 + 480*1.414 + 12 ≈ 700.7；锚点内容 y = 800。
    const vOff = 600.0;
    final o = pdfZoomAnchorOffsets(
      ratios: ratios,
      pageW: pageW,
      k: 2,
      anchor: anchor,
      hOffset: hOff,
      vOffset: vOff,
      contentW: 1000,
      newContentW: 1024,
    );
    // 横向：旧页左缘 (1000-480)/2=260，锚点距左缘 40，放大后 80；
    // 新页左缘 (1024-960)/2=32，新内容 x=112，偏移=112-300=-188
    // （实际 jumpTo 会夹到 0，页面比视口窄时横向锚不住，属预期）。
    expect(o.h, closeTo(-188, 0.01));
    // 纵向：锚点在第二页内 800-700.72=99.28，放大后 198.56；
    // 新第二页顶=10+960*1.414+12=1379.44，新内容 y=1578，偏移=1378。
    expect(o.v, closeTo(1378.0, 0.1));
    // 缩小回 0.5 应回到原偏移（往返不漂移）。
    final back = pdfZoomAnchorOffsets(
      ratios: ratios,
      pageW: pageW * 2,
      k: 0.5,
      anchor: anchor,
      hOffset: o.h,
      vOffset: o.v,
      contentW: 1024,
      newContentW: 1000,
    );
    expect(back.h, closeTo(hOff, 0.01));
    expect(back.v, closeTo(vOff, 0.1));
  });

  testWidgets('没有 pdfium 时给降级卡，而不是转圈', skip: pdfAvailable, (tester) async {
    await _pump(tester, _pdfItem(r'C:\nope\report.pdf'));
    await tester.pump();

    expect(find.textContaining('PDF 打不开内嵌阅读'), findsOneWidget);
    expect(find.textContaining('pdfium'), findsOneWidget);
    expect(find.text('用系统程序打开'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('PDF 进场的第一帧就有一句话，不是空舞台', (tester) async {
    await _pump(tester, _pdfItem(r'C:\nope\report.pdf'));
    await tester.pump();

    final hasNote = find.textContaining('PDF').evaluate().isNotEmpty ||
        find.textContaining('读取').evaluate().isNotEmpty ||
        find.textContaining('解析').evaluate().isNotEmpty;
    expect(hasNote, isTrue, reason: '打开 PDF 的第一帧什么都没有');

    await tester.pumpWidget(const SizedBox());
  });

  test('页码跳转偏移：顶距+前页高+间距', () {
    const ratios = [1.414, 1.0, 1.414];
    expect(pdfPageOffset(ratios: ratios, pageW: 480, index: 0), 10);
    expect(pdfPageOffset(ratios: ratios, pageW: 480, index: 1),
        closeTo(10 + 480 * 1.414 + 12, 0.01));
    expect(pdfPageOffset(ratios: ratios, pageW: 480, index: 2),
        closeTo(10 + 480 * 1.414 + 12 + 480 + 12, 0.01));
  });

  testWidgets('放映模式：一页适配、翻页按钮/键盘翻页、双击缩放（截图）', (tester) async {
    PreviewStage.debugPdfDoc = _FakeDoc();
    addTearDown(() => PreviewStage.debugPdfDoc = null);
    await _pump(tester, _pdfItem(r'C:\\nope\\deck.pdf'));
    await tester.pump();
    // 页位图解码是真异步，等它落地再截图（占位不是放映态）。
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 放映底栏：翻页按钮 + 页码 + 模式切换都在。
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    expect(find.text('放映'), findsOneWidget);
    expect(find.text('/ 3'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);

    await expectLater(
        find.byType(PreviewStage), matchesGoldenFile('goldens/slideshow.png'));

    // 下一页按钮。
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    expect(find.text('2'), findsWidgets);
    // 键盘钩子翻页（shell 硬件键先问它）。
    expect(PreviewOverlay.onPageKey?.call(LogicalKeyboardKey.space), isTrue);
    await tester.pump();
    // 末页再翻不越界，上一页可用。
    expect(
        PreviewOverlay.onPageKey?.call(LogicalKeyboardKey.arrowRight), isTrue);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();

    // 双击放大到 200%，再双击回适配。
    await tester.tap(find.byType(PreviewStage));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byType(PreviewStage));
    await tester.pump(const Duration(milliseconds: 400));
    // 单击翻页与双击缩放的竞态由手势竞技场裁决，这里只断言不崩。
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('双模式 Tab：阅读连续滚动、切换保页保缩放、模式记住（截图）', (tester) async {
    lsSet('mediary.doc.mode.v1', 'slideshow');
    PreviewStage.debugPdfDoc = _FakeDoc();
    addTearDown(() => PreviewStage.debugPdfDoc = null);
    await _pump(tester, _pdfItem(r'C:\\nope\\deck.pdf'));
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();

    // 顶部双 Tab 与外层页签分层：放映/阅读都在文档区。
    expect(find.byKey(const ValueKey('docMode-放映')), findsOneWidget);
    expect(find.byKey(const ValueKey('docMode-阅读')), findsOneWidget);
    expect(find.byType(ListView), findsNothing);

    // 翻到第 2 页后切阅读：连续滚动叠页、页码保留、模式落盘。
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('docMode-阅读')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ListView), findsOneWidget);
    expect(find.text('/ 3'), findsOneWidget);
    expect(lsGet('mediary.doc.mode.v1'), 'reading');

    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await expectLater(
        find.byType(PreviewStage), matchesGoldenFile('goldens/doc-tabs.png'));

    // 阅读方向键滚动不翻页（钩子消费、页码不跳变到末页）。
    expect(PreviewOverlay.onPageKey?.call(LogicalKeyboardKey.arrowDown),
        isTrue);
    await tester.pump();

    // 切回放映：一页呈现、模式落盘。
    await tester.tap(find.byKey(const ValueKey('docMode-放映')));
    await tester.pump();
    expect(find.byType(ListView), findsNothing);
    expect(lsGet('mediary.doc.mode.v1'), 'slideshow');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
  });
}
