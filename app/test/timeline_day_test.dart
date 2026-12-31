import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/gallery.dart';
import 'package:mediary/src/ui/thumb_pace.dart';
import 'package:mediary/src/theme.dart';

import 'test_fonts.dart';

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

MediaItem _textItem(String name, DateTime when) => MediaItem(
      sourceId: 's',
      rel: name,
      name: name,
      dir: 'd',
      kind: MediaKind.text,
      size: 2048,
      modified: when,
      createdAt: when,
    );

void main() {
  setUpAll(loadTestFonts);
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

  // 2026-12-31 业主定：日历展开文件太多卡主线程——先中间加载态，
  // 展开后分批上内容，不许同帧全建。
  testWidgets('展开大组：加载态先行，逐帧分批，取消与收起有效', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final day = DateTime(2026, 12, 28);
    final items = [
      for (var i = 0; i < 300; i++)
        _textItem('记录$i.txt', DateTime(2026, 12, 28, 10, i % 60, i % 60)),
    ];
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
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
    expect(find.byType(DayThumb), findsNWidgets(12));
    expect(find.text('还有 288 个 · 展开'), findsOneWidget);

    // 点击当帧：只出加载态，内容仍 12 张，不全建。
    await tester.tap(find.text('还有 288 个 · 展开'));
    await tester.pump();
    expect(find.text('展开中 12 / 300 · 点按取消'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(DayThumb), findsNWidgets(12));
    expect(tester.takeException(), isNull);

    // 逐帧分批：每帧至多 +60，单调增至全量后加载态消失。
    var prev = 12;
    var frames = 0;
    while (find.text('收起 · 300 个').evaluate().isEmpty && frames < 20) {
      await tester.pump();
      frames++;
      final n = find.byType(DayThumb).evaluate().length;
      expect(n - prev, lessThanOrEqualTo(60),
          reason: '第 $frames 帧一次上了 ${n - prev} 张');
      expect(n, greaterThanOrEqualTo(prev));
      prev = n;
      if (frames == 1) {
        expect(find.text('展开中 72 / 300 · 点按取消'), findsOneWidget);
        await expectLater(find.byType(TimelineDayPane),
            matchesGoldenFile('goldens/timeline-expand-loading.png'));
      }
    }
    expect(prev, 300);
    expect(frames, greaterThan(1), reason: '300 张不许一帧全上');
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // 收起回 12（芯片在 300 张底部，先滚进视口）。
    await tester.ensureVisible(find.text('收起 · 300 个'));
    await tester.pump();
    await tester.tap(find.text('收起 · 300 个'));
    await tester.pump();
    expect(find.byType(DayThumb), findsNWidgets(12));

    // 加载中点按取消：在途分批帧作废，不再往上加。
    await tester.tap(find.text('还有 288 个 · 展开'));
    await tester.pump();
    expect(find.text('展开中 12 / 300 · 点按取消'), findsOneWidget);
    await tester.tap(find.text('展开中 12 / 300 · 点按取消'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(find.byType(DayThumb), findsNWidgets(12));
    expect(find.text('还有 288 个 · 展开'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    ThumbPace.reset();
    await tester.pump(const Duration(seconds: 1));
  });
}
