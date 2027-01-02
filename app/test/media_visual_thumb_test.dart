import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/design/placeholder.dart';
import 'package:mediary/src/ui/common.dart';
import 'package:mediary/src/ui/content_thumb.dart';

MediaItem _item(String name, MediaKind kind,
    {String? peek, bool cloudPlaceholder = false}) {
  final it = MediaItem(
    sourceId: 's',
    rel: name,
    name: name,
    dir: 'd',
    kind: kind,
    size: 2048,
    modified: DateTime(2026),
    createdAt: DateTime(2026),
    cloudPlaceholder: cloudPlaceholder,
  );
  it.textPeek = peek;
  return it;
}

/// 胶片格尺寸下泵一格共享组件（文件板块与胶片栏同一源头）。
Future<void> _pumpStrip(WidgetTester tester, MediaItem item) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 58,
        height: 70,
        child: MediaVisualThumb(
          item: item,
          thumbs: ThumbEngine(),
          dense: true,
          surface: ThumbEngine.thumbSurfaceStrip,
        ),
      ),
    ),
  ));
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('胶片格档位与文件板块一致：mp3 粗波形档不落图标组件',
      (tester) async {
    await _pumpStrip(tester, _item('歌.mp3', MediaKind.audio));
    expect(find.byType(ContentThumb), findsOneWidget);
    expect(find.byType(MiniThumb), findsNothing);
  });

  testWidgets('胶片格档位：文本进层级框', (tester) async {
    await _pumpStrip(
        tester, _item('记录.txt', MediaKind.text, peek: '第一行\n第二行'));
    expect(find.byType(DescriptionCard), findsOneWidget);
    expect(find.byKey(const ValueKey('text-preview-frame')), findsOneWidget);
  });

  testWidgets('胶片格档位：工程文件走内容图/图标档', (tester) async {
    await _pumpStrip(tester, _item('工程.prproj', MediaKind.project));
    expect(find.byType(DescriptionCard), findsOneWidget);
    expect(find.byType(ContentThumb), findsOneWidget);
  });

  testWidgets('胶片格档位：mp4 走帧缩略图', (tester) async {
    await _pumpStrip(tester, _item('片.mp4', MediaKind.video));
    expect(find.byType(MiniThumb), findsOneWidget);
    expect(find.byType(ContentThumb), findsNothing);
  });

  testWidgets('小卡统一：时间轴/胶片同组件，mp3 波形档 mp4 帧档', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          MediaSmallCard(
              item: _item('歌.mp3', MediaKind.audio),
              thumbs: ThumbEngine(),
              width: 64,
              height: 64),
          MediaSmallCard(
              item: _item('片.mp4', MediaKind.video),
              thumbs: ThumbEngine(),
              width: 64,
              height: 64),
        ]),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(MediaSmallCard), findsNWidgets(2));
    expect(find.byType(ContentThumb), findsOneWidget);
    expect(find.byType(MiniThumb), findsOneWidget);
    expect(find.byType(BundledAppIcon), findsNothing);
  });

  testWidgets('小卡音频有峰值画波形条不平线', (tester) async {
    final item = _item('歌.mp3', MediaKind.audio)
      ..peaks = [0.2, 0.9, 0.4, 1.0, 0.3, 0.7];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaSmallCard(
            item: item, thumbs: ThumbEngine(), width: 120, height: 80),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(FractionallySizedBox), findsWidgets);
    expect(find.byType(BundledAppIcon), findsNothing);
  });

  testWidgets('小卡 tiny 槽：音频仍波形档不落图标', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MediaSmallCard(
            item: _item('歌.flac', MediaKind.audio),
            thumbs: ThumbEngine(),
            width: 36,
            height: 36,
            tiny: true),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(ContentThumb), findsOneWidget);
    expect(find.byType(BundledAppIcon), findsNothing);
  });

  // 0.4 状态可见：占位小卡必须带云角标，本地小卡不许误标。
  testWidgets('小卡云占位角标：占位出角标、本地不出', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          MediaSmallCard(
              item: _item('远端记录.txt', MediaKind.text,
                  cloudPlaceholder: true),
              thumbs: ThumbEngine(),
              width: 64,
              height: 64),
          MediaSmallCard(
              item: _item('本地记录.txt', MediaKind.text),
              thumbs: ThumbEngine(),
              width: 64,
              height: 64),
        ]),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
    expect(find.bySemanticsLabel('云端占位，打开时从云端拉取'),
        findsOneWidget);
  });
}
