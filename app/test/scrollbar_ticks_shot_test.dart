import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/gallery/time_ticks.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

void main() {
  testWidgets('滚动条时间刻度单调降序，悬停读数对位', (tester) async {
    tester.view.physicalSize = const Size(420, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    galleryTimeContentExtent = 10000;
    galleryTimeTicks.value = const [
      ScrollTimeTick(0, '2026年1月', major: true),
      ScrollTimeTick(0.25, '2024年6月', major: true),
      ScrollTimeTick(0.55, '2023年3月', major: true),
      ScrollTimeTick(0.85, '2018年5月', major: true),
    ];
    addTearDown(() {
      galleryTimeTicks.value = const [];
      galleryTimeContentExtent = 0;
    });
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Row(children: [
          Expanded(
            child: ListView.builder(
              controller: controller,
              itemCount: 200,
              itemExtent: 50,
              itemBuilder: (_, i) => ColoredBox(
                color: i.isEven ? Pal.bg2 : Pal.bg1,
                child: Text('$i', style: Tx.faint),
              ),
            ),
          ),
          SizedBox(
            width: 72,
            child: SlimScrollbar(controller: controller, timeTicks: true),
          ),
        ]),
      ),
    ));
    await tester.pump();
    // 悬停轨道中段唤醒刻度与气泡。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(400, 360));
    await gesture.moveTo(const Offset(405, 360));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final years = ['2026', '2024', '2023', '2018'];
    var lastY = -1.0;
    for (final y in years) {
      final finder = find.text(y);
      expect(finder, findsOneWidget, reason: y);
      final dy = tester.getTopLeft(finder).dy;
      expect(dy, greaterThan(lastY), reason: '$y 应在上一刻度下方');
      lastY = dy;
    }
    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/scrollbar_ticks.png'));
  });
}
