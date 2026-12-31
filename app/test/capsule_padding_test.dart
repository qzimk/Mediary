import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/design/tokens.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  testWidgets('只有隐藏类型胶囊时上下净距一致且不小于卡片间距', (tester) async {
    tester.view.physicalSize = const Size(900, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    // 默认隐藏类型非空且无其它筛选：胶囊行只有这一颗。
    expect(lib.hiddenTypes, isNotEmpty);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        backgroundColor: Pal.bg,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 工具栏替身：底边距与真工具栏同为 Insets.sm。
            Container(
              height: 64,
              padding: const EdgeInsets.fromLTRB(
                  Insets.xl, Insets.md, Insets.xl, Insets.sm),
              alignment: Alignment.bottomLeft,
              child: const Text('全部文件'),
            ),
            FilterChips(lib: lib),
            // 第一行卡片替身：左缘与网格同 gutter。
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Row(children: [
                for (var i = 0; i < 4; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Container(
                      width: 150,
                      height: 110,
                      decoration: BoxDecoration(
                          color: Pal.bg3,
                          borderRadius: BorderRadius.circular(10))),
                ],
              ]),
            ),
          ],
        ),
      ),
    ));
    await tester.pump();
    final chipText = find.textContaining('已隐藏类型');
    expect(chipText, findsOneWidget);
    // 胶囊本体是文字外层带圆角底色的 Container。
    final chip = find.ancestor(
        of: chipText,
        matching: find.byWidgetPredicate((w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).borderRadius ==
                BorderRadius.circular(Radii.pill)));
    final chipRect = tester.getRect(chip.first);
    final toolbarBottom = 64.0;
    final cardTop = tester.getRect(find.byType(Row).last).top;
    // 上净距 = 工具栏底边距 8 + 胶囊行顶 4；下净距 = 退让 12。
    expect(chipRect.top - (toolbarBottom - Insets.sm),
        Insets.boundaryRetreat,
        reason: '胶囊上缘离工具栏内容净距须为退让档 12');
    expect(cardTop - chipRect.bottom, Insets.boundaryRetreat,
        reason: '胶囊下缘离第一行卡片净距须为退让档 12，不小于卡片间距 8');
    expect(chipRect.left, Insets.xl, reason: '胶囊左缘与卡片左缘对齐');
    await expectLater(
        find.byType(MaterialApp), matchesGoldenFile('goldens/capsule_padding.png'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
