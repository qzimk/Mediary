// 信息栏最小宽度（280）下只读区不乱排（2026-12-31 实机截图）。
//
// 旧账：最小宽 264 时面板左右边距 20/34（右含小滚动条热区 14）+
// 只读卡内距 24，卡内只剩 186 < 标签 64 + 间距 10 + 值下限 120，
// 两列塌成上下堆叠；堆叠行又被只读卡 Column 默认 center 收缩居中，
// 标签/值各居中一截。修：最小宽按内容账重定 280，堆叠左对齐。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/file_panel.dart';
import 'package:mediary/src/ui/meta_fields.dart';

MediaItem _item() => MediaItem(
      sourceId: 'machine',
      rel: 'a/clip.mp4',
      name: 'clip.mp4',
      dir: 'a',
      kind: MediaKind.video,
      size: 3628006,
      modified: DateTime(2026, 12, 30, 21, 33),
      pixelWidth: 1920,
      pixelHeight: 1080,
    )..duration = 2;

Widget _panel(double width, Library lib) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: mediaryTheme(),
    home: Scaffold(
      backgroundColor: Pal.bg,
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          height: 900,
          child: FileInfoPanel(
            lib: lib,
            thumbs: ThumbEngine(),
            item: _item(),
            onRelatedTap: (_) {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('最小宽度 280：只读区标签值左右两列同行、左缘成列', (tester) async {
    tester.view.physicalSize = const Size(280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine());
    addTearDown(lib.dispose);
    await tester.pumpWidget(_panel(280, lib));
    await tester.pump(const Duration(seconds: 9));

    // 宽度账：280 - 左20 - 右34 - 卡内距24 = 卡内 202，
    // 标签64 + 间距10 + 值128，两列必须成立。
    for (final (label, value) in const [
      ('类型', '视频 · MP4（按后缀）'),
      ('大小', '3.46 MB'),
      ('分辨率', '1920 × 1080'),
    ]) {
      final l = tester.getRect(find.text(label));
      final v = tester.getRect(find.text(value));
      expect(v.top, closeTo(l.top, 1.5),
          reason: '$label 与值应同行两列，不是上下堆叠');
      expect(v.left - l.left,
          MetaFieldView.labelWidth + MetaFieldView.labelGap,
          reason: '$label 值从标签栏+间距处起步');
      // 标签左缘 = 面板左边距20 + 卡内距12，不居中漂移。
      expect(l.left, 32, reason: '$label 标签左缘对齐卡内距');
    }
    expect(tester.takeException(), isNull);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/infobar_minwidth.png'));
    // Library 集合任务的 8s 镜像定时器在截图后才起，泵完再收尾。
    await tester.pump(const Duration(seconds: 9));
  });

  testWidgets('更窄堆叠时标签值左对齐成列，不收缩居中', (tester) async {
    tester.view.physicalSize = const Size(230, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine());
    addTearDown(lib.dispose);
    await tester.pumpWidget(_panel(230, lib));
    await tester.pump(const Duration(seconds: 9));

    // 230 宽两列挤不进，退上下堆叠；标签与值左缘必须同列（32），
    // 旧版 Column 默认 center 把每行收缩居中，左缘各飘一截。
    final l = tester.getRect(find.text('类型'));
    final v = tester.getRect(find.text('视频 · MP4（按后缀）'));
    expect(v.top, greaterThan(l.bottom), reason: '窄宽应上下堆叠');
    expect(l.left, 32, reason: '堆叠标签左对齐');
    expect(v.left, 32, reason: '堆叠值左对齐，不居中');
    expect(tester.takeException(), isNull);
  });
}
