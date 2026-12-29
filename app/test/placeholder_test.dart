import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/design/app_icon_assets.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/models.dart';

MediaItem _item(String name, MediaKind kind) => MediaItem(
      sourceId: 's', rel: name, name: name, dir: 'd', kind: kind,
      size: 2048, modified: DateTime(2026), createdAt: DateTime(2026));

void main() {
  testWidgets('占位图：图标+扩展名居中偏上，不压底部信息层', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 200, height: 240,
      child: MediaPlaceholder(item: _item('片段.mp4', MediaKind.video))))));
    expect(find.text('MP4'), findsOneWidget);
    expect(find.byIcon(MediaKind.video.icon), findsOneWidget);
    // 标签中心在上 2/3，底部 48px 让给卡片信息层
    expect(tester.getCenter(find.text('MP4')).dy, lessThan(240 - 48));
  });
  testWidgets('小槽占位只画图标不挤文字', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 40, height: 40,
      child: MediaPlaceholder(item: _item('a.png', MediaKind.image))))));
    expect(find.text('PNG'), findsNothing);
    expect(find.byIcon(MediaKind.image.icon), findsOneWidget);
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
    for (final e in ['log', 'txt', 'md', 'markdown', 'ass', 'srt', 'json', 'csv']) {
      expect(kExtStandardApp.containsKey(e), isFalse, reason: e);
    }
    expect(kExtStandardApp['tar'], '7zip');
    expect(kExtStandardApp['svg'], 'inkscape');
    final fontview = kExtStandardApp.entries
        .where((e) => e.value == 'fontview').map((e) => e.key).toSet();
    expect(fontview, {'ttf', 'otf', 'woff', 'woff2'});
    final affinity = kExtStandardApp.entries
        .where((e) => e.value.startsWith('affinity'))
        .map((e) => e.key).toSet();
    expect(affinity, {'afdesign', 'afphoto', 'afpub'});
  });
}
