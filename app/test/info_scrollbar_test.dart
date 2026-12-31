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
                      // 与 file_panel 同口径：右 padding = 原边距 20 +
                      // 滚动条热区宽，内容整体左推相应距离。
                      padding: const EdgeInsets.only(
                          right: 20 + InfoScrollbar.hotWidth),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var i = 0; i < titles.length; i++)
                            Container(
                              key: anchors[i],
                              height: 300,
                              width: double.infinity,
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
                      width: InfoScrollbar.hotWidth,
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
    expect(tester.getSize(find.byKey(const ValueKey('info-thumb'))).width, 3,
        reason: '悬停位置线窄矩形 3 宽');
    final tickSize =
        tester.getSize(find.byKey(const ValueKey('info-tick-相似文件')));
    expect(tickSize, const Size(8, 2),
        reason: '刻度是向左伸出的 8×2 矩形提示刻度，不是大圆点');
    for (final t in titles) {
      expect(find.byKey(ValueKey('info-tick-$t')), findsOneWidget, reason: t);
    }
    // 占位推挤量净距：内容右缘 = 340-34，刻度左缘 = 340-10，
    // 净距 24；热区左缘 = 340-14，与内容净距 20（原边距量到热区）。
    final contentRect = tester.getRect(find.byKey(anchors[0]));
    final tickRect0 =
        tester.getRect(find.byKey(const ValueKey('info-tick-标签')));
    expect(contentRect.right, 340 - 20 - InfoScrollbar.hotWidth);
    expect(tickRect0.left - contentRect.right, 24,
        reason: '刻度向左伸出后与内容净距');
    expect(340 - InfoScrollbar.hotWidth - contentRect.right, 20,
        reason: '内容与滚动条热区净距');
    expect(find.byKey(const ValueKey('info-section-label')), findsOneWidget);

    // 拖滑轨到下段：内容跟着走，浮名换到靠后的分区。
    // 抓在位置线上拖：指针走多少，位置线走多少（1:1 跟手）。
    final thumbRect0 =
        tester.getRect(find.byKey(const ValueKey('info-thumb')));
    final grabY = thumbRect0.top + 10;
    await gesture.moveTo(Offset(333, grabY));
    await tester.pump();
        final drag = await tester.startGesture(Offset(333, grabY));
        await drag.moveTo(Offset(333, grabY + 200));
        await tester.pump();
    final thumbRect1 =
        tester.getRect(find.byKey(const ValueKey('info-thumb')));
    expect(thumbRect1.top - thumbRect0.top, closeTo(200, 1),
        reason: '拖动 1:1：指针下移 200，位置线顶同步下移 200');
    await drag.moveTo(const Offset(333, 480));
    await tester.pump();
    expect(controller.offset, greaterThan(600),
        reason: '拖滑轨应 seek 内容');
    await drag.up();
    await tester.pump();
    final label = tester.widget<Text>(
        find.byKey(const ValueKey('info-section-label')));
    expect(['相似文件', '关注度', '同目录文件'], contains(label.data),
        reason: '拖到下段浮名应是靠后分区，实际 ${label.data}');

    // 刻度是提示不是按钮：点刻度处走轨道 seek（位置线中心到指针），
    // 不做刻点吸附跳转、无动画等待。
    controller.jumpTo(0);
    await tester.pump();
    final tickRect =
        tester.getRect(find.byKey(const ValueKey('info-tick-标签')));
    // tickRect 仅证明刻度在；点其下方轨道空白处验立即 seek。
    expect(tickRect.height, 2);
    final tap = await tester.startGesture(const Offset(333, 500));
    await tester.pump();
    await tap.up();
    await tester.pump();
    expect(controller.offset, greaterThan(0),
        reason: '点轨道应立即 seek，不等动画');

    // 浮名首尾合理显示：指针到顶必是首分区「本机位置」、到底必是
    // 末分区「关注度」，浮名矩形钳在可视区内、右缘不贴边。
    await gesture.moveTo(const Offset(333, 2));
    await tester.pump();
    var labelText = tester
        .widget<Text>(find.byKey(const ValueKey('info-section-label')))
        .data;
    expect(labelText, '本机位置', reason: '指针到顶浮名应是首分区');
    var labelRect =
        tester.getRect(find.byKey(const ValueKey('info-section-label')));
    expect(labelRect.top, greaterThanOrEqualTo(0), reason: '浮名顶不溢出');
    expect(labelRect.right, lessThanOrEqualTo(340 - 20),
        reason: '浮名右缘距面板右界至少 20，不贴边');
    await gesture.moveTo(const Offset(333, 638));
    await tester.pump();
    labelText = tester
        .widget<Text>(find.byKey(const ValueKey('info-section-label')))
        .data;
    expect(labelText, '关注度', reason: '指针到底浮名应是末分区');
    labelRect =
        tester.getRect(find.byKey(const ValueKey('info-section-label')));
    expect(labelRect.bottom, lessThanOrEqualTo(640),
        reason: '浮名底不溢出可视区');

    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/info_scrollbar.png'));
  });
}
