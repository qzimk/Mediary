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
}