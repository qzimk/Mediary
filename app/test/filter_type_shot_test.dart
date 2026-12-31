import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

void main() {
  test('分类内类型筛选不生效且不接受新选，离开恢复', () {
    final lib = Library(ThumbEngine());
    lib.page = 'all';
    lib.toggleFilter('category', 'photo');
    expect(lib.effectiveFilterCategory, 'photo');
    expect(lib.activeFilterCount, 1);
    lib.page = 'center:visual';
    expect(lib.inCenterPage, isTrue);
    expect(lib.effectiveFilterCategory, isNull);
    expect(lib.activeFilterCount, 0);
    lib.toggleFilter('category', 'video');
    expect(lib.filterCategory, 'photo', reason: '分类内强选被拒、旧选择保留');
    lib.page = 'center:audio';
    expect(lib.effectiveFilterCategory, isNull);
    lib.page = 'center:other';
    expect(lib.effectiveFilterCategory, isNull);
    lib.page = 'all';
    expect(lib.effectiveFilterCategory, 'photo', reason: '离开分类恢复');
    lib.dispose();
  });

  testWidgets('分类内筛选面板无文件类型组，普通页保留', (tester) async {
    tester.view.physicalSize = const Size(640, 520);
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
    // 左（分类内）无文件类型，右（普通页）有：全屏只出现一次。
    expect(find.text('文件类型'), findsOneWidget);
    expect(find.text('大小'), findsNWidgets(2));
    await expectLater(find.byType(Scaffold),
        matchesGoldenFile('goldens/filter_type.png'));
  });
}
