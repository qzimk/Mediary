import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/ui/scroll_memory.dart';

/// 滚动条自适应（2026-12-28 业主判据放宽）：
/// 比例滑块长 ≤ 自身宽度（成圆形/方形，失去承载视口/容器比例作用）
/// → 滚动杆（位置线）；大于宽度才经典滚动条（滑块按比例）。
void main() {
  group('scrollBarForm 切换阈值', () {
    // 轨道 600、视口 600、滑块宽 6 → 滑块长=360000/内容，内容 60000 时正好 6。
    ScrollBarForm form(double content) => scrollBarForm(
          contentExtent: content,
          viewportExtent: 600,
          trackExtent: 600,
        );

    test('内容不满/刚超一屏：经典', () {
      expect(form(600), ScrollBarForm.classic);
      expect(form(1200), ScrollBarForm.classic);
      expect(form(30000), ScrollBarForm.classic); // 滑块长 12 > 宽 6
      expect(form(59999), ScrollBarForm.classic); // 滑块长略大于 6
    });

    test('恰好成方形/圆形（滑块长=宽）：滚动杆', () {
      expect(form(60000), ScrollBarForm.rod);
      expect(
        scrollThumbExtent(
            contentExtent: 60000, viewportExtent: 600, trackExtent: 600),
        kScrollThumbWidth,
      );
    });

    test('滑块长小于宽：滚动杆', () {
      expect(form(60001), ScrollBarForm.rod);
      expect(form(6000000), ScrollBarForm.rod);
    });

    test('滚动区越矮越容易切杆（比例滑块更短）', () {
      // 轨道 300、视口 600 → 滑块长=180000/内容，内容 30000 时正好 6。
      expect(
        scrollBarForm(
            contentExtent: 30000, viewportExtent: 600, trackExtent: 300),
        ScrollBarForm.rod,
      );
      expect(
        scrollBarForm(
            contentExtent: 29999, viewportExtent: 600, trackExtent: 300),
        ScrollBarForm.classic,
      );
    });

    test('无效尺寸归经典（不画滚动条的情形）', () {
      expect(
          scrollBarForm(
              contentExtent: 0, viewportExtent: 600, trackExtent: 600),
          ScrollBarForm.classic);
      expect(
          scrollBarForm(
              contentExtent: 1000, viewportExtent: 0, trackExtent: 600),
          ScrollBarForm.classic);
    });
  });

  group('scrollThumbExtent 比例滑块', () {
    test('严格比例，不设下限撑大', () {
      // 内容 2 倍视口 → 滑块半条轨道；10 倍 → 60；100 倍 → 6（不撑到 18）。
      expect(
          scrollThumbExtent(
              contentExtent: 1200, viewportExtent: 600, trackExtent: 600),
          300);
      expect(
          scrollThumbExtent(
              contentExtent: 6000, viewportExtent: 600, trackExtent: 600),
          60);
      expect(
          scrollThumbExtent(
              contentExtent: 60000, viewportExtent: 600, trackExtent: 600),
          6);
    });
  });

  group('组件形态（竖向配对层）', () {
    Future<void> pumpBar(WidgetTester tester, int itemCount) async {
      final controller = ScrollController();
      final hot = ValueNotifier<bool>(false);
      final drag = ValueNotifier<bool>(false);
      addTearDown(controller.dispose);
      addTearDown(hot.dispose);
      addTearDown(drag.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            // 滚动条在视口外：内容与 24px 独立轨道并排，轨道右缘留 2。
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView.builder(
                    key: const ValueKey('viewport'),
                    controller: controller,
                    itemExtent: 100,
                    itemCount: itemCount,
                    itemBuilder: (_, i) => Text('item $i'),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: SizedBox(
                    width: 24,
                    child: Stack(children: [
                      Positioned.fill(
                        child: IgnorePointer(
                          child: ScrollLineIndicator(
                              controller: controller, hot: hot, drag: drag),
                        ),
                      ),
                      Positioned.fill(
                        child: SlimScrollbar(
                            controller: controller, hot: hot, drag: drag),
                      ),
                    ]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump();
    }

    bool hasBoxWithColor(WidgetTester tester, Color color) {
      return tester
          .widgetList<DecoratedBox>(find.byType(DecoratedBox))
          .any((b) => (b.decoration as BoxDecoration?)?.color == color);
    }

    testWidgets('轨道在视口外：内容宽不含轨道', (tester) async {
      await pumpBar(tester, 20);
      // 总宽 400 - 轨道 24 - 右缘 2 = 374，内容视口不被轨道压。
      expect(tester.getSize(find.byKey(const ValueKey('viewport'))).width, 374);
      expect(
          tester.getTopLeft(find.byType(SlimScrollbar)).dx, 374);
    });

    testWidgets('内容少：经典比例滑块，无位置线', (tester) async {
      await pumpBar(tester, 20); // 内容 2000，3.3 倍视口
      expect(hasBoxWithColor(tester, Pal.scrollGrabIdle), isTrue);
      expect(hasBoxWithColor(tester, Pal.scrollLine), isFalse);
    });

    testWidgets('内容极多：滚动杆位置线，无比例滑块', (tester) async {
      await pumpBar(tester, 100000); // 内容 1000 万，滑块长远小于宽
      expect(hasBoxWithColor(tester, Pal.scrollLine), isTrue);
      expect(hasBoxWithColor(tester, Pal.scrollGrabIdle), isFalse);
    });
  });

  testWidgets('拖拽跟手：指针位移同帧落地，滑块高拖动中不变', (tester) async {
    final controller = ScrollController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ListView.builder(
            controller: controller,
            itemCount: 100,
            itemBuilder: (_, i) => SizedBox(height: 50 + (i % 7) * 13),
          ),
          Positioned(
            top: 0, bottom: 0, right: 2, width: 24,
            child: SlimScrollbar(controller: controller),
          ),
        ]),
      ),
    ));
    await tester.pump();
    double thumbH() {
      // 经典滑块是带 scrollGrab* 色的 DecoratedBox，取其渲染高。
      for (final e in find.byType(DecoratedBox).evaluate()) {
        final b = e.widget as DecoratedBox;
        final c = (b.decoration as BoxDecoration?)?.color;
        if (c == Pal.scrollGrabIdle || c == Pal.scrollGrabHover ||
            c == Pal.scrollGrabDrag || c == Pal.scrollGrabAwake) {
          return tester.getSize(find.byWidget(b)).height;
        }
      }
      return -1;
    }
    final h0 = thumbH();
    expect(h0, greaterThan(0));
    final gesture = await tester.startGesture(const Offset(790, 60));
    await tester.pump();
    final before = controller.offset;
    await gesture.moveBy(const Offset(0, 40));
    // 合并落地：滑块跟指针走，内容在下一帧起始 jumpTo（同帧 build 前），
    // pump 一帧后必须已落地，这就是跟手（2026-12-31 恢复帧合并）。
    await tester.pump();
    expect(controller.offset, greaterThan(before));
    expect(thumbH(), h0);
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    expect(thumbH(), h0);
    await gesture.up();
    // 交互闸门按真实时钟判，fake pump 排不空其链式定时器，先等真实时间过。
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    for (var i = 0; i < 60; i++) { await tester.pump(const Duration(milliseconds: 100)); }
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 60; i++) { await tester.pump(const Duration(milliseconds: 100)); }
  });
}
