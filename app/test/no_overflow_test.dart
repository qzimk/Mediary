import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
