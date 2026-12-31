import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/models.dart';
import 'package:mediary/src/theme.dart';
import 'package:mediary/src/thumbs.dart';

MediaItem _item(String name, {MediaKind kind = MediaKind.image}) => MediaItem(
      sourceId: 'test',
      rel: name,
      name: name,
      dir: r'D:\Photos',
      kind: kind,
      size: 1024,
      modified: DateTime(2025, 6, 1),
    );

void main() {
  test('跟随全局真生效：全部显示/种类隐藏/格式筛选一并撤回全局', () {
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    lib.items = [_item('a.jpg'), _item('b.md', kind: MediaKind.markdown)];
    final globalHidden = Set<String>.of(lib.hiddenTypes);
    expect(globalHidden, isNotEmpty);
    expect(lib.viewFollowsGlobal, isTrue);
    expect(lib.isExtShownHere('md'), isFalse, reason: '全局隐藏 md');

    // 全部显示只覆盖本视图，不毁全局——旧版清全局后跟随全局无从恢复。
    lib.showAllKindsInView();
    expect(lib.isExtShownHere('md'), isTrue);
    expect(lib.hiddenTypes, globalHidden, reason: '全局设置完好');
    expect(lib.viewFollowsGlobal, isFalse);

    // 跟随全局：md 回到全局隐藏，状态可见。
    lib.clearViewKindOverride();
    expect(lib.viewShowAllHere, isFalse);
    expect(lib.viewFollowsGlobal, isTrue);
    expect(lib.isExtShownHere('md'), isFalse, reason: '回到全局隐藏');

    // 种类隐藏 + 格式筛选同样一并撤。
    lib.toggleKindInView(MediaKind.image);
    lib.toggleFilterExt('jpg');
    expect(lib.isExtShownHere('jpg'), isFalse);
    lib.clearViewKindOverride();
    expect(lib.viewHiddenKindCount, 0);
    expect(lib.filterExts, isEmpty);
    expect(lib.isExtShownHere('jpg'), isTrue);
    expect(lib.viewFollowsGlobal, isTrue);

    // 已跟随全局时再点不崩、状态不变（有 toast 反馈，不再静默）。
    lib.clearViewKindOverride();
    expect(lib.viewFollowsGlobal, isTrue);

    // 全部显示后手动开关种类，覆盖退出、开关真生效。
    lib.showAllKindsInView();
    lib.toggleKindInView(MediaKind.image);
    expect(lib.viewShowAllHere, isFalse);
    expect(lib.isExtShownHere('jpg'), isFalse);
  });

  testWidgets('类型菜单页脚：跟随全局地球图标+当前态亮起', (tester) async {
    tester.view.physicalSize = const Size(1280, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine())..page = 'all';
    addTearDown(lib.dispose);
    lib.items = [_item('a.jpg'), _item('b.md', kind: MediaKind.markdown)];
    lib.showAllKindsInView();
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        body: ListenableBuilder(
          listenable: lib,
          builder: (context, _) => Toolbar(
            lib: lib,
            searchCtrl: ctrl,
            searchFocus: focus,
            showInspector: false,
            onToggleInspector: () {},
            onSearchChanged: (_) {},
            onBack: () {},
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.text('类型'));
    await tester.pumpAndSettle();
    expect(find.text('跟随全局'), findsOneWidget);
    expect(find.byIcon(Icons.language_outlined), findsOneWidget,
        reason: '地球经纬表全局，不再用调节杆');
    expect(find.byIcon(Icons.tune_outlined), findsNothing);
    // 全部显示覆盖中：该按钮亮起带勾，跟随全局未亮。
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/follow_global.png'));
    // 点跟随全局真生效，菜单内状态翻转。
    await tester.tap(find.text('跟随全局'));
    await tester.pumpAndSettle();
    expect(lib.viewFollowsGlobal, isTrue);
    expect(lib.isExtShownHere('md'), isFalse);
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
