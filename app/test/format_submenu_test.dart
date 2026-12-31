import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mediary/main.dart';
import 'package:mediary/src/centers.dart';
import 'package:mediary/src/core/filter_rules.dart';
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

Library _lib() {
  final lib = Library(ThumbEngine())..page = 'all';
  lib.items = [
    _item('a.jpg'),
    _item('b.jpg'),
    _item('c.png'),
    _item('d.pdf', kind: MediaKind.pdf),
    _item('e.mp3', kind: MediaKind.audio),
    _item('f.flac', kind: MediaKind.audio),
  ];
  return lib;
}

void main() {
  test('格式审计计数按分类与类型，降序', () {
    final lib = _lib();
    addTearDown(lib.dispose);
    final visual = lib.formatFacetsForCenter(MediaCenter.visual);
    expect(visual['jpg'], 2);
    expect(visual['png'], 1);
    expect(visual['pdf'], 1);
    expect(visual.containsKey('mp3'), isFalse);
    expect(visual.keys.first, 'jpg', reason: '计数降序，审计先看大头');
    final audio = lib.formatFacetsForCenter(MediaCenter.audio);
    expect(audio, {'flac': 1, 'mp3': 1});
    expect(lib.formatFacetsForKind(MediaKind.image), {'jpg': 2, 'png': 1});
    expect(lib.formatFacetsForKind(MediaKind.audio), {'flac': 1, 'mp3': 1});
  });

  testWidgets('左边分类箭头开格式二级菜单，开关多选不关菜单', (tester) async {
    tester.view.physicalSize = const Size(1100, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = _lib();
    addTearDown(lib.dispose);
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        body: Row(children: [
          SizedBox(
            width: 272,
            // 真机 shell 监听 lib 重建侧栏，测试台同口径，
            // 否则菜单已选态不刷新、截图看不出勾选。
            child: ListenableBuilder(
              listenable: lib,
              builder: (context, _) => Sidebar(
              lib: lib,
                onAddStorageSource: () {},
                onOpenItem: (_) {},
              ),
            ),
          ),
          const Expanded(child: SizedBox()),
        ]),
      ),
    ));
    await tester.pump();
    // 视觉行尾箭头（三个分类各一枚，第一枚是视觉）。
    final chevrons = find.byIcon(Icons.chevron_right_rounded);
    expect(chevrons, findsNWidgets(3));
    await tester.tap(chevrons.first);
    await tester.pumpAndSettle();
    expect(find.text('视觉的格式'), findsOneWidget);
    expect(find.text('.jpg'), findsOneWidget);
    expect(find.text('.png'), findsOneWidget);
    expect(find.text('.mp3'), findsNothing, reason: '听觉格式不进视觉审计');
    // 开 .jpg：自动进视觉页 + 格式生效，菜单不关可连选。
    await tester.tap(find.text('.jpg'));
    await tester.pumpAndSettle();
    expect(lib.filterExts, {'jpg'});
    expect(lib.page, 'center:visual');
    expect(find.text('.png'), findsOneWidget, reason: '开关后菜单仍开着');
    await tester.tap(find.text('.png'));
    await tester.pumpAndSettle();
    expect(lib.filterExts, {'jpg', 'png'});
    await expectLater(
        find.byType(MaterialApp), matchesGoldenFile('goldens/format_submenu.png'));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });

  testWidgets('高级条件 UI：下拉走菜单美化档', (tester) async {
    tester.view.physicalSize = const Size(820, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final lib = _lib()..page = 'center:visual';
    addTearDown(lib.dispose);
    lib.advConds.add(AdvCond('camera', 'contains', 'iPhone'));
    lib.advConds.add(AdvCond('width', 'gte', '3000'));
    await tester.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: mediaryTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: FilterPanel(lib: lib),
        ),
      ),
    ));
    await tester.pump();
    expect(find.text('高级条件'), findsOneWidget);
    expect(find.text('全部满足'), findsOneWidget);
    expect(find.text('任一满足'), findsOneWidget);
    expect(find.text('添加条件'), findsOneWidget);
    expect(find.byType(DropdownButton<String>), findsNothing,
        reason: '弹窗内二级 UI 不用原生 DropdownButton');
    // 打开字段下拉看菜单档（图标底块+勾选）。
    await tester.tap(find.text('相机'));
    await tester.pumpAndSettle();
    expect(find.text('文件名'), findsOneWidget);
    expect(find.text('关注度'), findsOneWidget);
    await expectLater(find.byType(MaterialApp),
        matchesGoldenFile('goldens/filter_advanced_ui.png'));
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 600));
    }
  });
}
