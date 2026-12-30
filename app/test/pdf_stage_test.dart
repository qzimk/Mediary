// PDF 预览的两条底线。
//
// 1. 不依赖浏览器、不依赖系统装的阅读器：渲染走随包分发的 pdfium.dll。
// 2. 万一这个 dll 不在（打包漏了、被杀软删了），必须当场说清楚，并给一条
//    「用系统程序打开」的出路——不能转圈，也不能装作能开。
//
// 这里跑的是第 2 条：测试进程旁边没有 pdfium.dll，正好等于「缺组件」的现场。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/plat/pdf.dart';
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
}
