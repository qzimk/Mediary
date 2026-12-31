import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/info_scrollbar.dart';

void main() {
  testWidgets('信息栏小滚动条：悬停显形、章节刻点、拖动浮名、点刻点跳转',
      (tester) async {
    tester.view.physicalSize = const Size(340, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final viewportKey = GlobalKey();
    final titles = ['本机位置', '信息', '标签', '同目录文件', '相似文件', '关注度'];
    final anchors = [for (final _ in titles) GlobalKey()];
    var hover = false;

    Widget app() => MaterialApp(
          theme: mediaryTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => MouseRegion(
                onEnter: (_) => setState(() => hover = true),
                onExit: (_) => setState(() => hover = false),
                child: Stack(
                  children: [
                    SingleChildScrollView(
                      key: viewportKey,
                      controller: controller,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var i = 0; i < titles.length; i++)
                            Container(
                              key: anchors[i],
                              height: 300,
                              width: 300,
                              color: i.isEven ? Pal.bg2 : Pal.bg1,
                              padding: const EdgeInsets.all(20),
                              child: Text(titles[i], style: Tx.body2),
                            ),
                        ],
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      width: 18,
                      child: InfoScrollbar(
                        controller: controller,
                        viewportKey: viewportKey,
                        expanded: hover,
                        sections: [
                          for (var i = 0; i < titles.length; i++)
                            InfoSectionMark(titles[i], anchors[i]),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

    await tester.pumpWidget(app());
    await tester.pump();

    // 收起态：只有细位置线（宽 2），无刻点无浮名。
    expect(tester.getSize(find.byKey(const ValueKey('info-thumb'))).width, 2);
    expect(find.byKey(const ValueKey('info-tick-相似文件')), findsNothing);
    expect(find.byKey(const ValueKey('info-section-label')), findsNothing);

    // 鼠标进信息栏：展开滑轨，刻点与当前分区浮名出现。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(100, 300));
    await gesture.moveTo(const Offset(120, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getSize(find.byKey(const ValueKey('info-thumb'))).width, 4);
    for (final t in titles) {
      expect(find.byKey(ValueKey('info-tick-$t')), findsOneWidget, reason: t);
    }
    expect(find.byKey(const ValueKey('info-section-label')), findsOneWidget);

    // 拖滑轨到下段：内容跟着走，浮名换到靠后的分区。
    await gesture.moveTo(const Offset(290, 60));
    await tester.pump();
    await gesture.down(const Offset(290, 60));
    await gesture.moveTo(const Offset(290, 480));
    await tester.pump();
    expect(controller.offset, greaterThan(600),
        reason: '拖滑轨应 seek 内容');
    final label = tester.widget<Text>(
        find.byKey(const ValueKey('info-section-label')));
    expect(['相似文件', '关注度', '同目录文件'], contains(label.data),
        reason: '拖到下段浮名应是靠后分区，实际 ${label.data}');
    await gesture.up();
    await tester.pump();

    // 点「标签」刻点：跳到该分区起始附近。
    controller.jumpTo(0);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('info-tick-标签')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(600, 2),
        reason: '点刻点应跳到标签分区（第 3 段 × 300）');

    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/info_scrollbar.png'));
  });
}
