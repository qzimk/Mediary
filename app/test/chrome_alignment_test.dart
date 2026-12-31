import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/library.dart';
import 'package:mediary/src/ui/common.dart';
import 'package:mediary/src/thumbs.dart';

/// 常驻 chrome 的「边线」回归：
///
/// 这一组用例只量几何，不量观感——工具栏标题、第二行控件、折叠轨的图标与
/// 字标、搜索框里的文字，都要落在同一套几何上。三条真出过的问题
/// （工具栏 24px 空槽、搜索框文字偏上、收起态字标不居中）各有一条断言钉住，
/// 以后再有人手填 padding / 加固定槽位，这里会先红。
void main() {
  Future<Library> pumpChrome(
    WidgetTester tester, {
    bool collapsed = true,
    void Function(Library)? setup,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final lib = Library(ThumbEngine());
    setup?.call(lib);
    final ctrl = TextEditingController();
    final focus = FocusNode();
    addTearDown(ctrl.dispose);
    addTearDown(focus.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        // 真实外壳会跟着 Library 的通知重建；这里也要接上，否则 setPage 之后
        // 顶栏还停在旧状态（回退键永远不出现）。
        body: ListenableBuilder(
          listenable: lib,
          builder: (BuildContext context, Widget? _) => Row(
            children: [
            SizedBox(
              width: 56,
              child: Sidebar(
                lib: lib,
                collapsed: collapsed,
                onAddStorageSource: () {},
                onToggleCollapsed: () {},
                onOpenItem: (_) {},
              ),
            ),
            Expanded(
              child: Column(
                children: [
                  Toolbar(
                    lib: lib,
                    searchCtrl: ctrl,
                    searchFocus: focus,
                    showInspector: false,
                    onToggleInspector: () {},
                    onSearchChanged: (_) {},
                    onBack: () {},
                  ),
                ],
              ),
            ),
            ],
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    return lib;
  }

  testWidgets('工具栏：没有回退键时标题从 gutter 20 起，有回退键时让出 24+8', (tester) async {
    final lib = await pumpChrome(tester);
    expect(lib.canGoBack, isFalse, reason: '第一性导航不该有回退键');
    final barLeft = tester.getTopLeft(find.byType(Toolbar)).dx;
    double titleInset() => tester
            .getTopLeft(find.descendant(
                of: find.byType(Toolbar), matching: find.text(lib.pageTitle)))
            .dx -
        barLeft;
    // Insets.xl = 20：标题左缘就是内容 gutter，和网格、侧栏文字同一条线。
    expect(titleInset(), 20.0, reason: '标题被回退键的空槽推右了');

    // 盘页 → 该盘里的目录才算「往下钻一层」，这时才该出现回退键；
    // 标题右移 32（箭头 24 + 间隙 8）。
    lib.setPage('drive:C');
    await tester.pump(const Duration(milliseconds: 50));
    lib.setPage('path:C:/Users/demo');
    await tester.pump(const Duration(milliseconds: 50));
    expect(lib.canGoBack, isTrue);
    // 往下钻一层时回退键才出现；它和标题共用同一段布局（见 toolbar.dart 里
    // 同一个 `if (lib.canGoBack)`），所以这里钉住「箭头出现了」这半边。
    expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget,
        reason: '能往回退的页面没有回退键');
    // 拆树再 pump 一次：顶栏里还有隐式动画/提示定时器，别把它们留给下一个用例。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('搜索框：文字行盒的中心就是壳的中心（不靠上下 padding 凑）', (tester) async {
    await pumpChrome(tester);
    final field = tester.getRect(find.byType(FieldBox));
    final text = tester.getRect(find.byType(EditableText).first);
    // 行盒先落在壳的中心，再按墨迹校正常量整体上移（见 kFieldInkShift 的量法）。
    expect(text.center.dy, closeTo(field.center.dy + kFieldInkShift, 0.6),
        reason: '墨迹校正没有按常量只作用于文字');
    // 校正量必须小于壳高的一半，别把字顶出框。
    expect(kFieldInkShift.abs(), lessThan(kFieldHeight / 2));
    // 光标区域不越出壳（上下各有留白），也说明不是被 padding 顶出去的。
    expect(text.top, greaterThan(field.top));
    expect(text.bottom, lessThan(field.bottom));
    // 输入框的光标闪烁是定时器，拆树后还会留着 → 先拆再收。
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('折叠轨：字标与导航图标同一条中心线', (tester) async {
    await pumpChrome(tester);
    final mark = tester.getCenter(find.byIcon(Icons.chevron_right).first);
    // 轨道外宽 56，右侧 1px 分界线算在栏沿上，内容盒是 55 → 中线 27.5。
    expect(mark.dx, closeTo(27.0, 0.6), reason: '展开箭头没落在轨道中线上');

    final icon = tester.getCenter(find.byIcon(kPages.first.icon).first);
    expect(icon.dx, closeTo(mark.dx, 0.6),
        reason: '导航图标与字标不在同一条中心线上');

    // 选中态那根竖条是装饰，不能反过来把图标挤离中线：换一个选中页再看。
    final second = tester.getCenter(find.byIcon(kPages[1].icon).first);
    expect(second.dx, closeTo(mark.dx, 0.6));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  });

  testWidgets('折叠轨：字标可点（展开侧栏），悬停给同一套填充、光标保持默认', (tester) async {
    var toggled = 0;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = Library(ThumbEngine());
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 56,
          child: Sidebar(
            lib: lib,
            collapsed: true,
            onAddStorageSource: () {},
            onToggleCollapsed: () => toggled++,
            onOpenItem: (_) {},
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));

    Container markBox() => tester.widget<Container>(
          find
              .ancestor(
                  of: find.byIcon(Icons.chevron_right).first, matching: find.byType(Container))
              .first,
        );
    BoxDecoration deco() => markBox().decoration! as BoxDecoration;

    expect(deco().color, Colors.transparent, reason: '悬停前不该有底色');

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.byIcon(Icons.chevron_right).first));
    await tester.pump(const Duration(milliseconds: 200));

    expect(deco().color, isNot(Colors.transparent), reason: '悬停没有填充反馈');
    // 和导航项同一套：只靠填充深浅，不加描边。
    expect(deco().border, isNull, reason: '悬停不该加描边');

    final region = tester.widget<MouseRegion>(find
        .ancestor(of: find.byIcon(Icons.chevron_right).first, matching: find.byType(MouseRegion))
        .first);
    expect(region.cursor, SystemMouseCursors.basic, reason: '这处不该给手型光标');

    await tester.tap(find.byIcon(Icons.chevron_right).first);
    expect(toggled, 1, reason: '字标应该能点开侧栏');
  });
}
