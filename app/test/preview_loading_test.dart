// 预览加载回执的行为合同。
//
// 用户的原话是「不要再出现加载中但用户无法看到反馈」。这条合同把它拆成
// 可断言的一句：**任何一次进入预览，第一帧上必须有一句「此刻在做什么」的
// 文案，而不是一块空舞台。**
//
// 最典型的一条是文本预览：桌面端没有平台视图（`supportsEmbeddedViews`
// 恒为 false），旧实现在读盘期间直接渲染一个空的正文容器——打开一个大日志
// 时先看到一片纯黑，没有任何东西在动。这里就盯这一段。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/preview.dart';

MediaItem _item(MediaKind kind, {String? absPath, double w = 1200, double h = 800}) {
  return MediaItem(
    sourceId: 'test',
    rel: absPath ?? 'x',
    name: absPath ?? 'x',
    dir: '',
    kind: kind,
    size: 1024,
    modified: DateTime(2026, 12, 9),
    absPath: absPath,
    pixelWidth: w.toInt(),
    pixelHeight: h.toInt(),
  );
}

Future<void> _pumpStage(WidgetTester tester, MediaItem item) async {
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
  late Directory tmp;
  late String bigText;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('mediary_pv_');
    // 刻意造一个大文件：读盘要花时间，「读的时候有没有回执」才测得出来。
    final f = File('${tmp.path}${Platform.pathSeparator}big.log');
    final buf = StringBuffer();
    for (var i = 0; i < 120000; i++) {
      buf.writeln('2026-12-09 10:00:00.000 INFO  line $i payload payload payload');
    }
    f.writeAsStringSync(buf.toString());
    bigText = f.path;
  });

  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  for (final kind in <MediaKind>[
    MediaKind.text,
    MediaKind.markdown,
    MediaKind.code,
    MediaKind.json,
  ]) {
    testWidgets('${kind.name} 预览的第一帧就有「在做什么」的回执', (tester) async {
      await _pumpStage(tester, _item(kind, absPath: bigText));

      // 第一帧：还没有正文，但必须已经有一句话。
      expect(find.textContaining('读取'), findsWidgets);

      // 卸载，别把 500ms 的计时器留在测试末尾。
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('文本读完之前不出现「纯黑空框」：回执与正文互斥且连续', (tester) async {
    final path = bigText;
    await _pumpStage(tester, _item(MediaKind.text, absPath: path));

    // 逐帧推进：任何一帧都必须是「有回执」或「有正文」，不能两者都没有。
    var sawReceipt = false;
    for (var i = 0; i < 40; i++) {
      final hasReceipt = find.textContaining('读取').evaluate().isNotEmpty;
      final hasBody = find.byType(SelectableText).evaluate().isNotEmpty ||
          find.byType(RichText).evaluate().isNotEmpty;
      expect(hasReceipt || hasBody, isTrue, reason: '第 $i 帧既没有回执也没有正文');
      if (hasReceipt) sawReceipt = true;
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(sawReceipt, isTrue, reason: '整个进场过程一帧回执都没出现');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('图片预览在解码完成前给出回执', (tester) async {
    // 给一条不存在的路径：读就会失败，但「读」这件事仍然必须先被说出来。
    await _pumpStage(tester, _item(MediaKind.image, absPath: '${tmp.path}/nope.png'));
    expect(find.textContaining('读取'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}