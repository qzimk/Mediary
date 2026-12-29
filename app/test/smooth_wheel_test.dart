// 滚轮物理（2026-12-29 业主定）：即时响应优先——每格 75% 当帧
// 落地、余量 70ms 短惯性；总位移不丢；反向/拖条作废余量；
// 触控板小位移直达。不许再全程缓进缓出追旧目标。
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/thumbs.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

void main() {
  testWidgets('滚轮一格即时落地大半且总位移=120', (tester) async {
    final controller = SmoothWheelScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView.builder(
          controller: controller,
          itemCount: 200,
          itemBuilder: (_, i) => SizedBox(height: 50, child: Text('$i')),
        ),
      ),
    ));
    final center = tester.getCenter(find.byType(ListView));
    tester.binding.handlePointerEvent(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 120),
      kind: PointerDeviceKind.mouse,
    ));
    // 不 pump 就量：即时位移必须在事件当下已经落地（毫秒级响应）。
    expect(controller.offset, greaterThanOrEqualTo(90),
        reason: '一格 120 的 75% 应即时落地，不许缓进');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final early = controller.offset;
    expect(early, greaterThan(90));
    expect(early, lessThan(120), reason: '余量短惯性收尾，不该一帧全到');
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(120, 0.5));
    // 连滚三格累积目标，不丢位移。
    for (var i = 0; i < 3; i++) {
      tester.binding.handlePointerEvent(PointerScrollEvent(
        position: center,
        scrollDelta: const Offset(0, 120),
        kind: PointerDeviceKind.mouse,
      ));
    }
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(480, 0.5));
    // 混乱操作：向下滚一格、余量没走完立刻反向一格。
    // 反向必须当帧生效且旧余量作废，最终回到 480 附近而不是被旧目标拖走。
    tester.binding.handlePointerEvent(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 120),
      kind: PointerDeviceKind.mouse,
    ));
    final afterDown = controller.offset;
    expect(afterDown, greaterThanOrEqualTo(480 + 90));
    tester.binding.handlePointerEvent(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, -120),
      kind: PointerDeviceKind.mouse,
    ));
    expect(controller.offset, lessThan(afterDown - 60),
        reason: '反向滚当帧就要往回走');
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(480, 1.0));
    // 滚完立刻拖滚动条（jumpTo）：余量作废，不回弹。
    tester.binding.handlePointerEvent(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 120),
      kind: PointerDeviceKind.mouse,
    ));
    controller.jumpTo(1000);
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(1000, 0.5));
  });

  // 回归：文件视图传 progressive:false（不渐进补批），滚轮平滑不能跟着关。
  testWidgets('ScrollMemory progressive:false 滚轮仍平滑', (tester) async {
    final lib = Library(ThumbEngine());
    ScrollController? captured;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ScrollMemory(
          lib: lib,
          progressive: false,
          builder: (context, controller) {
            captured = controller;
            return ListView.builder(
              controller: controller,
              itemCount: 200,
              itemBuilder: (_, i) => SizedBox(height: 50, child: Text('$i')),
            );
          },
        ),
      ),
    ));
    final center = tester.getCenter(find.byType(ListView));
    tester.binding.handlePointerEvent(PointerScrollEvent(
      position: center,
      scrollDelta: const Offset(0, 120),
      kind: PointerDeviceKind.mouse,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(captured!.offset, greaterThan(0));
    expect(captured!.offset, lessThan(120),
        reason: 'progressive:false 时滚轮瞬移 = 平滑又被绑错开关');
    await tester.pumpAndSettle();
    expect(captured!.offset, closeTo(120, 0.5));
    // 卸载时 flushScroll 还会挂落盘定时器，先卸载再走完它。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });
}
