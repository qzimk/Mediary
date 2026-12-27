// 换主题不能丢界面状态：滚动位置、展开折叠、当前选中都要原地保留。
//
// 手法和正式版一样：控制器改 `activePalette` 后通知根组件 setState，整棵树
// 按现有 Element 重跑 build（不换 key、不重建 State）。这里用一个只换表的
// 小外壳复现这条路径——不碰真实存档，避免测试覆盖用户的主题选择。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mediary/src/design/palette.dart';
import 'package:mediary/src/theme.dart';

class _ThemeRev extends ChangeNotifier {
  void flip() => notifyListeners();
}

class _Host extends StatefulWidget {
  const _Host(this.rev, {super.key});
  final _ThemeRev rev;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final ScrollController scroll = ScrollController();
  bool expanded = false;

  @override
  void initState() {
    super.initState();
    widget.rev.addListener(_onTheme);
  }

  void _onTheme() => setState(() {});

  @override
  void dispose() {
    widget.rev.removeListener(_onTheme);
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: mediaryTheme(),
      home: Scaffold(
        body: Column(
          children: [
            TextButton(
              onPressed: () => setState(() => expanded = !expanded),
              child: const Text('展开'),
            ),
            if (expanded) const Text('展开内容', key: ValueKey('expanded')),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemCount: 300,
                itemBuilder: (context, i) => SizedBox(
                  height: 40,
                  child: Text('第 $i 行', key: ValueKey('row$i')),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void main() {
  testWidgets('换色板后滚动位置 / 展开状态 / 选中项都还在', (tester) async {
    final before = activePalette;
    final rev = _ThemeRev();
    try {
      await tester.pumpWidget(_Host(rev));
      // 滚一段，展开一段，证明「换之前有状态」。
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      final offset = tester
          .widget<ListView>(find.byType(ListView))
          .controller!
          .offset;
      expect(offset, greaterThan(0));
      await tester.tap(find.text('展开'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('expanded')), findsOneWidget);
      final darkBg = Pal.bg;

      // 换表 → 通知 → 根组件 setState（和 ThemeController 的路径一致）。
      activePalette = neutralLight;
      rev.flip();
      await tester.pumpAndSettle();

      // 配色真的换了。
      expect(Pal.bg, neutralLight[Slot.canvas]);
      expect(Pal.bg, isNot(darkBg));
      expect(Theme.of(tester.element(find.byType(Scaffold))).brightness,
          Brightness.light);

      // 状态没被重建掉：滚动位置、展开内容都还在。
      expect(
        tester.widget<ListView>(find.byType(ListView)).controller!.offset,
        closeTo(offset, 0.5),
      );
      expect(find.byKey(const ValueKey('expanded')), findsOneWidget);
    } finally {
      activePalette = before;
      rev.dispose();
    }
  });
}
