import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/play_queue.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/viewer_surface.dart';

MediaItem item(String name, MediaKind kind, DateTime when) => MediaItem(
      sourceId: 'test',
      rel: name,
      name: name,
      dir: 'fixture',
      kind: kind,
      size: 1,
      modified: when,
    );

void main() {
  testWidgets('ViewerSurface 缩放时矢量形状跟缩放（pptx 缩放混乱回归）',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 800,
          height: 600,
          child: ViewerSurface(
            contentSize: const Size(1280, 720),
            content: Stack(children: [
              Positioned(
                left: 100,
                top: 100,
                width: 200,
                height: 100,
                child: Container(key: const Key('shape'), color: Colors.red),
              ),
            ]),
          ),
        ),
      ),
    ));
    await tester.pump();
    final fitRect = tester.getRect(find.byKey(const Key('shape')));
    // fit: 800/1280=0.625，形状宽应为 200*0.625=125 且居中整页。
    expect(fitRect.width, closeTo(125, 1));
    // 滚轮放大一格（锚点在形状上）。
    final center = tester.getCenter(find.byKey(const Key('shape')));
    await tester.sendEventToBinding(PointerScrollEvent(
        position: center, scrollDelta: const Offset(0, -240)));
    await tester.pump();
    final zoomRect = tester.getRect(find.byKey(const Key('shape')));
    expect(zoomRect.width, greaterThan(fitRect.width * 1.4),
        reason: '放大后形状必须真变大，旧版只有白纸变大');
  });

  test('默认分类页可选分组、默认按类型结构', () {
    final lib = Library(ThumbEngine());
    lib.page = 'center:visual';
    final items = [
      item('a.jpg', MediaKind.image, DateTime(2026, 1, 2)),
      item('b.mp4', MediaKind.video, DateTime(2026, 1, 1)),
      item('c.jpg', MediaKind.image, DateTime(2025, 12, 1)),
    ];
    // 默认：分类内部按类型分段。
    final def = lib.sections(items);
    expect(def.length, greaterThanOrEqualTo(2));
    // 选按天：按日期分段，不受类型结构限制。
    lib.setGroupMode('day');
    expect(lib.centerGroupId, 'day');
    expect(lib.groupId, 'day'); // 普通页口径未被污染（本就是 day）
    final byDay = lib.sections(items);
    expect(byDay.map((s) => s.items.length), [1, 1, 1]);
    // 切回默认。
    lib.setGroupMode('default');
    expect(lib.centerGroupId, 'default');
    lib.dispose();
  });

  test('分类内分组不再出现分类（嵌套矛盾），旧选择降级默认', () {
    final lib = Library(ThumbEngine());
    lib.page = 'center:visual';
    // 菜单选项不含按分类，也不含与默认同结果的按类型。
    expect(lib.groupModesForPage.map((g) => g.id),
        isNot(contains(anyOf('center', 'type'))));
    // 强选被拒，保持默认。
    lib.setGroupMode('center');
    expect(lib.centerGroupId, 'default');
    lib.setGroupMode('type');
    expect(lib.centerGroupId, 'default');
    // 旧存档直写 center：生效值降级默认，分段走默认结构不崩。
    lib.centerGroupId = 'center';
    expect(lib.effectiveGroupId, 'default');
    final items = [
      item('a.jpg', MediaKind.image, DateTime(2026, 1, 2)),
      item('b.mp4', MediaKind.video, DateTime(2026, 1, 1)),
    ];
    expect(lib.sections(items).length, greaterThanOrEqualTo(2));
    // 普通页仍可按分类分。
    lib.page = 'all';
    expect(lib.groupModesForPage.map((g) => g.id), contains('center'));
    lib.setGroupMode('center');
    expect(lib.groupId, 'center');
    lib.dispose();
  });

  test('队列移除当前项之前的条目，当前位左移不错位', () {
    final q = PlayQueue.i;
    q.clear();
    final a = item('a.mp3', MediaKind.audio, DateTime(2026));
    final b = item('b.mp3', MediaKind.audio, DateTime(2026));
    final c = item('c.mp3', MediaKind.audio, DateTime(2026));
    q.seed([a, b, c], c);
    expect(q.index, 2);
    q.removeAt(0);
    expect(q.items.map((e) => e.name), ['b.mp3', 'c.mp3']);
    expect(q.index, 1, reason: '当前仍是 c，下标应左移');
    q.clear();
  });
}
