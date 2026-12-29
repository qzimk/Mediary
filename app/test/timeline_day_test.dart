import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/thumb_pace.dart';

MediaItem _item(String name, DateTime when) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: 'd',
      kind: MediaKind.image,
      size: 2048,
      modified: when,
      createdAt: when,
    );

void main() {
  // 2026-12-29 实机：月历点开某一天全面卡死。首因链——单日小时行用
  // IntrinsicHeight 求高，它对整行做 dry layout，行内 DayThumb 的
  // MiniThumb（占位图 / 出图两档都是 LayoutBuilder）不支持 dry layout
  // 直接抛，ListView 的 sliver 布局中断、geometry 为 null，随后鼠标
  // 命中测试撞 geometry! 空检查，MouseTracker 毒化后每帧断言。
  testWidgets('单日小时行布局不抛 dry layout 异常', (tester) async {
    final day = DateTime(2026, 12, 28);
    final items = [
      _item('a.jpg', DateTime(2026, 12, 28, 10, 5)),
      _item('b.jpg', DateTime(2026, 12, 28, 10, 20)),
      _item('c.jpg', DateTime(2026, 12, 28, 9, 1)),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TimelineDayPane(
          day: day,
          buckets: {day: items},
          thumbs: ThumbEngine(),
          onOpen: (_) {},
        ),
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(DayThumb), findsNWidgets(3));
    // 小时行不许再用 IntrinsicHeight 求高：行内有 LayoutBuilder，
    // dry layout 必抛（见上）。
    expect(find.byType(IntrinsicHeight), findsNothing);
    // 卸树并清掉缩略图入场节流的队列/定时器，别留 pending timer。
    await tester.pumpWidget(const SizedBox.shrink());
    ThumbPace.reset();
  });
}
