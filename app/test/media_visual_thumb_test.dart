import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/common.dart';
import 'package:mediary/src/ui/content_thumb.dart';

MediaItem _item(String name, MediaKind kind, {String? peek}) {
  final it = MediaItem(
    sourceId: 's',
    rel: name,
    name: name,
    dir: 'd',
    kind: kind,
    size: 2048,
    modified: DateTime(2026),
    createdAt: DateTime(2026),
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
}
