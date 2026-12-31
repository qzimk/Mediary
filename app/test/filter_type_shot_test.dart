import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  test('文件类型筛选全上下文去掉，旧入口强选被忽略', () {
    final lib = Library(ThumbEngine());
    for (final page in ['all', 'center:visual', 'center:audio', 'favorites']) {
      lib.page = page;
      lib.toggleFilter('category', 'photo');
      expect(lib.activeFilterCount, 0, reason: '$page 不接受类型筛选');
    }
    lib.dispose();
  });

  testWidgets('筛选面板全上下文无文件类型组', (tester) async {
    tester.view.physicalSize = const Size(820, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'center:visual';
    final all = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    addTearDown(all.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Row(children: [
          FilterPanel(lib: lib),
          const VerticalDivider(width: 1),
          FilterPanel(lib: all),
        ]),
      ),
    ));
    await tester.pump();
    // 分类内与普通页都不再给文件类型。
    expect(find.text('文件类型'), findsNothing);
    expect(find.text('大小'), findsNWidgets(2));
    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/filter_type.png'));
  });
}
