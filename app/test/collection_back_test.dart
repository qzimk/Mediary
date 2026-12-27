import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/thumbs.dart';

/// 集合详情页的「出口」回归：进去之后必须能退回点开它的那一页，
/// 且退回去的那一页要跟离开时一样（页签、选中、滚动槽位都不重置）。
void main() {
  MediaItem img(String name, DateTime when) => MediaItem(
        sourceId: 'test',
        rel: name,
        name: name,
        dir: 'fixture',
        kind: MediaKind.image,
        size: 1,
        modified: when,
      );

  Library seeded() {
    final lib = Library(ThumbEngine());
    lib.items = [img('a.jpg', DateTime(2026, 1, 1)), img('b.jpg', DateTime(2026, 1, 2))];
    return lib;
  }

  test('进集合留一步可退，回退回到点开它的那一页', () {
    final lib = seeded();
    lib.setPage('collections');
    expect(lib.canGoBack, isFalse, reason: '刚进集合页，没有上一级');

    lib.setPage('col:manual:x');
    expect(lib.canGoBack, isTrue, reason: '集合详情页没有可退的一步，顶栏就不会有回退键');

    expect(lib.goBack(), isTrue);
    expect(lib.page, 'collections', reason: '回退没回到点开集合的那一页');
    expect(lib.canGoBack, isFalse, reason: '退到头了还留着一步');
    lib.dispose();
  });

  test('回退后上级页的页签与选中保持原样', () {
    final lib = seeded();
    lib.setPage('collections');
    lib.setCollectionsTab('manual');
    // 上级页上选了两个文件（真实入口里是点开集合前的那一份选中）。
    lib.selectAll(lib.items);
    final picked = lib.selected.toList()..sort();
    expect(picked.length, 2);

    lib.setPage('col:manual:x');
    expect(lib.selected, isEmpty, reason: '进详情页本来就该清掉上一页的选中');

    expect(lib.goBack(), isTrue);
    expect(lib.collectionsTab, 'manual', reason: '返回把页签重置回「智能集合」了');
    expect(lib.selected.toList()..sort(), picked, reason: '返回把上级页的选中弄丢了');
    lib.dispose();
  });

  test('回退只还原还解析得到的条目，不硬造消失的文件', () {
    final lib = seeded();
    lib.setPage('collections');
    lib.selectAll(lib.items);
    lib.setPage('col:manual:x');
    // 离开期间其中一个文件被移出索引。
    lib.items = [lib.items.first];
    final alive = lib.items.first.id;

    expect(lib.goBack(), isTrue);
    expect(lib.selected.toList(), [alive]);
    lib.dispose();
  });

  testWidgets('集合详情页的顶栏出现回退键，点它就走回退', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = seeded();
    lib.setPage('collections');
    lib.setPage('col:manual:x');
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);
    var backs = 0;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (BuildContext context, Widget? _) => SizedBox(
            width: 1280,
            child: Toolbar(
              lib: lib,
              searchCtrl: ctrl,
              searchFocus: focus,
              showInspector: false,
              onToggleInspector: () {},
              onSearchChanged: (_) {},
              onBack: () => backs++,
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget,
        reason: '集合详情页没有回退入口');

    await tester.tap(find.byIcon(Icons.arrow_back_rounded));
    await tester.pump(const Duration(milliseconds: 50));
    expect(backs, 1, reason: '回退键点下去没有走回退');

    // 顶栏里还有隐式动画与提示定时器，拆树再 pump 一次别留给下一个用例。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
    lib.dispose();
  });
}
