// 滚轮平滑：鼠标一格不瞬移、总位移不丢；触控板小位移直达。
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

void main() {
  testWidgets('滚轮一格平滑滑行且总位移=120', (tester) async {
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final early = controller.offset;
    expect(early, greaterThan(0));
    expect(early, lessThan(120), reason: '第一帧不该瞬移到位');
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
  });
}
