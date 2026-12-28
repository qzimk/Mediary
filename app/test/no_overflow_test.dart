import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/src/ui/resizable_pane.dart';

/// UI 不报警示：主要容器在最小宽度下无 RenderFlex overflow。
/// 播放小块按钮行：左栏最小内宽 216，6 颗 26px 图标按钮（play_bar 实际尺寸）。
void main() {
  testWidgets('播放小块按钮行最小宽无溢出', (tester) async {
    final errors = <FlutterErrorDetails>[];
    final old = FlutterError.onError;
    FlutterError.onError = errors.add;
    try {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 216,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var i = 0; i < 6; i++)
                  IconButton(
                    iconSize: 17,
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                    constraints:
                        const BoxConstraints.tightFor(width: 26, height: 26),
                    icon: const Icon(Icons.play_arrow),
                    onPressed: () {},
                  ),
              ],
            ),
          ),
        ),
      ));
    } finally {
      FlutterError.onError = old;
    }
    expect(
      errors.where((e) => e.exceptionAsString().contains('overflow')),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('左栏导航行窄宽无溢出（动画挤压回归）', (tester) async {
    // 复刻 _NavItem 行结构：图标+间距+Expanded 标签+固有宽计数，
    // 约束 w=17（用户日志）到 56 都不许 overflow。
    for (final w in [17.0, 40.0, 56.0, 120.0]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: w,
            height: 31,
            child: w < 44
                ? const Center(
                    child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Icon(Icons.folder_outlined, size: 16)))
                : Row(children: [
                    const Icon(Icons.folder_outlined, size: 16),
                    const SizedBox(width: 9),
                    const Expanded(
                      child: Text('听觉中心长标签',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    if (w >= 120) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 72),
                        child: const Text('123456',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right),
                      ),
                    ],
                  ]),
          ),
        ),
      ));
      expect(tester.takeException(), isNull, reason: 'width=$w');
    }
  });

  testWidgets('左栏宽度动画裁剪不挤压内容', (tester) async {
    // 复刻 shell：AnimatedContainer + ClipRect + OverflowBox 目标宽。
    Widget app(double w) => MaterialApp(
          home: Scaffold(
            body: Row(children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: w,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 272,
                    maxWidth: 272,
                    child: SizedBox(
                      width: 272,
                      child: Row(children: const [
                        Icon(Icons.computer_outlined, size: 16),
                        SizedBox(width: 9),
                        Expanded(
                            child: Text('本机',
                                maxLines: 1, overflow: TextOverflow.ellipsis)),
                        Text('203068'),
                      ]),
                    ),
                  ),
                ),
              ),
              const Expanded(child: SizedBox()),
            ]),
          ),
        );
    await tester.pumpWidget(app(56));
    await tester.pumpWidget(app(272));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('列表骨架矮视口无底溢（439高溢81回归）', (tester) async {
    // 复刻 GallerySkeleton._listBones：行数按可用高算，每行 42+10。
    for (final h in [200.0, 439.4, 600.0]) {
      final rows = (h / 52).floor().clamp(1, 10);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 936,
            height: h,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < rows; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(children: [
                      Container(width: 42, height: 42),
                      const SizedBox(width: 12),
                      const Expanded(child: SizedBox(height: 12)),
                      const SizedBox(width: 12),
                      const SizedBox(width: 80, height: 10),
                    ]),
                  ),
              ],
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull, reason: 'height=$h');
    }
  });

  testWidgets('左栏计数靠右缘不落中间（Expanded+Flexible 平分回归）', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 272,
          height: 31,
          child: Row(children: [
            Icon(Icons.computer_outlined, size: 16),
            SizedBox(width: 9),
            Expanded(
              child: Text('本机', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 72),
              child: Text('203068',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right),
            ),
          ]),
        ),
      ),
    ));
    final right = tester.getTopRight(find.text('203068')).dx;
    expect(right, closeTo(272, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('左栏拖动只报候选宽画虚拟边，松手才落位', (tester) async {
    final ghost = ValueNotifier<double?>(null);
    double? committed;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          Row(children: [
            const SizedBox(width: 272, child: ColoredBox(color: Colors.grey)),
            PaneDragHandle(
              width: 272,
              minW: 260,
              maxW: 420,
              side: PaneHandleSide.right,
              onGhost: (w) => ghost.value = w,
              onCommit: (w) => committed = w,
              onRestore: () {},
            ),
            const Expanded(child: SizedBox()),
          ]),
          Positioned.fill(
            child: PaneGhostOverlay(ghost: ghost, fromLeft: true),
          ),
        ]),
      ),
    ));
    final gesture = await tester
        .startGesture(tester.getCenter(find.byType(PaneDragHandle)));
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    // 拖动中：只有候选宽与虚拟边，没有落位。
    expect(ghost.value, closeTo(332, 1));
    expect(committed, isNull);
    expect(find.byType(PaneGhostBar), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(committed, closeTo(332, 1));
    expect(ghost.value, isNull);
    expect(tester.takeException(), isNull);
    ghost.dispose();
  });
}
