import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

/// 拉滚动条卡顿合成探针（2026-12-31）：
/// 1) 同一帧内 20 次指针移动应合并成 1 次落地跳转（docs 10.15 跳转合并），
///    逐事件 jumpTo 会同步派发 20 轮 ScrollStart/Update/End + 监听重建。
/// 2) 滞留揭示后继续拖 30px 指针应重新降级，不能拖 120px 真卡整屏重建。
void main() {
  testWidgets('同帧多次移动只落地一次跳转', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var notifications = 0;
    controller.addListener(() => notifications++);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ListView.builder(
            controller: controller,
            itemCount: 100000,
            itemExtent: 100,
            itemBuilder: (_, i) => Text('item $i'),
          ),
          Positioned(
            top: 0, bottom: 0, right: 2, width: 24,
            child: SlimScrollbar(controller: controller),
          ),
        ]),
      ),
    ));
    await tester.pump();
    final gesture = await tester.startGesture(const Offset(790, 60));
    await tester.pump();
    notifications = 0;
    for (var i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(0, 5));
    }
    // ignore: avoid_print
    print('PROBE moves=20 notificationsBeforeFrame=$notifications '
        'offset=${controller.offset}');
    await tester.pump();
    // ignore: avoid_print
    print('PROBE afterFrame notifications=$notifications '
        'offset=${controller.offset} scrubbing=${ThumbEngine.scrubbing}');
    expect(notifications, lessThanOrEqualTo(2),
        reason: '同帧 20 次移动应合并为一次落地');
    await gesture.up();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 2)));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}
